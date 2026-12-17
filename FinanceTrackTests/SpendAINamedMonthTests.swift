import XCTest
@testable import FinanceTrack

/// NAMED MONTHS — "how many transactions in October" must mean October of the right year, never all time
/// and never an inherited "last week".
///
/// Reference "now": Monday 2026-10-05 10:00, weeks start Sunday ⇒ this week Oct 4…10, last week Sep 27…Oct 3.
/// Connected fixture (all `.plaid` unless noted):
///   Sep 27 Shell 30 · Sep 30 Amazon 15 · Oct 1 Kroger 50 (Groceries) · Oct 2 Amazon 25 · Oct 3 Paycheck 1000 (deposit)
///   Oct 5 Costco 100 (Groceries) + Taco Bell 20 (pending) + Netflix 10
///   Sep 3 · Aug 15 · Oct 14 2025 · Oct 20 2025 · Nov 5 2025   ·   manual Oct 4 999 (never counted: connected scope)
///   plus Sep 22 deposit 500 and Sep 20 pending 12 (so deposit/pending questions genuinely depend on the month)
/// ⇒ last week (Sep 27–Oct 3) = 5, October 2026 = 6, October 2025 = 2, all time = 15.
@MainActor
final class SpendAINamedMonthTests: XCTestCase {

    private let calendar = Calendar.current
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }
    private var now: Date { date(2026, 10, 5, 10) }

    private func resolve(_ text: String, at reference: Date? = nil) -> (DateInterval?, String) {
        SpendAIDateRangeResolver.resolve(text.lowercased(), now: reference ?? now, calendar: calendar, weekStartsOnSunday: true, priorRange: nil)
    }
    private func month(_ y: Int, _ m: Int) -> DateInterval {
        DateInterval(start: date(y, m, 1), end: calendar.date(byAdding: .month, value: 1, to: date(y, m, 1))!)
    }

    // MARK: Fixture + conversation helper

    private struct Planner: SpendAIQueryPlanning { func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? { nil } }
    private struct Wording: SpendAIWordingGenerating {
        func word(question: String, result: SpendAIQueryResult) async throws -> String { "<<WORDED>>" }
        func plainReply(to question: String) async throws -> String { "<<APPLE-CHAT>>" }
    }

    private func context() -> AskSpendSmartToolContext {
        let groceries = FinanceTrack.Category(name: "Groceries"), dining = FinanceTrack.Category(name: "Dining")
        func t(_ name: String, _ amount: Decimal, _ y: Int, _ m: Int, _ d: Int, type: TransactionType = .expense, cat: FinanceTrack.Category? = nil, pending: Bool = false, source: TransactionSource = .plaid) -> FinanceTransaction {
            FinanceTransaction(amount: amount, date: date(y, m, d, 12), type: type, source: source, isPending: pending, merchantName: name, plaidAccountId: source == .plaid ? "acc-1" : nil, category: cat)
        }
        let txs = [
            t("Shell", 30, 2026, 9, 27), t("Amazon", 15, 2026, 9, 30), t("Kroger", 50, 2026, 10, 1, cat: groceries), t("Amazon", 25, 2026, 10, 2),
            t("Paycheck", 1000, 2026, 10, 3, type: .income), t("Costco", 100, 2026, 10, 5, cat: groceries), t("Taco Bell", 20, 2026, 10, 5, cat: dining, pending: true),
            t("Netflix", 10, 2026, 10, 5), t("Old Sep", 40, 2026, 9, 3), t("Old Aug", 60, 2026, 8, 15),
            t("Last Oct A", 70, 2025, 10, 14), t("Last Oct B", 80, 2025, 10, 20), t("Nov", 90, 2025, 11, 5),
            t("Sep Deposit", 500, 2026, 9, 22, type: .income), t("Old Pending", 12, 2026, 9, 20, pending: true),
            t("Register Entry", 999, 2026, 10, 4, source: .manual),
        ]
        return AskSpendSmartToolContext(transactions: txs, accounts: [], plaidConnections: [], incomeSources: [], recurringExpenses: [], budgetSettings: BudgetSettings(), monthlyPlanSettings: nil, now: now)
    }

    private func chat(_ messages: [String]) async throws -> [SpendAIQueryOrchestrator.Outcome] {
        let ctx = context()
        var follow: SpendAIFollowUpContext?
        var out: [SpendAIQueryOrchestrator.Outcome] = []
        for message in messages {
            let o = try await SpendAIQueryOrchestrator.handle(question: message, context: ctx, now: now, followUp: follow, planner: Planner(), wording: Wording())
            follow = o.followUp; out.append(o)
        }
        return out
    }

    // MARK: The physical-device failure, verbatim

    func testPhysicalOctoberSequenceUsesOctober2026NotAllTimeAndNotLastWeek() async throws {
        let out = try await chat([
            "How many transactions did I have last week?",
            "How many transactions do I have just for October",
            "I just wanna know how many transactions for the month of October",
        ])
        XCTAssertTrue(out[0].answer.contains("5 transactions"), out[0].answer)
        XCTAssertTrue(out[0].answer.contains("Sep 27 through Oct 3"), out[0].answer)
        for i in [1, 2] {
            XCTAssertTrue(out[i].answer.contains("6 transactions"), "turn \(i + 1): \(out[i].answer)")
            XCTAssertTrue(out[i].answer.contains("Oct 1 through Oct 31"), "turn \(i + 1): \(out[i].answer)")
            XCTAssertFalse(out[i].answer.contains("all time"), out[i].answer)
            XCTAssertFalse(out[i].answer.contains("Sep 27"), "must not retain last week: \(out[i].answer)")
            XCTAssertEqual(out[i].followUp?.dateRange, month(2026, 10))
        }
    }

    func testStandaloneNamedMonthWithNoPriorConversation() async throws {
        let out = try await chat(["How many transactions did I have in October?"])
        XCTAssertTrue(out[0].answer.contains("6 transactions"), out[0].answer)
        XCTAssertTrue(out[0].answer.contains("Oct 1 through Oct 31"), out[0].answer)
    }

    func testWhatAboutOctoberKeepsTransactionsAndCountButReplacesTheRange() async throws {
        let out = try await chat(["How many transactions did I have last week?", "What about October?"])
        XCTAssertEqual(out[1].followUp?.domain, .transactions)
        XCTAssertEqual(out[1].followUp?.operation, .count)
        XCTAssertEqual(out[1].followUp?.dateRange, month(2026, 10))
        XCTAssertTrue(out[1].answer.contains("You had 6 transactions"), out[1].answer)
        XCTAssertFalse(out[1].answer.contains("Sep 27"), out[1].answer)
    }

    func testLastOctoberIsOctober2025() async throws {
        let out = try await chat(["How many transactions did I have last October?"])
        XCTAssertTrue(out[0].answer.contains("2 transactions"), out[0].answer)
        XCTAssertTrue(out[0].answer.contains("Oct 1 through Oct 31"), out[0].answer)
        XCTAssertEqual(out[0].followUp?.dateRange, month(2025, 10))
    }

    // MARK: Named month combined with the other filters

    func testMerchantPlusMonth() async throws {
        let a = try await chat(["What did I spend at Amazon in October?"])[0].answer
        XCTAssertTrue(a.contains("1 transaction"), a); XCTAssertTrue(a.contains("$25.00"), a); XCTAssertFalse(a.contains("$15.00"), a)
    }
    func testCategoryPlusMonth() async throws {
        let a = try await chat(["How much did I spend on groceries in October?"])[0].answer
        XCTAssertTrue(a.contains("$150.00"), a); XCTAssertTrue(a.contains("October 2026"), a)
    }
    func testPendingPlusMonth() async throws {
        let a = try await chat(["Do I have any pending transactions in October?"])[0].answer
        XCTAssertTrue(a.contains("Taco Bell"), a); XCTAssertTrue(a.contains("1 transaction"), a); XCTAssertFalse(a.contains("Old Pending"), a)
    }
    func testDepositsPlusMonth() async throws {
        let a = try await chat(["Show my deposits in October"])[0].answer
        XCTAssertTrue(a.contains("Paycheck"), a); XCTAssertTrue(a.contains("(deposit)"), a); XCTAssertFalse(a.contains("Kroger"), a); XCTAssertFalse(a.contains("Sep Deposit"), a)
    }

    // MARK: Parser — every month, every spelling, every lead-in

    func testEveryMonthInEverySpellingResolvesToTheRightMonthAndYear() {
        let names: [(Int, [String])] = [
            (1, ["january", "jan"]), (2, ["february", "feb"]), (3, ["march", "mar"]), (4, ["april", "apr"]), (5, ["may"]), (6, ["june", "jun"]),
            (7, ["july", "jul"]), (8, ["august", "aug"]), (9, ["september", "sept", "sep"]), (10, ["october", "oct"]), (11, ["november", "nov"]), (12, ["december", "dec"]),
        ]
        for (number, spellings) in names {
            let year = number <= 10 ? 2026 : 2025      // reference is October 2026: later months mean the most recent past one
            for spelling in spellings {
                let (range, label) = resolve("how many transactions in \(spelling)")
                XCTAssertEqual(range, month(year, number), "“in \(spelling)” ⇒ month \(number)/\(year), got \(String(describing: range)) (\(label))")
            }
        }
    }

    func testOctoberRecognizedByItselfAndWithEveryLeadIn() {
        for text in ["October", "what about October?", "for October", "in October", "just October", "just for October", "the month of October",
                     "for the month of October", "how many transactions do I have just for October", "october transactions", "oct"] {
            XCTAssertEqual(resolve(text).0, month(2026, 10), text)
        }
    }

    func testOctoberWithNoYearIsOctober2026AtLocalStartOfDayAndTheIntervalIsHalfOpen() throws {
        let range = try XCTUnwrap(resolve("in October").0)
        XCTAssertEqual(range.start, calendar.startOfDay(for: date(2026, 10, 1)))
        XCTAssertEqual(range.end, calendar.startOfDay(for: date(2026, 11, 1)))
        XCTAssertEqual(resolve("in October").1, "October 2026")
    }

    func testExplicitYearsAndLeapFebruary() throws {
        XCTAssertEqual(resolve("october 2025").0, month(2025, 10))
        XCTAssertEqual(resolve("in oct 2024").0, month(2024, 10))
        XCTAssertEqual(resolve("transactions in march, 2025").0, month(2025, 3))
        let leap = try XCTUnwrap(resolve("transactions in february 2028").0)
        XCTAssertEqual(leap, month(2028, 2))
        XCTAssertEqual(calendar.dateComponents([.day], from: leap.start, to: leap.end).day, 29, "2028 is a leap year")
        XCTAssertEqual(calendar.dateComponents([.day], from: try XCTUnwrap(resolve("february 2027").0).start, to: try XCTUnwrap(resolve("february 2027").0).end).day, 28)
    }

    func testLastAndThisPrefixes() {
        XCTAssertEqual(resolve("last october").0, month(2025, 10), "the current month's name with “last” is the previous year's")
        XCTAssertEqual(resolve("this october").0, month(2026, 10))
        XCTAssertEqual(resolve("last march").0, month(2026, 3))
        XCTAssertEqual(resolve("last december").0, month(2025, 12))
    }

    func testYearBoundary() {
        let january = date(2027, 1, 10, 10)
        XCTAssertEqual(resolve("in december", at: january).0, month(2026, 12), "December asked in January is last year's")
        XCTAssertEqual(resolve("in january", at: january).0, month(2027, 1))
        XCTAssertEqual(resolve("last january", at: january).0, month(2026, 1))
        XCTAssertEqual(resolve("in february", at: january).0, month(2026, 2))
        let december = date(2026, 12, 31, 23)
        XCTAssertEqual(resolve("in december", at: december).0, month(2026, 12))
    }

    func testWordsThatMerelyLookLikeMonthsAreNotMonths() {
        XCTAssertNil(resolve("how many transactions may I have").0, "“may” the verb")
        XCTAssertNil(resolve("we march on").0)
        XCTAssertEqual(resolve("in may").0, month(2026, 5))
        XCTAssertEqual(resolve("may 2025").0, month(2025, 5))
        XCTAssertEqual(resolve("how many transactions do I have").1, "all time")
    }

    func testAMonthFollowedByADayIsADayNotAMonth() {
        XCTAssertNil(resolve("october 5").0, "a single day is handled by the explicit-date parser, not widened to the whole month")
        XCTAssertEqual(resolve("october 5 through october 9").0, DateInterval(start: date(2026, 10, 5), end: date(2026, 10, 10)))
    }

    // MARK: Everything that worked before still does

    func testExistingPeriodsAreUnchanged() {
        XCTAssertEqual(resolve("today").1, "today")
        XCTAssertEqual(resolve("yesterday").1, "yesterday")
        XCTAssertEqual(resolve("last week").0, DateInterval(start: date(2026, 9, 27), end: date(2026, 10, 4)))
        XCTAssertEqual(resolve("this week").0, DateInterval(start: date(2026, 10, 4), end: date(2026, 10, 11)))
        XCTAssertEqual(resolve("this month").0, month(2026, 10))
        XCTAssertEqual(resolve("last month").0, month(2026, 9))
        XCTAssertEqual(resolve("past 30 days").1, "the past 30 days")
        XCTAssertEqual(resolve("past two weeks").1, "the past 14 days")
        XCTAssertEqual(resolve("from september 1 through september 15").0, DateInterval(start: date(2026, 9, 1), end: date(2026, 9, 16)))
        XCTAssertNil(resolve("everything").0)
    }
}
