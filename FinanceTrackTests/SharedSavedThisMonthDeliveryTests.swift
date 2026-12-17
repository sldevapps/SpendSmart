import XCTest
@testable import FinanceTrack

/// SHARED "SAVED THIS MONTH" — delivery-chain proofs for a Secondary.
///
/// Production (read-only, 2026-10-04): the Primary shares `monthlySavings` and `savedViaTransfer`;
/// the Secondary's exact server read path returns `saved_this_month = 1500`. These tests pin the
/// client half of that chain using the SAME JSON shapes the deployed Edge Functions emit, so a
/// regression anywhere between the wire and the card is caught. Behavior tests drive the real
/// decoders, the real `AccountRelatedOptionsViewModel`, and the real `QuickStatsSettings`; the
/// card-visibility predicate itself lives in a private SwiftUI view and is checked structurally.
@MainActor
final class SharedSavedThisMonthDeliveryTests: XCTestCase {

    private func source(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(path)
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - Wire format → Swift (the exact shapes the deployed Edge Functions send)

    private func optionsJSON(monthlySavings: Bool, savedViaTransfer: Bool, monthlyPlan: Bool) -> Data {
        Data("""
        {"household_id":"754b4000-0000-4000-8000-000000000001","role":"secondary","status":"active",
         "secondary_member":null,"pending_invitation":null,"sharing_permissions":[],"connected_accounts":[],
         "manual_accounts":[],"primary_user_id":"d3aeb700-0000-4000-8000-000000000002",
         "primary_shared_connected_accounts":[],"primary_shared_manual_accounts":[],
         "primary_monthly_plan_shared":\(monthlyPlan),"primary_monthly_savings_shared":\(monthlySavings),
         "primary_saved_via_transfer_shared":\(savedViaTransfer)}
        """.utf8)
    }

    func testSecondaryResponseWithMonthlySavingsTrueDecodesToTrue() throws {
        let r = try JSONDecoder().decode(AccountRelatedOptionsResponse.self, from: optionsJSON(monthlySavings: true, savedViaTransfer: true, monthlyPlan: true))
        XCTAssertEqual(r.role, .secondary)
        XCTAssertTrue(r.primaryMonthlySavingsShared, "the Swift property must become true")
        XCTAssertTrue(r.primarySavedViaTransferShared)
        XCTAssertTrue(r.primaryMonthlyPlanShared)
        XCTAssertNotNil(r.primaryUserId, "the card needs the Primary's id to load anything")
    }

    func testTheTwoSavedFlagsAreIndependentOnTheWire() throws {
        let onlyTransfer = try JSONDecoder().decode(AccountRelatedOptionsResponse.self, from: optionsJSON(monthlySavings: false, savedViaTransfer: true, monthlyPlan: true))
        XCTAssertFalse(onlyTransfer.primaryMonthlySavingsShared)
        XCTAssertTrue(onlyTransfer.primarySavedViaTransferShared)
        let onlySavings = try JSONDecoder().decode(AccountRelatedOptionsResponse.self, from: optionsJSON(monthlySavings: true, savedViaTransfer: false, monthlyPlan: true))
        XCTAssertTrue(onlySavings.primaryMonthlySavingsShared)
        XCTAssertFalse(onlySavings.primarySavedViaTransferShared)
    }

    func testAMissingFlagDefaultsToFalseNeverTrue() throws {
        let r = try JSONDecoder().decode(AccountRelatedOptionsResponse.self, from: Data(#"{"role":"secondary","status":"active"}"#.utf8))
        XCTAssertFalse(r.primaryMonthlySavingsShared)
    }

    func testProductionSavedThisMonthSummaryShapeDecodesToTheExactAmount() throws {
        // Exactly what get-monthly-savings-summary returned for Scott's household (money as strings).
        let json = Data(#"{"summary":{"saved_this_month":"1500","total_savings_to_date":"0","updated_at":"2026-10-04T11:04:25.080391+00:00"}}"#.utf8)
        let r = try JSONDecoder().decode(SharedMonthlySavingsSummaryResponse.self, from: json)
        XCTAssertEqual(r.summary?.savedThisMonth, 1500)
        XCTAssertEqual(r.summary?.totalSavingsToDate, 0)
    }

    func testNullSummaryDecodesToNilWhichIsWhatHidesTheCard() throws {
        let r = try JSONDecoder().decode(SharedMonthlySavingsSummaryResponse.self, from: Data(#"{"summary":null}"#.utf8))
        XCTAssertNil(r.summary)
    }

    // MARK: - Sharing changes reach a signed-in Secondary WITHOUT a sign-out

    private final class MutableOptionsBackend: HouseholdSharingService, @unchecked Sendable {
        struct Offline: Error {}
        var monthlySavingsShared = false
        var failNext = false
        var calls = 0
        func getAccountRelatedOptions() async throws -> AccountRelatedOptionsResponse {
            calls += 1
            if failNext { failNext = false; throw Offline() }
            return AccountRelatedOptionsResponse(
                householdId: UUID(), role: .secondary, status: .active, secondaryMember: nil, pendingInvitation: nil,
                sharingPermissions: [], connectedAccounts: [], manualAccounts: [], primaryUserId: UUID(),
                primaryMonthlyPlanShared: true, primaryMonthlySavingsShared: monthlySavingsShared, primarySavedViaTransferShared: true)
        }
        func initializeHousehold() async throws -> HouseholdStateResponse { throw Offline() }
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
        func upsertSavingsSummary(_ request: UpsertSavingsSummaryRequest) async throws -> UpsertSavingsSummaryResponse { throw Offline() }
        func getMonthlySavingsSummary(ownerUserId: UUID) async throws -> SharedMonthlySavingsSummaryResponse { throw Offline() }
        func upsertSavedViaTransferSummary(_ request: UpsertSavedViaTransferSummaryRequest) async throws -> UpsertSavedViaTransferSummaryResponse { throw Offline() }
        func getSavedViaTransferSummary(ownerUserId: UUID) async throws -> SharedSavedViaTransferSummaryResponse { throw Offline() }
        func upsertDashboardSummary(_ request: UpsertDashboardSummaryRequest) async throws -> UpsertDashboardSummaryResponse { throw Offline() }
        func getDashboardSummary(ownerUserId: UUID) async throws -> SharedDashboardSummaryResponse { throw Offline() }
        func getMyManualAccounts() async throws -> MyManualAccountsResponse { throw Offline() }
    }

    func testFalseToTrueAndBackIsPickedUpByRefreshAloneWithNoReset() async {
        let backend = MutableOptionsBackend()
        let vm = AccountRelatedOptionsViewModel(backend: backend)
        await vm.refresh()
        XCTAssertEqual(vm.response?.primaryMonthlySavingsShared, false)

        backend.monthlySavingsShared = true                 // Primary flips it ON
        await vm.refresh()                                  // what launch / foreground / Dashboard-appear all call
        XCTAssertEqual(vm.response?.primaryMonthlySavingsShared, true, "false→true must appear without signing out")

        backend.monthlySavingsShared = false                // Primary turns it OFF again
        await vm.refresh()
        XCTAssertEqual(vm.response?.primaryMonthlySavingsShared, false, "true→false must hide it again")
        XCTAssertEqual(backend.calls, 3)
    }

    func testAFailedRefreshKeepsTheLastKnownFlagRatherThanFlippingIt() async {
        let backend = MutableOptionsBackend()
        backend.monthlySavingsShared = true
        let vm = AccountRelatedOptionsViewModel(backend: backend)
        await vm.refresh()
        backend.failNext = true
        await vm.refresh()
        XCTAssertEqual(vm.response?.primaryMonthlySavingsShared, true)
    }

    func testRefreshIsTriggeredOnLaunchOnForegroundReturnAndWhenTheDashboardAppears() throws {
        let app = try source("FinanceTrack/App/FinanceTrackApp.swift")
        XCTAssertTrue(app.contains("Task { await accountRelatedOptionsViewModel.refresh() }"))
        XCTAssertTrue(app.contains("newPhase == .active, oldPhase != .active"))
        let dash = try source("FinanceTrack/Views/Dashboard/DashboardView.swift")
        XCTAssertTrue(dash.contains(".task {\n                await accountRelatedOptionsViewModel.refresh()\n            }"))
    }

    // MARK: - Quick Stats picker: separate stable IDs, default-visible, additive

    func testSavedAndSavedThisMonthHaveDistinctStableIDsAndLabels() {
        XCTAssertEqual(QuickStatID.savedThisMonth.rawValue, "savedThisMonth")
        XCTAssertEqual(QuickStatID.savedViaTransfer.rawValue, "savedViaTransfer")
        XCTAssertNotEqual(QuickStatID.savedThisMonth.rawValue, QuickStatID.savedViaTransfer.rawValue)
        XCTAssertEqual(QuickStatID.savedThisMonth.displayName, "Saved This Month")
        XCTAssertEqual(QuickStatID.savedViaTransfer.displayName, "Saved")
        XCTAssertTrue(QuickStatID.allCases.contains(.savedThisMonth), "must be selectable in the picker")
    }

    func testAnOlderPreferenceListNeverHidesAStatItNeverMentioned() {
        // An installation from before an update only ever stored what the user explicitly HID.
        let old = QuickStatsSettings(hiddenRawIDs: ["spentThisWeek"])
        XCTAssertFalse(old.isHidden(.savedThisMonth), "a stat absent from the hidden list is shown")
        XCTAssertFalse(old.isHidden(.savedViaTransfer))
        XCTAssertTrue(old.isHidden(.spentThisWeek), "existing choices are preserved")
        XCTAssertFalse(QuickStatsSettings().isHidden(.savedThisMonth), "a brand-new record shows every stat")
    }

    func testHidingSavedThisMonthHidesOnlyThatCardAndIsIdempotent() {
        let s = QuickStatsSettings()
        s.setHidden(.savedThisMonth, hidden: true)
        s.setHidden(.savedThisMonth, hidden: true)
        XCTAssertEqual(s.hiddenRawIDs, ["savedThisMonth"])
        XCTAssertTrue(s.isHidden(.savedThisMonth))
        XCTAssertFalse(s.isHidden(.savedViaTransfer), "Saved must not collide with Saved This Month")
        s.setHidden(.savedThisMonth, hidden: false)
        XCTAssertTrue(s.hiddenRawIDs.isEmpty)
    }

    func testOnlyThePickerTapEverWritesTheHiddenList() throws {
        // Nothing else (no migration, no sign-in, no refresh) may hide a stat on its own.
        var writers: [String] = []
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("FinanceTrack")
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        while let url = walker?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.contains(".setHidden(") && url.lastPathComponent != "QuickStatsSettings.swift" { writers.append(url.lastPathComponent) }
        }
        XCTAssertEqual(writers, ["QuickStatsConfigurationView.swift"])
    }

    // MARK: - The complete visibility predicate (structural) and formulas pinned

    func testSharedSavedThisMonthCardRequiresExactlyTheseConditions() throws {
        let dash = try source("FinanceTrack/Views/Dashboard/DashboardView.swift")
        XCTAssertTrue(dash.contains("isQuickStatShown(.savedThisMonth) && accountRelatedOptionsLoaded && isSecondary && (accountRelatedOptionsViewModel.response?.primaryMonthlySavingsShared ?? false)"))
        XCTAssertTrue(dash.contains("if sharedSavingsQuickStatVisible, let primaryUserId = accountRelatedOptionsViewModel.response?.primaryUserId {"))
        XCTAssertTrue(dash.contains("SharedSavedThisMonthQuickStatCard(primaryUserId: primaryUserId, isPrivacyModeEnabled: privacyMode.isEnabled)"))
    }

    func testSavedAndSavedThisMonthStayTwoDistinctCardsWithUnchangedFormulas() throws {
        let dash = try source("FinanceTrack/Views/Dashboard/DashboardView.swift")
        XCTAssertTrue(dash.contains("amount: savedThisMonth + monthlySpendRemaining(summary: summary),"), "owner Saved formula")
        XCTAssertTrue(dash.contains("amount: summary.savedViaTransferThisMonth + (monthlyRemaining ?? 0),"), "shared Saved formula")
        XCTAssertTrue(dash.contains("savedThisMonth: summary.savedThisMonth,"), "shared Saved This Month shows the aggregate")
        XCTAssertEqual(dash.components(separatedBy: "SharedSavedThisMonthQuickStatCard(primaryUserId:").count - 1, 1, "no duplicate card")
        XCTAssertEqual(dash.components(separatedBy: "SharedSavedViaTransferQuickStatCard(\n").count - 1, 1, "no duplicate card")
    }
}
