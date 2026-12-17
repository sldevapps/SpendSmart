#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// Formats a `Decimal` money value the same plain, locale-independent way
/// `TransactionCSVExportService.amountFormatter` already does — no currency symbol, no grouping
/// separator, always exactly 2 fraction digits — so every Ask SpendSmart tool result reaches the
/// model as an unambiguous decimal string rather than a `Decimal` (FoundationModels' `@Generable`
/// guided generation does not directly support `Decimal`) or a locale-dependent formatted string.
enum AskSpendSmartMoneyFormat {
    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        formatter.negativePrefix = "-"
        return formatter
    }()

    static func string(_ amount: Decimal) -> String {
        formatter.string(from: amount as NSDecimalNumber) ?? "\(amount)"
    }
}

/// TRANSACTION SEARCH RELIABILITY FIX — safe amount comparison for `searchTransactions`. The user
/// always thinks and speaks in positive magnitudes ("$34.75"), and `FinanceTransaction.amount` is
/// ALSO always stored as a positive magnitude — direction comes from `TransactionType`, never the
/// sign of `amount` itself (see `TransactionType.countsAsSpending` and
/// `AskSpendSmartToolContext.merchantSpending`'s own delta computation, which derives sign from
/// `type`, not `amount`) — but this normalizes via `abs` on both sides regardless, so a caller that
/// still passes a negative number (e.g. a literal "-$34.75") matches correctly too. Compares at
/// 2-decimal-place (whole-cent) `Decimal` precision, never binary floating-point equality — a
/// `Double` literal like `34.75` is not exactly representable in binary floating point, so a naive
/// `==` after converting through `Double` would be fragile.
enum AskSpendSmartAmountMatch {
    static func matches(_ transactionAmount: Decimal, _ queryAmount: Decimal) -> Bool {
        roundedToCents(abs(transactionAmount)) == roundedToCents(abs(queryAmount))
    }

    private static func roundedToCents(_ amount: Decimal) -> Decimal {
        var rounded = Decimal()
        var mutableAmount = amount
        NSDecimalRound(&rounded, &mutableAmount, 2, .plain)
        return rounded
    }
}

/// THE DETERMINISTIC DATA/CALCULATION LAYER FOR ASK SPENDSMART — deliberately has no dependency on
/// FoundationModels, `Tool`, or `@Generable` at all, so it compiles and is directly unit-testable on
/// every deployment target this app supports (iOS 17+), independent of whether the on-device model
/// itself is available on a given test/build machine. `AskSpendSmartToolProvider.swift` (iOS 26+
/// only) wraps every method here in a thin `Tool` conformer — this is where the actual math lives.
///
/// EVERY calculation below calls straight into the app's existing, already-tested authoritative
/// calculators (`BudgetCalculator`/`MonthlyPlanCalculator`/`MonthlyPlanScenarioViewModel`) or reads
/// already-cached balances — nothing here re-derives a formula those calculators already own. This
/// is the one and only place Ask SpendSmart's tool layer is allowed to compute anything.
///
/// CONCURRENCY — `Tool.call(arguments:)` is `@concurrent` (FoundationModels may invoke it off the
/// main actor). Every stored property here is captured once, up front, from already-fetched
/// SwiftData arrays and already-cached Plaid balances (the same "fetch via `@Query`, then filter in
/// plain Swift" convention this project already uses everywhere else — see
/// `PlaidLocalDataCleanupService`'s own header). All computation below is pure, synchronous, and
/// touches no live `ModelContext` — so this type is safe to mark `@unchecked Sendable`: every method
/// only ever reads its own captured, immutable value-type arrays, never a shared mutable resource a
/// concurrent caller could race on.
final class AskSpendSmartToolContext: @unchecked Sendable {
    private let transactions: [FinanceTransaction]
    private let accounts: [Account]
    private let plaidConnections: [PlaidConnection]
    private let incomeSources: [IncomeSource]
    private let recurringExpenses: [RecurringExpense]
    private let budgetSettings: BudgetSettings?
    /// The GLOBAL/legacy Monthly Plan settings row — used only by the unscoped `financialSummary()`/
    /// `billsStatus()` overloads (Quick Stats and any other caller that intentionally never asks
    /// "which account"). Left exactly as every pre-existing caller already provides it (today,
    /// whichever row that caller's own `.first` resolves to) — see this phase's own report for why
    /// Quick Stats' aggregation across multiple account-scoped plans is a flagged, unresolved
    /// product question, not silently changed here.
    private let monthlyPlanSettings: MonthlyPlanSettings?
    /// PER-ACCOUNT MONTHLY PLAN PHASE — every Monthly Plan settings row, so a NAMED-account
    /// question ("What is my Checking Monthly Plan?") can resolve that SPECIFIC account's row —
    /// never used by the unscoped overloads above. Defaults empty so every pre-existing call site
    /// (including test fixtures) keeps compiling unchanged.
    private let monthlyPlanSettingsList: [MonthlyPlanSettings]
    /// FULL VISIBILITY PHASE — needed for `savingsStatus()`'s `SavingsCalculator.savedThisMonth`
    /// call; every other new tool reuses inputs already loaded above.
    private let savingsEntries: [SavingsEntry]
    private let now: Date
    /// SPENDAI APP KNOWLEDGE PHASE — the SAME screen-launch context `AskSpendSmartView` already
    /// threads through to the model's instructions hint (see `AskSpendSmartScreenContext`'s own
    /// header) — reused here, never a new tracking mechanism, purely so a bare "what does THIS
    /// mean?" can resolve against the screen SpendAI was opened from. `nil` for every context that
    /// doesn't supply one (e.g. every existing test fixture), which always falls back to asking for
    /// clarification rather than guessing.
    let screenContext: AskSpendSmartScreenContext?

    init(
        transactions: [FinanceTransaction],
        accounts: [Account],
        plaidConnections: [PlaidConnection],
        incomeSources: [IncomeSource],
        recurringExpenses: [RecurringExpense],
        budgetSettings: BudgetSettings?,
        monthlyPlanSettings: MonthlyPlanSettings?,
        savingsEntries: [SavingsEntry] = [],
        now: Date = .now,
        monthlyPlanSettingsList: [MonthlyPlanSettings] = [],
        screenContext: AskSpendSmartScreenContext? = nil
    ) {
        self.transactions = transactions
        self.accounts = accounts
        self.plaidConnections = plaidConnections
        self.incomeSources = incomeSources
        self.recurringExpenses = recurringExpenses
        self.budgetSettings = budgetSettings
        self.monthlyPlanSettings = monthlyPlanSettings
        self.savingsEntries = savingsEntries
        self.now = now
        self.monthlyPlanSettingsList = monthlyPlanSettingsList
        self.screenContext = screenContext
    }

    /// Read-only access to the snapshot's transactions for tests of the shared engine.
    var allTransactionsForTesting: [FinanceTransaction] { transactions }

    /// The moment this snapshot was taken.
    var referenceDate: Date { now }

    /// Whether `range` includes the moment this snapshot was taken ("is this the current month?").
    func rangeIncludesNow(_ range: DateInterval) -> Bool { range.contains(now) }

    /// TRANSACTION SEARCH RELIABILITY FIX — exposed so `SystemAskSpendSmartService` can ground its
    /// on-device model's instructions with "today's date," letting the model reliably resolve
    /// relative date phrases ("yesterday", "this week", "last month") into explicit `YYYY-MM-DD`
    /// tool arguments itself. The deterministic layer still performs every actual date-boundary
    /// filter (see `searchTransactions`) — this only tells the model what "today" means when IT
    /// constructs those arguments; it is never itself a filtering input.
    var currentDateForModelGrounding: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE, MMMM d, yyyy"
        return formatter.string(from: now)
    }

    // MARK: - Shared derived inputs (never re-read from SwiftData — see this type's own header)

    private var weekStartsOnSunday: Bool { budgetSettings?.weekStartsOnSunday ?? true }
    private var includePending: Bool { budgetSettings?.includePendingTransactions ?? true }
    private var warningThreshold: Double { budgetSettings?.warningThreshold ?? 0.70 }
    private var autoTrackedAccountIds: Set<String> { Set(budgetSettings?.autoCalculateConnectedAccountIds ?? []) }
    private var excludedTransactionIDs: Set<UUID> {
        guard budgetSettings?.excludeTransactionsEnabled == true else { return [] }
        return Set(budgetSettings?.excludedTransactionIDs ?? [])
    }
    private var currentMonth: DateInterval { DateRangeHelper.monthRangeContaining(now) }
    private var currentWeek: DateInterval { DateRangeHelper.weekRangeContaining(now, weekStartsOnSunday: weekStartsOnSunday) }

    // MARK: - 1. Financial summary (income, fixed bills, savings goal, flexible/planned/actual/remaining)

    struct FinancialSummaryResult: Sendable, Equatable {
        let monthlyIncome: String
        let fixedBillsTotal: String
        let monthlySavingsGoal: String
        let flexibleSpendingAvailable: String
        let plannedWeeklySpending: String
        let plannedMonthlySpending: String
        let weeklyActualSpending: String
        let weeklyRemaining: String
        let monthlyActualSpending: String
        let monthlyRemaining: String
        let weeklySpendingLimit: String
    }

    /// PER-ACCOUNT MONTHLY PLAN PHASE — which Manual Account a Monthly Plan/Bills question refers
    /// to. `nameFilter` is matched the same way `manualRegisterStatus(accountNameFilter:)` already
    /// matches one (case-insensitive substring against the real account name) — never invented,
    /// never guessed when it doesn't resolve to exactly one account.
    enum PlanAccountResolution: Sendable {
        case resolved(Account)
        /// Two or more Manual Accounts exist and the question didn't name one unambiguously —
        /// callers must ask, never silently pick one. Carries every candidate's name for the reply.
        case ambiguous(accountNames: [String])
        /// No Manual Account exists at all yet — callers fall back to the unscoped/global overload.
        case noAccountsYet
    }

    func resolvePlanAccount(nameFilter: String?) -> PlanAccountResolution {
        let candidates = accounts.filter { !$0.isArchived && $0.type != .creditCard }
        guard !candidates.isEmpty else { return .noAccountsYet }
        if let nameFilter, !nameFilter.isEmpty {
            let named = candidates.filter { $0.name.localizedCaseInsensitiveContains(nameFilter) }
            if named.count == 1, let only = named.first { return .resolved(only) }
            if named.count > 1 { return .ambiguous(accountNames: named.map(\.name).sorted()) }
            // A named filter that matched nothing falls through to the unscoped-count check below,
            // same as every other "unrecognized filter, don't error, just don't narrow" precedent.
        }
        if candidates.count == 1, let only = candidates.first { return .resolved(only) }
        // Several accounts exist, but if exactly ONE of them actually owns any plan data, that is the
        // only plan there is — nothing is being guessed. Two or more owners still means asking.
        let owners = candidates.filter { account in
            incomeSources.contains { $0.account?.id == account.id }
                || recurringExpenses.contains { $0.planAccount?.id == account.id }
                || monthlyPlanSettingsList.contains { $0.account?.id == account.id }
        }
        if owners.count == 1, let only = owners.first { return .resolved(only) }
        return .ambiguous(accountNames: candidates.map(\.name).sorted())
    }

    /// PER-ACCOUNT MONTHLY PLAN PHASE — the SAME `FinancialSummaryResult` shape as the unscoped
    /// `financialSummary()` below, but computed from exactly ONE resolved account's own income,
    /// bills, and settings — never mixed with another account's.
    func financialSummary(forResolvedAccount account: Account) -> FinancialSummaryResult {
        let accountIncome = incomeSources.filter { $0.account?.id == account.id }
        let accountBills = recurringExpenses.filter { $0.planAccount?.id == account.id }
        let accountSettings = monthlyPlanSettingsList.first { $0.account?.id == account.id }
        return financialSummary(incomeSources: accountIncome, recurringExpenses: accountBills, planSettings: accountSettings)
    }

    func financialSummary() -> FinancialSummaryResult {
        financialSummary(incomeSources: incomeSources, recurringExpenses: recurringExpenses, planSettings: monthlyPlanSettings)
    }

    private func financialSummary(incomeSources: [IncomeSource], recurringExpenses: [RecurringExpense], planSettings monthlyPlanSettings: MonthlyPlanSettings?) -> FinancialSummaryResult {
        let summary = MonthlyPlanCalculator.summary(
            month: currentMonth,
            incomeSources: incomeSources,
            recurringExpenses: recurringExpenses,
            planSettings: monthlyPlanSettings,
            weeklyBudgetLimit: budgetSettings?.weeklySpendingLimit ?? 0,
            transactions: transactions,
            weekInterval: currentWeek,
            weekStartsOnSunday: weekStartsOnSunday,
            includePending: includePending,
            warningThreshold: warningThreshold,
            autoTrackedAccountIds: autoTrackedAccountIds,
            excludedTransactionIDs: excludedTransactionIDs
        )
        let plannedWeekly = MonthlyPlanCalculator.effectivePlannedWeeklySpending(
            override: monthlyPlanSettings?.plannedWeeklySpendingOverride,
            flexibleSpendingAvailable: summary.flexibleSpendingAvailable
        )
        let weeklyRemaining = BudgetCalculator.remaining(limit: summary.currentManualWeeklyBudget, spent: summary.actualSpentThisWeek)
        let monthlyRemaining = MonthlyPlanCalculator.monthlySpendRemaining(
            monthlySpendingBudget: MonthlyPlanCalculator.monthlySpendingBudget(
                moneyAfterBills: MonthlyPlanCalculator.moneyAfterBills(income: summary.estimatedMonthlyIncome, fixedExpenses: summary.estimatedMonthlyFixedExpenses),
                savingsGoal: summary.monthlySavingsGoal,
                bufferAmount: summary.bufferAmount
            ),
            actualMonthlySpending: summary.actualSpentThisMonth
        )
        return FinancialSummaryResult(
            monthlyIncome: AskSpendSmartMoneyFormat.string(summary.estimatedMonthlyIncome),
            fixedBillsTotal: AskSpendSmartMoneyFormat.string(summary.estimatedMonthlyFixedExpenses),
            monthlySavingsGoal: AskSpendSmartMoneyFormat.string(summary.monthlySavingsGoal),
            flexibleSpendingAvailable: AskSpendSmartMoneyFormat.string(summary.flexibleSpendingAvailable),
            plannedWeeklySpending: AskSpendSmartMoneyFormat.string(plannedWeekly),
            plannedMonthlySpending: AskSpendSmartMoneyFormat.string(MonthlyPlanCalculator.plannedMonthlySpending(plannedWeeklySpending: plannedWeekly)),
            weeklyActualSpending: AskSpendSmartMoneyFormat.string(summary.actualSpentThisWeek),
            weeklyRemaining: AskSpendSmartMoneyFormat.string(weeklyRemaining),
            monthlyActualSpending: AskSpendSmartMoneyFormat.string(summary.actualSpentThisMonth),
            monthlyRemaining: AskSpendSmartMoneyFormat.string(monthlyRemaining),
            weeklySpendingLimit: AskSpendSmartMoneyFormat.string(summary.currentManualWeeklyBudget)
        )
    }

    // MARK: - 2. Account balances (manual + connected)

    struct AccountBalanceResult: Sendable, Equatable {
        let name: String
        let accountType: String
        let isManual: Bool
        let institutionName: String?
        let currentBalance: String
        let availableBalance: String?
        let creditLimit: String?
    }

    func accountBalances() -> [AccountBalanceResult] {
        var results = accounts
            .filter { !$0.isArchived }
            .map { account in
                AccountBalanceResult(
                    name: account.name,
                    accountType: account.type.label,
                    isManual: true,
                    institutionName: account.institutionName,
                    currentBalance: AskSpendSmartMoneyFormat.string(account.currentBalance),
                    availableBalance: account.availableCredit.map(AskSpendSmartMoneyFormat.string),
                    creditLimit: account.creditLimit.map(AskSpendSmartMoneyFormat.string)
                )
            }
        for connection in plaidConnections {
            guard let cached = connection.cachedBalances else { continue }
            for balance in cached.values.sorted(by: { ($0.name ?? "") < ($1.name ?? "") }) {
                results.append(
                    AccountBalanceResult(
                        name: ConnectedAccountAliasStore().resolvedLabel(accountId: balance.accountId, fallback: balance.name ?? connection.institutionName),
                        accountType: balance.subtype ?? balance.type ?? "connected",
                        isManual: false,
                        institutionName: connection.institutionName,
                        currentBalance: AskSpendSmartMoneyFormat.string(balance.currentBalance ?? 0),
                        availableBalance: balance.availableBalance.map(AskSpendSmartMoneyFormat.string),
                        creditLimit: balance.creditLimit.map(AskSpendSmartMoneyFormat.string)
                    )
                )
            }
        }
        return results
    }

    // MARK: - 3. Transaction search (date range / exact amount / account / merchant / category / pending)

    struct TransactionResult: Sendable, Equatable {
        let date: String
        let amount: String
        let type: String
        let description: String
        let category: String?
        let accountName: String?
        let isPending: Bool
        /// Stable identity, so a caller can prove no transaction appears twice.
        let id: String
        /// "spent" for money out (expense, withdrawal, transfer to savings), otherwise "deposit" —
        /// the same in/out split the Activity screen's signed total uses.
        let direction: String
    }

    /// Wraps the matched transactions together with match-count metadata, so the assistant can
    /// accurately tell the user when there were more matches than were returned — never silently
    /// truncating without saying so.
    struct TransactionSearchResult: Sendable, Equatable {
        let transactions: [TransactionResult]
        /// The number of transactions that matched EVERY filter, before any result-count cap was
        /// applied — always computed against the full local transaction set, never a pre-capped
        /// slice (see this method's own header for the exact prior bug this replaces).
        let totalMatchCount: Int
        let resultsReturned: Int
        let truncated: Bool
        /// First and last calendar day (local, "yyyy-MM-dd") of the date filter that was actually
        /// applied; `nil` when the search had no date restriction at all.
        let appliedRangeStart: String?
        let appliedRangeEnd: String?
        /// Totals across EVERY match, never just the returned rows: money out, money in, and
        /// in minus out (the Activity screen's signed convention).
        let spendingTotal: String
        let depositTotal: String
        let netTotal: String
        /// The single largest / smallest money-out match and the largest deposit, chosen from EVERY
        /// match (never just the capped detail rows) so "which one was largest?" is exact.
        var largestSpent: TransactionResult? = nil
        var smallestSpent: TransactionResult? = nil
        var largestDeposit: TransactionResult? = nil
    }

    enum PendingFilter: Sendable, Equatable {
        case all
        case pendingOnly
        case postedOnly
    }

    /// TRANSACTION SEARCH RELIABILITY FIX — a deterministic, structured lookup the on-device model
    /// can narrow with real criteria, replacing an architecture that silently failed on Scott's own
    /// real "known transaction not found" report. ROOT CAUSES this fixes (traced in the prior
    /// implementation, not guessed):
    ///
    /// 1. **Date-boundary bug**: the prior filter compared `transaction.date > endDate` against a
    ///    bare parsed `Date` sitting at literal midnight — so for a single-day query (`startDate ==
    ///    endDate`, the natural way to ask "on August 23"), ANY transaction later than midnight on
    ///    that day (i.e., nearly every real transaction) was incorrectly excluded. Fixed by
    ///    normalizing both boundaries through `DateRangeHelper.dayRangeContaining`, so `endDate` is
    ///    always treated as an EXCLUSIVE start-of-the-NEXT-day boundary, never a literal midnight
    ///    upper bound.
    /// 2. **No amount filter existed at all** — the model had no way to narrow "$34.75" at the
    ///    deterministic layer and had to (unreliably) eyeball a list of same-day transactions
    ///    itself. Fixed by adding `exactAmount`, matched via `AskSpendSmartAmountMatch` (sign- and
    ///    decimal-precision-safe, never fragile floating-point equality).
    /// 3. **`isExcludedFromReports` transactions were unconditionally dropped** — breaking parity
    ///    with the Activity screen, which deliberately still shows them (see `ExpenseListView`'s own
    ///    header: "it shows everything that happened, whether or not it counts toward Weekly or
    ///    Monthly spending"). A factual ledger lookup must not hide a real transaction merely
    ///    because it's excluded from budget math — that exclusion is now removed entirely.
    /// 4. **Account filtering only ever checked a Manual `Account.name`** — a connected/Plaid
    ///    transaction (identified by `plaidAccountId`, not the `account` relationship — see
    ///    `Account`'s own header: manual accounts only) could never match an account-name filter at
    ///    all, e.g. "Show me my Chase transactions." Fixed by also resolving through the SAME
    ///    canonical `ConnectedAccountOptionPresenter.label(forAccountId:in:)` the rest of the app
    ///    already uses for this exact lookup, and by also checking `Account.institutionName` for
    ///    manual accounts that have one.
    ///
    /// Filtering ALWAYS happens over the FULL local transaction set first; only the matched subset
    /// is ever capped by `resultLimit` — never a "most recent N, then filter" shortcut (which is
    /// exactly what made an older-than-the-most-recent-50 transaction unfindable before). Every
    /// filter is optional/independently combinable; passing none returns everything (still capped).
    func searchTransactions(
        startDate: Date?,
        endDate: Date?,
        exactAmount: Decimal?,
        accountName: String?,
        merchant: String?,
        category: String?,
        pendingFilter: PendingFilter,
        direction: SpendAIDirectionFilter = .any,
        resultLimit: Int = 50,
        connectedAccountsOnly: Bool = false
    ) -> TransactionSearchResult {
        let normalizedStart = startDate.map { DateRangeHelper.dayRangeContaining($0).start }
        let normalizedEnd = endDate.map { DateRangeHelper.dayRangeContaining($0).end }

        // Selection is delegated to the shared `TransactionQueryEngine` (the same engine SpendAI's
        // record questions and the future register calculator use) — this method keeps its own
        // signature, row shape and totals exactly as before.
        // SpendAI transaction questions default to connected-account (Plaid) activity; register
        // entries are included only when the caller says so (`connectedAccountsOnly == false`).
        var query = TransactionQuery()
        query.source = connectedAccountsOnly ? .connectedOnly : .all
        if normalizedStart != nil || normalizedEnd != nil {
            query.dateRange = DateInterval(start: normalizedStart ?? .distantPast, end: normalizedEnd ?? .distantFuture)
        }
        query.exactAmount = exactAmount
        if let accountName, !accountName.isEmpty { query.accountNames = [accountName] }
        query.text = merchant
        query.categoryName = category
        switch pendingFilter {
        case .all: query.pendingState = .any
        case .pendingOnly: query.pendingState = .pendingOnly
        case .postedOnly: query.pendingState = .postedOnly
        }
        switch direction {
        case .any: query.direction = .any
        case .depositsOnly: query.direction = .moneyIn
        case .spendingOnly: query.direction = .moneyOut
        }
        let matches = TransactionQueryEngine.matches(in: transactions, query: query, accountMatcher: { [self] transaction, name in
            matchesAccountFilter(transaction, filter: name)
        })
        // The engine returns newest first with a stable id tie-break.
        let sorted = matches
        let limited = Array(sorted.prefix(resultLimit))
        func row(_ transaction: FinanceTransaction) -> TransactionResult {
            TransactionResult(
                date: Self.localDateString(transaction.date),
                amount: AskSpendSmartMoneyFormat.string(transaction.amount),
                type: transaction.type.rawValue,
                description: transaction.displayName,
                category: transaction.category?.name,
                accountName: resolvedAccountName(for: transaction),
                isPending: transaction.isPending,
                id: transaction.id.uuidString,
                direction: Self.isMoneyOut(transaction.type) ? "spent" : "deposit"
            )
        }
        let results = limited.map(row)
        // Ties go to the most recent (the list is already newest-first), so the answer is stable.
        let moneyOut = sorted.filter { Self.isMoneyOut($0.type) }
        let moneyIn = sorted.filter { !Self.isMoneyOut($0.type) }
        let largestSpent = moneyOut.max { $0.amount < $1.amount }
        let smallestSpent = moneyOut.min { $0.amount < $1.amount }
        let largestDeposit = moneyIn.max { $0.amount < $1.amount }

        var spent = Decimal(0)
        var deposited = Decimal(0)
        for transaction in matches {
            if Self.isMoneyOut(transaction.type) { spent += transaction.amount } else { deposited += transaction.amount }
        }

        return TransactionSearchResult(
            transactions: results,
            totalMatchCount: matches.count,
            resultsReturned: results.count,
            truncated: matches.count > results.count,
            appliedRangeStart: normalizedStart.map(Self.localDateString),
            appliedRangeEnd: normalizedEnd.map { Self.localDateString(Calendar.current.date(byAdding: .day, value: -1, to: $0) ?? $0) },
            spendingTotal: AskSpendSmartMoneyFormat.string(spent),
            depositTotal: AskSpendSmartMoneyFormat.string(deposited),
            netTotal: AskSpendSmartMoneyFormat.string(deposited - spent),
            largestSpent: largestSpent.map(row),
            smallestSpent: smallestSpent.map(row),
            largestDeposit: largestDeposit.map(row)
        )
    }

    /// Money leaving an account, matching `signedActivityAmount` on the Activity screen.
    private static func isMoneyOut(_ type: TransactionType) -> Bool {
        TransactionQueryEngine.isMoneyOut(type)
    }

    /// "yyyy-MM-dd" in the device's local calendar, so an evening purchase is never shown on the
    /// next day the way a UTC formatter would.
    static func localDateString(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// One row per real transaction. Drops a repeated id, a repeated connected-account
    /// `externalTransactionId`, and a register copy of a connected transaction that is itself
    /// present (`importedFromTransactionId`). Never merges rows just because amount, merchant or
    /// date match.
    static func uniqueTransactionsForQuery(_ all: [FinanceTransaction]) -> [FinanceTransaction] {
        TransactionQueryEngine.uniqueTransactions(all)
    }

    /// The Budget Settings week-start preference, for resolving "this week"/"last week".
    var weekStartsOnSundayPreference: Bool { weekStartsOnSunday }

    /// TRANSACTION SEARCH RELIABILITY FIX — the DISPLAYED account name for a connected/Plaid
    /// transaction must be its own specific Plaid-reported name (e.g. "Chase Checking"), matching
    /// the same `balance.name ?? connection.institutionName` precedent `getAccountBalances` already
    /// uses above — never `ConnectedAccountOptionPresenter.label`, which is institution-only by
    /// design (built for "Paid With" attribution, where disambiguating between same-institution
    /// accounts by mask matters more than showing each one's own specific name) and would otherwise
    /// under-specify which of a user's several Chase accounts a result actually came from. Manual
    /// accounts resolve directly via their relationship, as before. Matching (`matchesAccountFilter`
    /// below) is unaffected — a search for "Chase" must still match every Chase account regardless
    /// of this display-name fix.
    private func resolvedAccountName(for transaction: FinanceTransaction) -> String? {
        if let name = transaction.account?.name { return name }
        guard let plaidAccountId = transaction.plaidAccountId else { return nil }
        for connection in plaidConnections {
            if let balance = connection.cachedBalances?[plaidAccountId] {
                return ConnectedAccountAliasStore().resolvedLabel(accountId: plaidAccountId, fallback: balance.name ?? connection.institutionName)
            }
        }
        return ConnectedAccountOptionPresenter.label(forAccountId: plaidAccountId, in: plaidConnections)
    }

    /// Matches `filter` against every name a user might plausibly type for this transaction's
    /// account: a Manual Account's own name, its institution name if it has one, or a connected/
    /// Plaid account's resolved institution label (e.g. "Chase", "American Express").
    private func matchesAccountFilter(_ transaction: FinanceTransaction, filter: String) -> Bool {
        if let manualName = transaction.account?.name, manualName.localizedCaseInsensitiveContains(filter) { return true }
        if let institutionName = transaction.account?.institutionName, institutionName.localizedCaseInsensitiveContains(filter) { return true }
        // The register screen lists an entry in BOTH registers of a transfer (`account` OR `transferDestinationAccount`),
        // so an account-scoped search must see the destination side too.
        if let destination = transaction.transferDestinationAccount {
            if destination.name.localizedCaseInsensitiveContains(filter) { return true }
            if let institution = destination.institutionName, institution.localizedCaseInsensitiveContains(filter) { return true }
        }
        if let connectedLabel = ConnectedAccountOptionPresenter.label(forAccountId: transaction.plaidAccountId, in: plaidConnections),
           connectedLabel.localizedCaseInsensitiveContains(filter) { return true }
        return false
    }

    // MARK: - 3b. Record questions (checks, payees, register entries, bill classifications)
    //
    // Selection and every total come from the shared `TransactionQueryEngine`; this section only
    // supplies the context-specific pieces (account-name matching against connected accounts, the
    // names of things the user actually has, and planned-vs-paid bills).

    /// The names of things this user actually has, read from their own data — so recognising a payee,
    /// an account or a category never depends on a keyword list.
    struct RecordEntities: Sendable, Equatable {
        /// Payee/description strings on register (non-Plaid) entries.
        let registerPayees: [String]
        /// Payee strings on connected (Plaid) activity.
        let connectedPayees: [String]
        /// Manual account names, their institutions, and connected account labels.
        let accountNames: [String]
        let categoryNames: [String]
    }

    func recordEntities() -> RecordEntities {
        var registerSeen = Set<String>(), connectedSeen = Set<String>()
        var register: [String] = [], connected: [String] = []
        for transaction in transactions {
            let name = transaction.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let key = TransactionQueryEngine.normalize(name)
            guard !key.isEmpty else { continue }
            if transaction.source == .plaid {
                if connectedSeen.insert(key).inserted { connected.append(name) }
            } else if registerSeen.insert(key).inserted {
                register.append(name)
            }
        }
        var accountSeen = Set<String>(), accountNames: [String] = []
        func addAccount(_ raw: String?) {
            guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            if accountSeen.insert(TransactionQueryEngine.normalize(raw)).inserted { accountNames.append(raw) }
        }
        for account in accounts { addAccount(account.name); addAccount(account.institutionName) }
        for connection in plaidConnections {
            addAccount(connection.institutionName)
            for balance in (connection.cachedBalances ?? [:]).values { addAccount(balance.name) }
        }
        var categorySeen = Set<String>(), categories: [String] = []
        for transaction in transactions {
            if let name = transaction.category?.name, categorySeen.insert(TransactionQueryEngine.normalize(name)).inserted { categories.append(name) }
        }
        return RecordEntities(registerPayees: register, connectedPayees: connected, accountNames: accountNames, categoryNames: categories)
    }

    /// Runs a validated record request. Everything numeric is computed over EVERY match.
    func recordAnswer(for request: SpendAIRecordRequest) -> SpendAIRecordAnswer {
        let matcher: TransactionQueryEngine.AccountMatcher = { [self] transaction, name in
            matchesAccountFilter(transaction, filter: name)
        }
        func records(_ query: TransactionQuery) -> [TransactionRecord] {
            TransactionQueryEngine.matches(in: transactions, query: query, accountMatcher: matcher)
                .map { TransactionRecord($0, accountName: resolvedAccountName(for: $0)) }
        }
        let all = records(request.query)
        let aggregate = TransactionQueryEngine.aggregate(all)

        var compareAggregate: TransactionAggregate?
        if let compareRange = request.compareRange {
            var other = request.query
            other.dateRange = compareRange
            compareAggregate = TransactionQueryEngine.aggregate(records(other))
        }

        // A miss on one side of the source boundary should say so, never silently look elsewhere.
        var otherSourceCount = 0
        if all.isEmpty, request.query.text != nil || request.query.checkNumber != nil, request.query.source != .all {
            var other = request.query
            other.source = request.query.source == .connectedOnly ? .registerOnly : .connectedOnly
            otherSourceCount = records(other).count
        }

        var outsideRange = 0
        if all.isEmpty, request.query.dateRange != nil {
            var unbounded = request.query
            unbounded.dateRange = nil
            outsideRange = records(unbounded).count
        }

        // Planned bills of the asked classification that have no paid entry yet this month.
        var scheduled: [SpendAIRecordAnswer.ScheduledBill] = []
        if !request.query.billTimings.isEmpty, let range = request.query.dateRange, range.contains(now) {
            let active = recurringExpenses.filter { bill in
                guard bill.isActive, request.query.billTimings.contains(bill.timing) else { return false }
                if request.query.accountNames.isEmpty { return true }
                guard let planAccount = bill.planAccount?.name else { return false }
                return request.query.accountNames.contains { planAccount.localizedCaseInsensitiveContains($0) }
            }
            let breakdown = MonthlyPlanCalculator.billPaymentVarianceBreakdown(recurringExpenses: active, transactions: transactions, in: currentMonth)
            let paidIDs = Set(breakdown.map { $0.bill.id })
            scheduled = active.filter { !paidIDs.contains($0.id) }
                .sorted { $0.name < $1.name }
                .map { SpendAIRecordAnswer.ScheduledBill(name: $0.name, amount: FixedBillsTimingFilter.displayAmount(for: $0), classification: $0.timing) }
        }

        let limit = SpendAIRecordAnswer.displayLimit
        return SpendAIRecordAnswer(
            request: request, records: Array(all.prefix(limit)), aggregate: aggregate,
            compareAggregate: compareAggregate, otherSourceMatchCount: otherSourceCount,
            outsideRangeMatchCount: outsideRange,
            scheduledBills: scheduled, didTruncate: all.count > limit
        )
    }

    // MARK: - Generic record access (used by the AI tool layer)

    /// Every record matching `query`, newest first, with nothing capped. Totals are always computed
    /// over this full set; callers cap only what they DISPLAY.
    func matchingRecords(for query: TransactionQuery) -> [TransactionRecord] {
        TransactionQueryEngine.matches(in: transactions, query: query, accountMatcher: { [self] transaction, name in
            matchesAccountFilter(transaction, filter: name)
        }).map { TransactionRecord($0, accountName: resolvedAccountName(for: $0)) }
    }

    /// How much data SpendAI can actually see, so a search can tell "searched and found nothing" apart
    /// from "there was nothing to search".
    struct DataCoverage: Sendable, Equatable {
        let authorizedAccounts: Int
        let manualRegisters: Int
        let registerEntries: Int
        let connectedEntries: Int
    }

    func dataCoverage() -> DataCoverage {
        let unique = TransactionQueryEngine.uniqueTransactions(transactions)
        let balances = accountBalances()
        return DataCoverage(
            authorizedAccounts: balances.count,
            manualRegisters: balances.filter(\.isManual).count,
            registerEntries: unique.filter { $0.source != .plaid }.count,
            connectedEntries: unique.filter { $0.source == .plaid }.count
        )
    }

    /// One scheduled (Monthly Plan) bill with its stored classification and this month's paid state.
    struct ScheduledBillDetail: Sendable, Equatable {
        let name: String
        let amount: Decimal
        let classification: PlanTiming
        /// The stored day of month the bill is due, when the user set one.
        let dueDay: Int?
        let isPaidThisMonth: Bool
        let paidAmount: Decimal?
        let accountName: String?
    }

    func scheduledBillDetails() -> [ScheduledBillDetail] {
        let active = recurringExpenses.filter(\.isActive)
        let breakdown = MonthlyPlanCalculator.billPaymentVarianceBreakdown(recurringExpenses: active, transactions: transactions, in: currentMonth)
        let paid = Dictionary(uniqueKeysWithValues: breakdown.map { ($0.bill.id, $0.actual) })
        return active.sorted { $0.name < $1.name }.map { bill in
            ScheduledBillDetail(
                name: bill.name, amount: FixedBillsTimingFilter.displayAmount(for: bill), classification: bill.timing,
                dueDay: bill.dayOfMonth, isPaidThisMonth: paid[bill.id] != nil, paidAmount: paid[bill.id],
                accountName: bill.planAccount?.name
            )
        }
    }

    /// The day of the month "today" falls on, in the context's own clock.
    var dayOfMonthNow: Int { Calendar.current.component(.day, from: now) }

    // MARK: - 4. Spending totals by category

    struct CategoryTotalResult: Sendable, Equatable {
        let categoryName: String
        let total: String
    }

    func categorySpending(startDate: Date, endDate: Date) -> [CategoryTotalResult] {
        let interval = DateInterval(start: startDate, end: max(startDate, endDate))
        return BudgetCalculator.categoryTotals(transactions, in: interval, includePending: includePending, context: .monthly)
            .map { CategoryTotalResult(categoryName: $0.category?.name ?? "Uncategorized", total: AskSpendSmartMoneyFormat.string($0.total)) }
    }

    // MARK: - 5. Spending totals by merchant

    struct MerchantTotalResult: Sendable, Equatable {
        let merchant: String
        let total: String
        let transactionCount: Int
    }

    func merchantSpending(startDate: Date, endDate: Date, merchantFilter: String?) -> [MerchantTotalResult] {
        let interval = DateInterval(start: startDate, end: max(startDate, endDate))
        var totals: [String: (Decimal, Int)] = [:]
        for transaction in transactions {
            guard interval.contains(transaction.date), !transaction.isExcludedFromReports else { continue }
            guard transaction.type == .expense || transaction.type == .refund else { continue }
            let name = transaction.displayName
            if let merchantFilter, !merchantFilter.isEmpty, !name.localizedCaseInsensitiveContains(merchantFilter) { continue }
            let delta = transaction.type == .expense ? transaction.amount : -transaction.amount
            let existing = totals[name] ?? (0, 0)
            totals[name] = (existing.0 + delta, existing.1 + 1)
        }
        return totals
            .map { MerchantTotalResult(merchant: $0.key, total: AskSpendSmartMoneyFormat.string($0.value.0), transactionCount: $0.value.1) }
            .sorted { ($0.total as NSString).doubleValue > ($1.total as NSString).doubleValue }
    }

    // MARK: - 6. Spending comparison between two periods

    struct PeriodComparisonResult: Sendable, Equatable {
        let periodASpent: String
        let periodBSpent: String
        let difference: String
        let categoryChanges: [CategoryChangeResult]
    }

    struct CategoryChangeResult: Sendable, Equatable {
        let categoryName: String
        let periodAAmount: String
        let periodBAmount: String
        let change: String
    }

    func comparePeriods(periodAStart: Date, periodAEnd: Date, periodBStart: Date, periodBEnd: Date) -> PeriodComparisonResult {
        let periodA = DateInterval(start: periodAStart, end: max(periodAStart, periodAEnd))
        let periodB = DateInterval(start: periodBStart, end: max(periodBStart, periodBEnd))
        let spentA = BudgetCalculator.monthlySpent(transactions, in: periodA, includePending: includePending)
        let spentB = BudgetCalculator.monthlySpent(transactions, in: periodB, includePending: includePending)

        var byCategory: [String: (Decimal, Decimal)] = [:]
        for total in BudgetCalculator.categoryTotals(transactions, in: periodA, includePending: includePending, context: .monthly) {
            byCategory[total.category?.name ?? "Uncategorized", default: (0, 0)].0 = total.total
        }
        for total in BudgetCalculator.categoryTotals(transactions, in: periodB, includePending: includePending, context: .monthly) {
            byCategory[total.category?.name ?? "Uncategorized", default: (0, 0)].1 = total.total
        }
        let changes = byCategory
            .map { name, amounts in
                CategoryChangeResult(
                    categoryName: name,
                    periodAAmount: AskSpendSmartMoneyFormat.string(amounts.0),
                    periodBAmount: AskSpendSmartMoneyFormat.string(amounts.1),
                    change: AskSpendSmartMoneyFormat.string(amounts.1 - amounts.0)
                )
            }
            .sorted { abs(($0.change as NSString).doubleValue) > abs(($1.change as NSString).doubleValue) }

        return PeriodComparisonResult(
            periodASpent: AskSpendSmartMoneyFormat.string(spentA),
            periodBSpent: AskSpendSmartMoneyFormat.string(spentB),
            difference: AskSpendSmartMoneyFormat.string(spentB - spentA),
            categoryChanges: changes
        )
    }

    // MARK: - 7. Hypothetical: change the monthly savings goal

    struct HypotheticalSavingsGoalResult: Sendable, Equatable {
        let hypotheticalSavingsGoal: String
        let currentFlexibleSpendingAvailable: String
        let hypotheticalFlexibleSpendingAvailable: String
        let hypotheticalRecommendedWeeklySpending: String
    }

    /// Reuses `MonthlyPlanScenarioViewModel` — the SAME non-persistent "what if" sandbox the real
    /// Monthly Plan Scenario Builder uses — never a second, competing what-if calculation. This
    /// view model is structurally incapable of writing to SwiftData (see its own header comment),
    /// so calling it here for a one-off AI-assistant query is safe by construction.
    func hypotheticalSavingsGoal(_ newGoal: Decimal) -> HypotheticalSavingsGoalResult {
        let viewModel = MonthlyPlanScenarioViewModel(
            incomeSources: incomeSources,
            recurringExpenses: recurringExpenses,
            planSettings: monthlyPlanSettings,
            weeklyBudgetLimit: budgetSettings?.weeklySpendingLimit ?? 0,
            transactions: transactions,
            month: currentMonth,
            weekInterval: currentWeek,
            weekStartsOnSunday: weekStartsOnSunday,
            includePending: includePending,
            warningThreshold: warningThreshold
        )
        let clampedGoal = max(0, newGoal)
        viewModel.changeMonthlySavingsGoal(clampedGoal)
        return HypotheticalSavingsGoalResult(
            hypotheticalSavingsGoal: AskSpendSmartMoneyFormat.string(clampedGoal),
            currentFlexibleSpendingAvailable: AskSpendSmartMoneyFormat.string(viewModel.currentSummary.flexibleSpendingAvailable),
            hypotheticalFlexibleSpendingAvailable: AskSpendSmartMoneyFormat.string(viewModel.scenarioSummary.flexibleSpendingAvailable),
            hypotheticalRecommendedWeeklySpending: AskSpendSmartMoneyFormat.string(viewModel.scenarioSummary.recommendedWeeklySpendingLimit)
        )
    }

    // MARK: - 8. Hypothetical: change the weekly spending limit

    struct HypotheticalWeeklySpendingResult: Sendable, Equatable {
        let hypotheticalWeeklyLimit: String
        let actualSpentThisWeek: String
        let remaining: String
        let isOverBudget: Bool
        let overBudgetAmount: String
    }

    /// Uses the SAME authoritative `BudgetCalculator` weekly math the real Weekly Budget screen
    /// uses, applied to a hypothetical limit against this week's REAL actual spending — never a
    /// separate estimate.
    func hypotheticalWeeklySpending(limit: Decimal) -> HypotheticalWeeklySpendingResult {
        let clampedLimit = max(0, limit)
        let spent = BudgetCalculator.weeklyActualSpending(
            transactions,
            in: currentWeek,
            includePending: includePending,
            autoTrackedAccountIds: autoTrackedAccountIds,
            excludedTransactionIDs: excludedTransactionIDs
        )
        let status = BudgetCalculator.status(spent: spent, limit: clampedLimit, warningThreshold: warningThreshold)
        return HypotheticalWeeklySpendingResult(
            hypotheticalWeeklyLimit: AskSpendSmartMoneyFormat.string(clampedLimit),
            actualSpentThisWeek: AskSpendSmartMoneyFormat.string(spent),
            remaining: AskSpendSmartMoneyFormat.string(BudgetCalculator.remaining(limit: clampedLimit, spent: spent)),
            isOverBudget: status == .over,
            overBudgetAmount: AskSpendSmartMoneyFormat.string(BudgetCalculator.overBudgetAmount(spent: spent, limit: clampedLimit))
        )
    }

    // MARK: - 9. Budget Exclusions — FULL VISIBILITY PHASE
    //
    // ROOT-CAUSE FIX for Scott's reported failure: "how many Budget Exclusions do I have checked"
    // routed into Monthly Plan because NO dedicated tool existed for this domain at all — the only
    // broad tool (getFinancialSummary) doesn't touch `excludedTransactionIDs`, so the model fell
    // back to what it did have. This is the required, explicit fix: a tool whose name/description
    // can ONLY be about Budget Exclusions. Reuses the exact canonical
    // `BudgetSettings.excludeTransactionsEnabled`/`excludedTransactionIDs` architecture every other
    // Budget Exclusions consumer (`ExcludeTransactionsView`, `BudgetCalculator.excludeTransactions`)
    // already reads — never a parallel exclusion system.

    struct ExcludedTransactionResult: Sendable, Equatable {
        let date: String
        let amount: String
        let type: String
        let description: String
        let category: String?
        let accountName: String?
        let isPending: Bool
    }

    struct BudgetExclusionsResult: Sendable, Equatable {
        let isEnabled: Bool
        /// The number of transactions the user has literally CHECKED in Budget Exclusions —
        /// `excludedTransactionIDs.count` itself, never filtered by whether each id still resolves
        /// to a live transaction (a stale/missing id is still something the user "checked"; see
        /// `totalAmount`'s own note for how a stale id is handled there instead).
        let count: Int
        /// DECISION (Part 4): a SIGNED NET total using the exact same expense-negative/income-
        /// positive display convention already established elsewhere in this app (Activity's own
        /// `signedActivityAmount`, `TransactionCSVExportService.signedAmount(for:)`) — never a raw
        /// magnitude sum, which would misleadingly combine unlike-signed transaction types into one
        /// number, and never a newly-invented convention. A stale/missing excluded id (no longer
        /// matches any transaction) is silently skipped from this total — there is nothing safe to
        /// total for a transaction that no longer exists — but never fabricated or guessed at.
        let totalAmount: String
        let transactions: [ExcludedTransactionResult]
        let totalMatchCount: Int
        let truncated: Bool
    }

    /// The app-wide signed DISPLAY convention (expense/transfer-out negative, income/refund/
    /// transfer-in positive) — same mapping `ExpenseListView.signedActivityAmount` and
    /// `TransactionCSVExportService.signedAmount(for:)` already use. Duplicated here (a 3rd private
    /// copy of the same tiny switch) rather than factored into one shared helper, matching this
    /// app's own existing precedent of two independent private copies already — not introducing a
    /// new cross-file dependency for a single switch statement.
    private func signedDisplayAmount(for transaction: FinanceTransaction) -> Decimal {
        switch transaction.type {
        case .expense, .transferWithdrawal, .transferToSavings, .adjustmentDecrease: return -transaction.amount
        case .refund, .income, .transfer, .creditCardPayment, .balanceAdjustment, .transferDeposit, .adjustmentIncrease: return transaction.amount
        }
    }

    /// RUNTIME RELIABILITY PHASE — `dateRange` is optional (default `nil` = all-time, the exact
    /// pre-existing behavior every current caller/test relies on) so a natural-language request
    /// like "the total of excluded transactions in the past two weeks" can be answered with a
    /// SINGLE deterministic call rather than the model trying to filter/re-sum an all-time list
    /// itself. Filter order is fixed and mandatory, never reordered: (1) read
    /// `excludeTransactionsEnabled`, (2) read `excludedTransactionIDs`, (3) resolve those ids to
    /// live transactions, (4) apply `dateRange` if given, (5) count, (6) total, (7) bounded
    /// details — an ordinary non-excluded transaction is never considered at any step. When
    /// `dateRange` is supplied, `count`/`totalAmount`/`transactions` all reflect the DATE-FILTERED
    /// subset (e.g. 7 of 10 checked exclusions in range), not the raw all-time checked-id count.
    func budgetExclusions(resultLimit: Int = 50, dateRange: DateInterval? = nil) -> BudgetExclusionsResult {
        let isEnabled = budgetSettings?.excludeTransactionsEnabled == true
        let checkedIDs = Set(budgetSettings?.excludedTransactionIDs ?? [])
        guard isEnabled, !checkedIDs.isEmpty else {
            return BudgetExclusionsResult(
                isEnabled: isEnabled, count: isEnabled ? checkedIDs.count : 0,
                totalAmount: AskSpendSmartMoneyFormat.string(0), transactions: [], totalMatchCount: 0, truncated: false
            )
        }
        var matched = transactions.filter { checkedIDs.contains($0.id) }
        if let dateRange {
            matched = matched.filter { dateRange.contains($0.date) }
        }
        let total = matched.reduce(Decimal(0)) { $0 + signedDisplayAmount(for: $1) }

        let dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withFullDate]
        let sorted = matched.sorted { $0.date > $1.date }
        let limited = Array(sorted.prefix(resultLimit))
        let details = limited.map { transaction in
            ExcludedTransactionResult(
                date: dateFormatter.string(from: transaction.date),
                amount: AskSpendSmartMoneyFormat.string(transaction.amount),
                type: transaction.type.rawValue,
                description: transaction.displayName,
                category: transaction.category?.name,
                accountName: resolvedAccountName(for: transaction),
                isPending: transaction.isPending
            )
        }
        return BudgetExclusionsResult(
            isEnabled: isEnabled,
            count: dateRange == nil ? checkedIDs.count : matched.count,
            totalAmount: AskSpendSmartMoneyFormat.string(total),
            transactions: details,
            totalMatchCount: matched.count,
            truncated: matched.count > details.count
        )
    }

    // MARK: - 10. Budget Settings — FULL VISIBILITY PHASE

    struct BudgetSettingsResult: Sendable, Equatable {
        let includePendingTransactions: Bool
        let excludeTransactionsEnabled: Bool
        let excludedTransactionsCount: Int
        let warningThresholdPercent: Int
        let weekStartsOnSunday: Bool
        let autoCalculateAccountNames: [String]
    }

    func budgetSettingsStatus() -> BudgetSettingsResult {
        let autoNames: [String] = autoTrackedAccountIds.compactMap { plaidAccountId in
            for connection in plaidConnections {
                if let balance = connection.cachedBalances?[plaidAccountId] {
                    return ConnectedAccountAliasStore().resolvedLabel(accountId: plaidAccountId, fallback: balance.name ?? connection.institutionName)
                }
            }
            return nil
        }.sorted()
        return BudgetSettingsResult(
            includePendingTransactions: includePending,
            excludeTransactionsEnabled: budgetSettings?.excludeTransactionsEnabled == true,
            excludedTransactionsCount: budgetSettings?.excludedTransactionIDs?.count ?? 0,
            warningThresholdPercent: Int((warningThreshold * 100).rounded()),
            weekStartsOnSunday: weekStartsOnSunday,
            autoCalculateAccountNames: autoNames
        )
    }

    // MARK: - 11. Weekly status — FULL VISIBILITY PHASE
    //
    // Reuses the EXACT SAME `MonthlyPlanCalculator.summary` call `financialSummary()` above already
    // makes, extracting only the weekly-scoped fields — guarantees byte-identical results with the
    // Weekly Budget screen and `financialSummary`, never a second calculation. A dedicated tool
    // exists purely for ROUTING clarity (a "Weekly" question should reach a tool literally named
    // for Weekly), not because the math differs.

    struct WeeklyStatusResult: Sendable, Equatable {
        let weekStartDate: String
        let weekEndDate: String
        let weeklyLimit: String
        let actualSpentThisWeek: String
        let remaining: String
        let isOverBudget: Bool
        let overBudgetAmount: String
    }

    func weeklyStatus() -> WeeklyStatusResult {
        let summary = MonthlyPlanCalculator.summary(
            month: currentMonth,
            incomeSources: incomeSources,
            recurringExpenses: recurringExpenses,
            planSettings: monthlyPlanSettings,
            weeklyBudgetLimit: budgetSettings?.weeklySpendingLimit ?? 0,
            transactions: transactions,
            weekInterval: currentWeek,
            weekStartsOnSunday: weekStartsOnSunday,
            includePending: includePending,
            warningThreshold: warningThreshold,
            autoTrackedAccountIds: autoTrackedAccountIds,
            excludedTransactionIDs: excludedTransactionIDs
        )
        let status = BudgetCalculator.status(spent: summary.actualSpentThisWeek, limit: summary.currentManualWeeklyBudget, warningThreshold: warningThreshold)
        let dateFormatter = ISO8601DateFormatter()
        dateFormatter.formatOptions = [.withFullDate]
        return WeeklyStatusResult(
            weekStartDate: dateFormatter.string(from: currentWeek.start),
            weekEndDate: dateFormatter.string(from: currentWeek.end),
            weeklyLimit: AskSpendSmartMoneyFormat.string(summary.currentManualWeeklyBudget),
            actualSpentThisWeek: AskSpendSmartMoneyFormat.string(summary.actualSpentThisWeek),
            remaining: AskSpendSmartMoneyFormat.string(BudgetCalculator.remaining(limit: summary.currentManualWeeklyBudget, spent: summary.actualSpentThisWeek)),
            isOverBudget: status == .over,
            overBudgetAmount: AskSpendSmartMoneyFormat.string(BudgetCalculator.overBudgetAmount(spent: summary.actualSpentThisWeek, limit: summary.currentManualWeeklyBudget))
        )
    }

    // MARK: - 12. Manual Register visibility — FULL VISIBILITY PHASE

    struct ManualRegisterResult: Sendable, Equatable {
        let accountName: String
        let currentBalance: String
        let transactionCount: Int
        let depositsTotal: String
        let expensesTotal: String
        let transfersTotal: String
    }

    /// `accountNameFilter` narrows to accounts whose name contains it (case-insensitive); `nil`/
    /// empty or a filter matching nothing returns every non-archived Manual Account.
    func manualRegisterStatus(accountNameFilter: String?) -> [ManualRegisterResult] {
        let manualAccounts = accounts.filter { !$0.isArchived }
        let filtered: [Account] = {
            guard let accountNameFilter, !accountNameFilter.isEmpty else { return manualAccounts }
            let matches = manualAccounts.filter { $0.name.localizedCaseInsensitiveContains(accountNameFilter) }
            return matches.isEmpty ? manualAccounts : matches
        }()

        return filtered.map { account in
            let accountTransactions = transactions.filter { $0.account?.id == account.id }
            let deposits = accountTransactions.filter { $0.type == .income || $0.type == .refund }
            let expenses = accountTransactions.filter { $0.type == .expense }
            let transferTypes: Set<TransactionType> = [.transfer, .transferWithdrawal, .transferDeposit, .transferToSavings, .creditCardPayment]
            let transfers = accountTransactions.filter { transferTypes.contains($0.type) }
            return ManualRegisterResult(
                accountName: account.name,
                currentBalance: AskSpendSmartMoneyFormat.string(account.currentBalance),
                transactionCount: accountTransactions.count,
                depositsTotal: AskSpendSmartMoneyFormat.string(deposits.reduce(Decimal(0)) { $0 + $1.amount }),
                expensesTotal: AskSpendSmartMoneyFormat.string(expenses.reduce(Decimal(0)) { $0 + $1.amount }),
                transfersTotal: AskSpendSmartMoneyFormat.string(transfers.reduce(Decimal(0)) { $0 + $1.amount })
            )
        }
    }

    // MARK: - 13. Bills status — FULL VISIBILITY PHASE
    //
    // Reuses `MonthlyPlanCalculator.billPaymentVarianceBreakdown` — the SAME "which bill has at
    // least one linked payment transaction dated this month" logic Pay Bills' own planned-vs-actual
    // comparison already uses — as the paid/unpaid determination, never an independent one. Never
    // marks a bill paid/unpaid; strictly read-only.

    struct BillStatusResult: Sendable, Equatable {
        let name: String
        let plannedAmount: String
        let isPaidThisMonth: Bool
        let actualAmountPaid: String?
    }

    struct BillsStatusResult: Sendable, Equatable {
        let bills: [BillStatusResult]
        let unpaidCount: Int
        let unpaidTotal: String
        let paidCount: Int
        let paidTotal: String
    }

    /// PER-ACCOUNT MONTHLY PLAN PHASE — bills belonging to exactly ONE resolved account's plan.
    func billsStatus(forResolvedAccount account: Account) -> BillsStatusResult {
        billsStatus(recurringExpenses: recurringExpenses.filter { $0.planAccount?.id == account.id })
    }

    func billsStatus() -> BillsStatusResult {
        billsStatus(recurringExpenses: recurringExpenses)
    }

    private func billsStatus(recurringExpenses: [RecurringExpense]) -> BillsStatusResult {
        let activeBills = recurringExpenses.filter(\.isActive)
        let breakdown = MonthlyPlanCalculator.billPaymentVarianceBreakdown(recurringExpenses: activeBills, transactions: transactions, in: currentMonth)
        let actualByBillID = Dictionary(uniqueKeysWithValues: breakdown.map { ($0.bill.id, $0.actual) })

        var results: [BillStatusResult] = []
        var unpaidTotal = Decimal(0)
        var paidTotal = Decimal(0)
        for bill in activeBills.sorted(by: { $0.name < $1.name }) {
            let planned = FixedBillsTimingFilter.displayAmount(for: bill)
            if let actual = actualByBillID[bill.id] {
                results.append(BillStatusResult(name: bill.name, plannedAmount: AskSpendSmartMoneyFormat.string(planned), isPaidThisMonth: true, actualAmountPaid: AskSpendSmartMoneyFormat.string(actual)))
                paidTotal += actual
            } else {
                results.append(BillStatusResult(name: bill.name, plannedAmount: AskSpendSmartMoneyFormat.string(planned), isPaidThisMonth: false, actualAmountPaid: nil))
                unpaidTotal += planned
            }
        }
        return BillsStatusResult(
            bills: results,
            unpaidCount: results.filter { !$0.isPaidThisMonth }.count,
            unpaidTotal: AskSpendSmartMoneyFormat.string(unpaidTotal),
            paidCount: actualByBillID.count,
            paidTotal: AskSpendSmartMoneyFormat.string(paidTotal)
        )
    }

    // MARK: - 14. Savings status — FULL VISIBILITY PHASE
    //
    // Reuses `SavingsCalculator`/`SavedViaTransferCalculator` exactly as Quick Stats' own
    // `.savedThisMonth`/`.savedViaTransfer` tiles do — never a duplicate savings calculation.

    struct SavingsStatusResult: Sendable, Equatable {
        let savedThisMonthManualEntries: String
        let savedViaTransferThisMonth: String
        let monthlySavingsGoal: String
        let totalSavingsToDate: String
        /// The Dashboard's "Saved This Month" figure, from the same canonical calculator call:
        /// savings added by hand + net register transfers/deposits into savings, never below zero.
        var savedThisMonthCombined: String = ""
    }

    func savingsStatus() -> SavingsStatusResult {
        // Same Plaid-savings resolution the Dashboard and the sharing push use, so a Connected
        // Savings withdrawal is netted here exactly as it is on the Dashboard.
        let savingsPlaidIds = ConnectedAccountOptionPresenter.savingsAccountIds(for: plaidConnections)
        return SavingsStatusResult(
            savedThisMonthManualEntries: AskSpendSmartMoneyFormat.string(SavingsCalculator.savedThisMonth(savingsEntries, in: currentMonth)),
            savedViaTransferThisMonth: AskSpendSmartMoneyFormat.string(SavedViaTransferCalculator.savedThisMonth(transactions, in: currentMonth, savingsPlaidAccountIds: savingsPlaidIds)),
            monthlySavingsGoal: AskSpendSmartMoneyFormat.string(monthlyPlanSettings?.monthlySavingsGoal ?? 0),
            totalSavingsToDate: AskSpendSmartMoneyFormat.string(SavingsCalculator.totalSavingsToDate(savingsEntries)),
            savedThisMonthCombined: AskSpendSmartMoneyFormat.string(SavedViaTransferCalculator.totalSavedThisMonth(entries: savingsEntries, transactions: transactions, in: currentMonth, savingsPlaidAccountIds: savingsPlaidIds))
        )
    }

    /// The month's savings goal and what has been saved toward it, as numbers (never re-derived by a model).
    func savingsGoalProgress() -> (goal: Decimal, saved: Decimal, remaining: Decimal) {
        let savingsPlaidIds = ConnectedAccountOptionPresenter.savingsAccountIds(for: plaidConnections)
        let goal = monthlyPlanSettings?.monthlySavingsGoal ?? 0
        let saved = SavedViaTransferCalculator.totalSavedThisMonth(entries: savingsEntries, transactions: transactions, in: currentMonth, savingsPlaidAccountIds: savingsPlaidIds)
        return (goal, saved, max(goal - saved, 0))
    }

    // MARK: - 14b. Saved over a period (historical)
    //
    // The same canonical calculators the Dashboard's Saved card uses, applied to each month (or the
    // exact range, when it is shorter than a month) and added up. No second savings formula.

    struct SavingsHistoryResult: Sendable, Equatable {
        struct Piece: Sendable, Equatable {
            let label: String
            let saved: Decimal
        }
        let total: Decimal
        let pieces: [Piece]
        let rangeLabel: String
        /// True when the range reaches past today, so only the part up to now is counted.
        let clippedToToday: Bool
    }

    func savingsHistory(in range: DateInterval, rangeLabel: String) -> SavingsHistoryResult {
        let calendar = Calendar.current
        let savingsPlaidIds = ConnectedAccountOptionPresenter.savingsAccountIds(for: plaidConnections)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let clipped = range.end > startOfTomorrow
        let effectiveEnd = min(range.end, startOfTomorrow)
        guard effectiveEnd > range.start else {
            return SavingsHistoryResult(total: 0, pieces: [], rangeLabel: rangeLabel, clippedToToday: clipped)
        }
        let effective = DateInterval(start: range.start, end: effectiveEnd)

        func saved(in interval: DateInterval) -> Decimal {
            SavedViaTransferCalculator.totalSavedThisMonth(entries: savingsEntries, transactions: transactions, in: interval, savingsPlaidAccountIds: savingsPlaidIds)
        }

        let days = calendar.dateComponents([.day], from: effective.start, to: effective.end).day ?? 0
        var pieces: [SavingsHistoryResult.Piece] = []
        if days <= 31 {
            pieces = [SavingsHistoryResult.Piece(label: rangeLabel, saved: saved(in: effective))]
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = calendar
            formatter.dateFormat = "MMM yyyy"
            var cursor = calendar.date(from: calendar.dateComponents([.year, .month], from: effective.start)) ?? effective.start
            while cursor < effective.end, let next = calendar.date(byAdding: .month, value: 1, to: cursor) {
                let piece = DateInterval(start: max(cursor, effective.start), end: min(next, effective.end))
                if piece.duration > 0 { pieces.append(SavingsHistoryResult.Piece(label: formatter.string(from: cursor), saved: saved(in: piece))) }
                cursor = next
            }
        }
        return SavingsHistoryResult(total: pieces.reduce(Decimal(0)) { $0 + $1.saved }, pieces: pieces, rangeLabel: rangeLabel, clippedToToday: clipped)
    }

    // MARK: - 15. App feature knowledge — FULL VISIBILITY PHASE
    //
    // SUPERSEDED by `SpendAIAppKnowledgeCatalog` (SPENDAI APP KNOWLEDGE PHASE) — that catalog is now
    // the ONE authoritative source `SpendAIDataRegistry.execute`'s `.appFeatureInformation` case
    // actually reads, with far broader coverage (navigation paths, not just definitions) and no
    // duplicate content vs. this table. This method/table is kept ONLY because it still has its own
    // direct unit tests below (`testAppFeatureInfo...`) — retiring it would mean deleting or
    // rewriting those, which is out of scope for a phase whose explicit brief is additive. Never add
    // a NEW feature description here; add it to `SpendAIAppKnowledgeCatalog.entries` instead.

    struct AppFeatureInfoResult: Sendable, Equatable {
        let found: Bool
        let featureName: String?
        let description: String?
    }

    private static let featureDescriptions: [(keys: [String], name: String, description: String)] = [
        (["budget exclusion", "exclude transaction", "excluded transaction"], "Budget Exclusions",
         "Budget Exclusions lets you check off specific transactions to leave them out of your Weekly and Monthly spending totals, without deleting them — they still show up in Activity and your account history, they just don't count toward your budget."),
        (["auto calculate", "autocalculate"], "Auto Calculate",
         "Auto Calculate automatically counts a connected (bank-linked) account's real transactions toward your Weekly/Monthly spending, so you don't have to enter them by hand. You choose exactly which connected accounts are turned on for this in Settings."),
        (["monthly plan"], "Monthly Plan",
         "Monthly Plan is where you set your income, fixed bills, and savings goal for the month. From those, SpendSmart calculates how much flexible spending you have available, and your recommended weekly spending limit."),
        (["quick stat"], "Quick Stats",
         "Quick Stats are the small summary tiles on your Dashboard — Planned Weekly Spending, Spent This Week, Planned Monthly Spending, Projected Available After Spend, Saved This Month, and Saved (via transfer). You can choose which ones show in Settings."),
        (["manual register", "manual account", "account register"], "Account Registers",
         "An Account Register is an account you track by hand — like a checking account, cash wallet, or any account you don't connect through Plaid. You add deposits, expenses, and transfers yourself, and SpendSmart keeps a running balance."),
        (["activity"], "Activity",
         "Activity is the full list of your transactions — both from connected (bank-linked) accounts and your own Account Registers — with filtering by account, date, pending/posted status, and more. It's a factual record of everything that happened, independent of budget totals."),
        (["weekly budget", "weekly spending"], "Weekly Budget",
         "Weekly Budget shows how much you've spent this week against your weekly spending limit (derived from Monthly Plan), and how much you have left."),
        (["saving"], "Savings",
         "SpendSmart tracks savings two ways: money you manually log as saved this month, and money you transfer into a savings-type account (Saved via Transfer). Your Monthly Plan savings goal is the target amount you're aiming to save each month."),
        (["bill", "pay bills"], "Bills / Pay Bills",
         "Fixed Bills are the recurring bills you set up in Monthly Plan. Pay Bills lets you record a bill as paid by linking it to an Account Register transaction — SpendSmart then tracks whether each bill has been paid yet this month.")
    ]

    func appFeatureInfo(topic: String) -> AppFeatureInfoResult {
        let normalized = topic.lowercased()
        for entry in Self.featureDescriptions {
            if entry.keys.contains(where: { normalized.contains($0) }) {
                return AppFeatureInfoResult(found: true, featureName: entry.name, description: entry.description)
            }
        }
        return AppFeatureInfoResult(found: false, featureName: nil, description: nil)
    }
}

/// FRESH SNAPSHOT PHASE — a mutable, thread-safe holder for the CURRENT `AskSpendSmartToolContext`,
/// so every registered `Tool` (see `AskSpendSmartToolProvider.swift`) reads through this box rather
/// than each holding its own snapshot fixed at session-creation time. Deliberately plain
/// Foundation, no `FoundationModels` import — like `AskSpendSmartToolContext` itself, this is
/// directly unit-testable on every deployment target this app supports.
///
/// WHY A LOCK, NOT A PLAIN `var`: `Tool.call(arguments:)` is `@concurrent` (FoundationModels may
/// invoke tool calls off the main actor, and possibly concurrently with each other), while
/// `update(_:)` is called from `@MainActor` code (`SystemAskSpendSmartService.updateToolContext`,
/// itself called from `AskSpendSmartConversationModel.send`) right before every new question. A
/// plain stored `var` mutated from one actor and read from another is a data race; the lock makes
/// both directions safe without requiring every tool to become `async`.
final class AskSpendSmartToolContextBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _current: AskSpendSmartToolContext

    init(_ context: AskSpendSmartToolContext) {
        self._current = context
    }

    var current: AskSpendSmartToolContext {
        lock.lock()
        defer { lock.unlock() }
        return _current
    }

    func update(_ context: AskSpendSmartToolContext) {
        lock.lock()
        _current = context
        lock.unlock()
    }
}
#endif
