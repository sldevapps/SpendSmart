import XCTest
@testable import FinanceTrack

/// PLAID LINK FREEZE FIX (restored) — focused tests.
///
/// Two kinds, and which is which matters:
///  - REAL BEHAVIOR: `LinkAttemptTimeout` (the 20s startup deadline) and `PlaidLinkDiagnostics`
///    (stage recorder) are ordinary types, so they are exercised directly.
///  - SOURCE STRUCTURE: the attempt state (`connectionAttempt`, `linkSession`, sheet flags) lives in
///    private `@State` inside a SwiftUI view that cannot be instantiated and driven in a unit test,
///    so its wiring (every terminal path goes through one reset, the guard, the watchdog, the
///    presentation hierarchy) is verified by reading the source, the same convention this suite
///    already uses. These prove the wiring exists; they do not run the view.
@MainActor
final class PlaidLinkFreezeRestoreTests: XCTestCase {

    private func source(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private let connectedAccounts = "FinanceTrack/Views/Settings/ConnectedAccountsView.swift"

    /// The body of one function in the view, from its declaration to the next `private func`.
    private func body(of signature: String, in file: String) throws -> String {
        guard let start = file.range(of: signature) else { throw XCTSkip("\(signature) not found") }
        let rest = file[start.lowerBound...]
        let afterDecl = rest.index(rest.startIndex, offsetBy: signature.count)
        let end = rest[afterDecl...].range(of: "\n    private func ")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    // MARK: - 20-second startup deadline (real behavior)

    func testStartupLimitIsTwentySeconds() {
        XCTAssertEqual(LinkAttemptTimeout.startupSeconds, 20)
    }

    func testTimeoutFiresEvenWhenTheWorkNeverFinishesAndIgnoresCancellation() async {
        // The work parks forever on a continuation nothing resumes, so it cannot honor cancellation.
        let started = Date()
        do {
            _ = try await LinkAttemptTimeout.run(seconds: 0.15) { () -> String in
                await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
                return "never"
            }
            XCTFail("must time out")
        } catch is LinkAttemptTimedOut {
            XCTAssertLessThan(Date().timeIntervalSince(started), 2, "the deadline must release the caller promptly")
        } catch {
            XCTFail("wrong error: \(error)")
        }
    }

    func testFastWorkReturnsItsValueWithoutTimingOut() async throws {
        let value = try await LinkAttemptTimeout.run(seconds: 5) { "link-ok" }
        XCTAssertEqual(value, "link-ok")
    }

    func testWorkErrorsPropagateUnchangedAndAreNotMistakenForTimeouts() async {
        struct Boom: Error {}
        do {
            _ = try await LinkAttemptTimeout.run(seconds: 5) { () -> String in throw Boom() }
            XCTFail("must throw")
        } catch is Boom {
        } catch { XCTFail("wrong error: \(error)") }
    }

    func testTimerArmedCallbackRunsExactlyOnce() async throws {
        final class Counter: @unchecked Sendable { var n = 0; let lock = NSLock(); func bump() { lock.lock(); n += 1; lock.unlock() } }
        let counter = Counter()
        _ = try await LinkAttemptTimeout.run(seconds: 5, onTimerArmed: { counter.bump() }) { 1 }
        XCTAssertEqual(counter.n, 1)
    }

    func testRetryWorksAfterATimeout() async throws {
        do {
            _ = try await LinkAttemptTimeout.run(seconds: 0.1) { () -> Int in
                try await Task.sleep(nanoseconds: 5_000_000_000); return 1
            }
            XCTFail("first attempt must time out")
        } catch is LinkAttemptTimedOut {}
        let second = try await LinkAttemptTimeout.run(seconds: 5) { 2 }
        XCTAssertEqual(second, 2, "a fresh tap after a timeout must run normally")
    }

    func testEachRunMakesExactlyOneRequestWithNoAutomaticRetry() async {
        final class Counter: @unchecked Sendable { var n = 0; let lock = NSLock(); func bump() { lock.lock(); n += 1; lock.unlock() } }
        let counter = Counter()
        _ = try? await LinkAttemptTimeout.run(seconds: 0.1) { () -> Int in
            counter.bump()
            try await Task.sleep(nanoseconds: 3_000_000_000)
            return 1
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(counter.n, 1, "one tap must be one request, even across a timeout")
    }

    func testALateFinishAfterTheTimeoutIsDiscardedWithoutCrashing() async {
        _ = try? await LinkAttemptTimeout.run(seconds: 0.05) { () -> Int in
            try? await Task.sleep(nanoseconds: 200_000_000); return 9
        }
        try? await Task.sleep(nanoseconds: 400_000_000) // let the loser finish; a double resume would trap
    }

    // MARK: - Diagnostic stages (real behavior, DEBUG)

    #if DEBUG
    func testStagesRecordInOrderAndKeepSeparateRequestDecodeHandlerAndPresentationSteps() {
        let d = PlaidLinkDiagnostics()
        let order: [PlaidLinkDiagnostics.Stage] = [
            .tapReceived, .requestingLinkToken, .sessionReady, .linkTokenResponseReceived,
            .linkTokenDecoded, .creatingHandler, .handlerCreated, .requestingPresentation, .presented,
        ]
        for stage in order {
            d.record(stage, httpStatus: stage == .linkTokenResponseReceived ? 200 : nil)
            XCTAssertEqual(d.stage, stage)
        }
        XCTAssertEqual(d.httpStatus, 200)
        XCTAssertTrue(d.handlerExists)
        XCTAssertTrue(d.presentationRequested)
    }

    func testRequestingPresentationIsNotTreatedAsProofLinkAppeared() {
        let d = PlaidLinkDiagnostics()
        d.record(.handlerCreated); d.record(.requestingPresentation)
        XCTAssertTrue(d.presentationRequested)
        XCTAssertNotEqual(d.stage, .presented, "only LinkKit's own onLoad may record .presented")
    }

    func testAFailureRemembersTheLastSuccessfulStage() {
        let d = PlaidLinkDiagnostics()
        d.record(.tapReceived); d.record(.requestingLinkToken); d.record(.sessionReady)
        d.record(.failed, errorCategory: "timeout")
        XCTAssertEqual(d.stage, .failed)
        XCTAssertEqual(d.stageBeforeFailure, .sessionReady, "stuck after Session Ready = the HTTP request was in flight")
        XCTAssertEqual(d.errorCategory, "timeout")
    }

    func testLateStagesFromAnAbandonedTaskCannotOverwriteWhereTheAttemptEnded() {
        let d = PlaidLinkDiagnostics()
        d.record(.requestingLinkToken); d.record(.failed, errorCategory: "timeout")
        d.record(.linkTokenResponseReceived, httpStatus: 200)
        XCTAssertEqual(d.stage, .failed)
        XCTAssertNil(d.httpStatus)
    }

    func testResetClearsEverythingSoARetryIsNeverConfusedWithTheLastAttempt() {
        let d = PlaidLinkDiagnostics()
        d.armTimeout(); d.fireTimeout()
        d.record(.handlerCreated); d.record(.requestingPresentation)
        d.record(.failed, httpStatus: 500, errorCategory: "server")
        d.reset()
        XCTAssertEqual(d.stage, .idle)
        XCTAssertNil(d.httpStatus); XCTAssertNil(d.errorCategory); XCTAssertNil(d.stageBeforeFailure)
        XCTAssertFalse(d.timeoutArmed); XCTAssertFalse(d.timeoutFired)
        XCTAssertFalse(d.handlerExists); XCTAssertFalse(d.presentationRequested)
        d.record(.tapReceived)
        XCTAssertEqual(d.stage, .tapReceived, "recording must work again after reset")
    }

    func testTimeoutFlagsAreRecordedSeparately() {
        let d = PlaidLinkDiagnostics()
        d.armTimeout()
        XCTAssertTrue(d.timeoutArmed); XCTAssertFalse(d.timeoutFired)
        d.fireTimeout()
        XCTAssertTrue(d.timeoutFired)
    }

    func testStagesRecordedFromABackgroundThreadArriveInOrderOnMain() {
        let d = PlaidLinkDiagnostics()
        let done = expectation(description: "recorded")
        DispatchQueue.global().async {
            d.record(.requestingLinkToken); d.record(.sessionReady); d.record(.linkTokenResponseReceived, httpStatus: 200)
            DispatchQueue.main.async { done.fulfill() }
        }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(d.stage, .linkTokenResponseReceived)
        XCTAssertEqual(d.httpStatus, 200)
    }

    func testCopyableDiagnosticsContainOnlySafeFieldsAndNoSecretShapes() {
        let d = PlaidLinkDiagnostics()
        for stage in [PlaidLinkDiagnostics.Stage.tapReceived, .requestingLinkToken, .sessionReady, .linkTokenResponseReceived] {
            d.record(stage, httpStatus: 200)
        }
        d.record(.failed, httpStatus: 401, errorCategory: "unauthorized")
        let text = d.copyableText
        let allowedLabels = ["Plaid Link Diagnostics", "Stage:", "Stalled After:", "Elapsed:", "HTTP Status:",
                             "Error Category:", "Timeout Armed:", "Timeout Fired:", "Handler Ready:", "Presentation Requested:"]
        for line in text.split(separator: "\n") {
            XCTAssertTrue(allowedLabels.contains { line.hasPrefix($0) }, "unexpected line in copied text: \(line)")
        }
        for secretShape in ["Bearer", "eyJ", "link-sandbox", "link-production", "public-", "access-", "sb_", "secret", "client_id"] {
            XCTAssertFalse(text.contains(secretShape), "\(secretShape) must never appear")
        }
    }

    func testTheRecorderHasNoStringFieldThatCouldHoldATokenOrBody() throws {
        let file = try source("FinanceTrack/Services/PlaidLinkDiagnostics.swift")
        // The only free-form String stored is the closed-set error category.
        let stored = file.split(separator: "\n").filter { $0.contains("private(set) var") }
        XCTAssertEqual(stored.filter { $0.contains("String") }.count, 1)
        XCTAssertTrue(file.hasPrefix("#if DEBUG"))
        XCTAssertTrue(file.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("#endif"))
    }
    #endif

    // MARK: - Wiring in the view (source structure — see class comment)

    func testEveryTerminalLinkPathGoesThroughTheOneCanonicalReset() throws {
        let file = try source(connectedAccounts)
        let start = try XCTUnwrap(file.range(of: "private func connect() async {"))
        let end = try XCTUnwrap(file.range(of: "private func handleLinkSuccess"))
        let region = String(file[start.lowerBound..<end.lowerBound])
        XCTAssertFalse(region.contains("connectionAttempt = .failed("), "Link start/cancel/error paths must use resetLinkAttempt")
        XCTAssertFalse(region.contains("connectionAttempt = .idle"))
        // timeout + error in connect, the same two in reconnect, two in Link's onExit
        // (error / cancelled), and one for handler-creation failure.
        XCTAssertEqual(region.components(separatedBy: "resetLinkAttempt(").count - 1, 7)
    }

    func testCanonicalResetClearsEveryPieceOfInFlightLinkState() throws {
        let file = try source(connectedAccounts)
        let reset = try body(of: "private func resetLinkAttempt(", in: file)
        for line in ["presentationWatchdog?.cancel()", "presentationWatchdog = nil", "isPresentingLink = false",
                     "linkSession = nil", "plaidConnection.hasActiveLinkFlow = false",
                     "linkReconnectingConnectionId = nil", "activeConnectionId = keepingActiveConnectionId",
                     "connectionAttempt = error.map { .failed($0) } ?? .idle"] {
            XCTAssertTrue(reset.contains(line), "reset must contain: \(line)")
        }
    }

    func testOneTapIsOneAttemptAndDuplicateTapsAreBlockedForBothNewAndReconnect() throws {
        let file = try source(connectedAccounts)
        let guardLine = "guard connectionAttempt != .requestingLinkToken, connectionAttempt != .exchangingToken else { return }"
        XCTAssertTrue(try body(of: "private func connect() async {", in: file).contains(guardLine))
        XCTAssertTrue(try body(of: "private func reconnect(", in: file).contains(guardLine))
        XCTAssertTrue(file.contains(".disabled(connectionAttempt == .requestingLinkToken || connectionAttempt == .exchangingToken)"))
    }

    func testBothTokenRequestsAreUnderTheTimeoutAndHaveATimeoutCatch() throws {
        let file = try source(connectedAccounts)
        for (name, call) in [("private func connect() async {", "backend.createLinkToken()"),
                             ("private func reconnect(", "backend.createUpdateLinkToken(")] {
            let fn = try body(of: name, in: file)
            XCTAssertTrue(fn.contains("requestLinkTokenWithTimeout"), "\(name) must use the timeout")
            XCTAssertTrue(fn.contains(call))
            XCTAssertTrue(fn.contains("catch is LinkAttemptTimedOut"))
            // Every line that calls the backend must be the timed wrapper's closure.
            for line in fn.split(separator: "\n") where line.contains("backend.create") {
                XCTAssertTrue(line.contains("requestLinkTokenWithTimeout"), "un-timed backend call: \(line)")
            }
            // One tap = one request: no loop around the request.
            XCTAssertFalse(fn.contains("while ") || fn.contains("for _ in") || fn.contains("repeat {"), "\(name) must not loop/retry")
            XCTAssertEqual(fn.components(separatedBy: "backend.create").count - 1, 1, "exactly one token request per attempt")
        }
    }

    func testPresentationWatchdogArmsAfterThePresentationRequestAndIsCancelledByLinkLoad() throws {
        let file = try source(connectedAccounts)
        let present = try body(of: "private func presentLink(withToken", in: file)
        let flagIndex = try XCTUnwrap(present.range(of: "isPresentingLink = true"))
        let armIndex = try XCTUnwrap(present.range(of: "armPresentationWatchdog()"))
        XCTAssertLessThan(flagIndex.lowerBound, armIndex.lowerBound)
        let onLoad = try XCTUnwrap(present.range(of: "onLoad: {"))
        XCTAssertTrue(String(present[onLoad.lowerBound...]).prefix(900).contains("presentationWatchdog?.cancel()"))
        let watchdog = try body(of: "private func armPresentationWatchdog()", in: file)
        XCTAssertTrue(watchdog.contains("LinkAttemptTimeout.startupSeconds"))
        XCTAssertTrue(watchdog.contains("resetLinkAttempt("), "a Link that never appears must recover, not stay on Connecting")
    }

    func testPresentedIsRecordedOnlyFromLinkKitsOnLoadNeverFromTheSheetFlag() throws {
        let file = try source(connectedAccounts)
        XCTAssertEqual(file.components(separatedBy: "record(.presented)").count - 1, 1)
        let present = try body(of: "private func presentLink(withToken", in: file)
        let onLoad = try XCTUnwrap(present.range(of: "onLoad: {"))
        XCTAssertTrue(String(present[onLoad.lowerBound...]).prefix(900).contains("record(.presented)"))
    }

    func testSheetDismissedWithoutAnExitCallbackStillRecovers() throws {
        let file = try source(connectedAccounts)
        XCTAssertTrue(file.contains(".sheet(isPresented: $isPresentingLink, onDismiss:"))
        XCTAssertTrue(file.contains("if connectionAttempt == .requestingLinkToken { resetLinkAttempt() }"))
    }

    func testSuccessMarksExchangingSynchronouslySoDismissRecoveryCannotResetIt() throws {
        let file = try source(connectedAccounts)
        let present = try body(of: "private func presentLink(withToken", in: file)
        let success = try XCTUnwrap(present.range(of: "onSuccess:"))
        let task = try XCTUnwrap(present.range(of: "Task {", range: success.upperBound..<present.endIndex))
        let marker = try XCTUnwrap(present.range(of: "connectionAttempt = .exchangingToken", range: success.upperBound..<present.endIndex))
        XCTAssertLessThan(marker.lowerBound, task.lowerBound)
    }

    func testHandlerCreationFailureResetsWithAUsefulMessage() throws {
        let present = try body(of: "private func presentLink(withToken", in: try source(connectedAccounts))
        XCTAssertTrue(present.contains("link_handler_creation"))
        XCTAssertTrue(present.contains("The bank connection screen couldn't be opened. Please try again."))
        XCTAssertTrue(present.contains("PlaidLinkDiagnostics.shared.record(.creatingHandler)"))
        XCTAssertTrue(present.contains("PlaidLinkDiagnostics.shared.record(.handlerCreated)"))
    }

    func testAuthSessionAndBackendOutcomesAreRecordedWithoutBodiesOrTokens() throws {
        let file = try source("FinanceTrack/Sync/PlaidBackendService.swift")
        for stage in [".requestingLinkToken", ".sessionReady", ".linkTokenResponseReceived", ".linkTokenDecoded"] {
            XCTAssertTrue(file.contains("PlaidLinkDiagnostics.shared.record(\(stage)"), stage)
        }
        XCTAssertTrue(file.contains("errorCategory: \"unauthorized\""), "a missing session must be a recorded, user-visible failure")
        let diagLines = file.split(separator: "\n").filter { $0.contains("PlaidLinkDiagnostics") }
        for line in diagLines {
            XCTAssertFalse(line.contains("accessToken") || line.contains("data") || line.contains("request."), "diagnostics must never receive a token or body: \(line)")
        }
    }

    // MARK: - DEBUG-only exclusion from Release

    /// Every reference to the recorder, the panel and its helpers must sit inside `#if DEBUG`.
    func testEveryDiagnosticReferenceIsInsideADebugBlock() throws {
        for path in [connectedAccounts, "FinanceTrack/Sync/PlaidBackendService.swift"] {
            var stack: [Bool] = []
            for (number, line) in try source(path).split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("#if") { stack.append(t.hasPrefix("#if DEBUG")) }
                else if t == "#endif" { _ = stack.popLast() }
                if t.hasPrefix("//") || t.hasPrefix("///") { continue }
                if t.contains("PlaidLinkDiagnostics") || t.contains("plaidLinkDiagnosticsPanel") || t.contains("didCopyDiagnostics") {
                    XCTAssertTrue(stack.contains(true), "\(path):\(number + 1) references diagnostics outside #if DEBUG: \(t)")
                }
            }
        }
    }

    func testDiagnosticPanelExistsInDebugAndShowsTheRequiredRows() throws {
        let file = try source(connectedAccounts)
        for row in ["\"Stage\"", "\"Elapsed\"", "\"HTTP Status\"", "\"Timeout Armed\"", "\"Timeout Fired\"",
                    "\"Handler Ready\"", "\"Presentation Requested\"", "\"Error Category\"", "Copy Diagnostics"] {
            XCTAssertTrue(file.contains(row), row)
        }
        XCTAssertTrue(file.contains("UIPasteboard.general.string = diagnostics.copyableText"), "copy must use the safe text only")
    }

    // MARK: - Presentation hierarchy and untouched configuration

    func testConnectedAccountsIsPresentedFullScreenFromAccountSettingsToAvoidNestedSheets() throws {
        let file = try source("FinanceTrack/Views/Settings/AccountSettingsView.swift")
        XCTAssertTrue(file.contains(".fullScreenCover(isPresented: $isPresentingConnectedAccounts)"))
        XCTAssertFalse(file.contains(".sheet(isPresented: $isPresentingConnectedAccounts)"))
        // Newer work in the same file is still there.
        XCTAssertTrue(file.contains("primaryPlanSettings"))
        XCTAssertTrue(file.contains("isPresentingAccountViewOrder"))
        XCTAssertTrue(try source(connectedAccounts).contains("Button(\"Done\") { dismiss() }"), "a full-screen cover must keep its own close button")
    }

    func testPlaidProductConfigurationIsUntouched() throws {
        let file = try source("supabase/functions/create-link-token/index.ts")
        XCTAssertTrue(file.contains("products: [\"transactions\"]"))
        XCTAssertTrue(file.contains("redirect_uri: PLAID_OAUTH_REDIRECT_URI"))
        XCTAssertTrue(file.contains("webhook: buildPlaidWebhookUrl()"))
        XCTAssertFalse(file.contains("investments"))
        XCTAssertFalse(file.contains("optional_products"))
        XCTAssertFalse(file.contains("additional_consented_products"))
    }
}
