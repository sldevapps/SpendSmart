#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// The AI-first execution path, independent of FoundationModels so it can be tested with a simulated
/// responder (clearly labelled as simulated in the tests) and run for real with the Apple one.
///
///   question → model (reads the question, picks tools) → SpendAIToolbox (validated, read-only)
///            → verified tool text → model words the answer → AnswerVerifier → reply
///
/// If the model is unavailable, fails, times out, answers without grounding, or states a figure no tool
/// returned, the deterministic fallback (or the tools' own verified headlines) answers instead — and
/// the route is recorded so nothing deterministic is ever presented as model output.

enum SpendAIResponderError: Error, Equatable {
    case contextExceeded
    case timedOut
    case failed(String)
}

protocol SpendAIToolCallingResponder: AnyObject, Sendable {
    /// Runs the model on `question`; the model calls tools on the shared toolbox itself.
    func respond(to question: String) async throws -> String
    /// Starts a fresh model transcript (context exhausted, new conversation).
    func resetTranscript()
}

enum SpendAIRoute: Equatable, Sendable {
    /// The model interpreted the question and worded the answer from verified tool results.
    case aiFirst
    /// The model's wording contained something unverified, so the tools' own verified sentences were used.
    case aiFirstCorrected(reason: String)
    /// The deterministic path answered (no model involvement in the answer).
    case fallback(reason: String)

    var label: String {
        switch self {
        case .aiFirst: return "AI-first"
        case .aiFirstCorrected(let r): return "AI-first (answer corrected: \(r))"
        case .fallback(let r): return "Deterministic fallback (\(r))"
        }
    }
}

struct SpendAIExecutionReport: Sendable, Equatable {
    var route: SpendAIRoute
    var modelInvoked: Bool
    var toolCalls: [SpendAIToolRecorder.Call]
    var totalMilliseconds: Int
    var modelMilliseconds: Int
    var toolMilliseconds: Int
    var validationFailures: [String]
    /// How many times the model was asked to redo a query that dropped an explicit constraint (bounded at 1).
    var correctionAttempts: Int = 0
    /// Structured shape of every record search that ran (non-sensitive fields + sensitive fields kept in memory only).
    var traces: [SpendAIQueryTrace] = []
    /// "available" / "unavailable (reason)" as seen when the question was asked.
    var modelAvailability: String = "unknown"
    /// Overall query validation outcome for the question.
    var queryValidation: String = "not applicable"
}

final class SpendAIAIFirstCoordinator: @unchecked Sendable {
    struct Result: Sendable {
        let answer: String
        let followUp: SpendAIFollowUpContext?
        let report: SpendAIExecutionReport
    }

    typealias Fallback = @Sendable (_ question: String, _ followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryOrchestrator.Outcome

    let toolbox: SpendAIToolbox
    private let responder: any SpendAIToolCallingResponder
    private let fallback: Fallback
    private let timeoutSeconds: Double
    /// Reported in the DEBUG diagnostics only.
    var availabilityDescription: @Sendable () -> String = { "unknown" }

    init(toolbox: SpendAIToolbox, responder: any SpendAIToolCallingResponder, timeoutSeconds: Double = 60, fallback: @escaping Fallback) {
        self.toolbox = toolbox
        self.responder = responder
        self.timeoutSeconds = timeoutSeconds
        self.fallback = fallback
    }

    func resetConversation() {
        responder.resetTranscript()
        toolbox.recorder.resetConversation()
    }

    func answer(_ question: String, followUp: SpendAIFollowUpContext?) async throws -> Result {
        let started = DispatchTime.now()
        func elapsed() -> Int { Int(Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000) }
        toolbox.recorder.beginTurn()

        var failures: [String] = []
        var reply: String?
        var modelMs = 0
        let modelStart = DispatchTime.now()
        do {
            reply = try await withTimeout { try await self.responder.respond(to: question) }
        } catch SpendAIResponderError.contextExceeded {
            // One clean retry against a fresh transcript, then give up to the fallback.
            responder.resetTranscript()
            toolbox.recorder.beginTurn()
            do { reply = try await withTimeout { try await self.responder.respond(to: question) } }
            catch { failures.append("context window exceeded twice") }
        } catch is CancellationError {
            throw CancellationError()
        } catch SpendAIResponderError.timedOut {
            failures.append("model timed out after \(Int(timeoutSeconds))s")
        } catch {
            failures.append("model error: \(Self.describe(error))")
        }
        modelMs = Int(Double(DispatchTime.now().uptimeNanoseconds - modelStart.uptimeNanoseconds) / 1_000_000)

        // Query-to-result validation: an amount the user literally wrote must have been applied as a typed
        // amount filter. If the model dropped it (or demoted it to a text search), ask it ONCE to redo the query.
        var corrections = 0
        var queryValidation = "not applicable"
        func unpreserved() -> [Decimal] {
            let searches = toolbox.recorder.outputs.filter { $0.toolName == "searchRecords" }
            return SpendAIQuestionConstraints.unpreservedAmounts(
                question: question, appliedFilters: searches.filter { !$0.isError }.map(\.appliedAmountFilter), searchedRecords: !searches.isEmpty)
        }
        if reply != nil, !unpreserved().isEmpty {
            corrections = 1
            let missing = unpreserved().map { CurrencyFormat.string(from: $0) }.joined(separator: ", ")
            failures.append("query dropped a stated amount (\(unpreserved().count)); correction requested")
            toolbox.recorder.restartTurn()
            let nudge = "CORRECTION NEEDED. The user asked: \"\(question)\". They stated the dollar amount \(missing), but your search did not apply it as a typed amount filter. Search again using amountComparison and amount (not payeeOrText), then answer from that result only."
            do {
                reply = try await withTimeout { try await self.responder.respond(to: nudge) }
            } catch {
                reply = nil
                failures.append("correction attempt failed")
            }
            if reply != nil, !unpreserved().isEmpty {
                queryValidation = "FAILED: stated amount not applied as an amount filter after correction"
                failures.append("stated amount still not applied after correction")
                reply = nil
            } else if reply != nil { queryValidation = "passed after one correction" }
        } else if !toolbox.recorder.outputs.filter({ $0.toolName == "searchRecords" }).isEmpty {
            queryValidation = toolbox.recorder.traces.allSatisfy { $0.validation == "passed" } ? "passed" : "see traces"
        }

        let calls = toolbox.recorder.calls
        let toolMs = calls.reduce(0) { $0 + $1.milliseconds }
        func report(_ route: SpendAIRoute, modelInvoked: Bool = true) -> SpendAIExecutionReport {
            var r = SpendAIExecutionReport(route: route, modelInvoked: modelInvoked, toolCalls: calls, totalMilliseconds: elapsed(),
                                           modelMilliseconds: modelMs, toolMilliseconds: toolMs, validationFailures: failures)
            r.correctionAttempts = corrections
            r.traces = toolbox.recorder.traces
            r.modelAvailability = availabilityDescription()
            r.queryValidation = queryValidation
            return r
        }

        if let text = reply?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let hadGroundedCall = calls.contains { !$0.isError }
            // An ungrounded answer that states any number is never trusted.
            if !hadGroundedCall, text.contains(where: \.isNumber) || !SpendAIAnswerVerifier.claimedCounts(in: text).isEmpty {
                failures.append("answered with figures but called no tool")
            } else {
                switch SpendAIAnswerVerifier.verify(reply: text, question: question, recorder: toolbox.recorder) {
                case .verified:
                    let result = Result(answer: text, followUp: nil, report: report(.aiFirst))
                    Self.trace(result.report)
                    return result
                case .unverifiedAmounts(let amounts):
                    failures.append("unverified amounts in wording: \(amounts.count)")
                    if let safe = SpendAIAnswerVerifier.safeAnswer(from: toolbox.recorder) {
                        let result = Result(answer: safe, followUp: nil, report: report(.aiFirstCorrected(reason: "amount not returned by any tool")))
                        Self.trace(result.report)
                        return result
                    }
                case .unverifiedCounts(let counts):
                    failures.append("unverified record counts in wording: \(counts)")
                    if let safe = SpendAIAnswerVerifier.safeAnswer(from: toolbox.recorder) {
                        let result = Result(answer: safe, followUp: nil, report: report(.aiFirstCorrected(reason: "record count not returned by any tool")))
                        Self.trace(result.report)
                        return result
                    }
                case .unverifiedChecks(let checks):
                    failures.append("unverified check numbers in wording: \(checks.count)")
                    if let safe = SpendAIAnswerVerifier.safeAnswer(from: toolbox.recorder) {
                        let result = Result(answer: safe, followUp: nil, report: report(.aiFirstCorrected(reason: "check number not returned by any tool")))
                        Self.trace(result.report)
                        return result
                    }
                case .numbersWithoutTools:
                    failures.append("figures without tool results")
                }
            }
        } else if reply != nil {
            failures.append("empty model reply")
        }

        // Deterministic fallback — honest about being one.
        let reason = failures.last ?? "model produced no usable answer"
        let outcome = try await fallback(question, followUp)
        let result = Result(answer: outcome.answer, followUp: outcome.followUp, report: report(.fallback(reason: reason), modelInvoked: reply != nil || !failures.isEmpty))
        Self.trace(result.report)
        return result
    }

    private func withTimeout(_ work: @escaping @Sendable () async throws -> String) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await work() }
            let seconds = timeoutSeconds
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw SpendAIResponderError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw SpendAIResponderError.failed("no result") }
            return first
        }
    }

    private static func describe(_ error: Error) -> String {
        if case SpendAIResponderError.failed(let m) = error { return m }
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }

    private static func trace(_ report: SpendAIExecutionReport) {
        #if DEBUG
        SpendAIDiagnostics.record(report)
        #endif
    }
}

#if DEBUG
/// DEBUG-ONLY. Records the shape of each answer's execution — route, tool names, counts, timings and
/// validation outcomes. It never stores or prints a question, an amount, a payee, an account or any
/// stored text. Compiled out of Release builds entirely.
@Observable
final class SpendAIDiagnostics {
    static let shared = SpendAIDiagnostics()
    private(set) var history: [SpendAIExecutionReport] = []

    static func record(_ report: SpendAIExecutionReport) {
        let tools = report.toolCalls.map { "\($0.tool)\($0.isError ? "!" : "")" }.joined(separator: ",")
        print("[SpendAI] route=\(report.route.label) modelInvoked=\(report.modelInvoked) tools=[\(tools)] calls=\(report.toolCalls.count) total=\(report.totalMilliseconds)ms model=\(report.modelMilliseconds)ms tools=\(report.toolMilliseconds)ms validation=\(report.validationFailures) queryValidation=\(report.queryValidation) corrections=\(report.correctionAttempts)")
        for t in report.traces { print("[SpendAI]   \(t.redactedSummary)") }
        DispatchQueue.main.async {
            shared.history.append(report)
            if shared.history.count > 20 { shared.history.removeFirst() }
        }
    }

    /// A copyable summary with NO payees, memos, balances, account names, account numbers, amounts or dates.
    static func redactedSummary(for r: SpendAIExecutionReport) -> String {
        var out: [String] = []
        out.append("SpendAI diagnostic (redacted)")
        out.append("route: \(r.route.label)")
        out.append("model availability: \(r.modelAvailability); model invoked: \(r.modelInvoked ? "yes" : "no")")
        out.append("tools: " + (r.toolCalls.isEmpty ? "none" : r.toolCalls.map { "\($0.tool)\($0.isError ? " (error)" : "")\($0.recordCount.map { " n=\($0)" } ?? "")" }.joined(separator: ", ")))
        for (i, t) in r.traces.enumerated() { out.append("query \(i + 1): \(t.redactedSummary)") }
        out.append("query validation: \(r.queryValidation); correction attempts: \(r.correctionAttempts)")
        out.append("validation notes: \(r.validationFailures.isEmpty ? "none" : r.validationFailures.joined(separator: " | "))")
        if case .fallback(let reason) = r.route { out.append("fallback reason: \(reason)") }
        out.append("duration: total \(r.totalMilliseconds) ms, model \(r.modelMilliseconds) ms, tools \(r.toolMilliseconds) ms")
        return out.joined(separator: "\n")
    }

    var lastSummary: String? {
        guard let r = history.last else { return nil }
        let tools = r.toolCalls.map(\.tool).joined(separator: ", ")
        return "\(r.route.label) · model \(r.modelInvoked ? "used" : "not used") · tools: \(tools.isEmpty ? "none" : tools) · \(r.totalMilliseconds) ms"
    }
}
#endif
#endif
