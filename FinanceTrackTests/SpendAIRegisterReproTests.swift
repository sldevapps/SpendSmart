import XCTest
@testable import FinanceTrack

/// SPENDAI OVERHAUL — PHASE A REPRODUCTION / REGRESSION.
///
/// Reproduces the production failure where "What was the last check I wrote to Claudia?" returned an
/// account balance. Everything here is SYNTHETIC. The payee names are only the ones used in the
/// original report — the production code contains no knowledge of any of them, and
/// `testArbitraryPayeesBehaveIdentically` proves the behavior is not name-specific.
///
/// Reference "now": Monday 2026-09-28 10:00.
///
/// Manual register "Everyday Checking" (balance $2,500.00):
///   • Claudia      check #001250  $280.00  2025-12-12   (last year)
///   • Claudia      check #001270  $300.00  2026-06-10
///   • Claudia      check #001284  $350.00  2026-08-14   ← the LAST check to Claudia
///   • Termite Bond expense        $120.00  2025-12-03   (last year)
///   • Termite Bond expense        $120.00  2026-03-03
///   • Termite Bond expense        $120.00  2026-06-03   ⇒ Termite Bond 2026 total = $240.00
///   • Marlowe Lawn Care check #001301 $85.00 2026-09-02
@MainActor
final class SpendAIRegisterReproTests: XCTestCase {

    private let calendar = Calendar.current
    private var now: Date { day(2026, 9, 28, hour: 10) }
    private func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour)) ?? .now
    }

    private final class PlannerSpy: SpendAIQueryPlanning, @unchecked Sendable {
        private(set) var consulted: [String] = []
        var plan: SpendAIQueryPlan?
        func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? {
            consulted.append(question); return plan
        }
    }
    private struct Wording: SpendAIWordingGenerating {
        func word(question: String, result: SpendAIQueryResult) async throws -> String { "<<WORDED>>" }
        func plainReply(to question: String) async throws -> String { "<<APPLE-CHAT-UNGROUNDED>>" }
    }

    private func buildContext() -> AskSpendSmartToolContext {
        let checking = Account(name: "Everyday Checking", type: .checking, currentBalance: 2500)
        func entry(_ payee: String, _ amount: Decimal, _ y: Int, _ m: Int, _ d: Int, check: String? = nil) -> FinanceTransaction {
            FinanceTransaction(amount: amount, date: day(y, m, d), type: .expense, source: .manual, note: payee, account: checking, checkNumber: check)
        }
        let txs = [
            entry("Claudia", 280, 2025, 12, 12, check: "001250"),
            entry("Claudia", 300, 2026, 6, 10, check: "001270"),
            entry("Claudia", 350, 2026, 8, 14, check: "001284"),
            entry("Termite Bond", 120, 2025, 12, 3),
            entry("Termite Bond", 120, 2026, 3, 3),
            entry("Termite Bond", 120, 2026, 6, 3),
            entry("Marlowe Lawn Care", 85, 2026, 9, 2, check: "001301"),
        ]
        return AskSpendSmartToolContext(
            transactions: txs, accounts: [checking], plaidConnections: [], incomeSources: [], recurringExpenses: [],
            budgetSettings: BudgetSettings(), monthlyPlanSettings: nil, now: now
        )
    }

    private func ask(_ question: String, planner: PlannerSpy = PlannerSpy()) async throws -> (answer: String, planner: PlannerSpy) {
        let outcome = try await SpendAIQueryOrchestrator.handle(
            question: question, context: buildContext(), now: now, followUp: nil, planner: planner, wording: Wording()
        )
        return (outcome.answer, planner)
    }

    // MARK: - Trace (diagnostic, always passes — prints where each question goes)

    func testTraceEveryReportedQuestion() async throws {
        let questions = [
            "What was the last check I wrote to Claudia?",
            "What check number did I write last to Claudia?",
            "How much was the last check I wrote to Claudia?",
            "When did I last write a check to Claudia?",
            "How much did I spend on Termite Bond this year?",
            "Look in my register for Termite Bond.",
        ]
        let ctx = buildContext()
        for q in questions {
            let routed = AskSpendSmartFallbackRouter.routeGeneralized(q, now: now, followUp: nil, weekStartsOnSunday: true, screenContext: ctx.screenContext)
            var line = "[REPRO] Q: \(q)\n[REPRO]   router: "
            if let routed {
                line += "domain=\(routed.domain) op=\(routed.operation) merchant=\(routed.merchantFilter ?? "nil") account=\(routed.accountFilter ?? "nil") range=\(routed.dateRangeLabel)"
                let result = SpendAIDataRegistry.execute(routed, using: ctx)
                line += "\n[REPRO]   registry -> \(SpendAIResultFormatter.format(result).replacingOccurrences(of: "\n", with: " / "))"
            } else {
                line += "nil (falls through to Apple's planner)"
            }
            let (answer, spy) = try await ask(q)
            line += "\n[REPRO]   orchestrator (planner unavailable): \(answer.replacingOccurrences(of: "\n", with: " / ")) | planner consulted: \(!spy.consulted.isEmpty)"
            print(line)
        }
        // What the registry returns for the plans Apple's planner COULD produce (inferred, NOT real model output):
        for (label, plan) in [
            ("manualAccounts/status", SpendAIQueryPlan(domain: .manualAccounts, operation: .status)),
            ("connectedAccounts/status", SpendAIQueryPlan(domain: .connectedAccounts, operation: .status)),
            ("transactions/search merchant=Claudia", SpendAIQueryPlan(domain: .transactions, operation: .search, merchantFilter: "Claudia")),
        ] {
            print("[REPRO] inferred Apple plan \(label) -> \(SpendAIResultFormatter.format(SpendAIDataRegistry.execute(plan, using: ctx)).replacingOccurrences(of: "\n", with: " / "))")
        }
    }

    // MARK: - Desired behavior (these FAIL before the fix)

    func testLastCheckToPayeeReturnsTheCheckNotABalance() async throws {
        let (a, _) = try await ask("What was the last check I wrote to Claudia?")
        XCTAssertTrue(a.contains("001284"), a)
        XCTAssertTrue(a.contains("350.00"), a)
        XCTAssertFalse(a.contains("2,500"), "Returned the account balance instead of the check: \(a)")
    }

    func testCheckNumberOfLastCheck() async throws {
        let (a, _) = try await ask("What check number did I write last to Claudia?")
        XCTAssertTrue(a.contains("001284"), a)
        XCTAssertFalse(a.contains("001270"), a)
    }

    func testAmountOfLastCheck() async throws {
        let (a, _) = try await ask("How much was the last check I wrote to Claudia?")
        XCTAssertTrue(a.contains("350.00"), a)
    }

    func testDateOfLastCheck() async throws {
        let (a, _) = try await ask("When did I last write a check to Claudia?")
        XCTAssertTrue(a.contains("August 14") || a.contains("Aug 14"), a)
    }

    func testSpentAtPayeeThisYearUsesRegisterEntries() async throws {
        let (a, _) = try await ask("How much did I spend on Termite Bond this year?")
        XCTAssertTrue(a.contains("240.00"), a)
        XCTAssertFalse(a.contains("360.00"), "Included last year's entry: \(a)")
    }

    func testLookInRegisterForPayee() async throws {
        let (a, _) = try await ask("Look in my register for Termite Bond.")
        XCTAssertTrue(a.contains("Termite Bond"), a)
        XCTAssertTrue(a.contains("120.00"), a)
        XCTAssertFalse(a.contains("2,500"), "Returned the account balance: \(a)")
    }

    /// The fix must be general. A payee that appears in no code, no test hint and no keyword list must behave the same.
    func testArbitraryPayeesBehaveIdentically() async throws {
        let (a, _) = try await ask("What was the last check I wrote to Marlowe Lawn Care?")
        XCTAssertTrue(a.contains("001301"), a)
        XCTAssertTrue(a.contains("85.00"), a)
    }
}
