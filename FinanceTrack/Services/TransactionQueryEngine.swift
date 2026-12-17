import Foundation

// MARK: - Shared register / transaction query engine
//
// ONE deterministic engine for "which records match, and what do they add up to". It is pure
// Foundation: no AI, no SwiftUI, no networking. SpendAI executes its record questions through it
// today, and the future "Calculate Entries" register feature is meant to use the very same types, so
// the same records under the same semantics always produce the same totals — there is deliberately
// no second calculation path.
//
// Semantics are inherited from the app, not invented here:
//  • money OUT = expense, transfer withdrawal, transfer to savings, adjustment decrease (the
//    Activity screen's signed convention); everything else is money IN.
//  • duplicates: a repeated id, a repeated Plaid `externalTransactionId`, and a register copy of a
//    Plaid transaction that is itself present (`importedFromTransactionId`) are counted once.
//  • money is `Decimal`; nothing is rounded here.

/// Which stored rows a query may read.
enum TransactionQuerySource: String, Sendable, Equatable {
    /// Connected (Plaid) activity AND register entries, each real transaction counted once.
    case all
    /// Connected (Plaid) activity only.
    case connectedOnly
    /// Everything that is not a Plaid import: manual register entries and CSV imports.
    case registerOnly
}

enum TransactionDirection: String, Sendable, Equatable {
    case any, moneyIn, moneyOut
}

enum TransactionPendingState: String, Sendable, Equatable {
    case any, pendingOnly, postedOnly
}

/// The register's own "Paid" checkbox (`FinanceTransaction.isPaymentConfirmed`).
enum TransactionPaidState: String, Sendable, Equatable {
    case any, paidOnly, unpaidOnly
}

/// A typed comparison against a transaction's absolute monetary magnitude. This is a first-class
/// query parameter — never a text search. Comparison is at whole-cent `Decimal` precision, so no
/// floating-point representation can make an exact match fail or a near amount match.
enum TransactionAmountFilter: Sendable, Equatable {
    case equals(Decimal)
    case greaterThan(Decimal)
    case greaterThanOrEqual(Decimal)
    case lessThan(Decimal)
    case lessThanOrEqual(Decimal)
    /// Inclusive on both ends.
    case between(Decimal, Decimal)
    /// Within ±`tolerance` of `center`, inclusive. Only for an explicit "about / around / roughly" request.
    case approximately(Decimal, tolerance: Decimal)

    /// The tolerance used for "about $X" when the user gave none: one dollar either side.
    static let defaultApproximateTolerance: Decimal = 1

    static func cents(_ amount: Decimal) -> Decimal {
        var rounded = Decimal()
        var value = abs(amount)
        NSDecimalRound(&rounded, &value, 2, .plain)
        return rounded
    }

    func matches(_ transactionAmount: Decimal) -> Bool {
        let a = Self.cents(transactionAmount)
        switch self {
        case .equals(let v): return a == Self.cents(v)
        case .greaterThan(let v): return a > Self.cents(v)
        case .greaterThanOrEqual(let v): return a >= Self.cents(v)
        case .lessThan(let v): return a < Self.cents(v)
        case .lessThanOrEqual(let v): return a <= Self.cents(v)
        case .between(let lo, let hi): return a >= Self.cents(min(lo, hi)) && a <= Self.cents(max(lo, hi))
        case .approximately(let c, let tol): return abs(a - Self.cents(c)) <= Self.cents(tol)
        }
    }

    /// Plain-language statement of what was applied, for results and diagnostics.
    var description: String {
        func m(_ v: Decimal) -> String { CurrencyFormat.string(from: v) }
        switch self {
        case .equals(let v): return "amount exactly \(m(v))"
        case .greaterThan(let v): return "amount greater than \(m(v))"
        case .greaterThanOrEqual(let v): return "amount \(m(v)) or more"
        case .lessThan(let v): return "amount less than \(m(v))"
        case .lessThanOrEqual(let v): return "amount \(m(v)) or less"
        case .between(let lo, let hi): return "amount between \(m(lo)) and \(m(hi)) inclusive"
        case .approximately(let c, let t): return "amount approximately \(m(c)) (within ±\(m(t)))"
        }
    }

    /// The operator name, for diagnostics.
    var operatorName: String {
        switch self {
        case .equals: return "equals"
        case .greaterThan: return "greaterThan"
        case .greaterThanOrEqual: return "greaterThanOrEqual"
        case .lessThan: return "lessThan"
        case .lessThanOrEqual: return "lessThanOrEqual"
        case .between: return "between"
        case .approximately: return "approximately"
        }
    }

    /// Every dollar figure this filter pins down (used to check a question's stated amount was kept).
    var anchors: [Decimal] {
        switch self {
        case .equals(let v), .greaterThan(let v), .greaterThanOrEqual(let v), .lessThan(let v), .lessThanOrEqual(let v): return [v]
        case .between(let lo, let hi): return [lo, hi]
        case .approximately(let c, _): return [c]
        }
    }
}

/// A fully specified, AI-independent description of which records to select.
struct TransactionQuery: Sendable, Equatable {
    var source: TransactionQuerySource = .all
    /// Half-open `[start, end)` in the local calendar. `nil` means no date restriction.
    var dateRange: DateInterval?
    /// A record matches if ANY of these matches its account (empty = every account).
    var accountNames: [String] = []
    /// Free text matched against the payee, memo/description and check number.
    var text: String?
    /// Exact check number (leading zeros ignored when comparing, preserved when displayed).
    var checkNumber: String?
    /// Only entries that carry a check number.
    var checksOnly = false
    var categoryName: String?
    /// Existing bill classifications (`PlanTiming`). Empty = no classification restriction.
    var billTimings: Set<PlanTiming> = []
    /// Only entries that are tagged as a bill (linked Fixed Bill, a timing tag, or a one-time bill).
    var billsOnly = false
    var paidState: TransactionPaidState = .any
    var direction: TransactionDirection = .any
    var pendingState: TransactionPendingState = .any
    /// The typed amount comparison (preferred). Applied in addition to the legacy fields below.
    var amountFilter: TransactionAmountFilter?
    /// Only records on accounts of these types (empty = any). Connected activity has no manual account type.
    var accountTypes: Set<AccountType> = []
    var exactAmount: Decimal?
    /// Inclusive amount bounds (always positive magnitudes, regardless of direction).
    var minAmount: Decimal?
    var maxAmount: Decimal?
    /// Restrict to these transaction types. Empty = every type.
    var types: Set<TransactionType> = []
}

/// An immutable, `Sendable` snapshot of one transaction, so results can cross actors and be
/// aggregated without touching live SwiftData objects.
struct TransactionRecord: Sendable, Equatable, Identifiable {
    let id: UUID
    let date: Date
    let createdAt: Date
    let amount: Decimal
    let type: TransactionType
    let source: TransactionSource
    /// The name a person recognises: merchant, else bank description, else the register note.
    let payee: String
    let memo: String
    let checkNumber: String?
    let accountName: String?
    let categoryName: String?
    /// The stored bill classification, whether set directly (`billTiming`) or through the linked bill.
    let classification: PlanTiming?
    let isBill: Bool
    let isPaid: Bool
    let isPending: Bool
    let isMoneyOut: Bool
    /// Money arriving. A transfer, credit-card payment or balance adjustment is NEITHER out nor in —
    /// it moves or restates money rather than earning or spending it — so it is counted as an entry
    /// but never added to withdrawals or deposits.
    let isMoneyIn: Bool
    /// The manual account's type; nil for connected activity.
    let accountType: AccountType?
    /// The type of a transfer's destination account, when it has one (the register lists the entry there too).
    let destinationAccountType: AccountType?

    init(_ transaction: FinanceTransaction, accountName: String?) {
        accountType = transaction.account?.type
        destinationAccountType = transaction.transferDestinationAccount?.type
        id = transaction.id
        date = transaction.date
        createdAt = transaction.createdAt
        amount = transaction.amount
        type = transaction.type
        source = transaction.source
        payee = transaction.displayName
        memo = transaction.note
        let trimmedCheck = transaction.checkNumber?.trimmingCharacters(in: .whitespacesAndNewlines)
        checkNumber = (trimmedCheck?.isEmpty ?? true) ? nil : trimmedCheck
        self.accountName = accountName ?? transaction.account?.name
        categoryName = transaction.category?.name
        classification = TransactionQueryEngine.classification(of: transaction)
        isBill = TransactionQueryEngine.isBill(transaction)
        isPaid = transaction.isPaymentConfirmed
        isPending = transaction.isPending
        isMoneyOut = TransactionQueryEngine.isMoneyOut(transaction.type)
        isMoneyIn = TransactionQueryEngine.isMoneyIn(transaction.type)
    }
}

/// Totals over a set of records. Computed over EVERY record handed in — callers cap what they
/// display, never what they total.
struct TransactionAggregate: Sendable, Equatable {
    let count: Int
    let moneyOutCount: Int
    let moneyInCount: Int
    let moneyOut: Decimal
    let moneyIn: Decimal
    /// Deposits minus withdrawals (the Activity screen's signed convention).
    var net: Decimal { moneyIn - moneyOut }
    let latest: TransactionRecord?
    let earliest: TransactionRecord?
    let largestOut: TransactionRecord?
    let smallestOut: TransactionRecord?
    let largestIn: TransactionRecord?
    let smallestIn: TransactionRecord?
    /// Entries that are neither withdrawals nor deposits (transfers, card payments, balance adjustments).
    var neutralCount = 0

    // MARK: Named semantics
    // One ambiguous "total" is never right for every question, so the pieces are kept apart:
    //  • spending      = `.expense` entries only (a refund, a transfer or an adjustment is not spending)
    //  • income        = `.income` entries only (a refund or a transfer in is not income)
    //  • gross out/in  = `moneyOut`/`moneyIn` above: every entry that moved money out of / into the ledger
    //  • savings       = transfers recorded as "Transfer to Savings"
    // Entry types with no stored direction (`.transfer`, `.creditCardPayment`, `.balanceAdjustment`) are
    // reported as `neutralCount`/`undirectedTotal` — never silently added to any of the above.
    var expenseTotal: Decimal = 0
    var expenseCount = 0
    var incomeTotal: Decimal = 0
    var incomeCount = 0
    var refundTotal: Decimal = 0
    var refundCount = 0
    var savingsTransferTotal: Decimal = 0
    var savingsTransferCount = 0
    var undirectedTotal: Decimal = 0

    /// Spending after refunds are taken back off (shown only when a refund is present).
    var spendingAfterRefunds: Decimal { expenseTotal - refundTotal }
}

/// The explicit calculation a question needs. The planner (AI or fallback) chooses one; the engine
/// computes it; the formatter names it. Nothing here is a model guess.
enum LedgerMeasure: String, Sendable, CaseIterable {
    case spending, income, refunds, grossOut, grossIn, net, savingsTransfers, count

    var label: String {
        switch self {
        case .spending: return "Spending (expense entries)"
        case .income: return "Income (deposit entries)"
        case .refunds: return "Refunds"
        case .grossOut: return "Money out of the ledger, gross (expenses, transfers out, adjustments down)"
        case .grossIn: return "Money into the ledger, gross (deposits, refunds, transfers in, adjustments up)"
        case .net: return "Net ledger movement (money in minus money out)"
        case .savingsTransfers: return "Transfers to savings"
        case .count: return "Entry count"
        }
    }

    func amount(from a: TransactionAggregate) -> Decimal? {
        switch self {
        case .spending: return a.expenseTotal
        case .income: return a.incomeTotal
        case .refunds: return a.refundTotal
        case .grossOut: return a.moneyOut
        case .grossIn: return a.moneyIn
        case .net: return a.net
        case .savingsTransfers: return a.savingsTransferTotal
        case .count: return nil
        }
    }
}

struct TransactionGroupTotal: Sendable, Equatable {
    let name: String
    let aggregate: TransactionAggregate
}

enum TransactionQueryEngine {
    typealias AccountMatcher = (FinanceTransaction, String) -> Bool

    // MARK: Semantics shared with the rest of the app

    /// Money leaving an account, matching `signedActivityAmount` on the Activity screen.
    static func isMoneyOut(_ type: TransactionType) -> Bool {
        switch type {
        case .expense, .transferWithdrawal, .transferToSavings, .adjustmentDecrease: return true
        case .refund, .income, .transferDeposit, .transfer, .creditCardPayment, .balanceAdjustment, .adjustmentIncrease: return false
        }
    }

    /// Money arriving in an account.
    static func isMoneyIn(_ type: TransactionType) -> Bool {
        switch type {
        case .refund, .income, .transferDeposit, .adjustmentIncrease: return true
        case .expense, .transferWithdrawal, .transferToSavings, .adjustmentDecrease, .transfer, .creditCardPayment, .balanceAdjustment: return false
        }
    }

    /// The entry's bill classification: the direct tag, else its linked bill's timing. The two are
    /// mutually exclusive in the model, so an entry is never classified twice.
    static func classification(of transaction: FinanceTransaction) -> PlanTiming? {
        transaction.billTiming ?? transaction.linkedRecurringExpense?.timing
    }

    static func isBill(_ transaction: FinanceTransaction) -> Bool {
        transaction.linkedRecurringExpense != nil || transaction.billTiming != nil || transaction.isOneTimeBillEntry
    }

    /// One row per real transaction. Drops a repeated id, a repeated connected-account
    /// `externalTransactionId`, and a register copy of a connected transaction that is itself
    /// present (`importedFromTransactionId`). Never merges rows just because amount, merchant or
    /// date match.
    static func uniqueTransactions(_ all: [FinanceTransaction]) -> [FinanceTransaction] {
        let presentIds = Set(all.map(\.id))
        var seenIds = Set<UUID>()
        var seenExternalIds = Set<String>()
        var unique: [FinanceTransaction] = []
        unique.reserveCapacity(all.count)
        for transaction in all {
            guard seenIds.insert(transaction.id).inserted else { continue }
            if let sourceId = transaction.importedFromTransactionId, presentIds.contains(sourceId) { continue }
            if transaction.source == .plaid, let externalId = transaction.externalTransactionId, !externalId.isEmpty,
               !seenExternalIds.insert(externalId).inserted { continue }
            unique.append(transaction)
        }
        return unique
    }

    // MARK: Text

    private static let stopWords: Set<String> = ["the", "a", "an", "of", "to", "for", "and", "at", "my", "on", "in", "from", "with"]

    /// Lowercased, accent-folded, punctuation collapsed to single spaces.
    static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var out = ""
        var lastWasSpace = true
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// True when `needle` appears in any of `haystacks` as a phrase, or — for a multi-word needle —
    /// when every meaningful word appears somewhere across them (so "Termite Bond" finds a note
    /// "Bond - termite treatment").
    static func textMatches(_ haystacks: [String], needle: String) -> Bool {
        let wanted = normalize(needle)
        guard !wanted.isEmpty else { return true }
        let folded = haystacks.map(normalize).filter { !$0.isEmpty }
        // A purely numeric needle ("140") must equal a whole token — it may never match inside a longer
        // number or store number ("#1402"). Numbers are amounts or check numbers, not substrings.
        if wanted.allSatisfy({ $0.isNumber || $0 == " " }) {
            let needleTokens = wanted.split(separator: " ").map(String.init)
            return folded.contains { hay in
                let tokens = hay.split(separator: " ").map(String.init)
                return needleTokens.allSatisfy { tokens.contains($0) }
            }
        }
        if folded.contains(where: { $0.contains(wanted) }) { return true }
        let tokens = wanted.split(separator: " ").map(String.init).filter { $0.count >= 2 && !stopWords.contains($0) }
        guard tokens.count >= 2 else { return false }
        let joined = folded.joined(separator: " ")
        return tokens.allSatisfy { joined.contains($0) }
    }

    /// Check numbers are text. "001284" and "1284" are the same check; the text itself is never altered.
    static func checkNumbersMatch(_ stored: String, _ wanted: String) -> Bool {
        let a = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.caseInsensitiveCompare(b) == .orderedSame { return true }
        guard !a.isEmpty, !b.isEmpty, a.allSatisfy(\.isNumber), b.allSatisfy(\.isNumber) else { return false }
        let strippedA = String(a.drop(while: { $0 == "0" })), strippedB = String(b.drop(while: { $0 == "0" }))
        return strippedA == strippedB
    }

    static func searchableText(_ transaction: FinanceTransaction) -> [String] {
        [transaction.merchantName, transaction.originalDescription, transaction.note, transaction.checkNumber]
            .compactMap { $0 }.filter { !$0.isEmpty }
    }

    // MARK: Selection

    /// Every transaction in `all` that satisfies `query`, de-duplicated, newest first (ties broken by
    /// id so the order is stable). Filtering always runs over the FULL set; capping is the caller's job.
    static func matches(
        in all: [FinanceTransaction],
        query: TransactionQuery,
        accountMatcher: AccountMatcher? = nil
    ) -> [FinanceTransaction] {
        let pool: [FinanceTransaction]
        switch query.source {
        case .all: pool = all
        case .connectedOnly: pool = all.filter { $0.source == .plaid }
        case .registerOnly: pool = all.filter { $0.source != .plaid }
        }
        let matcher: AccountMatcher = accountMatcher ?? { transaction, name in
            (transaction.account?.name.localizedCaseInsensitiveContains(name) ?? false)
                || (transaction.account?.institutionName?.localizedCaseInsensitiveContains(name) ?? false)
                || (transaction.transferDestinationAccount?.name.localizedCaseInsensitiveContains(name) ?? false)
        }
        let selected = uniqueTransactions(pool).filter { transaction in
            if let range = query.dateRange, transaction.date < range.start || transaction.date >= range.end { return false }
            if let filter = query.amountFilter, !filter.matches(transaction.amount) { return false }
            if !query.accountTypes.isEmpty {
                let onSource = transaction.account.map { query.accountTypes.contains($0.type) } ?? false
                let onDestination = transaction.transferDestinationAccount.map { query.accountTypes.contains($0.type) } ?? false
                guard onSource || onDestination else { return false }
            }
            if let exact = query.exactAmount, !amountsMatch(transaction.amount, exact) { return false }
            if let low = query.minAmount, transaction.amount < low { return false }
            if let high = query.maxAmount, transaction.amount > high { return false }
            if !query.accountNames.isEmpty, !query.accountNames.contains(where: { matcher(transaction, $0) }) { return false }
            if let text = query.text, !text.isEmpty, !textMatches(searchableText(transaction), needle: text) { return false }
            if query.checksOnly || query.checkNumber != nil {
                guard let stored = transaction.checkNumber?.trimmingCharacters(in: .whitespacesAndNewlines), !stored.isEmpty else { return false }
                if let wanted = query.checkNumber, !checkNumbersMatch(stored, wanted) { return false }
            }
            if let category = query.categoryName, !category.isEmpty,
               !(transaction.category?.name.localizedCaseInsensitiveContains(category) ?? false) { return false }
            if query.billsOnly, !isBill(transaction) { return false }
            if !query.billTimings.isEmpty {
                guard let timing = classification(of: transaction), query.billTimings.contains(timing) else { return false }
            }
            switch query.paidState {
            case .any: break
            case .paidOnly: if !transaction.isPaymentConfirmed { return false }
            case .unpaidOnly: if transaction.isPaymentConfirmed { return false }
            }
            switch query.pendingState {
            case .any: break
            case .pendingOnly: if !transaction.isPending { return false }
            case .postedOnly: if transaction.isPending { return false }
            }
            switch query.direction {
            case .any: break
            case .moneyIn: if !isMoneyIn(transaction.type) { return false }
            case .moneyOut: if !isMoneyOut(transaction.type) { return false }
            }
            if !query.types.isEmpty, !query.types.contains(transaction.type) { return false }
            return true
        }
        return selected.sorted { lhs, rhs in
            lhs.date != rhs.date ? lhs.date > rhs.date : lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static func amountsMatch(_ lhs: Decimal, _ rhs: Decimal) -> Bool {
        TransactionAmountFilter.cents(lhs) == TransactionAmountFilter.cents(rhs)
    }

    // MARK: Aggregation (works on ANY set of records — a query result or a user's selection)

    /// "Latest" is by date, then by when the entry was created, then by id — so two checks written
    /// the same day resolve to the one entered last.
    private static func isLater(_ lhs: TransactionRecord, _ rhs: TransactionRecord) -> Bool {
        if lhs.date != rhs.date { return lhs.date > rhs.date }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id.uuidString > rhs.id.uuidString
    }

    static func aggregate(_ records: [TransactionRecord]) -> TransactionAggregate {
        var out = Decimal(0), into = Decimal(0)
        var outCount = 0, inCount = 0
        var expense = Decimal(0), expenseN = 0, income = Decimal(0), incomeN = 0, refund = Decimal(0), refundN = 0
        var savings = Decimal(0), savingsN = 0, undirected = Decimal(0)
        for record in records {
            if record.isMoneyOut { out += record.amount; outCount += 1 } else if record.isMoneyIn { into += record.amount; inCount += 1 } else { undirected += record.amount }
            switch record.type {
            case .expense: expense += record.amount; expenseN += 1
            case .income: income += record.amount; incomeN += 1
            case .refund: refund += record.amount; refundN += 1
            case .transferToSavings: savings += record.amount; savingsN += 1
            default: break
            }
        }
        let outs = records.filter(\.isMoneyOut), ins = records.filter(\.isMoneyIn)
        // Ties on amount go to the most recent so the answer is stable.
        func extreme(_ set: [TransactionRecord], largest: Bool) -> TransactionRecord? {
            set.min { lhs, rhs in
                if lhs.amount != rhs.amount { return largest ? lhs.amount > rhs.amount : lhs.amount < rhs.amount }
                return isLater(lhs, rhs)
            }
        }
        return TransactionAggregate(
            count: records.count, moneyOutCount: outCount, moneyInCount: inCount, moneyOut: out, moneyIn: into,
            latest: records.min(by: isLater), earliest: records.max(by: isLater),
            largestOut: extreme(outs, largest: true), smallestOut: extreme(outs, largest: false),
            largestIn: extreme(ins, largest: true), smallestIn: extreme(ins, largest: false),
            neutralCount: records.count - outCount - inCount,
            expenseTotal: expense, expenseCount: expenseN, incomeTotal: income, incomeCount: incomeN,
            refundTotal: refund, refundCount: refundN, savingsTransferTotal: savings, savingsTransferCount: savingsN,
            undirectedTotal: undirected
        )
    }

    enum GroupField: String, Sendable, CaseIterable { case payee, category, account, month, classification, type }

    /// Totals grouped by any record field, largest money-out first. Over EVERY record handed in.
    static func totals(_ records: [TransactionRecord], by field: GroupField, calendar: Calendar = .current) -> [TransactionGroupTotal] {
        func key(_ r: TransactionRecord) -> String {
            switch field {
            case .payee: return r.payee
            case .category: return r.categoryName ?? "Uncategorized"
            case .account: return r.accountName ?? "No account"
            case .classification: return r.classification?.label ?? "Not classified"
            case .type: return r.type.label
            case .month:
                let c = calendar.dateComponents([.year, .month], from: r.date)
                return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
            }
        }
        let groups = Dictionary(grouping: records, by: { field == .payee ? normalize(key($0)) : key($0) })
        return groups.compactMap { _, group -> TransactionGroupTotal? in
            guard let first = group.first else { return nil }
            return TransactionGroupTotal(name: key(first), aggregate: aggregate(group))
        }
        .sorted {
            if field == .month { return $0.name < $1.name }
            return $0.aggregate.moneyOut != $1.aggregate.moneyOut ? $0.aggregate.moneyOut > $1.aggregate.moneyOut : $0.name < $1.name
        }
    }

    /// Totals per bill classification (entries with no classification are omitted).
    static func totalsByClassification(_ records: [TransactionRecord]) -> [PlanTiming: TransactionAggregate] {
        Dictionary(grouping: records.filter { $0.classification != nil }, by: { $0.classification! }).mapValues(aggregate)
    }

    /// Totals per payee (case/punctuation-insensitive), largest money-out first.
    static func totalsByPayee(_ records: [TransactionRecord]) -> [TransactionGroupTotal] {
        let groups = Dictionary(grouping: records, by: { normalize($0.payee) })
        return groups.compactMap { _, group -> TransactionGroupTotal? in
            guard let name = group.first?.payee else { return nil }
            return TransactionGroupTotal(name: name, aggregate: aggregate(group))
        }
        .sorted { $0.aggregate.moneyOut != $1.aggregate.moneyOut ? $0.aggregate.moneyOut > $1.aggregate.moneyOut : $0.name < $1.name }
    }
}
