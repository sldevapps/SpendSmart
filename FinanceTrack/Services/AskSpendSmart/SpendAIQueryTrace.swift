#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

// MARK: - Query trace, query validation and question constraints
//
// Three independent safety layers that sit AROUND the model's tool arguments:
//   1. `SpendAIQueryTrace`        — a structured record of what a search call actually did (for the answer
//                                    check and the DEBUG diagnostics). The non-sensitive fields never contain
//                                    payees, memos, balances or account numbers.
//   2. `SpendAIQueryValidator`    — re-checks every returned record against the filters that were APPLIED,
//                                    independently of the engine's own selection code. A record that breaks
//                                    its own query is an engine error, never a confident answer.
//   3. `SpendAIQuestionConstraints` — reads the user's literal question for explicit monetary constraints and
//                                    checks the model's executed query preserved them. It never interprets the
//                                    question for the model; it only verifies a stated dollar amount was not
//                                    dropped or demoted into a text search.

/// What the user wants computed. Independent of which measure (spending, income, …) is meant.
enum SpendAIRecordOperation: String, Sendable, CaseIterable {
    case count, sum, list, average, minimum, maximum, latest, earliest, group, compare
}

struct SpendAIQueryTrace: Sendable, Equatable {
    var tool: String = "searchRecords"
    // Non-sensitive shape of the query.
    var operation: String = "list"
    var requestedSource: String = "all"
    var resolvedSource: String = "all"
    var accountTypes: [String] = []
    var accountScopeCount = 0
    var amountOperator: String?
    var dateScope: String = "all time"
    var direction: String = "any"
    var otherFilters: [String] = []
    // Counts.
    var authorizedAccounts = 0
    var manualRegisterRecords = 0
    var connectedRecords = 0
    var recordsSearched = 0
    var recordsMatched = 0
    // Outcome.
    var validation: String = "not run"
    var sourceStatus: String = "searched"
    // Sensitive — shown only after an explicit reveal in DEBUG; never in the redacted summary.
    #if DEBUG
    var sensitiveArguments: String = ""
    var sensitiveResult: String = ""
    #else
    // Release builds never keep arguments or results: the setters discard what they are given.
    var sensitiveArguments: String { get { "" } set { _ = newValue } }
    var sensitiveResult: String { get { "" } set { _ = newValue } }
    #endif

    /// A single redacted line: no payees, memos, balances, account names or amounts.
    var redactedSummary: String {
        var parts = ["\(tool)", "op=\(operation)", "source=\(requestedSource)→\(resolvedSource)", "status=\(sourceStatus)"]
        if !accountTypes.isEmpty { parts.append("accountTypes=\(accountTypes.joined(separator: "|"))") }
        if accountScopeCount > 0 { parts.append("accounts=\(accountScopeCount)") }
        parts.append("amountOp=\(amountOperator ?? "none")")
        parts.append("date=\(dateScope)")
        parts.append("direction=\(direction)")
        if !otherFilters.isEmpty { parts.append("filters=\(otherFilters.joined(separator: "|"))") }
        parts.append("authorizedAccounts=\(authorizedAccounts) registerRecords=\(manualRegisterRecords) connectedRecords=\(connectedRecords)")
        parts.append("searched=\(recordsSearched) matched=\(recordsMatched)")
        parts.append("validation=\(validation)")
        return parts.joined(separator: " ")
    }
}

// MARK: Validator

enum SpendAIQueryValidator {
    /// Every way a returned record can contradict the query that produced it. Empty = consistent.
    /// Written against the query's own fields, not the engine's code path.
    static func violations(records: [TransactionRecord], query: TransactionQuery) -> [String] {
        var found: [String] = []
        func flag(_ text: String) { if !found.contains(text) { found.append(text) } }
        for r in records {
            if let filter = query.amountFilter, !filter.matches(r.amount) { flag("a record's amount does not satisfy the \(filter.operatorName) amount filter") }
            if let exact = query.exactAmount, TransactionAmountFilter.cents(r.amount) != TransactionAmountFilter.cents(exact) { flag("a record's amount differs from the exact amount") }
            if let low = query.minAmount, TransactionAmountFilter.cents(r.amount) < TransactionAmountFilter.cents(low) { flag("a record is below the minimum amount") }
            if let high = query.maxAmount, TransactionAmountFilter.cents(r.amount) > TransactionAmountFilter.cents(high) { flag("a record is above the maximum amount") }
            if let range = query.dateRange, r.date < range.start || r.date >= range.end { flag("a record is outside the date range") }
            switch query.source {
            case .all: break
            case .connectedOnly: if r.source != .plaid { flag("a non-connected record is in a connected-only result") }
            case .registerOnly: if r.source == .plaid { flag("a connected record is in a register-only result") }
            }
            switch query.direction {
            case .any: break
            case .moneyIn: if !r.isMoneyIn { flag("a record is not money in") }
            case .moneyOut: if !r.isMoneyOut { flag("a record is not money out") }
            }
            if !query.types.isEmpty, !query.types.contains(r.type) { flag("a record has a type that was not requested") }
            if !query.accountTypes.isEmpty, !((r.accountType.map(query.accountTypes.contains) ?? false) || (r.destinationAccountType.map(query.accountTypes.contains) ?? false)) { flag("a record is on an account type that was not requested") }
            switch query.pendingState {
            case .any: break
            case .pendingOnly: if !r.isPending { flag("a posted record is in a pending-only result") }
            case .postedOnly: if r.isPending { flag("a pending record is in a posted-only result") }
            }
            switch query.paidState {
            case .any: break
            case .paidOnly: if !r.isPaid { flag("an unpaid record is in a paid-only result") }
            case .unpaidOnly: if r.isPaid { flag("a paid record is in an unpaid-only result") }
            }
            if !query.billTimings.isEmpty, !(r.classification.map(query.billTimings.contains) ?? false) { flag("a record has a bill classification that was not requested") }
            if query.billsOnly, !r.isBill { flag("a non-bill record is in a bills-only result") }
            if query.checksOnly || query.checkNumber != nil, r.checkNumber == nil { flag("a record without a check number is in a check result") }
        }
        // De-duplication invariant: no id twice.
        if Set(records.map(\.id)).count != records.count { flag("a record appears more than once") }
        return found
    }
}

// MARK: Question constraints

enum SpendAIQuestionConstraints {
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?:\$\s?([0-9][0-9,]*(?:\.[0-9]{1,2})?))|(?:\b([0-9][0-9,]*(?:\.[0-9]{1,2})?)\s?(?:dollars?|bucks|usd)\b)"#,
        options: [.caseInsensitive])

    /// Dollar amounts the user literally wrote ("$140", "140 dollars"). Bare numbers are NOT amounts here
    /// (they may be check numbers, counts or dates).
    static func statedAmounts(in question: String) -> [Decimal] {
        let ns = question as NSString
        var out: [Decimal] = []
        for match in pattern.matches(in: question, range: NSRange(location: 0, length: ns.length)) {
            for group in 1...2 where match.range(at: group).location != NSNotFound {
                let raw = ns.substring(with: match.range(at: group)).replacingOccurrences(of: ",", with: "")
                if let value = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")), !out.contains(value) { out.append(value) }
            }
        }
        return out
    }

    /// Problems with how the executed record searches treated the user's literal dollar amounts.
    /// Returns an empty list when the question states no amount, or every stated amount was applied as a
    /// typed amount filter in at least one successful search (or the question is not about records at all).
    static func unpreservedAmounts(question: String, appliedFilters: [TransactionAmountFilter?], searchedRecords: Bool) -> [Decimal] {
        let stated = statedAmounts(in: question)
        guard !stated.isEmpty, searchedRecords else { return [] }
        let anchors = appliedFilters.compactMap { $0 }.flatMap(\.anchors).map(TransactionAmountFilter.cents)
        return stated.filter { !anchors.contains(TransactionAmountFilter.cents($0)) }
    }
}

extension TransactionQuery {
    /// The amount constraint this query applies, whether it was set through the typed filter or the legacy fields.
    var effectiveAmountFilter: TransactionAmountFilter? {
        if let amountFilter { return amountFilter }
        if let exactAmount { return .equals(exactAmount) }
        if let minAmount, let maxAmount { return .between(minAmount, maxAmount) }
        if let minAmount { return .greaterThanOrEqual(minAmount) }
        if let maxAmount { return .lessThanOrEqual(maxAmount) }
        return nil
    }
}
#endif
