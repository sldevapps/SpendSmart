import XCTest
@testable import FinanceTrack

/// HELD-OUT EVALUATION RUNNER. Pipeline-neutral: it feeds the held-out questions to whichever
/// answerer it is given and scores only the final text. It REPORTS; it does not tune anything.
///
/// Two answerers exist, and every report says which one produced it:
///  • `.deterministicFallback` — the production fallback path with NO model (planner returns nil).
///    This is what runs when Apple Intelligence is unavailable. It is NOT AI.
///  • `.liveFoundationModels` — the real on-device model, only when the host actually has it
///    (`SystemLanguageModel.default.availability == .available`). Otherwise it is skipped, never faked.
///
/// Set TEST_RUNNER_SPENDAI_EVAL_OUT=<file> to write the per-case table.
@MainActor
final class SpendAIHeldOutEvaluationTests: XCTestCase {

    enum Answerer: String { case deterministicFallback, liveFoundationModels }

    struct Score { let id: String; let kind: String; let passed: Bool; let reason: String; let reply: String }

    static func judge(_ c: SpendAIHeldOutCase, reply: String) -> (Bool, String) {
        for needle in c.mustContain where !reply.contains(needle) { return (false, "missing \(needle)") }
        if !c.mustContainAny.isEmpty, !c.mustContainAny.contains(where: { reply.contains($0) }) { return (false, "none of \(c.mustContainAny)") }
        for needle in c.mustNotContain where reply.contains(needle) { return (false, "contains forbidden \(needle)") }
        return (true, "")
    }

    struct NoWordingPublic: SpendAIWordingGenerating {
        func word(question: String, result: SpendAIQueryResult) async throws -> String { SpendAIResultFormatter.format(result) }
        func plainReply(to question: String) async throws -> String { "(no data answer — model not consulted)" }
    }
    struct NoPlannerPublic: SpendAIQueryPlanning {
        func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? { nil }
    }

    private struct Wording: SpendAIWordingGenerating {
        func word(question: String, result: SpendAIQueryResult) async throws -> String { "" }
        func plainReply(to question: String) async throws -> String { "(no data answer — model not consulted)" }
    }
    private struct NoPlanner: SpendAIQueryPlanning {
        func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? { nil }
    }

    static func runFallback(_ c: SpendAIHeldOutCase) async -> String {
        let context = SpendAIHeldOutLedger.makeContext()
        var followUp: SpendAIFollowUpContext?
        var last = ""
        for turn in c.turns {
            do {
                let outcome = try await SpendAIQueryOrchestrator.handle(
                    question: turn, context: context, now: SpendAIHeldOutLedger.now, followUp: followUp, planner: NoPlanner(), wording: Wording())
                followUp = outcome.followUp
                last = outcome.answer
            } catch { last = "ERROR \(error)" }
        }
        return last
    }

    func testHeldOutLedgerIsIndependentOfDevelopmentFixtures() throws {
        // The held-out ledger must not reuse the development fixtures' names.
        let dev = ["Everyday Checking", "Claudia", "Termite Bond", "Marlowe", "Mortgage", "Northwind", "Rainy Day"]
        let context = SpendAIHeldOutLedger.makeContext()
        let names = context.recordEntities().registerPayees + context.recordEntities().accountNames
        for d in dev { XCTAssertFalse(names.contains { $0.localizedCaseInsensitiveContains(d) }, "held-out ledger reuses \(d)") }
        XCTAssertEqual(Set(SpendAIHeldOutCases.all.map(\.id)).count, SpendAIHeldOutCases.all.count)
    }

    func testReportDeterministicFallbackOnHeldOutSet() async throws {
        var scores: [Score] = []
        for c in SpendAIHeldOutCases.all {
            let reply = await Self.runFallback(c)
            let (ok, why) = Self.judge(c, reply: reply)
            scores.append(Score(id: c.id, kind: c.kind.rawValue, passed: ok, reason: why, reply: reply))
        }
        let passed = scores.filter(\.passed).count
        var report = "ANSWERER=\(Answerer.deterministicFallback.rawValue) (no AI)  passed \(passed)/\(scores.count)\n"
        for s in scores { report += "\(s.passed ? "PASS" : "FAIL") \(s.id) [\(s.kind)] \(s.reason)\n      -> \(s.reply.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(220))\n" }
        print(report)
        if let out = ProcessInfo.processInfo.environment["SPENDAI_EVAL_OUT"] ?? ProcessInfo.processInfo.environment["TEST_RUNNER_SPENDAI_EVAL_OUT"] {
            try? report.write(toFile: out, atomically: true, encoding: .utf8)
        }
        // REPORT ONLY. The keyword fallback is not expected to pass the held-out set (that is the point of
        // the AI-first architecture); its score is recorded as evidence, not asserted.
        XCTAssertEqual(scores.count, SpendAIHeldOutCases.all.count)
    }
}
