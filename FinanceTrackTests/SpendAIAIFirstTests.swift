import XCTest
import FoundationModels
@testable import FinanceTrack

/// SPENDAI AI-FIRST COORDINATOR.
///
/// HONESTY NOTE — two kinds of test live here and they are never mixed:
///  • "SIMULATED" tests drive the coordinator with a scripted `SpendAIToolCallingResponder` that calls the
///    real toolbox the way a model would. They verify the coordinator, verifier, fallback and conversation
///    handling. They say NOTHING about whether Apple's on-device model chooses tools well.
///  • "LIVE" tests use the real `LanguageModelSession` and only run when the host reports the model
///    available; otherwise they are skipped with the reason, never faked.
@MainActor
final class SpendAIAIFirstTests: XCTestCase {

    // MARK: scripted responder (SIMULATED — not a model)

    final class ScriptedResponder: SpendAIToolCallingResponder, @unchecked Sendable {
        var script: [(String) async throws -> String] = []
        private(set) var asked: [String] = []
        private(set) var resets = 0
        func respond(to question: String) async throws -> String {
            asked.append(question)
            guard !script.isEmpty else { return "" }
            return try await script.removeFirst()(question)
        }
        func resetTranscript() { resets += 1 }
    }

    private func make(_ responder: ScriptedResponder, timeout: Double = 5, fallbackAnswer: String = "FALLBACK-ANSWER") -> (SpendAIAIFirstCoordinator, SpendAIToolbox) {
        let context = SpendAIHeldOutLedger.makeContext()
        let toolbox = SpendAIToolbox(contextBox: AskSpendSmartToolContextBox(context), sharedAggregates: nil)
        let coordinator = SpendAIAIFirstCoordinator(toolbox: toolbox, responder: responder, timeoutSeconds: timeout) { _, _ in
            SpendAIQueryOrchestrator.Outcome(answer: fallbackAnswer, followUp: nil)
        }
        return (coordinator, toolbox)
    }

    func testSimulatedGroundedAnswerIsAcceptedAsAIFirst() async throws {
        let responder = ScriptedResponder()
        let (c, tb) = make(responder)
        responder.script = [{ _ in
            let out = tb.searchRecords(.init(payeeOrText: "Brightwater", periodPhrase: "all time"))
            return "Here is what I found. " + out.headline
        }]
        let r = try await c.answer("how much did I pay Brightwater", followUp: nil)
        XCTAssertEqual(r.report.route, .aiFirst)
        XCTAssertTrue(r.report.modelInvoked)
        XCTAssertEqual(r.report.toolCalls.map(\.tool), ["searchRecords"])
        XCTAssertTrue(r.answer.contains("$2,150.00"), r.answer)
    }

    func testSimulatedInventedFigureIsReplacedByVerifiedToolSentence() async throws {
        let responder = ScriptedResponder()
        let (c, tb) = make(responder)
        responder.script = [{ _ in _ = tb.searchRecords(.init(payeeOrText: "Brightwater")); return "You paid Brightwater Roofing $9,999.00." }]
        let r = try await c.answer("how much did I pay Brightwater", followUp: nil)
        guard case .aiFirstCorrected = r.report.route else { return XCTFail("expected corrected, got \(r.report.route)") }
        XCTAssertFalse(r.answer.contains("9,999"))
        XCTAssertTrue(r.answer.contains("$2,150.00"))
        XCTAssertFalse(r.report.validationFailures.isEmpty)
    }

    func testSimulatedNumbersWithoutAnyToolCallFallBackAndAreLabelledAsFallback() async throws {
        let responder = ScriptedResponder()
        let (c, _) = make(responder)
        responder.script = [{ _ in "You have $5,400.00 in checking." }]
        let r = try await c.answer("balance?", followUp: nil)
        guard case .fallback = r.report.route else { return XCTFail("route \(r.report.route)") }
        XCTAssertEqual(r.answer, "FALLBACK-ANSWER")
        XCTAssertFalse(r.answer.contains("5,400"))
    }

    func testSimulatedConversationalReplyWithoutNumbersNeedsNoTool() async throws {
        let responder = ScriptedResponder()
        let (c, _) = make(responder)
        responder.script = [{ _ in "Hi! I can look up your entries, bills, budget and savings." }]
        let r = try await c.answer("hello", followUp: nil)
        XCTAssertEqual(r.report.route, .aiFirst)
        XCTAssertTrue(r.report.toolCalls.isEmpty)
    }

    func testSimulatedModelFailureTimeoutAndEmptyReplyAllFallBack() async throws {
        for (label, step) in [("throws", { (_: String) async throws -> String in throw SpendAIResponderError.failed("boom") }),
                              ("empty", { (_: String) async throws -> String in "   " }),
                              ("slow", { (_: String) async throws -> String in try await Task.sleep(nanoseconds: 3_000_000_000); return "late" })] {
            let responder = ScriptedResponder()
            let (c, _) = make(responder, timeout: label == "slow" ? 0.2 : 5)
            responder.script = [step]
            let r = try await c.answer("anything", followUp: nil)
            guard case .fallback = r.report.route else { return XCTFail("\(label): \(r.report.route)") }
            XCTAssertEqual(r.answer, "FALLBACK-ANSWER", label)
            XCTAssertFalse(r.report.validationFailures.isEmpty, label)
        }
    }

    func testSimulatedContextOverflowResetsTranscriptAndRetriesOnce() async throws {
        let responder = ScriptedResponder()
        let (c, _) = make(responder)
        responder.script = [{ _ in throw SpendAIResponderError.contextExceeded }, { _ in "Fine." }]
        let r = try await c.answer("q", followUp: nil)
        XCTAssertEqual(responder.resets, 1)
        XCTAssertEqual(responder.asked.count, 2)
        XCTAssertEqual(r.report.route, .aiFirst)
        let twice = ScriptedResponder()
        let (c2, _) = make(twice)
        twice.script = [{ _ in throw SpendAIResponderError.contextExceeded }, { _ in throw SpendAIResponderError.contextExceeded }]
        let r2 = try await c2.answer("q", followUp: nil)
        XCTAssertEqual(twice.asked.count, 2, "retries are bounded to one")
        guard case .fallback = r2.report.route else { return XCTFail() }
    }

    func testSimulatedNewConversationClearsKnownFiguresAndTranscript() async throws {
        let responder = ScriptedResponder()
        let (c, tb) = make(responder)
        responder.script = [{ _ in _ = tb.searchRecords(.init(payeeOrText: "Brightwater")); return "Paid $2,150.00." }]
        _ = try await c.answer("q", followUp: nil)
        XCTAssertFalse(tb.recorder.knownAmounts.isEmpty)
        c.resetConversation()
        XCTAssertTrue(tb.recorder.knownAmounts.isEmpty)
        XCTAssertEqual(responder.resets, 1)
    }

    func testSimulatedEachQuestionStartsAFreshToolBudget() async throws {
        let responder = ScriptedResponder()
        let (c, tb) = make(responder)
        for _ in 0..<3 {
            responder.script = [{ _ in for _ in 0..<SpendAIToolbox.maxToolCallsPerQuestion { _ = tb.listAccounts(nameQuery: nil) }; return "Listed." }]
            let r = try await c.answer("q", followUp: nil)
            XCTAssertEqual(r.report.toolCalls.count, SpendAIToolbox.maxToolCallsPerQuestion)
            XCTAssertFalse(r.report.toolCalls.contains { $0.isError })
        }
    }

    // MARK: LIVE Foundation Models (skipped, with the reason, when the host cannot run it)

    /// `availability == .available` is necessary but NOT sufficient: the iOS Simulator on a Mac can report
    /// `.available` and then fail every generation with an inference-host error. So this also performs one
    /// tiny real generation, and skips (with the real error) if that fails — otherwise a "live" run would
    /// silently be the deterministic fallback.
    private func requireLiveModel() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("LIVE: OS older than iOS 26 — Foundation Models cannot run.") }
        let availability = SystemLanguageModel.default.availability
        guard case .available = availability else {
            throw XCTSkip("LIVE: SystemLanguageModel.default.availability = \(availability). The real on-device model is not available on this host, so nothing below was run live.")
        }
        do {
            let probe = LanguageModelSession(instructions: "Reply with one word.")
            _ = try await probe.respond(to: "Say OK.")
        } catch {
            let ns = error as NSError
            throw XCTSkip("LIVE: availability reports .available but a real generation FAILED on this host (\(ns.domain) code \(ns.code): \(ns.localizedDescription.prefix(160))). The live model cannot be exercised here; use a physical device. Nothing below ran live.")
        }
    }

    @available(iOS 26.0, *)
    private func liveCoordinator(context: AskSpendSmartToolContext) -> (SpendAIAIFirstCoordinator, SpendAIToolbox) {
        let box = AskSpendSmartToolContextBox(context)
        let toolbox = SpendAIToolbox(contextBox: box, sharedAggregates: nil)
        let instructions = SpendAIInstructions.build(todayDescription: context.currentDateForModelGrounding,
                                                     weekStartsOnSunday: context.weekStartsOnSundayPreference, screenHint: "")
        let c = SpendAIAIFirstCoordinator(toolbox: toolbox, responder: AppleToolCallingResponder(toolbox: toolbox, instructions: instructions), timeoutSeconds: 120) { q, f in
            try await SpendAIQueryOrchestrator.handle(question: q, context: context, now: SpendAIHeldOutLedger.now, followUp: f,
                                                      planner: SpendAIHeldOutEvaluationTests.NoPlannerPublic(), wording: SpendAIHeldOutEvaluationTests.NoWordingPublic())
        }
        return (c, toolbox)
    }

    func testLiveModelReportsAvailabilityAndCanCallATool() async throws {
        try await requireLiveModel()
        guard #available(iOS 26.0, *) else { return }
        let (c, _) = liveCoordinator(context: SpendAIHeldOutLedger.makeContext())
        let r = try await c.answer("Which accounts do I have?", followUp: nil)
        print("[LIVE] route=\(r.report.route.label) tools=\(r.report.toolCalls.map(\.tool)) ms=\(r.report.totalMilliseconds)")
        XCTAssertTrue(r.report.modelInvoked)
        XCTAssertFalse(r.report.toolCalls.isEmpty, "the live model should have called a tool for a question about the user's data")
    }

    /// The held-out set through the REAL model. Report-only: the table is the evidence.
    func testLiveModelOnHeldOutSet() async throws {
        try await requireLiveModel()
        guard #available(iOS 26.0, *) else { return }
        var rows: [String] = []
        var passed = 0, aiFirst = 0, corrected = 0, fellBack = 0
        for c in SpendAIHeldOutCases.all {
            let (coordinator, _) = liveCoordinator(context: SpendAIHeldOutLedger.makeContext())
            var last: SpendAIAIFirstCoordinator.Result?
            var followUp: SpendAIFollowUpContext?
            for turn in c.turns {
                do { let r = try await coordinator.answer(turn, followUp: followUp); followUp = r.followUp; last = r } catch { last = nil }
            }
            guard let last else { rows.append("\(c.id)\tERROR"); continue }
            let (ok, why) = SpendAIHeldOutEvaluationTests.judge(c, reply: last.answer)
            if ok { passed += 1 }
            switch last.report.route { case .aiFirst: aiFirst += 1; case .aiFirstCorrected: corrected += 1; case .fallback: fellBack += 1 }
            rows.append("\(c.id)\t\(c.kind)\t\(ok ? "PASS" : "FAIL")\t\(last.report.route.label)\ttools=\(last.report.toolCalls.map(\.tool).joined(separator: ","))\t\(last.report.totalMilliseconds)ms\t\(why)\t\(last.answer.replacingOccurrences(of: "\n", with: " ").prefix(160))")
        }
        let report = "LIVE FOUNDATION MODELS — held-out set\npassed \(passed)/\(SpendAIHeldOutCases.all.count)  aiFirst=\(aiFirst) corrected=\(corrected) fellBack=\(fellBack)\n" + rows.joined(separator: "\n")
        print(report)
        if let out = ProcessInfo.processInfo.environment["SPENDAI_LIVE_OUT"] ?? ProcessInfo.processInfo.environment["TEST_RUNNER_SPENDAI_LIVE_OUT"] {
            try? report.write(toFile: out, atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(rows.count, SpendAIHeldOutCases.all.count)
    }
}
