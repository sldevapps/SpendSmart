import XCTest
import SwiftUI
import SwiftData
import UIKit
@testable import FinanceTrack

/// RESPONSIVE UI AUDIT HARNESS — opt-in screenshot renderer, NOT a pass/fail test.
///
/// Renders the app's real SwiftUI screens, with an in-memory SwiftData store and offline stubs
/// (never the real backend, never a real account), into PNG files at THE NATIVE LOGICAL SIZE OF
/// WHICHEVER SIMULATOR THE TEST RUNS ON, so layout can be inspected at 375x667 (iPhone SE class)
/// through Pro Max by running it once per simulator. It does nothing unless an output folder is
/// supplied, so it is inert in a normal test run:
///
///   TEST_RUNNER_RESPONSIVE_AUDIT_OUT=/some/folder \
///   TEST_RUNNER_RESPONSIVE_AUDIT_TYPES=default,xxxl,ax3 \   (optional; default = "default")
///   xcodebuild test -only-testing:FinanceTrackTests/ResponsiveLayoutAuditTests ...
///
/// Layout decisions in the app must never depend on device model — this harness varies only the
/// real screen size and the Dynamic Type category, the same inputs real devices vary.
@MainActor
final class ResponsiveLayoutAuditTests: XCTestCase {

    // MARK: - Opt-in plumbing

    private func outputDirectory() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["RESPONSIVE_AUDIT_OUT"], !path.isEmpty else {
            throw XCTSkip("Opt-in only: set TEST_RUNNER_RESPONSIVE_AUDIT_OUT to render audit screenshots.")
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func requestedTypeSizes() -> [(label: String, category: UIContentSizeCategory)] {
        let raw = ProcessInfo.processInfo.environment["RESPONSIVE_AUDIT_TYPES"] ?? "default"
        return raw.split(separator: ",").compactMap { token in
            switch token.trimmingCharacters(in: .whitespaces) {
            case "default": return ("default", .large)
            case "xxxl": return ("xxxL", .extraExtraExtraLarge)
            case "ax3": return ("AX3", .accessibilityExtraLarge)
            default: return nil
            }
        }
    }

    // MARK: - Offline stub (no network, ever)

    private struct HarnessOffline: Error {}

    private struct OfflineHouseholdSharing: HouseholdSharingService {
        func initializeHousehold() async throws -> HouseholdStateResponse { throw HarnessOffline() }
        /// A Primary with no household members/shares — the state a normal single-user Scott is in. It is what
        /// flips the Dashboard's `accountRelatedOptionsLoaded` gate, which in turn is what makes the This Week,
        /// Monthly Outlook and Week-by-Week sections render at all.
        func getAccountRelatedOptions() async throws -> AccountRelatedOptionsResponse {
            AccountRelatedOptionsResponse(
                householdId: UUID(), role: .primary, status: .active,
                secondaryMember: nil, pendingInvitation: nil,
                sharingPermissions: [], connectedAccounts: [], manualAccounts: []
            )
        }
        func manageInvitation(_ request: InvitationActionRequest) async throws -> InvitationActionResponse { throw HarnessOffline() }
        func updateSharingPermission(_ request: SharingPermissionUpdateRequest) async throws -> SharingPermissionUpdateResponse { throw HarnessOffline() }
        func previewInvitation(token: String) async throws -> InvitationPreviewResponse { throw HarnessOffline() }
        func acceptInvitation(token: String) async throws -> AcceptInvitationResponse { throw HarnessOffline() }
        func checkMyPendingInvitation() async throws -> MyPendingInvitationResponse { throw HarnessOffline() }
        func acceptInvitation(invitationId: UUID) async throws -> AcceptInvitationResponse { throw HarnessOffline() }
        func declineInvitation(invitationId: UUID) async throws -> DeclineInvitationResponse { throw HarnessOffline() }
        func getSharedConnectedAccountTransactions(plaidAccountId: UUID) async throws -> SharedConnectedAccountTransactionsResponse { throw HarnessOffline() }
        func getSharedManualAccountData(manualAccountId: UUID) async throws -> SharedManualAccountDataResponse { throw HarnessOffline() }
        func getSharedMonthlyPlan(ownerUserId: UUID) async throws -> SharedMonthlyPlanResponse { throw HarnessOffline() }
        func upsertSavingsSummary(_ request: UpsertSavingsSummaryRequest) async throws -> UpsertSavingsSummaryResponse { throw HarnessOffline() }
        func getMonthlySavingsSummary(ownerUserId: UUID) async throws -> SharedMonthlySavingsSummaryResponse { throw HarnessOffline() }
        func upsertSavedViaTransferSummary(_ request: UpsertSavedViaTransferSummaryRequest) async throws -> UpsertSavedViaTransferSummaryResponse { throw HarnessOffline() }
        func getSavedViaTransferSummary(ownerUserId: UUID) async throws -> SharedSavedViaTransferSummaryResponse { throw HarnessOffline() }
        func upsertDashboardSummary(_ request: UpsertDashboardSummaryRequest) async throws -> UpsertDashboardSummaryResponse { throw HarnessOffline() }
        func getDashboardSummary(ownerUserId: UUID) async throws -> SharedDashboardSummaryResponse { throw HarnessOffline() }
        func getMyManualAccounts() async throws -> MyManualAccountsResponse { throw HarnessOffline() }
    }

    /// A Secondary whose Primary shares exactly what Production reports for Scott's household:
    /// Monthly Plan + Saved (transfers) always, Monthly Savings per `monthlySavingsShared`.
    private struct OfflineSecondaryHouseholdSharing: HouseholdSharingService {
        let monthlySavingsShared: Bool
        let primaryUserId = UUID()
        func initializeHousehold() async throws -> HouseholdStateResponse { throw HarnessOffline() }
        func getAccountRelatedOptions() async throws -> AccountRelatedOptionsResponse {
            AccountRelatedOptionsResponse(
                householdId: UUID(), role: .secondary, status: .active,
                secondaryMember: nil, pendingInvitation: nil,
                sharingPermissions: [], connectedAccounts: [], manualAccounts: [],
                primaryUserId: primaryUserId,
                primaryMonthlyPlanShared: true,
                primaryMonthlySavingsShared: monthlySavingsShared,
                primarySavedViaTransferShared: true
            )
        }
        func manageInvitation(_ request: InvitationActionRequest) async throws -> InvitationActionResponse { throw HarnessOffline() }
        func updateSharingPermission(_ request: SharingPermissionUpdateRequest) async throws -> SharingPermissionUpdateResponse { throw HarnessOffline() }
        func previewInvitation(token: String) async throws -> InvitationPreviewResponse { throw HarnessOffline() }
        func acceptInvitation(token: String) async throws -> AcceptInvitationResponse { throw HarnessOffline() }
        func checkMyPendingInvitation() async throws -> MyPendingInvitationResponse { throw HarnessOffline() }
        func acceptInvitation(invitationId: UUID) async throws -> AcceptInvitationResponse { throw HarnessOffline() }
        func declineInvitation(invitationId: UUID) async throws -> DeclineInvitationResponse { throw HarnessOffline() }
        func getSharedConnectedAccountTransactions(plaidAccountId: UUID) async throws -> SharedConnectedAccountTransactionsResponse { throw HarnessOffline() }
        func getSharedManualAccountData(manualAccountId: UUID) async throws -> SharedManualAccountDataResponse { throw HarnessOffline() }
        func getSharedMonthlyPlan(ownerUserId: UUID) async throws -> SharedMonthlyPlanResponse { throw HarnessOffline() }
        func upsertSavingsSummary(_ request: UpsertSavingsSummaryRequest) async throws -> UpsertSavingsSummaryResponse { throw HarnessOffline() }
        func getMonthlySavingsSummary(ownerUserId: UUID) async throws -> SharedMonthlySavingsSummaryResponse { throw HarnessOffline() }
        func upsertSavedViaTransferSummary(_ request: UpsertSavedViaTransferSummaryRequest) async throws -> UpsertSavedViaTransferSummaryResponse { throw HarnessOffline() }
        func getSavedViaTransferSummary(ownerUserId: UUID) async throws -> SharedSavedViaTransferSummaryResponse { throw HarnessOffline() }
        func upsertDashboardSummary(_ request: UpsertDashboardSummaryRequest) async throws -> UpsertDashboardSummaryResponse { throw HarnessOffline() }
        func getDashboardSummary(ownerUserId: UUID) async throws -> SharedDashboardSummaryResponse { throw HarnessOffline() }
        func getMyManualAccounts() async throws -> MyManualAccountsResponse { throw HarnessOffline() }
    }

    // MARK: - Seeded in-memory world (deliberately includes long names and large amounts)

    @MainActor
    private struct World {
        let container: ModelContainer
        let privacy = PrivacyModeManager()
        let biometric = BiometricAuthManager()
        let plaid: PlaidConnectionManager
        let autoBackup = AutoBackupManager()
        let cloudBackup = CloudBackupManager()
        let manualSync = ManualDataCloudSyncManager()
        let planSync = MonthlyPlanCloudSyncManager()
        var related = AccountRelatedOptionsViewModel(backend: OfflineHouseholdSharing())
        let pending = PendingInvitationPopupViewModel(backend: OfflineHouseholdSharing())
        let auth = AuthenticationService()
        let primaryAccount: Account
        let creditAccount: Account
    }

    /// Worlds are retained for the whole test process: tearing a ModelContainer/manager down while a
    /// just-hidden hosting window may still reference it can crash the runner when many renders
    /// share one process (seen once, not reproducible in isolation).
    private static var retainedWorlds: [Any] = []

    private func makeWorld(related: AccountRelatedOptionsViewModel? = nil, hiddenQuickStats: [String] = [], extraTransactions: Int = 0) throws -> World {
        let schema = Schema([
            Account.self, FinanceTransaction.self, BudgetSettings.self, Category.self,
            IncomeSource.self, RecurringExpense.self, MonthlyPlanSettings.self,
            PendingCloudDeletion.self, SavingsEntry.self, FavoritesSettings.self,
            QuickStatsSettings.self, OnboardingSettings.self, ScheduledTransfer.self,
        ])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        let ctx = container.mainContext

        let groceries = Category(name: "Groceries", iconName: "cart.fill", colorName: "green", isDefault: true)
        let dining = Category(name: "Food", iconName: "fork.knife", colorName: "orange", isDefault: true)
        let gas = Category(name: "Gas", iconName: "fuelpump.fill", colorName: "yellow", isDefault: true)
        [groceries, dining, gas].forEach { ctx.insert($0) }

        let checking = Account(name: "Everyday Checking", type: .checking, currentBalance: 4231.55, institutionName: "Chase")
        let longSavings = Account(name: "Wells Fargo Way2Save Premier Savings", type: .savings, currentBalance: 123456.78, institutionName: "Wells Fargo")
        let amex = Account(name: "Amex Gold", type: .creditCard, currentBalance: 812.40, institutionName: "American Express", creditLimit: 8000, colorHex: "#C7A15A")
        [checking, longSavings, amex].forEach { ctx.insert($0) }

        let settings = BudgetSettings(weeklySpendingLimit: 1350, monthlyGoal: 1400)
        ctx.insert(settings)
        let plan = MonthlyPlanSettings(monthlySavingsGoal: 500, bufferAmount: 100, account: checking)
        ctx.insert(plan)
        ctx.insert(IncomeSource(name: "Paycheck", amount: 2100, frequency: .biweekly, timing: .customDate))
        ctx.insert(RecurringExpense(name: "Rent", amount: 1800, frequency: .monthly, timing: .beginningMonth, isEssential: true))
        ctx.insert(RecurringExpense(name: "Streaming Subscriptions", amount: 45, frequency: .monthly, timing: .beginningMonth, isEssential: false))
        ctx.insert(FavoritesSettings(orderedDestinationIDs: FavoriteDestinationID.allCases.prefix(6).map(\.rawValue)))

        let now = Date()
        func daysAgo(_ n: Int) -> Date { Calendar.current.date(byAdding: .day, value: -n, to: now) ?? now }
        let entries: [FinanceTransaction] = [
            FinanceTransaction(amount: 42.18, date: daysAgo(0), type: .expense, note: "Trader Joe's Market #1234 San Francisco California", account: nil, category: groceries),
            FinanceTransaction(amount: 12345.67, date: daysAgo(0), type: .expense, note: "Costco Wholesale Mountain View", account: nil, category: groceries),
            FinanceTransaction(amount: 18.50, date: daysAgo(1), type: .expense, note: "Sweetgreen", isPending: true, account: nil, category: dining),
            FinanceTransaction(amount: 64.00, date: daysAgo(1), type: .expense, note: "Shell", account: nil, category: gas),
            FinanceTransaction(amount: 15.00, date: daysAgo(2), type: .refund, note: "Nike.com Refund", account: nil, category: dining),
            FinanceTransaction(amount: 9.75, date: daysAgo(3), type: .expense, note: "Blue Bottle Coffee", account: checking, category: dining),
            FinanceTransaction(amount: 56.32, date: daysAgo(4), type: .expense, note: "Whole Foods", account: checking, category: groceries),
            FinanceTransaction(amount: 1500, date: daysAgo(5), type: .income, note: "Paycheck Deposit", account: checking, category: groceries),
        ]
        entries.forEach { ctx.insert($0) }
        // DIAGNOSTIC — a realistic connected-account history, spread over the last ~75 days.
        for i in 0..<extraTransactions {
            ctx.insert(FinanceTransaction(
                amount: Decimal(5 + (i * 37) % 195), date: daysAgo(i % 75), type: i % 17 == 0 ? .income : .expense, source: .plaid,
                isPending: i % 29 == 0, merchantName: "Merchant \(i % 40)", plaidAccountId: i % 2 == 0 ? "acc-chk" : "acc-amex",
                category: [groceries, dining, gas][i % 3]
            ))
        }
        try ctx.save()

        let defaults = UserDefaults(suiteName: "responsive.audit.\(UUID().uuidString)")!
        let plaid = PlaidConnectionManager(defaults: defaults)
        plaid.addOrUpdate(connectionId: "conn-chase", institutionId: "ins_1", institutionName: "Chase")
        plaid.updateCachedBalances(connectionId: "conn-chase", balances: [
            PlaidAccountBalance(accountId: "acc-chk", name: "Total Checking", officialName: nil, mask: "1234", type: "depository", subtype: "checking", currentBalance: 123456.78, availableBalance: 120000.10, creditLimit: nil, isoCurrencyCode: "USD", unofficialCurrencyCode: nil),
            PlaidAccountBalance(accountId: "acc-sav", name: "Premier Savings", officialName: nil, mask: "9876", type: "depository", subtype: "savings", currentBalance: 8765.43, availableBalance: 8765.43, creditLimit: nil, isoCurrencyCode: "USD", unofficialCurrencyCode: nil),
        ])
        plaid.addOrUpdate(connectionId: "conn-amex", institutionId: "ins_2", institutionName: "American Express")
        plaid.updateCachedBalances(connectionId: "conn-amex", balances: [
            PlaidAccountBalance(accountId: "acc-amex", name: "Platinum Card", officialName: nil, mask: "1005", type: "credit", subtype: "credit card", currentBalance: 2345.67, availableBalance: 7654.33, creditLimit: 10000, isoCurrencyCode: "USD", unofficialCurrencyCode: nil),
        ])

        if !hiddenQuickStats.isEmpty {
            ctx.insert(QuickStatsSettings(hiddenRawIDs: hiddenQuickStats))
            try ctx.save()
        }
        var world = World(container: container, plaid: plaid, primaryAccount: checking, creditAccount: amex)
        if let related { world.related = related }
        let finalWorld = world
        Self.retainedWorlds.append(finalWorld)
        // Loads the (offline, in-memory) role/sharing state on the main actor; the capture run loop lets it land.
        Task { @MainActor in await finalWorld.related.refresh() }
        return finalWorld
    }

    private func wrapped<V: View>(_ view: V, in world: World) -> AnyView {
        AnyView(
            view
                .modelContainer(world.container)
                .environment(world.privacy)
                .environment(world.biometric)
                .environment(world.plaid)
                .environment(world.autoBackup)
                .environment(world.cloudBackup)
                .environment(world.manualSync)
                .environment(world.planSync)
                .environment(world.related)
                .environment(world.pending)
                .environment(world.auth)
                .preferredColorScheme(.dark)
        )
    }

    // MARK: - Rendering

    /// `tallHeight` renders the same view in a window taller than the screen so a ScrollView's
    /// whole content is visible in one image (the viewport-sized render shows only the first
    /// screenful). A tall render has no real tab bar/keyboard; it exists only to see all content.
    private func capture(_ name: String, content: AnyView, wait: TimeInterval = 1.6, tallHeight: CGFloat? = nil) throws {
        let dir = try outputDirectory()
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(true) }

        for (label, category) in requestedTypeSizes() {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
            window.frame = UIScreen.main.bounds
            if let tallHeight { window.frame.size.height = tallHeight }
            window.windowLevel = .alert + 1
            let host = UIHostingController(rootView: content)
            host.traitOverrides.preferredContentSizeCategory = category
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(wait))
            window.layoutIfNeeded()

            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let size = window.bounds.size
            let screen = UIScreen.main.bounds.size
            let tag = tallHeight == nil ? "" : "_tall"
            let file = dir.appendingPathComponent("\(Int(screen.width))x\(Int(screen.height))_\(label)_\(name)\(tag).png")
            _ = size
            try XCTUnwrap(image.pngData()).write(to: file)

            window.isHidden = true
            window.rootViewController = nil
        }
    }

    // MARK: - The five root tabs, inside the same TabView the app uses (real tab bar included)

    private struct TabShell: View {
        let selected: Int
        var body: some View {
            TabView(selection: .constant(selected)) {
                DashboardView().tabItem { TabBarIconRenderer.label("Dashboard", assetName: "NavDashboard") }.tag(0)
                WeeklyBudgetView().tabItem { TabBarIconRenderer.label("Weekly", assetName: "NavWeekly") }.tag(1)
                ExpenseListView().tabItem { TabBarIconRenderer.label("Activity", assetName: "NavActivity") }.tag(2)
                AccountListView().tabItem { TabBarIconRenderer.label("Account Registers", assetName: "AccountsArtwork") }.tag(3)
                SettingsView().tabItem { TabBarIconRenderer.label("Settings", assetName: "NavSettings") }.tag(4)
            }
            .tint(Theme.accent)
        }
    }

    // MARK: - Secondary Quick Stats (Production flags: Monthly Plan + Saved shared)

    private func secondaryDashboard(monthlySavingsShared: Bool, hidden: [String]) throws -> AnyView {
        let related = AccountRelatedOptionsViewModel(backend: OfflineSecondaryHouseholdSharing(monthlySavingsShared: monthlySavingsShared))
        let world = try makeWorld(related: related, hiddenQuickStats: hidden)
        return wrapped(DashboardView(), in: world)
    }
    func testSecondaryQuickStatsFlagOnPickerDefault() throws {
        try capture("SecondaryQS_flagOn_pickerDefault", content: try secondaryDashboard(monthlySavingsShared: true, hidden: []), tallHeight: 1500)
    }
    func testSecondaryQuickStatsFlagOnSavedThisMonthHiddenInPicker() throws {
        try capture("SecondaryQS_flagOn_savedThisMonthHidden", content: try secondaryDashboard(monthlySavingsShared: true, hidden: ["savedThisMonth"]), tallHeight: 1500)
    }
    func testSecondaryQuickStatsFlagOff() throws {
        try capture("SecondaryQS_flagOff", content: try secondaryDashboard(monthlySavingsShared: false, hidden: []), tallHeight: 1500)
    }

    func testTab0Dashboard() throws { try capture("tab0_Dashboard", content: wrapped(TabShell(selected: 0), in: try makeWorld())) }
    func testTab1Weekly() throws { try capture("tab1_Weekly", content: wrapped(TabShell(selected: 1), in: try makeWorld())) }
    func testTab2Activity() throws { try capture("tab2_Activity", content: wrapped(TabShell(selected: 2), in: try makeWorld())) }
    func testTab3AccountRegisters() throws { try capture("tab3_AccountRegisters", content: wrapped(TabShell(selected: 3), in: try makeWorld())) }
    func testTab4Settings() throws { try capture("tab4_Settings", content: wrapped(TabShell(selected: 4), in: try makeWorld())) }

    // MARK: - Full-height renders of the scrollable roots (all content, no tab bar)

    func testTallDashboard() throws { try capture("Dashboard", content: wrapped(DashboardView(), in: try makeWorld()), tallHeight: 2600) }
    func testTallWeekly() throws { try capture("Weekly", content: wrapped(WeeklyBudgetView(), in: try makeWorld()), tallHeight: 2200) }
    func testTallActivity() throws { try capture("Activity", content: wrapped(ExpenseListView(), in: try makeWorld()), tallHeight: 2200) }
    func testTallAccountRegisters() throws { try capture("AccountRegisters", content: wrapped(AccountListView(), in: try makeWorld()), tallHeight: 1800) }
    func testTallSettings() throws { try capture("Settings", content: wrapped(SettingsView(), in: try makeWorld()), tallHeight: 3000) }

    // MARK: - Forms and sheets (rendered standalone, as a sheet would present them)

    func testAddExpense() throws { try capture("sheet_AddExpense", content: wrapped(AddExpenseView(), in: try makeWorld())) }
    func testAddAccount() throws { try capture("sheet_AddAccount", content: wrapped(AddAccountView(), in: try makeWorld())) }
    func testAccountSettings() throws { try capture("sheet_AccountSettings", content: wrapped(AccountSettingsView(), in: try makeWorld())) }
    func testCalculateTransactions() throws { try capture("sheet_CalculateTransactions", content: wrapped(CalculateTransactionsView(), in: try makeWorld())) }
    func testSpendAI() throws { try capture("sheet_SpendAI", content: wrapped(AskSpendSmartView(screenContext: .dashboard), in: try makeWorld())) }

    func testManualAccountRegister() throws {
        let world = try makeWorld()
        try capture("sheet_ManualAccountRegister", content: wrapped(ManualAccountDetailView(account: world.primaryAccount), in: world))
    }

    // MARK: - Batch 2: more forms, Settings sub-screens, Monthly Plan, auth, onboarding

    func testPayBills() throws { let w = try makeWorld(); try capture("sheet_PayBills", content: wrapped(PayBillsView(account: w.primaryAccount), in: w)) }
    func testBalanceAdjustment() throws { let w = try makeWorld(); try capture("sheet_BalanceAdjustment", content: wrapped(BalanceAdjustmentView(account: w.primaryAccount), in: w)) }
    func testCreditCardDetail() throws { let w = try makeWorld(); try capture("sheet_CreditCardDetail", content: wrapped(CreditCardDetailView(account: w.creditAccount), in: w)) }
    func testMonthlyPlan() throws { try capture("sheet_MonthlyPlan", content: wrapped(MonthlyPlanView(), in: try makeWorld())) }
    func testTallMonthlyPlan() throws { try capture("MonthlyPlan", content: wrapped(MonthlyPlanView(), in: try makeWorld()), tallHeight: 3000) }
    func testConnectedAccounts() throws { try capture("sheet_ConnectedAccounts", content: wrapped(ConnectedAccountsView(), in: try makeWorld())) }
    func testDataBackup() throws { try capture("sheet_DataBackup", content: wrapped(DataBackupView(), in: try makeWorld())) }
    func testProfile() throws { try capture("sheet_Profile", content: wrapped(AccountView(), in: try makeWorld())) }
    func testCategoryManagement() throws { try capture("sheet_Categories", content: wrapped(CategoryManagementView(), in: try makeWorld())) }
    func testFavoritesConfiguration() throws { try capture("sheet_FavoritesConfig", content: wrapped(FavoritesConfigurationView(), in: try makeWorld())) }
    func testQuickStatsConfiguration() throws { try capture("sheet_QuickStatsConfig", content: wrapped(QuickStatsConfigurationView(), in: try makeWorld())) }
    func testUsersGuide() throws { try capture("sheet_UsersGuide", content: wrapped(UsersGuideView(), in: try makeWorld())) }
    func testScheduledTransfers() throws { try capture("sheet_ScheduledTransfers", content: wrapped(ScheduledTransfersView(), in: try makeWorld())) }
    func testExcludeTransactions() throws { try capture("sheet_ExcludeTransactions", content: wrapped(ExcludeTransactionsView(), in: try makeWorld())) }
    func testWeeklyLimitEdit() throws { try capture("sheet_WeeklyLimitEdit", content: wrapped(WeeklyLimitEditView(limit: 350), in: try makeWorld())) }
    func testAddIncomeSource() throws { try capture("sheet_AddIncomeSource", content: wrapped(AddEditIncomeSourceView(), in: try makeWorld())) }
    func testAddRecurringExpense() throws { try capture("sheet_AddRecurringExpense", content: wrapped(AddEditRecurringExpenseView(), in: try makeWorld())) }
    func testAddCategory() throws { try capture("sheet_AddCategory", content: wrapped(AddEditCategoryView(), in: try makeWorld())) }
    func testCalculator() throws { try capture("sheet_Calculator", content: wrapped(CalculatorView(), in: try makeWorld())) }

    func testAuthSignIn() throws { try capture("auth_SignIn", content: wrapped(SignInView(onBack: {}, onForgotPassword: {}, onCreateAccount: {}), in: try makeWorld())) }
    func testAuthCreateAccount() throws { try capture("auth_CreateAccount", content: wrapped(CreateAccountView(onBack: {}, onAccountCreated: { _, _ in }), in: try makeWorld())) }
    func testAuthForgotPassword() throws { try capture("auth_ForgotPassword", content: wrapped(ForgotPasswordView(onBack: {}), in: try makeWorld())) }
    func testAuthVerifyEmail() throws { try capture("auth_VerifyEmail", content: wrapped(VerifyEmailView(email: "someone@example.com", password: "unused", onBackToSignIn: {}), in: try makeWorld())) }
    func testOnboardingPathSelection() throws { try capture("onboarding_PathSelection", content: wrapped(OnboardingPathSelectionView(onSelect: { _ in }), in: try makeWorld())) }
    func testAppLock() throws { try capture("applock", content: wrapped(AppLockView(), in: try makeWorld())) }

    // MARK: - DIAGNOSTIC: Dashboard cost as the transaction history grows (not a pass/fail test)

    func testDiagnosticDashboardCostByTransactionCount() async throws {
        _ = try outputDirectory()   // opt-in only
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(true) }
        func ms(_ since: CFTimeInterval) -> Double { (CACurrentMediaTime() - since) * 1000 }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        var lines = ["", "DASHBOARD PERF | transactions | mount ms | redraw(toggle) median ms | redraw(reassign) median ms | syncAll ms | full fetch ms"]
        for n in [0, 500, 1500, 3000] {
            let world = try makeWorld(extraTransactions: n)
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
            window.frame = UIScreen.main.bounds
            window.windowLevel = .alert + 1
            let host = UIHostingController(rootView: wrapped(DashboardView(), in: world))
            window.rootViewController = host
            window.makeKeyAndVisible()

            let mountStart = CACurrentMediaTime()
            window.layoutIfNeeded()
            let mount = ms(mountStart)
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))   // let the launch tasks (offline) settle
            window.layoutIfNeeded()

            var toggle: [Double] = [], reassign: [Double] = []
            for _ in 0..<7 {
                var t = CACurrentMediaTime()
                world.privacy.toggle()
                CATransaction.flush(); window.layoutIfNeeded(); host.view.layoutIfNeeded()
                toggle.append(ms(t))
                t = CACurrentMediaTime()
                host.rootView = wrapped(DashboardView(), in: world)
                CATransaction.flush(); window.layoutIfNeeded(); host.view.layoutIfNeeded()
                reassign.append(ms(t))
            }

            let context = world.container.mainContext
            var t = CACurrentMediaTime()
            await SavingsSummarySyncService.syncAll(context: context, connections: [], backend: OfflineHouseholdSharing())
            let syncAll = ms(t)
            t = CACurrentMediaTime()
            _ = try context.fetch(FetchDescriptor<FinanceTransaction>())
            let fetch = ms(t)

            lines.append(String(format: "DASHBOARD PERF | %5d | %7.0f | %7.0f | %7.0f | %7.0f | %6.0f", n, mount, median(toggle), median(reassign), syncAll, fetch))
            window.isHidden = true
            window.rootViewController = nil
        }
        lines.forEach { print($0) }
    }

    // MARK: - Calculate Entries screenshots (opt-in, like everything in this harness)

    /// Same renderer as `capture`, plus an optional forced system appearance (to prove the register stays dark).
    private func captureCE(_ name: String, content: AnyView, style: UIUserInterfaceStyle = .unspecified, sheetOnTop: Bool = false) throws {
        let dir = try outputDirectory()
        UIView.setAnimationsEnabled(false)
        defer { UIView.setAnimationsEnabled(true) }
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        window.frame = UIScreen.main.bounds
        window.windowLevel = .alert + 1
        let host = UIHostingController(rootView: content)
        host.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(1.8))
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let screen = UIScreen.main.bounds.size
        let styleTag = style == .light ? "light" : (style == .dark ? "dark" : "system")
        try XCTUnwrap(image.pngData()).write(to: dir.appendingPathComponent("\(Int(screen.width))x\(Int(screen.height))_\(styleTag)_\(name).png"))
        window.isHidden = true
        window.rootViewController = nil
    }

    /// A realistic register: this month's Mid-Month bills (a linked bill and a tagged one), other
    /// classifications, a check, a deposit, and a Plaid-sourced row — all synthetic.
    @MainActor private func seedRegister(_ world: World) -> [FinanceTransaction] {
        let ctx = world.container.mainContext
        let cal = Calendar.current
        let now = Date()
        func d(_ day: Int, monthOffset: Int = 0) -> Date {
            let base = cal.date(byAdding: .month, value: monthOffset, to: now) ?? now
            var c = cal.dateComponents([.year, .month], from: base); c.day = day; c.hour = 12
            return cal.date(from: c) ?? now
        }
        let checking = world.primaryAccount
        let mortgage = RecurringExpense(name: "Mortgage", amount: 1400, timing: .midMonth, paymentAccount: checking, planAccount: checking)
        ctx.insert(mortgage)
        func entry(_ payee: String, _ amt: Decimal, _ date: Date, type: TransactionType = .expense, bill: PlanTiming? = nil,
                   linked: RecurringExpense? = nil, check: String? = nil, paid: Bool = true) -> FinanceTransaction {
            let t = FinanceTransaction(amount: amt, date: date, type: type, source: .manual, note: payee, account: checking,
                                       linkedRecurringExpense: linked, billTiming: bill, isPaymentConfirmed: paid, checkNumber: check)
            ctx.insert(t); return t
        }
        let list = [
            entry("Mortgage", 1400, d(15), linked: mortgage),
            entry("Water Utility Company of Mountain View", 90.45, d(16), bill: .midMonth),
            entry("Internet", 70, d(14), bill: .midMonth),
            entry("Car Insurance", 160, d(28), bill: .endMonth),
            entry("Storage Unit", 200, d(2), bill: .beginningMonth),
            entry("Claudia", 350, d(10), check: "001284"),
            entry("Coffee Roasters", 12.5, d(15)),
            entry("Paycheck Deposit", 2100, d(1), type: .income),
            entry("Mortgage", 1400, d(15, monthOffset: -1), linked: mortgage),
        ]
        try? ctx.save()
        return list
    }

    private func midMonthThisMonthSession(_ list: [FinanceTransaction], selecting: Bool) -> RegisterCalculateSession {
        var f = RegisterCalculateFilters(); f.period = .thisMonth; f.classification = .midMonth
        var s = RegisterCalculateSession(filters: f)
        if selecting { s.selectAllVisible(in: list, now: Date()) }
        return s
    }

    func testCE01_RegisterNormal() throws {
        let w = try makeWorld(); _ = seedRegister(w)
        try captureCE("01_register_normal", content: wrapped(ManualAccountDetailView(account: w.primaryAccount), in: w), style: .dark)
    }
    func testCE04_StandardCalculator() throws {
        let w = try makeWorld()
        try captureCE("04_standard_calculator", content: wrapped(CalculatorView(), in: w), style: .dark)
    }
    func testCE05_CalculateModeEmptySelection() throws {
        let w = try makeWorld(); let list = seedRegister(w)
        try captureCE("05_calculate_mode", content: wrapped(ManualAccountDetailView(account: w.primaryAccount, previewCalculateSession: RegisterCalculateSession()), in: w), style: .dark)
        _ = list
    }
    func testCE06_SelectedEntriesAndTotalsBar() throws {
        let w = try makeWorld(); let list = seedRegister(w)
        var s = RegisterCalculateSession(); s.toggle(list[0]); s.toggle(list[5]); s.toggle(list[7])
        try captureCE("06_selected_entries_totals_bar", content: wrapped(ManualAccountDetailView(account: w.primaryAccount, previewCalculateSession: s), in: w), style: .dark)
    }
    func testCE08_MidMonthFilterAllSelected() throws {
        let w = try makeWorld(); let list = seedRegister(w)
        try captureCE("08_midmonth_thismonth_selected", content: wrapped(ManualAccountDetailView(account: w.primaryAccount, previewCalculateSession: midMonthThisMonthSession(list, selecting: true)), in: w), style: .dark)
    }
    func testCE08b_HiddenSelectedByFilter() throws {
        let w = try makeWorld(); let list = seedRegister(w)
        var s = midMonthThisMonthSession(list, selecting: true)
        s.filters.classification = .endMonth      // selection stays; filter now hides it
        try captureCE("08b_hidden_selected_by_filter", content: wrapped(ManualAccountDetailView(account: w.primaryAccount, previewCalculateSession: s), in: w), style: .dark)
    }
    func testCE09_TotalsSheet() throws {
        let w = try makeWorld(); let list = seedRegister(w)
        let calc = midMonthThisMonthSession(list, selecting: true).calculation(in: list)
        try captureCE("09_totals_sheet", content: wrapped(CalculateEntriesResultsView(calculation: calc, isPrivacyModeEnabled: false), in: w), style: .dark)
    }
    func testCE09b_TotalsSheetAllEntriesWithNeutral() throws {
        let w = try makeWorld(); var list = seedRegister(w)
        list.append(FinanceTransaction(amount: 300, date: Date(), type: .creditCardPayment, note: "Card payment", account: w.primaryAccount))
        let calc = RegisterEntryCalculation.make(from: list)
        try captureCE("09b_totals_sheet_all", content: wrapped(CalculateEntriesResultsView(calculation: calc, isPrivacyModeEnabled: false), in: w), style: .dark)
    }
    func testCE10_ActivityCalculate() throws {
        let w = try makeWorld(); let list = seedRegister(w)
        var s = RegisterCalculateSession(); s.toggle(list[0]); s.toggle(list[2])
        try captureCE("10_activity_calculate", content: wrapped(ExpenseListView(previewCalculateSession: s), in: w), style: .dark)
    }
    func testCE12_LightSystemAppearanceStillDark() throws {
        let w = try makeWorld(); let list = seedRegister(w)
        try captureCE("12_register_calculate_system_light", content: wrapped(ManualAccountDetailView(account: w.primaryAccount, previewCalculateSession: midMonthThisMonthSession(list, selecting: true)), in: w), style: .light)
    }
    func testCE13_PrivacyMasking() throws {
        let w = try makeWorld(); let list = seedRegister(w)
        w.privacy.isEnabled = true
        try captureCE("13_privacy_on", content: wrapped(ManualAccountDetailView(account: w.primaryAccount, previewCalculateSession: midMonthThisMonthSession(list, selecting: true)), in: w), style: .dark)
    }
    /// Control: the UNCHANGED register (no Calculate mode) under the same forced-light UIKit trait.
    func testCE12b_ControlRegisterNormalSystemLight() throws {
        let w = try makeWorld(); _ = seedRegister(w)
        try captureCE("12b_control_register_normal_system_light", content: wrapped(ManualAccountDetailView(account: w.primaryAccount), in: w), style: .light)
    }
}
