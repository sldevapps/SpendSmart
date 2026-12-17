import XCTest
@testable import FinanceTrack

/// SHARED "SAVED" CARD (`SharedSavedViaTransferQuickStatCard`) — end-to-end trace pinned as tests.
///
/// Production (read-only, 2026-10-04): `savedViaTransfer` sharing is ON, `saved_via_transfer_this_month
/// = 1500`, and the Secondary's exact server read path returns it. These tests pin the CLIENT half with
/// the same JSON the deployed `get-saved-via-transfer-summary` emits. The card itself is a file-private
/// SwiftUI view, so its insertion predicate is verified structurally; its data path (decoder + view model)
/// is exercised for real.
@MainActor
final class SharedSavedCardTraceTests: XCTestCase {

    private func source(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(path)
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - Wire format

    func testProductionSavedAggregateShapeDecodesTo1500() throws {
        let json = Data(#"{"summary":{"saved_via_transfer_this_month":"1500","updated_at":"2026-10-04T11:12:03.694288+00:00"}}"#.utf8)
        let r = try JSONDecoder().decode(SharedSavedViaTransferSummaryResponse.self, from: json)
        XCTAssertEqual(r.summary?.savedViaTransferThisMonth, 1500)
    }

    func testNullSummaryDecodesToNilWhichIsTheOnlyWayTheLoadedCardRendersNothing() throws {
        let r = try JSONDecoder().decode(SharedSavedViaTransferSummaryResponse.self, from: Data(#"{"summary":null}"#.utf8))
        XCTAssertNil(r.summary)
    }

    func testRequestBodyUsesTheKeyTheDeployedFunctionReads() throws {
        let body = try JSONEncoder().encode(OwnerUserIdRequest(ownerUserId: "d3aeb700-0000-4000-8000-000000000002"))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(Array(object.keys), ["owner_user_id"])
    }

    func testSecondaryFlagForSavedDecodesTrueAndIsIndependentOfTheSavedThisMonthFlag() throws {
        let json = Data("""
        {"role":"secondary","status":"active","primary_user_id":"d3aeb700-0000-4000-8000-000000000002",
         "primary_monthly_plan_shared":true,"primary_monthly_savings_shared":false,"primary_saved_via_transfer_shared":true}
        """.utf8)
        let r = try JSONDecoder().decode(AccountRelatedOptionsResponse.self, from: json)
        XCTAssertTrue(r.primarySavedViaTransferShared, "Saved is gated ONLY by its own flag")
        XCTAssertFalse(r.primaryMonthlySavingsShared)
        XCTAssertNotNil(r.primaryUserId)
    }

    // MARK: - The card's view model (real code, stubbed network)

    private final class StubBackend: HouseholdSharingService, @unchecked Sendable {
        struct Offline: Error {}
        var results: [Result<SharedSavedViaTransferSummaryResponse, Error>]
        private(set) var calls = 0
        private(set) var lastOwner: UUID?
        init(_ results: [Result<SharedSavedViaTransferSummaryResponse, Error>]) { self.results = results }
        func getSavedViaTransferSummary(ownerUserId: UUID) async throws -> SharedSavedViaTransferSummaryResponse {
            lastOwner = ownerUserId
            let r = results[min(calls, results.count - 1)]; calls += 1
            return try r.get()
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
        func upsertSavingsSummary(_ request: UpsertSavingsSummaryRequest) async throws -> UpsertSavingsSummaryResponse { throw Offline() }
        func getMonthlySavingsSummary(ownerUserId: UUID) async throws -> SharedMonthlySavingsSummaryResponse { throw Offline() }
        func upsertSavedViaTransferSummary(_ request: UpsertSavedViaTransferSummaryRequest) async throws -> UpsertSavedViaTransferSummaryResponse { throw Offline() }
        func upsertDashboardSummary(_ request: UpsertDashboardSummaryRequest) async throws -> UpsertDashboardSummaryResponse { throw Offline() }
        func getDashboardSummary(ownerUserId: UUID) async throws -> SharedDashboardSummaryResponse { throw Offline() }
        func getMyManualAccounts() async throws -> MyManualAccountsResponse { throw Offline() }
    }

    private func summary(_ amount: Decimal) -> SharedSavedViaTransferSummaryResponse {
        SharedSavedViaTransferSummaryResponse(summary: SharedSavedViaTransferSummaryDTO(savedViaTransferThisMonth: amount, updatedAt: Date()))
    }

    func testViewModelLoadsTheProductionAmountForThePrimary() async {
        let primary = UUID()
        let backend = StubBackend([.success(summary(1500))])
        let vm = SharedSavedViaTransferViewModel(primaryUserId: primary, backend: backend)
        await vm.load()
        guard case .loaded(let loaded?) = vm.state else { return XCTFail("expected a loaded summary, got \(vm.state)") }
        XCTAssertEqual(loaded.savedViaTransferThisMonth, 1500)
        XCTAssertEqual(backend.lastOwner, primary, "must ask for the PRIMARY's aggregate")
        XCTAssertEqual(backend.calls, 1)
    }

    func testViewModelSurfacesNullAsLoadedNilWhichRendersNothing() async {
        let vm = SharedSavedViaTransferViewModel(primaryUserId: UUID(), backend: StubBackend([.success(SharedSavedViaTransferSummaryResponse(summary: nil))]))
        await vm.load()
        guard case .loaded(let value) = vm.state else { return XCTFail("expected loaded") }
        XCTAssertNil(value)
    }

    func testViewModelRetriesOnceThenSucceeds() async {
        let backend = StubBackend([.failure(StubBackend.Offline()), .success(summary(1500))])
        let vm = SharedSavedViaTransferViewModel(primaryUserId: UUID(), backend: backend)
        await vm.load()
        guard case .loaded(let loaded?) = vm.state else { return XCTFail("expected loaded after retry") }
        XCTAssertEqual(loaded.savedViaTransferThisMonth, 1500)
        XCTAssertEqual(backend.calls, 2)
    }

    func testViewModelShowsAVisibleFailureNotSilenceWhenBothAttemptsFail() async {
        let vm = SharedSavedViaTransferViewModel(primaryUserId: UUID(), backend: StubBackend([.failure(StubBackend.Offline())]))
        await vm.load()
        guard case .failed = vm.state else { return XCTFail("a failure must be visible, not blank") }
    }

    // MARK: - Card predicate, title, and independence (structural)

    func testSavedCardInsertionPredicateIsExactlyPickerAndSharedFlagAndPrimaryId() throws {
        let dash = try source("FinanceTrack/Views/Dashboard/DashboardView.swift")
        XCTAssertTrue(dash.contains("accountRelatedOptionsLoaded && isSecondary && (accountRelatedOptionsViewModel.response?.primarySavedViaTransferShared ?? false)"))
        XCTAssertTrue(dash.contains("if isQuickStatShown(.savedViaTransfer), sharedSavedViaTransferQuickStatVisible,\n                   let primaryUserId = accountRelatedOptionsViewModel.response?.primaryUserId {"))
        // The local fallback is the exact complement, so a Secondary always gets exactly one "Saved" card.
        XCTAssertTrue(dash.contains("if isQuickStatShown(.savedViaTransfer) && !sharedSavedViaTransferQuickStatVisible {"))
    }

    func testSavedCardDoesNotRequireMonthlyPlanOrRemainingToBeInserted() throws {
        let dash = try source("FinanceTrack/Views/Dashboard/DashboardView.swift")
        XCTAssertTrue(dash.contains("let monthlyRemaining: Decimal?"), "Remaining is optional input, not a render gate")
        XCTAssertTrue(dash.contains("monthlyRemaining: sharedDashboardSummary?.monthlySpendRemaining,"))
        XCTAssertFalse(dash.contains("sharedSavedViaTransferQuickStatVisible: Bool {\n        secondaryOutlookAuthorized"), "must not be gated on Monthly Plan")
    }

    func testSharedSavedCardTitleIsSavedAndUsesTheSharedAggregate() throws {
        let dash = try source("FinanceTrack/Views/Dashboard/DashboardView.swift")
        guard let start = dash.range(of: "private struct SharedSavedViaTransferQuickStatCard: View {") else { return XCTFail("card not found") }
        let card = String(dash[start.lowerBound...].prefix(2600))
        XCTAssertTrue(card.contains("title: \"Saved\""))
        XCTAssertTrue(card.contains("amount: summary.savedViaTransferThisMonth + (monthlyRemaining ?? 0),"))
        XCTAssertTrue(card.contains("case .loaded(nil):\n                EmptyView()"), "the only silent path is a confirmed-not-shared (null) summary")
        XCTAssertEqual(QuickStatID.savedViaTransfer.displayName, "Saved")
    }

    func testHidingSavedInThePickerHidesOnlySavedAndLeavesSavedThisMonth() {
        let s = QuickStatsSettings(hiddenRawIDs: ["savedViaTransfer"])
        XCTAssertTrue(s.isHidden(.savedViaTransfer), "this is exactly what would make the shared Saved card vanish")
        XCTAssertFalse(s.isHidden(.savedThisMonth))
        XCTAssertFalse(QuickStatsSettings().isHidden(.savedViaTransfer), "default Secondary: Saved is shown")
    }
}
