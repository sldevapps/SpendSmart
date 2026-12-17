#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// PHASE F — the ONE authoritative execution path for a validated `SpendAIQueryPlan`. Every
/// domain maps to an EXISTING `AskSpendSmartToolContext` method — the same deterministic layer the
/// original 15 model-facing tools already called — never a duplicated formula, never a second
/// calculation path. This is deliberately a thin dispatch table: `AskSpendSmartToolContext` still
/// owns 100% of the actual math (which itself calls straight into `BudgetCalculator`/
/// `MonthlyPlanCalculator`, as it always has).
///
/// CONCURRENCY NOTE (Phase B's own "do not treat NSLock as proof live SwiftData objects can safely
/// cross concurrency boundaries" caution, addressed directly): this function is a plain,
/// synchronous, non-`@concurrent` call — it is never registered as a `FoundationModels.Tool` and
/// is therefore never invoked by the framework's own concurrent tool-dispatch machinery. It is
/// only ever called from `SpendAIQueryOrchestrator.handle(...)`, itself only ever called from
/// `SystemAskSpendSmartService.send(_:)`, which runs on the SAME actor as the `@MainActor`
/// `AskSpendSmartConversationModel.send` that kicked it off — the live `[FinanceTransaction]`/
/// `[Account]` arrays `AskSpendSmartToolContext` wraps are read exactly once, synchronously, on
/// that single actor, then this function returns a plain, fully Sendable `SpendAIQueryResult` —
/// nothing containing a `@Model` reference or `ModelContext` ever crosses an actor boundary.
enum SpendAIDataRegistry {
    static func execute(_ plan: SpendAIQueryPlan, using context: AskSpendSmartToolContext) -> SpendAIQueryResult {
        switch plan.domain {
        case .budgetExclusions:
            return .budgetExclusions(
                context.budgetExclusions(dateRange: plan.dateRange),
                operation: plan.operation,
                operationWasExplicit: plan.operationWasExplicit,
                dateRangeLabel: plan.dateRangeLabel
            )

        case .budgetSettings, .autoCalculate:
            return .budgetSettings(context.budgetSettingsStatus())

        case .weekly:
            return .weeklyStatus(context.weeklyStatus())

        // PER-ACCOUNT MONTHLY PLAN PHASE — Quick Stats stays exactly as it was (global/unscoped —
        // see this phase's own report on why aggregating it across multiple account-scoped plans
        // is a flagged, unresolved product question, not silently decided here). A genuine Monthly
        // Plan question resolves the SPECIFIC account it names; with no name and more than one
        // Manual Account, it asks rather than guesses — never an invented default.
        case .quickStats:
            return .monthlyPlanStatus(context.financialSummary())

        case .monthlyPlan:
            switch context.resolvePlanAccount(nameFilter: plan.accountFilter) {
            case .resolved(let account):
                return .monthlyPlanStatus(context.financialSummary(forResolvedAccount: account))
            case .noAccountsYet:
                return .monthlyPlanStatus(context.financialSummary())
            case .ambiguous(let accountNames):
                return .unsupported("You have more than one account with a Monthly Plan — which one do you mean: \(accountNames.joined(separator: ", "))?")
            }

        case .transactions:
            let (startDate, endDate) = searchBounds(for: plan.dateRange)
            let result = context.searchTransactions(
                startDate: startDate,
                endDate: endDate,
                exactAmount: plan.exactAmount,
                accountName: plan.accountFilter,
                merchant: plan.merchantFilter,
                category: plan.categoryFilter,
                pendingFilter: contextPendingFilter(plan.pendingFilter),
                direction: plan.direction,
                resultLimit: plan.resultLimit,
                connectedAccountsOnly: true
            )
            return .transactionList(result, operation: plan.operation, dateRangeLabel: plan.dateRangeLabel)

        case .connectedAccounts:
            return .accountBalances(balances(context.accountBalances(), preferManual: false, nameFilter: plan.accountFilter))

        case .manualAccounts:
            if plan.operation == .status || plan.operation == .summary {
                return .manualRegisters(context.manualRegisterStatus(accountNameFilter: plan.accountFilter))
            }
            return .accountBalances(balances(context.accountBalances(), preferManual: true, nameFilter: plan.accountFilter))

        case .bills:
            switch context.resolvePlanAccount(nameFilter: plan.accountFilter) {
            case .resolved(let account):
                return .billsStatus(context.billsStatus(forResolvedAccount: account))
            case .noAccountsYet:
                return .billsStatus(context.billsStatus())
            case .ambiguous(let accountNames):
                return .unsupported("You have more than one account with bills — which one do you mean: \(accountNames.joined(separator: ", "))?")
            }

        case .savings:
            // A period other than this exact month is answered from the same canonical Saved
            // calculators, month by month. No period named (or exactly this month) = the status card.
            if let range = plan.dateRange, range != DateRangeHelper.monthRangeContaining(context.referenceDate) {
                return .savingsHistory(context.savingsHistory(in: range, rangeLabel: plan.dateRangeLabel))
            }
            return .savingsStatus(context.savingsStatus())

        case .categories:
            let (start, end) = plan.dateRange.map { ($0.start, $0.end) } ?? (.distantPast, .distantFuture)
            let totals = context.categorySpending(startDate: start, endDate: end)
            // A named category ("how much did I spend on groceries?") answers for THAT category only —
            // the filter used to be ignored, which returned every category's total.
            guard let filter = plan.categoryFilter?.trimmingCharacters(in: .whitespaces), !filter.isEmpty else {
                return .categoryTotals(totals, dateRangeLabel: plan.dateRangeLabel)
            }
            let variants = Self.nameVariants(filter)
            let named = totals.filter { total in variants.contains { total.categoryName.localizedCaseInsensitiveContains($0) } }
            if !named.isEmpty { return .categoryTotals(named, dateRangeLabel: plan.dateRangeLabel) }
            // Not a category — it may be a merchant ("spent on Amazon"); answer from the transactions.
            let (startDate, endDate) = searchBounds(for: plan.dateRange)
            let byMerchant = context.searchTransactions(
                startDate: startDate, endDate: endDate, exactAmount: nil, accountName: nil, merchant: filter, category: nil,
                pendingFilter: .all, direction: .spendingOnly, resultLimit: plan.resultLimit, connectedAccountsOnly: true
            )
            if byMerchant.totalMatchCount > 0 {
                return .transactionList(byMerchant, operation: .both, dateRangeLabel: plan.dateRangeLabel)
            }
            return .noMatches("I couldn't find a category or merchant called \"\(filter)\" in your spending.")

        case .calculateTransactions:
            return .calculateTransactionsExplanation(Self.calculateTransactionsExplanation)

        // SPENDAI APP KNOWLEDGE PHASE — the ONE place `SpendAIAppKnowledgeCatalog.lookup` is ever
        // called to actually resolve an answer (the router calls it too, but only to decide WHETHER
        // to route here at all — it never pre-resolves an id, so router and registry can never
        // disagree about what a topic means). `plan.featureTopic` here is a raw natural-language
        // phrase whether it came from the local router or from Apple's on-device planner.
        case .appFeatureInformation:
            let topic = plan.featureTopic ?? ""
            if topic == SpendAIAppKnowledgeCatalog.ambiguousThisSentinel {
                return .unsupported("Which feature or screen would you like me to explain?")
            }
            switch SpendAIAppKnowledgeCatalog.lookup(topic, includeDebugOnly: Self.isDebugBuild) {
            case .notFound:
                return .unsupported("I can't find that feature in SpendSmart's app guide. Try asking about a specific screen or setting, like Categories or Monthly Plan.")
            case .ambiguous(let candidates):
                return .unsupported("Do you mean \(candidates.map(\.displayName).joined(separator: ", "))?")
            case .found(let entry):
                return .featureExplanation(name: entry.displayName, description: description(for: entry, intent: plan.appKnowledgeIntent))
            }

        case .records:
            guard let request = plan.record else { return .unsupported("I can't quite tell what to look up for that yet — could you rephrase it?") }
            return .records(context.recordAnswer(for: request))

        case .hypotheticalScenario:
            // HONEST SCOPE NOTE: this phase wires up the required "change my monthly savings
            // goal" scenario (the one in this phase's own required end-to-end test list). The
            // pre-existing `runHypotheticalWeeklySpendingLimit` tool/method remains available and
            // unaffected for a weekly-limit hypothetical — it is just not yet reachable through
            // this generalized plan/registry path, since the plan schema doesn't yet distinguish
            // WHICH hypothetical a user meant. Flagged here rather than silently narrowed.
            guard let amount = plan.hypotheticalAmount else {
                return .unsupported("I need a dollar amount to run that scenario.")
            }
            return .hypotheticalSavingsGoal(context.hypotheticalSavingsGoal(amount))
        }
    }

    /// Converts a half-open `[start, end)` plan date range into the inclusive start/end `Date?`
    /// pair `searchTransactions` already expects (that method re-normalizes both through
    /// `DateRangeHelper.dayRangeContaining` itself) — subtracting one second from the exclusive
    /// upper bound keeps it inside the intended final calendar day.
    private static func searchBounds(for dateRange: DateInterval?) -> (Date?, Date?) {
        guard let dateRange else { return (nil, nil) }
        return (dateRange.start, dateRange.end.addingTimeInterval(-1))
    }

    private static func contextPendingFilter(_ spec: SpendAIQueryPlan.PendingFilterSpec) -> AskSpendSmartToolContext.PendingFilter {
        switch spec {
        case .all: return .all
        case .pendingOnly: return .pendingOnly
        case .postedOnly: return .postedOnly
        }
    }

    /// "groceries" must also find a category named "Grocery" and vice versa — plain plural handling,
    /// nothing fuzzier.
    static func nameVariants(_ raw: String) -> [String] {
        let lowered = raw.lowercased()
        var variants = [lowered]
        if lowered.hasSuffix("ies"), lowered.count > 3 { variants.append(String(lowered.dropLast(3)) + "y") }
        if lowered.hasSuffix("s"), lowered.count > 1 { variants.append(String(lowered.dropLast())) }
        if lowered.hasSuffix("y"), lowered.count > 1 { variants.append(String(lowered.dropLast()) + "ies") }
        return variants
    }

    /// A named balance is found among the preferred kind first, then the other kind ("my House
    /// Savings balance" is a Manual Account even though "balance" alone means connected accounts).
    /// With no match anywhere, the preferred kind's full list is returned, as before.
    private static func balances(_ all: [AskSpendSmartToolContext.AccountBalanceResult], preferManual: Bool, nameFilter: String?) -> [AskSpendSmartToolContext.AccountBalanceResult] {
        guard let nameFilter, !nameFilter.isEmpty else { return filteredAccounts(all, isManual: preferManual, nameFilter: nil) }
        func named(_ isManual: Bool) -> [AskSpendSmartToolContext.AccountBalanceResult] {
            all.filter { $0.isManual == isManual && $0.name.localizedCaseInsensitiveContains(nameFilter) }
        }
        let preferred = named(preferManual)
        if !preferred.isEmpty { return preferred }
        let other = named(!preferManual)
        if !other.isEmpty { return other }
        return filteredAccounts(all, isManual: preferManual, nameFilter: nil)
    }

    private static func filteredAccounts(_ all: [AskSpendSmartToolContext.AccountBalanceResult], isManual: Bool, nameFilter: String?) -> [AskSpendSmartToolContext.AccountBalanceResult] {
        let scoped = all.filter { $0.isManual == isManual }
        guard let nameFilter, !nameFilter.isEmpty else { return scoped }
        let named = scoped.filter { $0.name.localizedCaseInsensitiveContains(nameFilter) }
        return named.isEmpty ? scoped : named
    }

    private static let calculateTransactionsExplanation = """
        Calculate Transactions (Settings ▸ Tools) lets you pick an account, check off individual \
        transactions, and see a running subtotal for that account plus one combined grand total \
        across every selected transaction from every account. An "Excluded Transactions" toggle \
        can switch it to show only your Budget Excluded transactions across every account instead. \
        It's read-only — it never changes a transaction, balance, or budget. Selections only exist \
        while the screen is open, so I can't see what's currently checked after you close it.
        """

    /// SPENDAI APP KNOWLEDGE PHASE — `true` only in a DEBUG build, so a Release user asking about
    /// "Developer Options" gets the same honest "can't find that" answer as any other made-up
    /// feature, never a pointer to a screen that doesn't exist in their build at all.
    private static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// Renders ONE catalog entry per `SpendAIAppKnowledgeIntent` — navigation questions get the
    /// breadcrumb + short action; definition questions get the plain explanation (+ an important
    /// note, if any). A `navigationPath`-less entry (a pure term/concept, e.g. "Saved") always
    /// answers with its definition regardless of intent, since there is nowhere to send someone.
    private static func description(for entry: SpendAIAppKnowledgeEntry, intent: SpendAIAppKnowledgeIntent) -> String {
        guard intent == .navigation, let navigationPath = entry.navigationPath else {
            if let notes = entry.importantNotes, !notes.isEmpty {
                return "\(entry.purpose) \(notes)"
            }
            return entry.purpose
        }
        if let instructions = entry.instructions, !instructions.isEmpty {
            return "Go to \(navigationPath). \(instructions)"
        }
        return "Go to \(navigationPath)."
    }
}
#endif
