import SwiftUI
import SwiftData

/// A date range the Activity screen can filter its history to. Purely a display filter — never
/// changes what `BudgetCalculator` counts elsewhere, only what's shown in this list.
enum ActivityDateFilter: String, CaseIterable, Identifiable {
    case thisWeek = "This Week"
    case thisMonth = "This Month"
    case lastMonth = "Last Month"
    case quarter = "Quarter"
    case year = "Year"
    case custom = "Custom"

    var id: String { rawValue }
}

/// One selectable Activity source: User B's own `ActivityTab` (Manual Transactions or one of
/// their own connected accounts), or one Primary-shared account. Deliberately a SEPARATE type
/// from `ActivityTab` itself — that enum is also used by `DashboardView`'s Recent Activity widget
/// and `WeeklyBudgetView`'s weekly-spend account filter, neither of which may ever be able to
/// select shared data (shared activity must never affect weekly/monthly spending), so extending
/// `ActivityTab` itself would force those unrelated, calculation-sensitive screens to account for
/// cases that must never reach them. This type exists only to drive `ExpenseListView`'s own tab
/// bar, matching Part B's "same normal account-selection UI" requirement without touching
/// `ActivityTab`/`ActivityTabPresenter`'s existing, tested behavior at all.
private enum ActivitySource: Identifiable, Equatable {
    case owned(ActivityTab)
    case sharedConnected(SharedConnectedAccountDTO)
    case sharedManual(SharedManualAccountDTO)

    var id: String {
        switch self {
        case .owned(let tab): return "owned-\(tab.id)"
        case .sharedConnected(let account): return "shared-connected-\(account.id.uuidString)"
        case .sharedManual(let account): return "shared-manual-\(account.id.uuidString)"
        }
    }

    var label: String {
        switch self {
        case .owned(let tab): return tab.label
        case .sharedConnected(let account): return account.name ?? "Connected Account"
        case .sharedManual(let account): return account.name
        }
    }

    static func == (lhs: ActivitySource, rhs: ActivitySource) -> Bool { lhs.id == rhs.id }
}

/// Transaction history — manual transactions and, separately, each connected Plaid account's
/// activity, selected via a source tab (see `ActivityTabPresenter`). Grouped by day within
/// whichever tab is selected, filterable to a date range. This is a history screen, not where
/// accounts or categories are managed.
///
/// POST-PHASE-10 CORRECTION — Primary-shared Connected/Manual Accounts now appear as additional
/// tabs in the SAME `sourceTabSection` bar as User B's own accounts (Part B: "same normal
/// account-selection UI", not a separate dumped-together list), day-grouped with the same
/// `DailyTransactionTotals` day-bucketing logic (generalized, see that type's own header) and
/// rendered with the same day-header/total/card-list layout as owned connected-account activity.
/// `filteredTransactions`/`dailyGroups` below remain scoped ONLY to User B's own `@Query`-backed
/// `FinanceTransaction` rows, completely unchanged — shared entries flow through a fully separate
/// `sharedEntries`/`sharedDailyGroups` computed pair, sourced from `SharedActivityViewModel`
/// (never SwiftData, never a `FinanceTransaction`), so shared data can never reach
/// `BudgetCalculator`/weekly/monthly spending/budgets/Spend Sense/reports — those all consume
/// `transactions`/`filteredTransactions`, never `sharedEntries`.
struct ExpenseListView: View {
    static let infoExplanation = """
        This is your full transaction history — every expense, deposit, and refund across your \
        accounts, in one searchable list.

        Use the tabs at the top to switch between your own Manual entries and any connected bank \
        or card accounts. Use the filters to narrow the list down to a specific week, month, or \
        custom date range. Tap the + button to add a new entry by hand.

        This screen is a record-keeping view — it shows everything that happened, whether or not \
        it counts toward your Weekly or Monthly spending totals elsewhere in the app. A bill \
        payment or an excluded transaction still shows up here, even though it's left out of \
        those other totals.

        Example: you paid your electric bill and bought groceries on the same day. Both show up \
        here as a complete record, even though the bill payment doesn't count toward your Weekly \
        spending (it's already priced into your Monthly Plan) while the groceries do.
        """

    @Query(sort: \FinanceTransaction.date, order: .reverse) private var transactions: [FinanceTransaction]
    @Query private var settingsList: [BudgetSettings]
    /// ACCOUNT VIEW ORDER PHASE — same deterministic sort `DashboardView`/`WeeklyBudgetView` use
    /// for the analogous query.
    @Query(sort: \FavoritesSettings.id) private var favoritesSettingsList: [FavoritesSettings]
    @Environment(PrivacyModeManager.self) private var privacyMode
    @Environment(PlaidConnectionManager.self) private var plaidConnection
    @Environment(\.modelContext) private var modelContext
    /// Same already-refreshed instance as everywhere else; read-only here, purely to surface the
    /// Primary-shared account lists that now drive the shared tabs below.
    @Environment(AccountRelatedOptionsViewModel.self) private var accountRelatedOptionsViewModel

    @State private var isPresentingAdd = false
    @State private var isPresentingAskSpendSmart = false
    /// ACTIVITY REGISTER IMPORT — Select/Cancel toggle, connected-account transactions only.
    @State private var isSelectingTransactions = false
    /// ACTIVITY CALCULATE ENTRIES — separate from register-import selection; any listed entry can be ticked.
    @State private var isCalculatingEntries = false
    @State private var calculateSession = RegisterCalculateSession()
    @State private var isPresentingCalculateResults = false
    /// The `FinanceTransaction.id`s of the currently selected connected transactions. Cleared
    /// automatically whenever `effectiveSource` changes (see `.onChange` in `body`) — selection
    /// never silently carries to a different source account, per this phase's explicit rule.
    @State private var selectedTransactionIDs: Set<UUID> = []
    @State private var isPresentingRegisterImportFlow = false
    @State private var transactionPendingDuplicateWarning: FinanceTransaction?
    @State private var selectedDateFilter: ActivityDateFilter = .thisMonth
    @State private var customRangeStart: Date = .now
    @State private var customRangeEnd: Date = .now
    @State private var transactionPendingDeletion: FinanceTransaction?
    @State private var isPresentingDeletionError = false
    /// ACTIVITY DEFAULT ACCOUNT PHASE — presents `ActivityDefaultAccountView`, the gear icon beside
    /// the "Account" label.
    @State private var isPresentingActivityDefaultPicker = false
    /// nil means "no explicit in-screen choice yet" — `effectiveSource` falls back to whatever
    /// was passed in via `init(initialTab:)`, then to `ActivityTabPresenter.defaultTab`.
    @State private var selectedSource: ActivitySource?
    private let initialTab: ActivityTab?
    /// All currently Primary-shared Connected/Manual Account activity, loaded once per discovered
    /// account list (see `.task(id:)` below) and filtered client-side per selected shared tab —
    /// the same "load everything, filter by tab" pattern `transactions`/`ActivityTabPresenter`
    /// already use for owned data.
    @State private var sharedActivityViewModel = SharedActivityViewModel()
    /// Per-redraw memo for the values below that scan the whole history and are read many times per redraw — see `ActivityPassCache`.
    @State private var passCache = ActivityPassCache()

    /// `initialTab` lets a caller (the Dashboard's "More" action) open this screen with a
    /// specific source already selected — never required, so every other existing call site
    /// (the app's own Activity tab) keeps working unchanged with the deterministic default.
    init(initialTab: ActivityTab? = nil) {
        self.initialTab = initialTab
    }

    /// Screenshot-harness entry: the same screen, opened straight into Calculate Entries with this session.
    init(previewCalculateSession: RegisterCalculateSession) {
        self.init(initialTab: nil)
        _calculateSession = State(initialValue: previewCalculateSession)
        _isCalculatingEntries = State(initialValue: true)
    }

    private var settings: BudgetSettings? { settingsList.first }

    private var ownedTabs: [ActivityTab] {
        passCache.ownedTabs { ActivityTabPresenter.tabs(transactions: transactions, connections: plaidConnection.connections) }
    }

    private var sharedConnectedAccounts: [SharedConnectedAccountDTO] {
        accountRelatedOptionsViewModel.response?.primarySharedConnectedAccounts ?? []
    }

    private var sharedManualAccounts: [SharedManualAccountDTO] {
        accountRelatedOptionsViewModel.response?.primarySharedManualAccounts ?? []
    }

    private var sharedAccountKey: [UUID] {
        sharedConnectedAccounts.map(\.id) + sharedManualAccounts.map(\.id)
    }

    /// Owned tabs first (unchanged order/composition — see `ActivityTabPresenter`), then every
    /// currently-shared account, so "American Express / Chase / Manual Transactions" (owned) and
    /// any Primary-shared accounts all appear in the same bar.
    private var sources: [ActivitySource] {
        ownedTabs.map(ActivitySource.owned)
            + sharedConnectedAccounts.map(ActivitySource.sharedConnected)
            + sharedManualAccounts.map(ActivitySource.sharedManual)
    }

    private var effectiveSource: ActivitySource {
        passCache.effectiveSource {
            if let selectedSource, sources.contains(selectedSource) { return selectedSource }
            if let initialTab {
                let wrapped = ActivitySource.owned(initialTab)
                if sources.contains(wrapped) { return wrapped }
            }
            return .owned(defaultOwnedTab)
        }
    }

    /// ACTIVITY DEFAULT ACCOUNT PHASE — only ever consulted here, as the INITIAL selection when
    /// neither an active in-session choice (`selectedSource`) nor a caller-supplied `initialTab`
    /// applies — never used to override either of those, so switching accounts mid-session and a
    /// later data refresh can never snap back to this default.
    ///
    /// Fallback order: Scott's explicit `activityDefaultAccountKey` if it still names a real owned
    /// account; else the first entry in his Account View Order (`orderedAccountKeys`) that still
    /// names one (a safety net for a stale/never-set default, never a silent promotion of View
    /// Order into an explicit default he never chose); else the pre-existing canonical
    /// `ActivityTabPresenter.defaultTab`, unchanged for anyone who has set neither preference.
    private var defaultOwnedTab: ActivityTab {
        let favorites = favoritesSettingsList.first
        if let key = favorites?.activityDefaultAccountKey, let match = ownedTabs.first(where: { $0.id == key }) {
            return match
        }
        for key in favorites?.orderedAccountKeys ?? [] {
            if let match = ownedTabs.first(where: { $0.id == key }) { return match }
        }
        return ActivityTabPresenter.defaultTab(tabs: ownedTabs)
    }

    /// ACCOUNT PICKER (Part 1) — alphabetical-by-DISPLAYED-name ordering for the picker's menu
    /// only; never touches `ownedTabs`/`ActivityTabPresenter.tabs`'s own stable id-based order,
    /// which Dashboard/Weekly still rely on unchanged. Manual Transactions always sorts last,
    /// matching its existing "reference bucket, not an account" positioning; any Primary-shared
    /// accounts keep their existing relative order, appended after owned sources exactly as the
    /// old chip bar did.
    private var pickerSources: [ActivitySource] {
        let ownedConnected = ownedTabs.compactMap { tab -> ActivitySource? in
            if case .connectedAccount = tab { return .owned(tab) }
            return nil
        }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        let shared = sharedConnectedAccounts.map(ActivitySource.sharedConnected) + sharedManualAccounts.map(ActivitySource.sharedManual)
        return ownedConnected + [.owned(.manual)] + shared
    }

    /// ACTIVITY REGISTER IMPORT (Part 2) — the Select control (and select-mode checkboxes) only
    /// ever apply to an owned CONNECTED account; Manual Transactions rows are already register
    /// entries themselves, and shared accounts are read-only reference data.
    private var isShowingSelectableConnectedSource: Bool {
        if case .owned(.connectedAccount) = effectiveSource { return true }
        return false
    }

    /// Every source transaction id that already has a manual register entry pointing to it —
    /// computed from the same `@Query`-backed `transactions` array every other Activity
    /// computation already uses, never a second fetch.
    private var alreadyImportedSourceIds: Set<UUID> {
        passCache.alreadyImportedSourceIds { RegisterImportService.alreadyImportedSourceIds(in: transactions) }
    }

    private var selectedSourceTransactions: [FinanceTransaction] {
        filteredTransactions.filter { selectedTransactionIDs.contains($0.id) }
    }

    private var selectedInterval: DateInterval {
        passCache.selectedInterval { computeSelectedInterval() }
    }

    private func computeSelectedInterval() -> DateInterval {
        switch selectedDateFilter {
        case .thisWeek:
            return DateRangeHelper.currentWeekRange(weekStartsOnSunday: settings?.weekStartsOnSunday ?? true)
        case .thisMonth:
            return DateRangeHelper.currentMonthRange()
        case .lastMonth:
            return DateRangeHelper.lastMonthRange()
        case .quarter:
            return DateRangeHelper.currentQuarterRange()
        case .year:
            return DateRangeHelper.currentYearRange()
        case .custom:
            let start = min(customRangeStart, customRangeEnd)
            let end = Calendar.current.date(byAdding: .day, value: 1, to: max(customRangeStart, customRangeEnd)) ?? customRangeEnd
            return DateInterval(start: start, end: end)
        }
    }

    /// Scoped to the selected OWNED tab only — `nil` whenever a shared tab is selected, so this
    /// (and everything derived from it) never has anything to compute for shared data. Unchanged
    /// from before this correction for every owned tab.
    private var filteredTransactions: [FinanceTransaction] {
        guard case .owned(let tab) = effectiveSource else { return [] }
        return passCache.filteredTransactions {
            // Hoisted: this used to rebuild the date interval once per transaction.
            let interval = selectedInterval
            return ActivityTabPresenter.transactions(for: tab, in: transactions)
                .filter { interval.contains($0.date) }
        }
    }

    /// One entry per day with at least one transaction in range, newest first. Unchanged from
    /// before this correction — still only ever built from `filteredTransactions` above.
    private var dailyGroups: [(day: Date, transactions: [FinanceTransaction], total: Decimal)] {
        passCache.dailyGroups { computeDailyGroups() }
    }

    private func computeDailyGroups() -> [(day: Date, transactions: [FinanceTransaction], total: Decimal)] {
        guard case .owned(let tab) = effectiveSource else { return [] }
        switch tab {
        case .manual:
            let calendar = Calendar.current
            let days = Set(filteredTransactions.map { calendar.startOfDay(for: $0.date) }).sorted(by: >)
            return days.map { day in
                let dayTransactions = filteredTransactions
                    .filter { calendar.isDate($0.date, inSameDayAs: day) }
                    .sorted { $0.date > $1.date }
                let dayEnd = calendar.date(byAdding: .day, value: 1, to: day) ?? day
                let total = BudgetCalculator.monthlySpent(dayTransactions, in: DateInterval(start: day, end: dayEnd), includePending: true)
                return (day, dayTransactions, total)
            }
        case .connectedAccount:
            // FINANCIAL DATA CORRECTNESS PHASE — root cause of a deposit-only day (e.g. four
            // pending Wells Fargo deposits totaling $8,678.47) showing a "$0.00" heading: this
            // used to read `DailyTransactionTotals.groups(for:).total`, which sums
            // `spendingDelta` (an "amount spent" accumulator — `.expense` positive, `.refund`/
            // `.income` negative, everything else — including `.creditCardPayment`, the type a
            // Plaid deposit with a negative reported amount is classified as, see
            // `PlaidTransactionImportService.classifyPlaidAmount` — contributes exactly ZERO) and
            // then FLOORS the result at zero. A day of only `.creditCardPayment`-typed deposits
            // therefore summed to 0, floored to 0, matching the reported bug exactly. Per this
            // phase's own "create an Activity-account-specific net value, do not change the
            // shared helper globally" instruction, this now sums `signedActivityAmount(for:)` —
            // the SAME signed-net convention already correctly used for this screen's own bottom
            // Posted/Pending/Total summary — never floored, so a deposit-only day now shows a
            // true positive net and an expense-only day still shows a true negative net.
            // `DailyTransactionTotals`/`spendingDelta`/`groups(for:)`/`sharedDailyGroups` are
            // completely untouched — this is a change to THIS call site only.
            let calendar = Calendar.current
            let days = Set(filteredTransactions.map { calendar.startOfDay(for: $0.date) }).sorted(by: >)
            return days.map { day in
                let dayTransactions = filteredTransactions
                    .filter { calendar.isDate($0.date, inSameDayAs: day) }
                    .sorted { $0.date > $1.date }
                let total = dayTransactions.reduce(Decimal(0)) { $0 + signedActivityAmount(for: $1) }
                return (day, dayTransactions, total)
            }
        }
    }

    /// Every shared entry belonging to the currently-selected shared tab, within the same
    /// `selectedInterval` owned tabs use — empty whenever an owned tab is selected. `Entry.date`
    /// is optional (a shared row with no known date can't be placed in a specific day); those are
    /// simply excluded here rather than grouped under an arbitrary day.
    private var sharedEntries: [SharedActivityViewModel.Entry] {
        let matchesSource: (SharedActivityViewModel.Entry) -> Bool
        switch effectiveSource {
        case .owned:
            return []
        case .sharedConnected(let account):
            matchesSource = { $0.connectedAccountId == account.id }
        case .sharedManual(let account):
            matchesSource = { $0.manualAccountId == account.id }
        }
        return sharedActivityViewModel.entries.filter { entry in
            guard let date = entry.date else { return false }
            return matchesSource(entry) && selectedInterval.contains(date)
        }
    }

    /// Same day-bucketing algorithm as owned connected-account activity
    /// (`DailyTransactionTotals.genericGroups`), applied to shared entries. Every shared entry's
    /// full `amount` contributes to the day total exactly the way `ConnectedTransactionRow`/
    /// `DailyTransactionTotals.spendingDelta` treat owned Plaid activity (always shown/summed as
    /// spending) — shared rows are read-only reference data, never a budget-eligibility input.
    private var sharedDailyGroups: [DailyTransactionTotals.GenericDayGroup<SharedActivityViewModel.Entry>] {
        DailyTransactionTotals.genericGroups(for: sharedEntries, date: { $0.date ?? .distantPast }, delta: { $0.amount })
    }

    /// The safe "Paid With" label for a general Manual Transaction's optional connected-account
    /// attribution — `nil` for a Plaid-imported row, a Manual Account transaction, or a legacy
    /// Manual Transaction with no attribution.
    private func connectedAccountLabel(for transaction: FinanceTransaction) -> String? {
        ConnectedAccountOptionPresenter.label(forAccountId: transaction.plaidAccountId, in: plaidConnection.connections)
    }

    /// This transaction's contribution to the Activity screen's own filtered Total — deliberately
    /// the SAME signed convention each row already displays (`TransactionRow`/
    /// `ConnectedTransactionRow`'s own `signPrefix`: expense negative, refund/income positive,
    /// transfer/creditCardPayment/balanceAdjustment shown as a plain positive figure), never
    /// `DailyTransactionTotals.spendingDelta`/`BudgetCalculator`'s "amount spent" conventions —
    /// this Total answers "what do these displayed rows arithmetically add up to," not "how much
    /// was spent," so it must never be floored at zero or sign-flipped the way those are.
    private func signedActivityAmount(for transaction: FinanceTransaction) -> Decimal {
        switch transaction.type {
        case .expense, .transferWithdrawal, .transferToSavings, .adjustmentDecrease: return -transaction.amount
        case .refund, .income, .transferDeposit, .adjustmentIncrease: return transaction.amount
        case .transfer, .creditCardPayment, .balanceAdjustment: return transaction.amount
        }
    }

    /// The arithmetic sum of exactly `filteredTransactions` — the same collection `dailyGroups`
    /// itself partitions into day buckets, so this can never disagree with what's on screen and
    /// never double-counts a row (every transaction appears in exactly one day bucket).
    private var filteredTransactionsTotal: Decimal {
        filteredTransactions.reduce(Decimal(0)) { $0 + signedActivityAmount(for: $1) }
    }

    /// The signed sum of exactly the `filteredTransactions` rows where `isPending == false` —
    /// this reads each transaction's own existing `isPending` flag directly, never infers it, and
    /// never independently applies the Budget Settings pending-inclusion toggle (a budgeting-rule
    /// setting, not a display filter): if a pending row is currently visible on screen, it is
    /// simply excluded from this subtotal and counted in `pendingTransactionsTotal` instead —
    /// Activity's own visibility is completely unchanged by this split.
    private var postedTransactionsTotal: Decimal {
        filteredTransactions.filter { !$0.isPending }.reduce(Decimal(0)) { $0 + signedActivityAmount(for: $1) }
    }

    /// The signed sum of exactly the `filteredTransactions` rows where `isPending == true`. Every
    /// `filteredTransactions` row is either posted or pending, never both, so
    /// `postedTransactionsTotal + pendingTransactionsTotal` always equals `filteredTransactionsTotal`
    /// exactly — this is a straight partition of the same array, not two separate computations
    /// that could drift apart.
    private var pendingTransactionsTotal: Decimal {
        filteredTransactions.filter { $0.isPending }.reduce(Decimal(0)) { $0 + signedActivityAmount(for: $1) }
    }

    /// SPENDAI LAUNCHER VISUAL CORRECTION — the ONE `SpendAILauncherControl` call site for this
    /// screen, shared by both the iOS 26+ and pre-26 toolbar branches below (see `body`'s own
    /// `.toolbar` for why two branches exist at all) — factored out so the two branches present
    /// the exact same control instance/action rather than two independently-constructed copies.
    #if DEBUG
    private var spendAILauncherContent: some View {
        SpendAILauncherControl(glyphSize: 28) {
            isPresentingAskSpendSmart = true
        }
    }
    #endif

    var body: some View {
        // Start of a redraw: values memoized for the previous redraw must never be reused.
        passCache.reset()
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                    if sources.count > 1 {
                        accountPickerSection
                    }
                    selectControlRow
                    if case .owned = effectiveSource { calculateControlRow }
                    filterSection

                    if case .owned = effectiveSource {
                        ownedActivityList
                    } else {
                        sharedActivityList
                    }
                }
                .padding(.vertical, Theme.Spacing.lg)
            }
            .background(Theme.backgroundGradient.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                if !selectedTransactionIDs.isEmpty {
                    selectedActionBar
                } else if isCalculatingEntries {
                    CalculateEntriesBar(
                        calculation: calculateSession.calculation(in: transactions),
                        counts: calculateSession.counts(visibleEntries: calculatableEntries, allEntries: transactions),
                        scopeText: "Activity · \(effectiveSource.label) · \(selectedDateFilter.rawValue)",
                        isPrivacyModeEnabled: privacyMode.isEnabled,
                        onShowTotals: { isPresentingCalculateResults = true }
                    )
                }
            }
            .sheet(isPresented: $isPresentingCalculateResults) {
                CalculateEntriesResultsView(
                    calculation: calculateSession.calculation(in: transactions),
                    isPrivacyModeEnabled: privacyMode.isEnabled
                )
            }
            .onChange(of: effectiveSource) {
                // ACTIVITY REGISTER IMPORT — selection never silently carries to a different
                // source account: switching sources always clears it and exits select mode.
                isSelectingTransactions = false
                selectedTransactionIDs = []
            }
            .navigationTitle("Activity")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    InfoButton(title: "About Activity", explanation: Self.infoExplanation)
                }
                // Only Manual Transactions can be added from here — a connected-account tab
                // (owned or shared) is a read-only reference list (see `ConnectedTransactionRow`'s
                // own doc comment), so adding a new entry from it would have nowhere correct to go.
                if effectiveSource == .owned(.manual) {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            isPresentingAdd = true
                        } label: {
                            Image(systemName: "plus.circle.fill")
                        }
                    }
                }
                // SPENDAI UI PLACEMENT CORRECTION — always present regardless of which Activity
                // tab is selected (unlike the conditional "+" above); artwork ABOVE the "SpendAI"
                // label via the one shared `SpendAILauncherControl` (never a per-screen
                // duplicate), noticeably larger than the prior bare 20pt glyph.
                //
                // SPENDAI LAUNCHER VISUAL CORRECTION — ROOT CAUSE of the unwanted circle Scott saw
                // on a physical device: this is not a background/circle/capsule this app ever
                // drew itself (`SpendAILauncherControl`/`AskSpendSmartGlyph` contain no such
                // modifier — confirmed by direct inspection of both). It is the OS automatically
                // applying its Liquid Glass effect to toolbar item content in the navigation bar
                // (confirmed via current SwiftUI documentation: "toolbar items will be given a
                // glass background effect"). `.sharedBackgroundVisibility(.hidden)` is Apple's
                // documented lever for opting a specific toolbar item out of that automatic glass
                // background — the correct fix at its actual source, not a cosmetic override.
                // Gated behind `#available(iOS 26.0, *)` since this modifier doesn't exist on the
                // app's iOS 17.0 deployment target; pre-26 runtimes had no Liquid Glass to begin
                // with, so the plain (ungated) `ToolbarItem` below is already circle-free there.
                // Both branches present the exact same `spendAILauncherContent` — one control,
                // never a second/duplicate launcher — only the glass-visibility modifier differs.
#if DEBUG
                    if #available(iOS 26.0, *) {
                        ToolbarItem(placement: .topBarTrailing) {
                            spendAILauncherContent
                        }
                        .sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .topBarTrailing) {
                            spendAILauncherContent
                        }
                    }
                
#endif
            }
            .sheet(isPresented: $isPresentingAdd) {
                AddExpenseView()
            }
#if DEBUG
            .sheet(isPresented: $isPresentingAskSpendSmart) {
                AskSpendSmartView(screenContext: .activity)
            }
#endif
            .sheet(isPresented: $isPresentingActivityDefaultPicker) {
                ActivityDefaultAccountView()
            }
            .sheet(isPresented: $isPresentingRegisterImportFlow) {
                RegisterImportFlowView(
                    sourceTransactions: selectedSourceTransactions,
                    alreadyImportedSourceIds: alreadyImportedSourceIds,
                    onSuccess: {
                        isSelectingTransactions = false
                        selectedTransactionIDs = []
                    }
                )
            }
            .alert(
                "Already Added",
                isPresented: Binding(
                    get: { transactionPendingDuplicateWarning != nil },
                    set: { isPresented in if !isPresented { transactionPendingDuplicateWarning = nil } }
                )
            ) {
                Button("OK") { transactionPendingDuplicateWarning = nil }
            } message: {
                Text("This transaction has already been added to a register.")
            }
            .confirmationDialog(
                transactionPendingDeletion.map { ManualTransactionDeletionService.confirmationCopy(for: $0).title } ?? "Delete?",
                isPresented: Binding(
                    get: { transactionPendingDeletion != nil },
                    set: { isPresented in if !isPresented { transactionPendingDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let transaction = transactionPendingDeletion {
                    Button(ManualTransactionDeletionService.confirmationCopy(for: transaction).destructiveActionTitle, role: .destructive) {
                        let succeeded = ManualTransactionDeletionService.delete(transaction, context: modelContext)
                        transactionPendingDeletion = nil
                        if !succeeded { isPresentingDeletionError = true }
                    }
                }
                Button("Cancel", role: .cancel) { transactionPendingDeletion = nil }
            } message: {
                if let transaction = transactionPendingDeletion {
                    Text(ManualTransactionDeletionService.confirmationCopy(for: transaction).message)
                }
            }
            .alert("Couldn't Delete", isPresented: $isPresentingDeletionError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("This transaction couldn't be safely deleted, so nothing was changed.")
            }
        }
        .preferredColorScheme(.dark)
        .task(id: sharedAccountKey) {
            await sharedActivityViewModel.load(connectedAccounts: sharedConnectedAccounts, manualAccounts: sharedManualAccounts)
        }
    }

    // MARK: - Owned activity (unchanged behavior)

    @ViewBuilder
    private var ownedActivityList: some View {
        if dailyGroups.isEmpty {
            ContentUnavailableView(
                "No Activity",
                systemImage: "list.bullet.rectangle",
                description: Text("Nothing was entered in this date range.")
            )
            .padding(.top, Theme.Spacing.xl)
        } else {
            VStack(spacing: Theme.Spacing.lg) {
                ForEach(dailyGroups, id: \.day) { group in
                    daySection(group)
                }
                activityTotalRow
            }
            .padding(.horizontal, Theme.Spacing.lg)
        }
    }

    /// The filtered-result totals, shown once at the very bottom of the currently displayed rows
    /// (after the final day group) — hidden entirely whenever `dailyGroups` is empty, since
    /// `ownedActivityList` already shows a clean `ContentUnavailableView` in that case and a
    /// $0.00 totals card would just add a redundant, misleading-looking line beneath it.
    ///
    /// Posted Transactions + Pending Transactions always reconciles exactly to Total — all three
    /// are computed from the SAME `filteredTransactions` array (Posted/Pending are a straight
    /// partition of it by `isPending`, Total is the unfiltered sum), never a second query, and
    /// never independently re-applies the Budget Settings pending-inclusion toggle — this is a
    /// display reconciliation of what's already on screen, not a budgeting-rule change.
    private var activityTotalRow: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            activityAmountRow(label: "Posted Transactions", amount: postedTransactionsTotal, emphasized: false)
            activityAmountRow(label: "Pending Transactions", amount: pendingTransactionsTotal, emphasized: false)
            Divider().overlay(Theme.cardStroke)
            activityAmountRow(label: "Total", amount: filteredTransactionsTotal, emphasized: true)
        }
        .padding(.top, Theme.Spacing.xs)
    }

    @ViewBuilder
    private func activityAmountRow(label: String, amount: Decimal, emphasized: Bool) -> some View {
        HStack {
            Text(label)
                .font(Theme.headlineFont)
                .foregroundStyle(emphasized ? Theme.textPrimary : Theme.textSecondary)
            Spacer()
            PrivacyAmountView(
                amount: amount,
                isPrivacyModeEnabled: privacyMode.isEnabled,
                font: Theme.headlineFont,
                color: emphasized ? Theme.textPrimary : Theme.textSecondary
            )
        }
    }

    // MARK: - Shared activity (same normal day-grouped presentation, separate data path)

    @ViewBuilder
    private var sharedActivityList: some View {
        if sharedActivityViewModel.isLoading && sharedEntries.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.top, Theme.Spacing.xl)
        } else if sharedDailyGroups.isEmpty {
            ContentUnavailableView(
                "No Activity",
                systemImage: "list.bullet.rectangle",
                description: Text("Nothing was entered in this date range.")
            )
            .padding(.top, Theme.Spacing.xl)
        } else {
            VStack(spacing: Theme.Spacing.lg) {
                ForEach(sharedDailyGroups) { group in
                    sharedDaySection(group)
                }
            }
            .padding(.horizontal, Theme.Spacing.lg)
        }
    }

    // MARK: - Source tabs (Manual Transactions, each owned connected account, each shared account)

    /// ACCOUNT PICKER (Part 1) — replaces the old horizontally-scrolling `FilterChip` row with a
    /// single compact `Menu`, directly under the Activity title. `pickerSources` (alphabetized by
    /// displayed name) drives the menu's contents; selecting an entry still just writes
    /// `selectedSource`, so `effectiveSource`/`filteredTransactions`/`dailyGroups` and every
    /// calculation downstream of them are completely unchanged.
    private var accountPickerSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.xs) {
                Text("Account")
                    .font(Theme.captionFont)
                    .foregroundStyle(Theme.textSecondary)
                Button {
                    isPresentingActivityDefaultPicker = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
            }
            Menu {
                ForEach(pickerSources) { source in
                    Button {
                        selectedSource = source
                    } label: {
                        if source == effectiveSource {
                            Label(source.label, systemImage: "checkmark")
                        } else {
                            Text(source.label)
                        }
                    }
                }
            } label: {
                HStack {
                    Text(effectiveSource.label)
                        .font(Theme.bodyFont)
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.horizontal, Theme.Spacing.md)
                .frame(minHeight: 44)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).fill(Theme.cardSurface))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(Theme.cardStroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, Theme.Spacing.lg)
    }

    /// ACTIVITY CALCULATE ENTRIES — every entry currently listed (the day groups the screen shows).
    private var calculatableEntries: [FinanceTransaction] { dailyGroups.flatMap(\.transactions) }

    @ViewBuilder
    private var calculateControlRow: some View {
        if isCalculatingEntries {
            CalculateControlsRow(
                counts: calculateSession.counts(visibleEntries: calculatableEntries, allEntries: transactions),
                scopeNote: "Totals cover only the entries you select here, not all account history.",
                onDone: { isCalculatingEntries = false; isPresentingCalculateResults = false; calculateSession = RegisterCalculateSession() },
                onSelectAllShown: { calculateSession.select(calculatableEntries) },
                onClearAll: { calculateSession.clearAll() }
            )
        } else {
            HStack {
                Button("Calculate Entries") {
                    calculateSession = RegisterCalculateSession()
                    isCalculatingEntries = true
                    isSelectingTransactions = false
                    selectedTransactionIDs = []
                }
                .font(Theme.bodyFont)
                .foregroundStyle(Theme.accent)
                Spacer()
            }
            .padding(.horizontal, Theme.Spacing.lg)
        }
    }

    /// ACTIVITY REGISTER IMPORT (Part 2) — Select/Cancel, connected accounts only.
    @ViewBuilder
    private var selectControlRow: some View {
        if isShowingSelectableConnectedSource {
            HStack {
                Button(isSelectingTransactions ? "Cancel" : "Select") {
                    isSelectingTransactions.toggle()
                    if !isSelectingTransactions {
                        selectedTransactionIDs = []
                    }
                }
                .font(Theme.bodyFont)
                .foregroundStyle(Theme.accent)
                Spacer()
            }
            .padding(.horizontal, Theme.Spacing.lg)
        }
    }

    /// ACTIVITY REGISTER IMPORT (Part 2/3) — the "N Selected / Add to..." action area, pinned
    /// above the bottom tab bar via `.safeAreaInset(edge: .bottom)` so it never covers it.
    private var selectedActionBar: some View {
        HStack {
            Text("\(selectedTransactionIDs.count) Selected")
                .font(Theme.bodyFont)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Button("Add to...") {
                isPresentingRegisterImportFlow = true
            }
            .font(Theme.bodyFont.weight(.semibold))
            .foregroundStyle(Theme.accent)
        }
        .padding(Theme.Spacing.md)
        .background(.ultraThinMaterial)
    }

    // MARK: - Filters

    private var filterSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Spacing.sm) {
                    ForEach(ActivityDateFilter.allCases) { filter in
                        FilterChip(title: filter.rawValue, isSelected: selectedDateFilter == filter) {
                            selectedDateFilter = filter
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.lg)
            }

            if selectedDateFilter == .custom {
                CardBackground {
                    VStack(spacing: Theme.Spacing.sm) {
                        DatePicker("From", selection: $customRangeStart, displayedComponents: .date)
                            .tint(Theme.accent)
                            .foregroundStyle(Theme.textPrimary)
                        DatePicker("To", selection: $customRangeEnd, displayedComponents: .date)
                            .tint(Theme.accent)
                            .foregroundStyle(Theme.textPrimary)
                    }
                }
                .padding(.horizontal, Theme.Spacing.lg)
            }
        }
    }

    // MARK: - Day section (owned)

    @ViewBuilder
    private func daySection(_ group: (day: Date, transactions: [FinanceTransaction], total: Decimal)) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack {
                Text(group.day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))
                    .font(Theme.headlineFont)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                PrivacyAmountView(
                    amount: group.total,
                    isPrivacyModeEnabled: privacyMode.isEnabled,
                    font: Theme.bodyFont,
                    color: Theme.textSecondary
                )
            }

            CardBackground {
                VStack(spacing: Theme.Spacing.md) {
                    ForEach(Array(group.transactions.enumerated()), id: \.element.id) { index, transaction in
                        HStack(spacing: 0) {
                            if isCalculatingEntries {
                                CalculateEntryCheckbox(isSelected: calculateSession.isSelected(transaction)) {
                                    calculateSession.toggle(transaction)
                                }
                            }
                            transactionRow(for: transaction)
                        }
                        if index < group.transactions.count - 1 {
                            Divider().overlay(Theme.cardStroke)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Day section (shared) — same layout as `daySection` above, entries instead of `FinanceTransaction`

    @ViewBuilder
    private func sharedDaySection(_ group: DailyTransactionTotals.GenericDayGroup<SharedActivityViewModel.Entry>) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack {
                Text(group.day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))
                    .font(Theme.headlineFont)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                PrivacyAmountView(
                    amount: group.total,
                    isPrivacyModeEnabled: privacyMode.isEnabled,
                    font: Theme.bodyFont,
                    color: Theme.textSecondary
                )
            }

            CardBackground {
                VStack(spacing: Theme.Spacing.md) {
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, entry in
                        SharedActivityTransactionRow(entry: entry, isPrivacyModeEnabled: privacyMode.isEnabled)
                        if index < group.items.count - 1 {
                            Divider().overlay(Theme.cardStroke)
                        }
                    }
                }
            }
        }
    }

    /// Connected (Plaid) transactions render via the minimal, read-only `ConnectedTransactionRow`
    /// — no context menu, no options menu, no editing surface of any kind, matching "connected
    /// activity is a simple reference list." Manual transactions keep their exact prior
    /// presentation and behavior (full `TransactionRow`, delete context menu/options menu).
    @ViewBuilder
    private func transactionRow(for transaction: FinanceTransaction) -> some View {
        if transaction.source == .plaid {
            let isAlreadyImported = alreadyImportedSourceIds.contains(transaction.id)
            if isSelectingTransactions {
                Button {
                    if isAlreadyImported {
                        transactionPendingDuplicateWarning = transaction
                    } else if selectedTransactionIDs.contains(transaction.id) {
                        selectedTransactionIDs.remove(transaction.id)
                    } else {
                        selectedTransactionIDs.insert(transaction.id)
                    }
                } label: {
                    HStack(spacing: Theme.Spacing.sm) {
                        Image(systemName: selectedTransactionIDs.contains(transaction.id) ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20))
                            .foregroundStyle(selectedTransactionIDs.contains(transaction.id) ? Theme.accent : Theme.textTertiary)
                        ConnectedTransactionRow(transaction: transaction, isPrivacyModeEnabled: privacyMode.isEnabled)
                    }
                    .opacity(isAlreadyImported ? 0.5 : 1)
                }
                .buttonStyle(.plain)
                .accessibilityHint(isAlreadyImported ? "Already added to a register" : "")
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ConnectedTransactionRow(transaction: transaction, isPrivacyModeEnabled: privacyMode.isEnabled)
                    if isAlreadyImported {
                        Text("\u{2713} In Register")
                            .font(Theme.captionFont)
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
        } else {
            HStack(spacing: 0) {
                TransactionRow(transaction: transaction, isPrivacyModeEnabled: privacyMode.isEnabled, showsTypeBadge: true, connectedAccountLabel: connectedAccountLabel(for: transaction))
                    .contextMenu {
                        if ManualTransactionDeletionService.eligibility(for: transaction) == .eligible {
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                transactionPendingDeletion = transaction
                            }
                        }
                    }
                if ManualTransactionDeletionService.eligibility(for: transaction) == .eligible {
                    transactionOptionsMenu(for: transaction)
                }
            }
        }
    }

    private func transactionOptionsMenu(for transaction: FinanceTransaction) -> some View {
        Menu {
            Button("Delete", systemImage: "trash", role: .destructive) {
                transactionPendingDeletion = transaction
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Transaction Options")
    }
}

/// A shared-account transaction row styled identically to `ConnectedTransactionRow` (same fonts,
/// pending badge, "-" prefix, privacy-mode support) — Part B's "same normal account-selection UI"
/// requirement extends to row styling, not just the tab bar. No context menu/options menu, same as
/// `ConnectedTransactionRow` — shared activity is read-only reference data.
/// Not `private` — reused by `WeeklyBudgetView`'s Secondary daily breakdown for the exact same
/// row presentation, rather than a second copy of this markup.
struct SharedActivityTransactionRow: View {
    let entry: SharedActivityViewModel.Entry
    var isPrivacyModeEnabled: Bool = false

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.description)
                        .font(Theme.bodyFont)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                    if entry.isPending {
                        Text("Pending")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.statusWarning)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Theme.statusWarning.opacity(0.15)))
                    }
                }
                if let date = entry.date {
                    Text(date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                        .font(Theme.captionFont)
                        .foregroundStyle(Theme.textTertiary)
                }
            }

            Spacer(minLength: Theme.Spacing.sm)

            PrivacyAmountView(
                amount: entry.amount,
                isPrivacyModeEnabled: isPrivacyModeEnabled,
                font: Theme.bodyFont,
                color: Theme.textPrimary,
                prefix: "-"
            )
        }
    }
}

#Preview {
    ExpenseListView()
        .modelContainer(SampleData.previewContainer)
        .environment(PrivacyModeManager())
        .environment(PlaidConnectionManager())
        .environment(AccountRelatedOptionsViewModel())
}

#Preview("Empty") {
    ExpenseListView()
        .modelContainer(SampleData.emptyPreviewContainer())
        .environment(PrivacyModeManager())
        .environment(PlaidConnectionManager())
        .environment(AccountRelatedOptionsViewModel())
}

/// Values the Activity screen needs many times in ONE redraw, computed once per redraw instead of once per use.
///
/// `filteredTransactions` alone was read about ten times per redraw, and each read re-derived the selected source
/// (which scans the whole history for the account tabs) and then filtered the whole history again. `reset()` is
/// called at the very start of `ExpenseListView.body`, so a value is only ever reused within the redraw that computed
/// it — never across redraws and never across data changes. Nothing here is observed. Main thread only, like `body`.
@MainActor
fileprivate final class ActivityPassCache {
    private var ownedTabsValue: [ActivityTab]?
    private var effectiveSourceValue: ActivitySource?
    private var selectedIntervalValue: DateInterval?
    private var filteredValue: [FinanceTransaction]?
    private var dailyGroupsValue: [(day: Date, transactions: [FinanceTransaction], total: Decimal)]?
    private var alreadyImportedValue: Set<UUID>?

    func reset() {
        ownedTabsValue = nil
        effectiveSourceValue = nil
        selectedIntervalValue = nil
        filteredValue = nil
        dailyGroupsValue = nil
        alreadyImportedValue = nil
    }

    func ownedTabs(_ compute: () -> [ActivityTab]) -> [ActivityTab] {
        if let value = ownedTabsValue { return value }
        let value = compute()
        ownedTabsValue = value
        return value
    }

    func effectiveSource(_ compute: () -> ActivitySource) -> ActivitySource {
        if let value = effectiveSourceValue { return value }
        let value = compute()
        effectiveSourceValue = value
        return value
    }

    func selectedInterval(_ compute: () -> DateInterval) -> DateInterval {
        if let value = selectedIntervalValue { return value }
        let value = compute()
        selectedIntervalValue = value
        return value
    }

    func filteredTransactions(_ compute: () -> [FinanceTransaction]) -> [FinanceTransaction] {
        if let value = filteredValue { return value }
        let value = compute()
        filteredValue = value
        return value
    }

    func dailyGroups(
        _ compute: () -> [(day: Date, transactions: [FinanceTransaction], total: Decimal)]
    ) -> [(day: Date, transactions: [FinanceTransaction], total: Decimal)] {
        if let value = dailyGroupsValue { return value }
        let value = compute()
        dailyGroupsValue = value
        return value
    }

    func alreadyImportedSourceIds(_ compute: () -> Set<UUID>) -> Set<UUID> {
        if let value = alreadyImportedValue { return value }
        let value = compute()
        alreadyImportedValue = value
        return value
    }
}
