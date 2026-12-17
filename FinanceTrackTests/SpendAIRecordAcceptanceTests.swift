import XCTest
@testable import FinanceTrack

/// SPENDAI OVERHAUL — ACCEPTANCE through the real conversation flow.
///
/// Every record is SYNTHETIC. `AskSpendSmartConversationModel` is the real model; its service is a
/// test double that runs the SAME orchestrator loop the production service runs (follow-up context
/// carried between turns), with no Apple model available — so everything asserted here is the
/// deterministic path. Nothing here claims anything about Apple Foundation Models output.
///
/// "Now" = Monday 2026-09-28 10:00. Fixture (all on "Everyday Checking" unless noted):
///   Checks:   Claudia 001250 $280 (2025-12-12) · 001270 $300 (2026-06-10) · 001284 $350 (2026-08-14)
///             Marlowe Lawn Care 001301 $85 (2026-09-02, marked paid) · Northwind Electric 000412 $140 (2026-07-21)
///   Other:    Termite Bond $120 on 2025-12-03, 2026-03-03, 2026-06-03
///   Mid-Month bills (stored classification): Mortgage (linked bill) $1,400 on 2026-07-15, 08-15, 09-15
///             Water Utility (billTiming .midMonth) $90 on 2026-08-16 · Internet (.midMonth) $70 on 2026-09-14
///   NOT Mid-Month: Car Insurance (.endMonth) $160 on 2026-08-30 · Storage (.beginningMonth) $200 on 2026-09-02
///             Coffee Roasters — an ordinary expense on the 15th, $12 on 2026-08-15 (must never count)
///   Scheduled, unpaid this month: Gym — a Mid-Month planned bill, $45
///   Connected (Plaid): Fresh Market $60 on 2026-05-10
///   Business Operating account: Harbor Plumbing check 000077 $500 on 2026-04-02
///   Saved: manual savings $200 (2026-02-10), $150 (2026-09-05); Transfer to Savings $300 (2026-05-20)
@MainActor
final class SpendAIRecordAcceptanceTests: XCTestCase {

    private let calendar = Calendar.current
    private var now: Date { day(2026, 9, 28, hour: 10) }
    private func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour)) ?? .now
    }

    private struct Wording: SpendAIWordingGenerating {
        func word(question: String, result: SpendAIQueryResult) async throws -> String { "<<WORDED>>" }
        func plainReply(to question: String) async throws -> String { "<<APPLE-CHAT-UNGROUNDED>>" }
    }
    private struct NoPlanner: SpendAIQueryPlanning {
        func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? { nil }
    }

    /// Mirrors `SystemAskSpendSmartService.runOrchestrator` (follow-up context carried across turns).
    private final class ScriptedService: AskSpendSmartServicing {
        var context: AskSpendSmartToolContext
        let now: Date
        var followUp: SpendAIFollowUpContext?
        init(context: AskSpendSmartToolContext, now: Date) { self.context = context; self.now = now }
        func updateToolContext(_ context: AskSpendSmartToolContext) { self.context = context }
        func send(_ userMessage: String) async throws -> String {
            let outcome = try await SpendAIQueryOrchestrator.handle(
                question: userMessage, context: context, now: now, followUp: followUp, planner: NoPlanner(), wording: Wording()
            )
            followUp = outcome.followUp
            return outcome.answer
        }
    }

    private func buildContext(includeRegister: Bool = true) -> AskSpendSmartToolContext {
        let checking = Account(name: "Everyday Checking", type: .checking, currentBalance: 2500)
        let business = Account(name: "Business Operating", type: .checking, currentBalance: 9000)
        let savings = Account(name: "Rainy Day Savings", type: .savings, currentBalance: 1000)
        let mortgage = RecurringExpense(name: "Mortgage", amount: 1400, timing: .midMonth, paymentAccount: checking, planAccount: checking)
        let gym = RecurringExpense(name: "Gym", amount: 45, timing: .midMonth, paymentAccount: checking, planAccount: checking)

        func entry(_ payee: String, _ amount: Decimal, _ y: Int, _ m: Int, _ d: Int, check: String? = nil, paid: Bool = false,
                   bill: PlanTiming? = nil, linked: RecurringExpense? = nil, account: Account? = nil, type: TransactionType = .expense) -> FinanceTransaction {
            FinanceTransaction(amount: amount, date: day(y, m, d), type: type, source: .manual, note: payee, account: account ?? checking,
                               linkedRecurringExpense: linked, billTiming: bill, isPaymentConfirmed: paid, checkNumber: check)
        }
        var txs: [FinanceTransaction] = []
        guard includeRegister else {
            return AskSpendSmartToolContext(transactions: [], accounts: [], plaidConnections: [], incomeSources: [], recurringExpenses: [],
                                            budgetSettings: BudgetSettings(), monthlyPlanSettings: nil, now: now)
        }
        txs += [
            entry("Claudia", 280, 2025, 12, 12, check: "001250"),
            entry("Claudia", 300, 2026, 6, 10, check: "001270"),
            entry("Claudia", 350, 2026, 8, 14, check: "001284"),
            entry("Marlowe Lawn Care", 85, 2026, 9, 2, check: "001301", paid: true),
            entry("Northwind Electric", 140, 2026, 7, 21, check: "000412"),
            entry("Termite Bond", 120, 2025, 12, 3),
            entry("Termite Bond", 120, 2026, 3, 3),
            entry("Termite Bond", 120, 2026, 6, 3),
            entry("Mortgage", 1400, 2026, 7, 15, paid: true, linked: mortgage),
            entry("Mortgage", 1400, 2026, 8, 15, paid: true, linked: mortgage),
            entry("Mortgage", 1400, 2026, 9, 15, paid: true, linked: mortgage),
            entry("Water Utility", 90, 2026, 8, 16, paid: true, bill: .midMonth),
            entry("Internet", 70, 2026, 9, 14, paid: true, bill: .midMonth),
            entry("Car Insurance", 160, 2026, 8, 30, paid: true, bill: .endMonth),
            entry("Storage", 200, 2026, 9, 2, paid: true, bill: .beginningMonth),
            entry("Coffee Roasters", 12, 2026, 8, 15),
            entry("Harbor Plumbing", 500, 2026, 4, 2, check: "000077", account: business),
            entry("Transfer to Rainy Day", 300, 2026, 5, 20, type: .transferToSavings),
            FinanceTransaction(amount: 60, date: day(2026, 5, 10), type: .expense, source: .plaid, note: "", externalTransactionId: "plaid-fresh-1", merchantName: "Fresh Market", plaidAccountId: "acct-1"),
        ]
        let entries = [SavingsEntry(amount: 200, date: day(2026, 2, 10)), SavingsEntry(amount: 150, date: day(2026, 9, 5))]
        return AskSpendSmartToolContext(
            transactions: txs, accounts: [checking, business, savings], plaidConnections: [], incomeSources: [],
            recurringExpenses: [mortgage, gym], budgetSettings: BudgetSettings(), monthlyPlanSettings: nil, savingsEntries: entries, now: now
        )
    }

    /// Runs `questions` as ONE conversation through the real conversation model and returns the replies.
    private func conversation(_ questions: [String], context: AskSpendSmartToolContext? = nil) async -> [String] {
        let ctx = context ?? buildContext()
        let service = ScriptedService(context: ctx, now: now)
        let model = AskSpendSmartConversationModel(availability: .available, service: service)
        for q in questions { await model.send(q) }
        return model.messages.filter { $0.role == .assistant }.map(\.text)
    }

    private func ask(_ question: String) async -> String { await conversation([question]).first ?? "<no reply>" }

    private func assertNoBalanceSubstitute(_ answer: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(answer.contains("balance is"), answer, file: file, line: line)
        XCTAssertFalse(answer.contains("2,500.00"), answer, file: file, line: line)
        XCTAssertFalse(answer.contains("<<"), "must not reach Apple wording/chat: \(answer)", file: file, line: line)
    }

    // MARK: - The required acceptance questions

    func testCheckConversationFollowUps() async {
        let replies = await conversation([
            "What was the last check I wrote to Claudia?",
            "What check number did I write last to Claudia?",
            "How much was that check?",
            "Has it cleared?",
        ])
        XCTAssertEqual(replies.count, 4)
        XCTAssertTrue(replies[0].contains("001284") && replies[0].contains("$350.00") && replies[0].contains("August 14, 2026"), replies[0])
        XCTAssertTrue(replies[1].contains("001284"), replies[1])
        XCTAssertTrue(replies[2].contains("$350.00"), replies[2])
        // SpendSmart has no bank-clearing data — it must say so, and report the register's Paid flag.
        XCTAssertTrue(replies[3].contains("doesn't track whether a check has cleared"), replies[3])
        XCTAssertTrue(replies[3].contains("not marked as paid"), replies[3])
        replies.forEach { assertNoBalanceSubstitute($0) }
    }

    func testPaidFlagIsReportedWhenSet() async {
        let a = await ask("Has my last check to Marlowe Lawn Care cleared?")
        XCTAssertTrue(a.contains("001301") || a.contains("marked as paid"), a)
        XCTAssertTrue(a.contains("is marked as paid"), a)
    }

    func testHowMuchDidIPayPayeeThisYear() async {
        let a = await ask("How much did I pay Claudia this year?")
        XCTAssertTrue(a.contains("$650.00"), a)          // 300 + 350 in 2026; the 2025 check is excluded
        XCTAssertTrue(a.contains("2 entries"), a)
        assertNoBalanceSubstitute(a)
    }

    func testSpentOnPayeeThisYear() async {
        let a = await ask("How much did I spend on Termite Bond this year?")
        XCTAssertTrue(a.contains("$240.00"), a)
        assertNoBalanceSubstitute(a)
    }

    func testLookInRegister() async {
        let a = await ask("Look in my register for Termite Bond.")
        XCTAssertTrue(a.contains("3 entries"), a)
        XCTAssertTrue(a.contains("Total: $360.00"), a)
        assertNoBalanceSubstitute(a)
    }

    func testMidMonthBillsConversation() async {
        let replies = await conversation([
            "In my register, how much did I spend for the middle of the month on bills?",
            "Show me those bills.",
            "What did they total last month?",
        ])
        XCTAssertEqual(replies.count, 3)
        // Mortgage ×3 (linked bill) + Water Utility + Internet (direct tag) = 5 entries, $4,360 — and
        // NOT Coffee Roasters, which merely falls on the 15th.
        XCTAssertTrue(replies[0].contains("$4,360.00") && replies[0].contains("5 entries"), replies[0])
        XCTAssertTrue(replies[1].contains("Mortgage") && replies[1].contains("Water Utility") && replies[1].contains("Internet"), replies[1])
        XCTAssertFalse(replies[1].contains("Coffee Roasters"), replies[1])
        XCTAssertFalse(replies[1].contains("Car Insurance") || replies[1].contains("Storage"), replies[1])
        XCTAssertTrue(replies[2].contains("$1,490.00") && replies[2].contains("2 entries"), replies[2])
    }

    func testLargestMidMonthBillThisYear() async {
        let a = await ask("What was my largest Mid Month bill this year?")
        XCTAssertTrue(a.contains("Mortgage") && a.contains("$1,400.00"), a)
        XCTAssertTrue(a.contains("September 15, 2026"), a)   // equal amounts: the most recent one
    }

    func testPaidAndScheduledBillsAreReportedSeparately() async {
        let a = await ask("How much did I spend on Mid-Month bills this month?")
        XCTAssertTrue(a.contains("$1,470.00"), a)                       // Mortgage 1,400 + Internet 70 (paid)
        XCTAssertTrue(a.contains("Still scheduled and not yet paid"), a)
        XCTAssertTrue(a.contains("Gym $45.00"), a)
        XCTAssertFalse(a.contains("Mortgage $1,400.00 ("), "a paid bill must not also appear as scheduled: \(a)")
    }

    func testLastQuarterAndYearQuestions() async {
        let lastQuarter = await ask("How much did I spend last quarter?")
        // Q2 2026 across ALL sources, ordinary expenses only: Claudia 300 + Termite 120 + Harbor Plumbing 500
        // + Fresh Market 60 (connected). The $300 Transfer to Savings is movement, not spending.
        XCTAssertTrue(lastQuarter.contains("$980.00") && lastQuarter.contains("4 entries"), lastQuarter)
        XCTAssertTrue(lastQuarter.contains("last quarter"), lastQuarter)
        let y2025 = await ask("How much did I spend in 2025?")
        XCTAssertTrue(y2025.contains("$400.00") && y2025.contains("2025"), y2025)
        let largest = await ask("What was my largest expense this year?")
        XCTAssertTrue(largest.contains("$1,400.00"), largest)
    }

    func testSavedThisYearUsesTheCanonicalSavedCalculators() async {
        let a = await ask("How much have I saved this year?")
        XCTAssertTrue(a.contains("$650.00"), a)   // Feb 200 + May 300 (transfer) + Sep 150
        XCTAssertFalse(a.contains("I can only report savings for the current month"), a)
    }

    // MARK: - Different payees, accounts, classifications and wording (nothing is name-specific)

    func testSamePatternsWorkForOtherPayeesAndWordings() async {
        let marlowe = await ask("What number was the last check to Marlowe Lawn Care?")
        XCTAssertTrue(marlowe.contains("001301") && marlowe.contains("$85.00"), marlowe)
        let northwind = await ask("When did I last write a check to Northwind Electric?")
        XCTAssertTrue(northwind.contains("000412") && northwind.contains("July 21, 2026"), northwind)
        let harbor = await ask("How much did I pay Harbor Plumbing in 2026?")
        XCTAssertTrue(harbor.contains("$500.00"), harbor)
        let search = await ask("Search my register for Northwind")
        XCTAssertTrue(search.contains("Northwind Electric") && search.contains("$140.00"), search)
    }

    func testCheckByNumberKeepsLeadingZerosAndMatchesWithoutThem() async {
        let withZeros = await ask("Show me check number 001270")
        XCTAssertTrue(withZeros.contains("001270") && withZeros.contains("$300.00"), withZeros)
        let without = await ask("Show me check #1270")
        XCTAssertTrue(without.contains("001270"), without)
        let zeroPrefixed = await ask("Show me check number 000412")
        XCTAssertTrue(zeroPrefixed.contains("Northwind Electric"), zeroPrefixed)
    }

    func testChecksInAPeriodAndUnclearedChecks() async {
        let lastMonth = await ask("How many checks did I write last month?")
        XCTAssertTrue(lastMonth.contains("1 entry"), lastMonth)   // only Claudia 001284 in August
        let uncleared = await ask("Which checks are uncleared?")
        XCTAssertTrue(uncleared.contains("001284") && uncleared.contains("000412"), uncleared)
        XCTAssertFalse(uncleared.contains("001301"), uncleared)  // that one is marked paid
    }

    func testAccountScopeUsesRealAccountNames() async {
        let a = await ask("In Business Operating, what was the last check I wrote?")
        XCTAssertTrue(a.contains("Harbor Plumbing") && a.contains("000077"), a)
        XCTAssertFalse(a.contains("Claudia"), a)
    }

    func testEveryStoredClassificationIsRecognised() async {
        let end = await ask("How much did I spend on end of the month bills?")
        let beginning = await ask("How much did I spend on beginning of the month bills?")
        let mid = await ask("How much did I spend on midmonth bills in August?")
        let middle = await ask("how much did i spend on Middle of the Month bills in august")
        XCTAssertTrue(end.contains("$160.00"), end)
        XCTAssertTrue(beginning.contains("$200.00"), beginning)
        XCTAssertTrue(mid.contains("$1,490.00"), mid)
        XCTAssertTrue(middle.contains("$1,490.00"), middle)
    }

    func testClassificationIsNeverInferredFromTheDate() async {
        let a = await ask("Show my Mid Month bills in August")
        XCTAssertFalse(a.contains("Coffee Roasters"), a)
        XCTAssertTrue(a.contains("Water Utility"), a)
        // Two entries only; the entry that is both on the 15th AND a plain expense is not a bill.
        XCTAssertTrue(a.contains("2 entries"), a)
    }

    func testCompareMidMonthBillsThisMonthToLast() async {
        let a = await ask("Compare my Mid Month bills this month to last month")
        XCTAssertTrue(a.contains("$1,470.00") && a.contains("$1,490.00"), a)
        XCTAssertTrue(a.contains("lower"), a)
    }

    // MARK: - Honesty

    func testMissingPayeeIsReportedAsNotFoundNeverABalance() async {
        let a = await ask("What was the last check I wrote to Zebediah Quill?")
        XCTAssertTrue(a.lowercased().contains("couldn't find"), a)
        assertNoBalanceSubstitute(a)
    }

    func testUnresolvableDateAsksInsteadOfAnsweringAllTime() async {
        let a = await ask("How much did I spend last decade?")
        XCTAssertTrue(a.contains("couldn't work out which period"), a)
        XCTAssertFalse(a.contains("all time"), a)
        let b = await ask("How much did I pay Claudia since the flood?")
        XCTAssertTrue(b.contains("couldn't work out which period"), b)
    }

    func testEmptyPeriodMentionsEntriesInOtherPeriods() async {
        let a = await ask("How much did I pay Marlowe Lawn Care last year?")
        XCTAssertTrue(a.contains("couldn't find"), a)
        XCTAssertTrue(a.contains("other periods"), a)
    }

    func testNoRegisterDataMeansNothingIsInvented() async {
        let replies = await conversation(["What was the last check I wrote to Claudia?"], context: buildContext(includeRegister: false))
        XCTAssertTrue(replies[0].lowercased().contains("couldn't find"), replies[0])
        XCTAssertFalse(replies[0].contains("$"), replies[0])
    }

    func testTopicChangeDoesNotInheritTheRecordQuery() async {
        let replies = await conversation([
            "What was the last check I wrote to Claudia?",
            "What is my Everyday Checking balance?",
        ])
        XCTAssertTrue(replies[1].contains("2,500.00"), replies[1])
        XCTAssertFalse(replies[1].contains("Claudia"), replies[1])
    }

    func testCheckWordAsAVerbStillRoutesToBalanceAndOtherDomains() async {
        let a = await ask("Can you check my Everyday Checking balance?")
        XCTAssertTrue(a.contains("2,500.00"), a)
    }

    // MARK: - Apple planner path (INFERRED model output — the on-device model cannot run in unit tests)

    @available(iOS 26.0, *)
    func testAppleRecordPlanMapsToTheSameDeterministicAnswer() async throws {
        // What a correct model response would look like for "what was the last check I wrote to Marlowe?"
        let generated = GeneratedQueryPlan(
            isFactualSpendSmartQuestion: true, domain: .records, operation: .search, startDate: nil, endDate: nil,
            accountName: nil, merchant: nil, category: nil, exactAmount: nil, hypotheticalAmount: nil, featureTopic: nil,
            payeeText: "Marlowe", checkNumber: nil, checksOnly: true, billClassification: nil, recordSource: .all,
            recordFocus: .latest, recordDirection: .moneyOut, requestedFields: [.checkNumber]
        )
        let plan = try XCTUnwrap(generated.toPlan(now: now))
        XCTAssertEqual(plan.domain, .records)
        XCTAssertTrue(SpendAIQueryPlanValidator.validate(plan))
        let answer = SpendAIResultFormatter.format(SpendAIDataRegistry.execute(plan, using: buildContext()))
        XCTAssertTrue(answer.contains("001301") && answer.contains("$85.00"), answer)
    }

    @available(iOS 26.0, *)
    func testAppleMidMonthClassificationIsStoredDataNotADateWindow() async throws {
        let generated = GeneratedQueryPlan(
            isFactualSpendSmartQuestion: true, domain: .records, operation: .total, startDate: "2026-08-01", endDate: "2026-08-31",
            accountName: nil, merchant: nil, category: nil, exactAmount: nil, hypotheticalAmount: nil, featureTopic: nil,
            payeeText: nil, checkNumber: nil, checksOnly: nil, billClassification: .midMonth, recordSource: .register,
            recordFocus: .total, recordDirection: .moneyOut, requestedFields: nil
        )
        let plan = try XCTUnwrap(generated.toPlan(now: now))
        let answer = SpendAIResultFormatter.format(SpendAIDataRegistry.execute(plan, using: buildContext()))
        XCTAssertTrue(answer.contains("$1,490.00"), answer)
    }

    /// The model picked the old transaction search for a register payee; the orchestrator upgrades it
    /// so the register is searched too, instead of reporting "none on your connected accounts".
    func testAModelTransactionSearchForARegisterPayeeSearchesTheRegisterToo() async throws {
        final class Planner: SpendAIQueryPlanning, @unchecked Sendable {
            func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? {
                SpendAIQueryPlan(domain: .transactions, operation: .list, merchantFilter: "Northwind")
            }
        }
        // A phrasing the local parser does not claim, so the (spied) model is consulted.
        let outcome = try await SpendAIQueryOrchestrator.handle(
            question: "northwind history please", context: buildContext(), now: now, followUp: nil, planner: Planner(), wording: Wording()
        )
        XCTAssertTrue(outcome.answer.contains("Northwind Electric") && outcome.answer.contains("$140.00"), outcome.answer)
    }

    // MARK: - Secondary / authorization

    func testASecondaryWithoutLocalRegisterDataSeesNoPrimaryRecords() async {
        // A Secondary's SpendAI is built only from the signed-in user's OWN local data; the Primary's
        // register is never in it. Same questions, empty local data: nothing from the fixture appears.
        let secondary = buildContext(includeRegister: false)
        for q in ["What was the last check I wrote to Claudia?", "Show my Mid Month bills", "How much did I spend in 2025?"] {
            let replies = await conversation([q], context: secondary)
            XCTAssertFalse(replies[0].contains("Claudia") && replies[0].contains("$350"), replies[0])
            XCTAssertFalse(replies[0].contains("$1,400"), replies[0])
            XCTAssertFalse(replies[0].contains("001284"), replies[0])
        }
    }

    private struct StubShared: SpendAISharedAggregateProviding {
        let value: SpendAISharedAggregates?
        func load() async -> SpendAISharedAggregates? { value }
    }

    func testSharedAggregatesAreAnsweredButPrimaryRecordsAreNeverExposed() async throws {
        let shared = StubShared(value: SpendAISharedAggregates(savedThisMonth: 420, totalSavingsToDate: 5200, savedViaTransferThisMonth: 300))
        let secondary = buildContext(includeRegister: false)
        let outcome = try await SpendAIQueryOrchestrator.handle(
            question: "How much has my partner saved this month?", context: secondary, now: now, followUp: nil,
            planner: NoPlanner(), wording: Wording(), sharedAggregates: shared
        )
        XCTAssertTrue(outcome.answer.contains("$420.00") && outcome.answer.contains("$300.00") && outcome.answer.contains("$5,200.00"), outcome.answer)
        XCTAssertTrue(outcome.answer.contains("can't see their individual transactions"), outcome.answer)
        // Their records stay out of reach even when asked directly.
        let records = try await SpendAIQueryOrchestrator.handle(
            question: "What was the last check my partner wrote to Claudia?", context: secondary, now: now, followUp: nil,
            planner: NoPlanner(), wording: Wording(), sharedAggregates: shared
        )
        XCTAssertFalse(records.answer.contains("001284"), records.answer)
        XCTAssertFalse(records.answer.contains("$350"), records.answer)
    }

    func testNothingSharedIsReportedTheSameWayAsNotASecondary() async throws {
        let notShared = try await SpendAIQueryOrchestrator.handle(
            question: "How much has the primary saved?", context: buildContext(), now: now, followUp: nil,
            planner: NoPlanner(), wording: Wording(), sharedAggregates: StubShared(value: nil)
        )
        let noProvider = try await SpendAIQueryOrchestrator.handle(
            question: "How much has the primary saved?", context: buildContext(), now: now, followUp: nil,
            planner: NoPlanner(), wording: Wording(), sharedAggregates: nil
        )
        XCTAssertEqual(notShared.answer, noProvider.answer)
        XCTAssertTrue(notShared.answer.contains("don't have any shared savings information"), notShared.answer)
    }

    // MARK: - Shared engine parity (the future Calculate Entries feature uses the same engine)

    func testEngineAggregatesMatchWhatSpendAIReports() throws {
        let ctx = buildContext()
        var query = TransactionQuery()
        query.text = "Claudia"
        query.checksOnly = true
        query.dateRange = DateInterval(start: day(2026, 1, 1, hour: 0), end: day(2027, 1, 1, hour: 0))
        let request = SpendAIRecordRequest(query: query, focus: .total, subject: "checks to Claudia", rangeLabel: "this year")
        let answer = ctx.recordAnswer(for: request)
        XCTAssertEqual(answer.aggregate.moneyOut, 650)
        XCTAssertEqual(answer.aggregate.count, 2)
        XCTAssertEqual(answer.aggregate.latest?.checkNumber, "001284")
        XCTAssertEqual(answer.aggregate.largestOut?.amount, 350)
        XCTAssertEqual(answer.aggregate.earliest?.checkNumber, "001270")
        // Same records, aggregated again by the engine alone — identical, no AI or SpendAI in the loop.
        let again = TransactionQueryEngine.aggregate(answer.records)
        XCTAssertEqual(again, answer.aggregate)
    }

    func testEngineCountsADuplicatedConnectedTransactionOnce() {
        let account = Account(name: "Everyday Checking", type: .checking, currentBalance: 0)
        let a = FinanceTransaction(amount: 25, date: day(2026, 9, 1), type: .expense, source: .plaid, note: "", externalTransactionId: "x1", merchantName: "Cafe Uno", plaidAccountId: "p")
        let b = FinanceTransaction(amount: 25, date: day(2026, 9, 1), type: .expense, source: .plaid, note: "", externalTransactionId: "x1", merchantName: "Cafe Uno", plaidAccountId: "p")
        _ = account
        let matches = TransactionQueryEngine.matches(in: [a, b], query: TransactionQuery())
        XCTAssertEqual(matches.count, 1)
    }

    func testEngineGroupsByClassificationAndPayee() {
        let ctx = buildContext()
        var query = TransactionQuery()
        query.billsOnly = true
        let records = TransactionQueryEngine.matches(in: ctxTransactions(ctx), query: query).map { TransactionRecord($0, accountName: nil) }
        let byClass = TransactionQueryEngine.totalsByClassification(records)
        XCTAssertEqual(byClass[.midMonth]?.moneyOut, 4360)
        XCTAssertEqual(byClass[.endMonth]?.moneyOut, 160)
        XCTAssertEqual(byClass[.beginningMonth]?.moneyOut, 200)
        let byPayee = TransactionQueryEngine.totalsByPayee(records)
        XCTAssertEqual(byPayee.first?.name, "Mortgage")
        XCTAssertEqual(byPayee.first?.aggregate.moneyOut, 4200)
    }

    // MARK: - Calculate Entries parity: a hand-built register selection equals the SpendAI answer

    /// Selects, in a Calculate Entries session on "Everyday Checking", exactly what `configure`'s
    /// filters match, and returns the live calculation — the same result the register's totals bar shows.
    private func registerSelection(_ configure: (inout RegisterCalculateFilters) -> Void) -> (calc: RegisterEntryCalculation, members: [FinanceTransaction]) {
        let all = buildContext().allTransactionsForTesting.filter { $0.account?.name == "Everyday Checking" }
        var session = RegisterCalculateSession()
        configure(&session.filters)
        session.selectAllVisible(in: all, now: now)
        return (session.calculation(in: all), session.visible(in: all, now: now))
    }

    private func entriesPhrase(_ n: Int) -> String { n == 1 ? "1 entry" : "\(n) entries" }

    private func assertParity(_ question: String, _ configure: (inout RegisterCalculateFilters) -> Void,
                              file: StaticString = #filePath, line: UInt = #line) async {
        let reply = await ask(question)
        let manual = registerSelection(configure)
        XCTAssertGreaterThan(manual.calc.aggregate.count, 0, "fixture must contain matches for: \(question)", file: file, line: line)
        XCTAssertTrue(reply.contains(CurrencyFormat.string(from: manual.calc.aggregate.moneyOut)),
                      "\(question) → expected \(manual.calc.aggregate.moneyOut) in: \(reply)", file: file, line: line)
        XCTAssertTrue(reply.contains(entriesPhrase(manual.calc.aggregate.count)),
                      "\(question) → expected \(entriesPhrase(manual.calc.aggregate.count)) in: \(reply)", file: file, line: line)
        XCTAssertEqual(manual.calc.aggregate.moneyIn, 0, file: file, line: line)
    }

    func testParityMidMonthBillsInMyRegister() async {
        await assertParity("In my register, how much did I spend for the middle of the month on bills?") { $0.classification = .midMonth }
    }

    func testParityMidMonthBillsThisMonth() async {
        await assertParity("How much did I spend on Mid Month bills this month?") { $0.classification = .midMonth; $0.period = .thisMonth }
        let m = registerSelection { $0.classification = .midMonth; $0.period = .thisMonth }
        XCTAssertEqual(m.calc.aggregate.moneyOut, 1470)   // Mortgage 1,400 (linked) + Internet 70 (tagged), once each
    }

    func testParityShowMyMidMonthBillsListsTheSameMembers() async {
        let reply = await ask("Show me my Mid Month bills.")
        let manual = registerSelection { $0.classification = .midMonth }
        for member in manual.members {
            XCTAssertTrue(reply.contains(member.displayName), "\(member.displayName) missing from: \(reply)")
        }
        for outsider in ["Car Insurance", "Storage", "Coffee Roasters", "Claudia", "Termite Bond"] {
            XCTAssertFalse(reply.contains(outsider), "\(outsider) must not be listed: \(reply)")
        }
    }

    func testParityPaidClaudiaThisYear() async {
        await assertParity("How much did I pay Claudia this year?") { $0.payeeText = "Claudia"; $0.period = .thisYear; $0.direction = .moneyOut }
    }

    func testParitySpentOnTermiteBondThisYear() async {
        await assertParity("How much did I spend on Termite Bond this year?") { $0.payeeText = "Termite Bond"; $0.period = .thisYear }
    }

    func testRegisterAccountScopeExcludesOtherAccountsEntries() {
        let all = buildContext().allTransactionsForTesting
        XCTAssertTrue(all.contains { $0.displayName == "Harbor Plumbing" })
        var session = RegisterCalculateSession()
        let checking = all.filter { $0.account?.name == "Everyday Checking" }
        session.selectAllVisible(in: checking, now: now)
        XCTAssertFalse(session.calculation(in: checking).payeeGroups.contains { $0.name == "Harbor Plumbing" })
    }

    private func ctxTransactions(_ ctx: AskSpendSmartToolContext) -> [FinanceTransaction] { ctx.allTransactionsForTesting }
}
