import XCTest
import SwiftData
@testable import FinanceTrack

/// DASHBOARD LAUNCH PERFORMANCE — what was changed to stop the lag, and proof that behavior did not change.
///
/// Changes under test: (1) the duplicate `syncAll` call is gone, (2) the launch syncs run as ONE ordered
/// pass, (3) `syncAll` reads only this month's transactions, (4) an automatic Plaid pull skips a connection
/// synced in the last two minutes, (5) the heavy per-redraw values are computed once per redraw.
@MainActor
final class DashboardPerformanceTests: XCTestCase {

    private func source(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(path)
        return try String(contentsOf: url, encoding: .utf8)
    }
    private func dashboard() throws -> String { try source("FinanceTrack/Views/Dashboard/DashboardView.swift") }
    /// The body of one function, from its declaration to the next `private func`.
    private func body(of signature: String, in file: String) throws -> String {
        let start = try XCTUnwrap(file.range(of: signature), "\(signature) not found")
        let rest = file[start.lowerBound...]
        let after = rest.index(rest.startIndex, offsetBy: signature.count)
        let end = rest[after...].range(of: "\n    private func ")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    // MARK: 1 + 2. One ordered launch pass, no duplicate

    func testTheDuplicateSavingsSyncIsGoneAndSyncAllIsCalledExactlyOnceByTheDashboard() throws {
        let file = try dashboard()
        XCTAssertFalse(file.contains("syncSavedViaTransferSummaryIfNeeded"))
        let code = file.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        XCTAssertEqual(code.components(separatedBy: "SavingsSummarySyncService.syncAll").count - 1, 1, "one call pushes both summaries")
    }

    func testLoadAndForegroundBothRunTheSameSingleOrderedPass() throws {
        let file = try dashboard()
        XCTAssertEqual(file.components(separatedBy: ".task {\n                await runLaunchSyncs()\n            }").count - 1, 1)
        XCTAssertTrue(file.contains("if newPhase == .active {\n                    Task { await runLaunchSyncs() }"))
        XCTAssertTrue(file.contains("Task { await loadDashboardSummaryIfNeeded() }"), "the Secondary's shared-aggregate refresh is unchanged")
        // The five separate launch tasks no longer exist.
        for old in [".task {\n                await syncSavingsSummaryIfNeeded()", ".task {\n                await syncDashboardSummaryIfNeeded()",
                    ".task {\n                await pullSyncedTransactionsForConnectedAccountsIfNeeded()", ".task {\n                postDueScheduledTransfersIfNeeded()"] {
            XCTAssertFalse(file.contains(old), "still launched on its own: \(old)")
        }
    }

    func testThePassKeepsEveryStepInTheirOriginalRelativeOrderWithYieldsBetween() throws {
        let pass = try body(of: "private func runLaunchSyncs() async {", in: try dashboard())
        let steps = ["postDueScheduledTransfersIfNeeded()", "await syncSavingsSummaryIfNeeded()", "await syncDashboardSummaryIfNeeded()", "await pullSyncedTransactionsForConnectedAccountsIfNeeded()"]
        var last = pass.startIndex
        for step in steps {
            let range = try XCTUnwrap(pass.range(of: step, range: last..<pass.endIndex), "missing or out of order: \(step)")
            last = range.upperBound
        }
        XCTAssertGreaterThanOrEqual(pass.components(separatedBy: "await Task.yield()").count - 1, 4, "the screen gets to draw between steps")
    }

    func testAForegroundReturnWhileAPassIsRunningDoesNotStartASecondOne() throws {
        let pass = try body(of: "private func runLaunchSyncs() async {", in: try dashboard())
        XCTAssertTrue(pass.contains("guard !isRunningLaunchSyncs else { return }"))
        XCTAssertTrue(pass.contains("defer { isRunningLaunchSyncs = false }"), "the flag always clears, even if the task is cancelled")
    }

    func testTheCrashFixCancellationAndAttachGuardsSurvive() throws {
        let file = try dashboard()
        let savings = try body(of: "private func syncSavingsSummaryIfNeeded() async {", in: file)
        XCTAssertTrue(savings.contains("guard !Task.isCancelled else { return }"))
        XCTAssertTrue(savings.contains("await Task.yield()"))
        XCTAssertTrue(savings.contains("guard !isSecondary else { return }"), "a Secondary still never pushes")
        let pass = try body(of: "private func runLaunchSyncs() async {", in: file)
        XCTAssertTrue(pass.contains("guard !Task.isCancelled else { return }\n        await Task.yield()"), "the fresh-attach guard runs before any @Query read")
    }

    // MARK: 4. Plaid pull throttle

    func testAConnectionNeverSyncedIsAlwaysPulled() {
        XCTAssertTrue(PlaidPullThrottle.shouldPull(lastSyncedAt: nil))
    }

    func testARecentlySyncedConnectionIsSkippedAndAnOlderOneIsPulled() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(PlaidPullThrottle.minimumInterval, 120)
        XCTAssertFalse(PlaidPullThrottle.shouldPull(lastSyncedAt: now.addingTimeInterval(-5), now: now))
        XCTAssertFalse(PlaidPullThrottle.shouldPull(lastSyncedAt: now.addingTimeInterval(-119), now: now))
        XCTAssertTrue(PlaidPullThrottle.shouldPull(lastSyncedAt: now.addingTimeInterval(-120), now: now), "exactly two minutes is old enough")
        XCTAssertTrue(PlaidPullThrottle.shouldPull(lastSyncedAt: now.addingTimeInterval(-3_600), now: now))
    }

    func testATimestampInTheFutureNeverSuppressesAPull() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(PlaidPullThrottle.shouldPull(lastSyncedAt: now.addingTimeInterval(600), now: now))
    }

    func testOnlyTheAutomaticDashboardPullUsesTheThrottleAndManualRefreshIsUntouched() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("FinanceTrack")
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        var users: [String] = []
        while let url = walker?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            if code.contains("PlaidPullThrottle.shouldPull") { users.append(url.lastPathComponent) }
        }
        XCTAssertEqual(users, ["DashboardView.swift"])
        let pull = try body(of: "private func pullSyncedTransactionsForConnectedAccountsIfNeeded() async {", in: try dashboard())
        XCTAssertTrue(pull.contains("guard PlaidPullThrottle.shouldPull(lastSyncedAt: connection.lastSyncedAt) else { continue }"))
        XCTAssertTrue(pull.contains("!connection.requiresReauth"), "reauth connections are still skipped as before")
    }

    // MARK: 5. Per-redraw cache

    func testEachHeavyValueIsComputedOnceUntilTheNextRedrawResetsIt() {
        let cache = DashboardPassCache()
        var spent = 0, saved = 0, tabs = 0
        for _ in 0..<5 {
            XCTAssertEqual(cache.spentThisWeek { spent += 1; return 12 }, 12)
            XCTAssertEqual(cache.savedThisMonth { saved += 1; return 34 }, 34)
            XCTAssertEqual(cache.activityTabs { tabs += 1; return [] }.count, 0)
        }
        XCTAssertEqual([spent, saved, tabs], [1, 1, 1], "five reads in one redraw, one computation each")

        cache.reset()                                    // the next redraw
        XCTAssertEqual(cache.spentThisWeek { spent += 1; return 99 }, 99, "a new redraw never reuses the previous redraw's value")
        XCTAssertEqual(cache.savedThisMonth { saved += 1; return 98 }, 98)
        _ = cache.activityTabs { tabs += 1; return [] }
        XCTAssertEqual([spent, saved, tabs], [2, 2, 2])
    }

    func testBillPaymentVarianceIsComputedOnceUntilTheNextRedrawResetsIt() {
        let cache = DashboardPassCache()
        var computed = 0
        for _ in 0..<14 {
            XCTAssertEqual(cache.billPaymentVariance { computed += 1; return 7 }, 7)
        }
        XCTAssertEqual(computed, 1, "fourteen reads in one redraw, one scan")
        cache.reset()
        XCTAssertEqual(cache.billPaymentVariance { computed += 1; return 8 }, 8)
        XCTAssertEqual(computed, 2)
    }

    func testTheDashboardReadsBillVarianceOnlyThroughTheMemoAndTheSyncResetsItFirst() throws {
        let file = try dashboard()
        XCTAssertEqual(file.components(separatedBy: "MonthlyPlanCalculator.billPaymentVariance(").count - 1, 1, "one call site, inside the memo")
        let sync = try body(of: "private func syncDashboardSummaryIfNeeded() async {", in: file)
        let reset = try XCTUnwrap(sync.range(of: "passCache.reset()"))
        let read = try XCTUnwrap(sync.range(of: "let summary = monthlyPlanSummary"))
        XCTAssertLessThan(reset.lowerBound, read.lowerBound)
    }

    func testTheActivityScreenMemoizesItsHeavyValuesPerRedrawAndResetsFirst() throws {
        let file = try source("FinanceTrack/Views/Expenses/ExpenseListView.swift")
        let reset = try XCTUnwrap(file.range(of: "passCache.reset()\n        return NavigationStack {"))
        let firstUse = try XCTUnwrap(file.range(of: "if sources.count > 1 {"))
        XCTAssertLessThan(reset.lowerBound, firstUse.lowerBound, "reset happens before the redraw reads anything")
        for slot in ["passCache.ownedTabs {", "passCache.effectiveSource {", "passCache.selectedInterval {",
                     "passCache.filteredTransactions {", "passCache.dailyGroups {", "passCache.alreadyImportedSourceIds {"] {
            XCTAssertTrue(file.contains(slot), "\(slot) must stay memoized")
        }
        XCTAssertTrue(file.contains("let interval = selectedInterval"), "the date interval is built once, not once per transaction")
        XCTAssertFalse(file.contains(".filter { selectedInterval.contains($0.date) }"))
    }

    func testTheCacheIsResetAtTheStartOfEveryRedrawAndOnlyTheDefinitionsChanged() throws {
        let file = try dashboard()
        let reset = try XCTUnwrap(file.range(of: "passCache.reset()"))
        let summary = try XCTUnwrap(file.range(of: "let summary = monthlyPlanSummary\n        return NavigationStack {"))
        XCTAssertLessThan(reset.lowerBound, summary.lowerBound, "reset happens before anything in the redraw reads a cached value")
        XCTAssertTrue(file.contains("passCache.spentThisWeek { BudgetCalculator.weeklyActualSpending("))
        XCTAssertTrue(file.contains("passCache.savedThisMonth {"))
        XCTAssertTrue(file.contains("passCache.activityTabs {"))
        // Call sites (and every test that pins them) are unchanged.
        XCTAssertTrue(file.contains("spent: spentThisWeek"))
        XCTAssertTrue(file.contains("let tabs = activityTabs"))
        XCTAssertTrue(file.contains("let currentTab = effectiveActivityTab"))
        XCTAssertTrue(file.contains("let visibleTransactions = recentTransactions"))
    }

    // MARK: 3. syncAll sends the same numbers, once each, from a month-only fetch

    private final class RecordingBackend: HouseholdSharingService, @unchecked Sendable {
        struct Offline: Error {}
        private(set) var savings: [UpsertSavingsSummaryRequest] = []
        private(set) var viaTransfer: [UpsertSavedViaTransferSummaryRequest] = []
        func upsertSavingsSummary(_ request: UpsertSavingsSummaryRequest) async throws -> UpsertSavingsSummaryResponse {
            savings.append(request); return UpsertSavingsSummaryResponse(ok: true)
        }
        func upsertSavedViaTransferSummary(_ request: UpsertSavedViaTransferSummaryRequest) async throws -> UpsertSavedViaTransferSummaryResponse {
            viaTransfer.append(request); return UpsertSavedViaTransferSummaryResponse(ok: true)
        }
        func initializeHousehold() async throws -> HouseholdStateResponse { throw Offline() }
        func getAccountRelatedOptions() async throws -> AccountRelatedOptionsResponse { throw Offline() }
        func manageInvitation(_ request: InvitationActionRequest) async throws -> InvitationActionResponse { throw Offline() }
        func updateSharingPermission(_ request: SharingPermissionUpdateRequest) async throws -> SharingPermissionUpdateResponse { throw Offline() }
        func previewInvitation(token: String) async throws -> InvitationPreviewResponse { throw Offline() }
        func acceptInvitation(token: String) async throws -> AcceptInvitationResponse { throw Offline() }
        func checkMyPendingInvitation() async throws -> MyPendingInvitationResponse { throw Offline() }
        func acceptInvitation(invitationId: UUID) async throws -> AcceptInvitationResponse { throw Offline() }
        func declineInvitation(invitationId: UUID) async throws -> DeclineInvitationResponse { throw Offline() }
        func getSharedConnectedAccountTransactions(plaidAccountId: UUID) async throws -> SharedConnectedAccountTransactionsResponse { throw Offline() }
        func getSharedManualAccountData(manualAccountId: UUID) async throws -> SharedManualAccountDataResponse { throw Offline() }
        func getSharedMonthlyPlan(ownerUserId: UUID) async throws -> SharedMonthlyPlanResponse { throw Offline() }
        func getMonthlySavingsSummary(ownerUserId: UUID) async throws -> SharedMonthlySavingsSummaryResponse { throw Offline() }
        func getSavedViaTransferSummary(ownerUserId: UUID) async throws -> SharedSavedViaTransferSummaryResponse { throw Offline() }
        func upsertDashboardSummary(_ request: UpsertDashboardSummaryRequest) async throws -> UpsertDashboardSummaryResponse { throw Offline() }
        func getDashboardSummary(ownerUserId: UUID) async throws -> SharedDashboardSummaryResponse { throw Offline() }
        func getMyManualAccounts() async throws -> MyManualAccountsResponse { throw Offline() }
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            Account.self, FinanceTransaction.self, BudgetSettings.self, FinanceTrack.Category.self, IncomeSource.self, RecurringExpense.self,
            MonthlyPlanSettings.self, PendingCloudDeletion.self, SavingsEntry.self, FavoritesSettings.self, QuickStatsSettings.self,
            OnboardingSettings.self, ScheduledTransfer.self,
        ])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)])
        return container.mainContext
    }

    func testSyncAllSendsEachSummaryExactlyOnceWithTheSameFigureAsTheFullHistoryCalculation() async throws {
        let context = try makeContext()
        let month = DateRangeHelper.currentMonthRange()
        let day: TimeInterval = 86_400
        let checking = Account(name: "Checking", type: .checking), savings = Account(name: "Savings", type: .savings)
        [checking, savings].forEach { context.insert($0) }
        func transfer(_ amount: Decimal, at date: Date) -> FinanceTransaction {
            FinanceTransaction(amount: amount, date: date, type: .transferToSavings, source: .manual, account: checking, transferDestinationAccount: savings)
        }
        let all = [
            transfer(100, at: month.start),                                   // first instant of the month: counted
            transfer(250, at: month.start.addingTimeInterval(10 * day)),      // mid-month: counted
            transfer(999, at: month.start.addingTimeInterval(-1)),            // last instant of LAST month: not counted
            transfer(999, at: month.end),                                     // first instant of NEXT month: not counted
            transfer(777, at: month.start.addingTimeInterval(-40 * day)),     // long ago: not counted
        ]
        all.forEach { context.insert($0) }
        let entries = [SavingsEntry(amount: 200, date: month.start.addingTimeInterval(3 * day)), SavingsEntry(amount: 70, date: month.start.addingTimeInterval(-60 * day))]
        entries.forEach { context.insert($0) }
        try context.save()

        let expected = SavedViaTransferCalculator.totalSavedThisMonth(entries: entries, transactions: all, in: month, savingsPlaidAccountIds: [])
        XCTAssertEqual(expected, 550, "200 added by hand + 100 + 250 transferred; the three out-of-month transfers are ignored")

        let backend = RecordingBackend()
        await SavingsSummarySyncService.syncAll(context: context, connections: [], backend: backend)

        XCTAssertEqual(backend.savings.count, 1, "the savings summary is sent exactly once")
        XCTAssertEqual(backend.viaTransfer.count, 1, "the Saved-via-Transfer summary is sent exactly once")
        XCTAssertEqual(Decimal(string: backend.savings[0].savedThisMonth), expected)
        XCTAssertEqual(Decimal(string: backend.viaTransfer[0].savedViaTransferThisMonth), expected)
        XCTAssertEqual(Decimal(string: backend.savings[0].totalSavingsToDate), 270, "the lifetime total still counts EVERY savings entry")
    }

    func testSyncAllWithNothingThisMonthSendsZeroNotAnError() async throws {
        let context = try makeContext()
        let month = DateRangeHelper.currentMonthRange()
        context.insert(FinanceTransaction(amount: 500, date: month.start.addingTimeInterval(-86_400), type: .transferToSavings, source: .manual))
        try context.save()
        let backend = RecordingBackend()
        await SavingsSummarySyncService.syncAll(context: context, connections: [], backend: backend)
        XCTAssertEqual(Decimal(string: backend.viaTransfer.first?.savedViaTransferThisMonth ?? "x"), 0)
        XCTAssertEqual(backend.savings.count, 1)
    }

    func testSyncAllNoLongerFetchesTheWholeTransactionHistory() throws {
        let service = try source("FinanceTrack/Services/SavingsSummarySyncService.swift")
        let code = service.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        XCTAssertFalse(code.contains("context.fetch(FetchDescriptor<FinanceTransaction>())"), "an unfiltered fetch of every transaction is what made launch cost grow with history")
        XCTAssertTrue(code.contains("predicate: #Predicate { $0.date >= monthStart && $0.date < monthEnd }"))
    }
}
