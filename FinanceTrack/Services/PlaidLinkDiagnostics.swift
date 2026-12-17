#if DEBUG
import Foundation
import Observation

/// PHYSICAL-DEVICE DIAGNOSTICS — a single, DEBUG-only recorder for the Add Account / Plaid Link
/// flow, so the exact last stage reached can be read on an iPhone with no Xcode console attached.
/// `ConnectedAccountsView` renders the current snapshot as an on-screen panel. This whole file is
/// compiled out of Release builds.
///
/// SAFETY: every stored field is a stage name, a `Date`, a `Bool`, an HTTP status `Int`, or a
/// closed-set error-category `String`. There is structurally nowhere to put a link token, access
/// token, public token, JWT, key, or response body, and `copyableText` is built from exactly
/// those fields.
///
/// Stage meanings, in order — "stuck at X" means X was the last thing that happened:
/// - `tapReceived`: the button action ran.
/// - `requestingLinkToken`: the backend call began. Stuck HERE = obtaining the signed-in session.
/// - `sessionReady`: a session token was obtained. Stuck HERE = the HTTP request is in flight.
/// - `linkTokenResponseReceived`: an HTTP response arrived (see `httpStatus`).
/// - `linkTokenDecoded`: the response parsed into a link token.
/// - `creatingHandler` / `handlerCreated`: LinkKit session creation started / succeeded.
/// - `requestingPresentation`: the sheet was asked to open. NOT proof Link appeared.
/// - `presented`: LinkKit's own `onLoad` fired — the only proof Link's content actually loaded.
@Observable
final class PlaidLinkDiagnostics: @unchecked Sendable {
    static let shared = PlaidLinkDiagnostics()
    init() {}

    enum Stage: String {
        case idle, tapReceived, sessionReady, requestingLinkToken, linkTokenResponseReceived
        case linkTokenDecoded, creatingHandler, handlerCreated, requestingPresentation
        case presented, exited, failed

        var displayName: String {
            switch self {
            case .idle: return "Idle"
            case .tapReceived: return "Tap Received"
            case .sessionReady: return "Session Ready"
            case .requestingLinkToken: return "Requesting Link Token"
            case .linkTokenResponseReceived: return "Link Token Response Received"
            case .linkTokenDecoded: return "Link Token Decoded"
            case .creatingHandler: return "Creating Handler"
            case .handlerCreated: return "Handler Created"
            case .requestingPresentation: return "Requesting Presentation"
            case .presented: return "Presented (Link Loaded)"
            case .exited: return "Exited"
            case .failed: return "Failed"
            }
        }
    }

    private(set) var stage: Stage = .idle
    /// The stage the attempt had reached when it failed — the answer to "where did it stall".
    private(set) var stageBeforeFailure: Stage?
    private(set) var startedAt: Date?
    private(set) var lastUpdatedAt: Date?
    private(set) var httpStatus: Int?
    private(set) var errorCategory: String?
    private(set) var timeoutArmed = false
    private(set) var timeoutFired = false
    private(set) var handlerExists = false
    private(set) var presentationRequested = false

    var isTerminal: Bool { stage == .failed || stage == .exited }

    /// Milliseconds from the first stage to the last recorded one.
    var elapsedMilliseconds: Int? {
        guard let startedAt, let lastUpdatedAt else { return nil }
        return Int(lastUpdatedAt.timeIntervalSince(startedAt) * 1000)
    }

    /// A fresh attempt — clears every field so a retry can never be confused with the last one.
    func reset() {
        apply { $0.clear() }
    }

    func record(_ stage: Stage, httpStatus: Int? = nil, errorCategory: String? = nil) {
        apply { $0.update(stage, httpStatus: httpStatus, errorCategory: errorCategory) }
    }

    func armTimeout() { apply { $0.timeoutArmed = true } }
    func fireTimeout() { apply { $0.timeoutFired = true } }

    /// Safe, copy-pasteable plain text — every field is already restricted to non-sensitive metadata.
    var copyableText: String {
        """
        Plaid Link Diagnostics
        Stage: \(stage.displayName)
        Stalled After: \(stageBeforeFailure?.displayName ?? "—")
        Elapsed: \(elapsedMilliseconds.map { "\($0)ms" } ?? "—")
        HTTP Status: \(httpStatus.map(String.init) ?? "—")
        Error Category: \(errorCategory ?? "None")
        Timeout Armed: \(timeoutArmed ? "Yes" : "No")
        Timeout Fired: \(timeoutFired ? "Yes" : "No")
        Handler Ready: \(handlerExists ? "Yes" : "No")
        Presentation Requested: \(presentationRequested ? "Yes" : "No")
        """
    }

    // MARK: - Thread safety
    // `SupabasePlaidBackendService.post` records from a background executor; the observed state is
    // read by SwiftUI on the main thread. Main-thread callers apply immediately; others hop to the
    // main queue (FIFO, so an attempt's stages stay in order).
    private func apply(_ change: @escaping (PlaidLinkDiagnostics) -> Void) {
        if Thread.isMainThread { change(self) }
        else { DispatchQueue.main.async { change(self) } }
    }

    private func clear() {
        stage = .idle; stageBeforeFailure = nil; startedAt = nil; lastUpdatedAt = nil
        httpStatus = nil; errorCategory = nil; timeoutArmed = false; timeoutFired = false
        handlerExists = false; presentationRequested = false
    }

    private func update(_ newStage: Stage, httpStatus: Int?, errorCategory: String?) {
        // Once an attempt has ended, a late stage from a cancelled/abandoned task must not
        // overwrite where it actually stopped. `reset()` (a new tap) re-opens recording.
        guard !isTerminal else { return }
        let now = Date()
        if startedAt == nil { startedAt = now }
        if newStage == .failed { stageBeforeFailure = stage }
        stage = newStage
        lastUpdatedAt = now
        if let httpStatus { self.httpStatus = httpStatus }
        if let errorCategory { self.errorCategory = errorCategory }
        if newStage == .handlerCreated { handlerExists = true }
        if newStage == .requestingPresentation { presentationRequested = true }
    }
}
#endif
