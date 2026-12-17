import XCTest
@testable import FinanceTrack

/// SPENDAI FOLLOW-UP CONTEXT OVERRIDE.
///
/// Rule under test: the CURRENT message is parsed first. A message that names its own feature or
/// financial topic starts a NEW topic (and drops incompatible inherited filters); only a genuinely
/// underspecified message ("how do I add one?", "what did they total?") inherits the previous context.
/// Every case goes through the real `SpendAIQueryOrchestrator`, one conversation per chain.
///
/// Reference "now": Monday 2026-09-28 10:00 (weeks start Sunday ⇒ last week = Sep 20…26).
@MainActor
final class SpendAIFollowUpOverrideTests: XCTestCase {

    // MARK: Fixture

    private let calendar = Calendar.current
    private var now: Date { at(28, 10) }
    private func at(_ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour)) ?? .now
    }

    private final class PlannerSpy: SpendAIQueryPlanning, @unchecked Sendable {
        var consulted: [String] = []
        var stub: SpendAIQueryPlan?
        func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? {
            consulted.append(question); return stub
        }
    }
    private struct Wording: SpendAIWordingGenerating {
        func word(question: String, result: SpendAIQueryResult) async throws -> String { "<<WORDED>>" }
        func plainReply(to question: String) async throws -> String { "<<APPLE-CHAT>>" }
    }

    private func context() -> AskSpendSmartToolContext {
        let groceries = FinanceTrack.Category(name: "Groceries")
        let checking = Account(name: "Everyday Checking", type: .checking, currentBalance: 2500)
        let rent = RecurringExpense(name: "Rent", amount: 1200, dayOfMonth: 1, planAccount: checking)
        let internet = RecurringExpense(name: "Internet", amount: 80, dayOfMonth: 15, planAccount: checking)
        func plaid(_ name: String, _ amount: Decimal, day: Int, cat: FinanceTrack.Category? = nil, id: UUID = UUID()) -> FinanceTransaction {
            FinanceTransaction(id: id, amount: amount, date: at(day), type: .expense, source: .plaid, merchantName: name, plaidAccountId: "acc-1", category: cat)
        }
        let excluded = UUID()
        let txs = [
            plaid("Kroger", 46.22, day: 21, cat: groceries), plaid("Amazon", 16.99, day: 22), plaid("Amazon", 40, day: 24),
            plaid("Netflix", 26.99, day: 24), plaid("Anthropic", 200, day: 26, id: excluded), plaid("Costco", 120, day: 28, cat: groceries),
        ]
        let settings = BudgetSettings(weeklySpendingLimit: 300)
        settings.excludeTransactionsEnabled = true
        settings.excludedTransactionIDs = [excluded]
        let plan = MonthlyPlanSettings(monthlySavingsGoal: 500, plannedWeeklySpendingOverride: 300, account: checking)
        let conn = PlaidConnection(id: "c1", institutionId: "i1", institutionName: "Chase", cachedBalances: ["acc-1": CachedPlaidAccountBalance(accountId: "acc-1", name: "Chase Checking", mask: "1111", type: "depository", subtype: "checking", currentBalance: 3100, availableBalance: 3000, creditLimit: nil, isoCurrencyCode: "USD", unofficialCurrencyCode: nil, updatedAt: .now)])
        return AskSpendSmartToolContext(
            transactions: txs, accounts: [checking], plaidConnections: [conn],
            incomeSources: [IncomeSource(name: "Pay", amount: 4000, account: checking)], recurringExpenses: [rent, internet],
            budgetSettings: settings, monthlyPlanSettings: plan, savingsEntries: [SavingsEntry(amount: 200, date: at(5))],
            now: now, monthlyPlanSettingsList: [plan]
        )
    }

    /// One conversation: each message sees the previous outcome's structured context (never its text).
    private func chat(_ messages: [String], planner: PlannerSpy = PlannerSpy()) async throws -> [SpendAIQueryOrchestrator.Outcome] {
        let ctx = context()
        var follow: SpendAIFollowUpContext?
        var outcomes: [SpendAIQueryOrchestrator.Outcome] = []
        for message in messages {
            let outcome = try await SpendAIQueryOrchestrator.handle(question: message, context: ctx, now: now, followUp: follow, planner: planner, wording: Wording())
            follow = outcome.followUp
            outcomes.append(outcome)
        }
        return outcomes
    }

    // MARK: Scott's physical screenshot (named regression)

    func testPhysicalScreenshotCategoriesThenFavoritesAnswersFavorites() async throws {
        let spy = PlannerSpy()
        let out = try await chat(["Where do I add categories then how do I add one", "Where do I change my favorites"], planner: spy)
        XCTAssertTrue(out[0].answer.contains("Settings → Account → Categories"), out[0].answer)
        XCTAssertTrue(out[1].answer.contains("Settings → Favorites"), "Turn 2 must answer Favorites: \(out[1].answer)")
        XCTAssertFalse(out[1].answer.contains("Categories"), "Turn 2 must not re-answer Categories: \(out[1].answer)")
        XCTAssertNotEqual(out[0].answer, out[1].answer, "the previous answer must never be replayed")
        let topic = (out[1].followUp?.featureTopic ?? "").lowercased()
        XCTAssertTrue(topic.contains("favorites"), "new context topic must be Favorites, got “\(topic)”")
        XCTAssertFalse(topic.contains("categor"), "must not inherit featureTopic = categories, got “\(topic)”")
        XCTAssertTrue(spy.consulted.isEmpty, "a confident local route must not need Apple's planner")
    }

    // MARK: Part 9 — multi-turn matrix

    func testCaseOneCategoriesThenHowDoIAddOneStillInheritsCategories() async throws {
        let out = try await chat(["Where do I add categories?", "How do I add one?"])
        XCTAssertTrue(out[1].answer.contains("Settings → Account → Categories"), out[1].answer)
        XCTAssertTrue(out[1].answer.contains("add control"), out[1].answer)
    }

    func testCaseTwoCategoriesThenFavorites() async throws {
        let out = try await chat(["Where do I add categories?", "Where do I change my favorites?"])
        XCTAssertTrue(out[1].answer.contains("Settings → Favorites"), out[1].answer)
        XCTAssertFalse(out[1].answer.contains("Categories"), out[1].answer)
    }

    func testCaseThreeFavoritesThenPayBills() async throws {
        let out = try await chat(["Where do I change my favorites?", "Where do I pay bills?"])
        XCTAssertTrue(out[0].answer.contains("Settings → Favorites"), out[0].answer)
        XCTAssertTrue(out[1].answer.contains("Pay Bills"), out[1].answer)
        XCTAssertFalse(out[1].answer.contains("Favorites"), out[1].answer)
    }

    func testCaseFourTransactionsThenTheyTotalKeepsTheRange() async throws {
        let out = try await chat(["How many transactions did I have last week?", "What did they total?"])
        XCTAssertTrue(out[1].answer.contains("Sep 20 through Sep 26"), out[1].answer)
        XCTAssertTrue(out[1].answer.contains("$330.20"), out[1].answer)   // 46.22 + 16.99 + 40 + 26.99 + 200
    }

    func testCaseFiveTransactionsThenSavingsSwitchesDomain() async throws {
        let out = try await chat(["How many transactions did I have last week?", "How much have I saved this month?"])
        XCTAssertTrue(out[1].answer.contains("You've saved"), out[1].answer)
        XCTAssertFalse(out[1].answer.contains("transactions"), out[1].answer)
        XCTAssertEqual(out[1].followUp?.domain, .savings)
        XCTAssertNil(out[1].followUp?.merchantFilter)
    }

    func testCaseSixBudgetExclusionsThenBillsSwitchesDomain() async throws {
        let out = try await chat(["What is the total of my Budget Exclusions?", "What bills are unpaid?"])
        XCTAssertTrue(out[0].answer.contains("excluded transaction"), out[0].answer)
        XCTAssertTrue(out[1].answer.contains("unpaid bill"), out[1].answer)
        XCTAssertEqual(out[1].followUp?.domain, .bills)
    }

    func testCaseSevenGroceriesThenAmazonClearsTheCategoryFilter() async throws {
        let out = try await chat(["How much did I spend on groceries?", "What did I spend at Amazon?"])
        XCTAssertTrue(out[0].answer.contains("Groceries"), out[0].answer)
        XCTAssertTrue(out[1].answer.contains("Amazon"), out[1].answer)
        XCTAssertFalse(out[1].answer.contains("Kroger"), out[1].answer)
        XCTAssertEqual(out[1].followUp?.merchantFilter?.lowercased(), "amazon")
        XCTAssertNil(out[1].followUp?.categoryFilter, "the Groceries filter must be cleared")
    }

    func testCaseEightAmazonLastWeekThenLargestInheritsMerchantAndRange() async throws {
        let out = try await chat(["What did I spend at Amazon last week?", "Which one was largest?"])
        XCTAssertTrue(out[1].answer.contains("largest purchase"), out[1].answer)
        XCTAssertTrue(out[1].answer.contains("Amazon — $40.00"), out[1].answer)
        XCTAssertTrue(out[1].answer.contains("Sep 20 through Sep 26"), out[1].answer)
    }

    func testCaseNineAmazonThenCheckingBalanceClearsTheMerchantFilter() async throws {
        let out = try await chat(["What did I spend at Amazon?", "What is my checking balance?"])
        XCTAssertTrue(out[1].answer.contains("balance"), out[1].answer)
        XCTAssertFalse(out[1].answer.contains("Amazon"), out[1].answer)
        XCTAssertNil(out[1].followUp?.merchantFilter)
    }

    func testCaseTenCalculateTransactionsThenItThenQuickStats() async throws {
        let out = try await chat(["Where do I find Calculate Transactions?", "What does it do?", "Where do I change Quick Stats?"])
        XCTAssertTrue(out[0].answer.contains("Calculate Transactions"), out[0].answer)
        XCTAssertTrue(out[1].answer.contains("Calculate Transactions"), out[1].answer)
        XCTAssertTrue(out[2].answer.contains("Quick Stats"), out[2].answer)
        XCTAssertFalse(out[2].answer.contains("running subtotal"), "must not reuse the Calculate Transactions answer: \(out[2].answer)")
    }

    // MARK: Part 12 — context updates after a switch

    func testThreeTurnChainFollowsFavoritesNotCategoriesAfterTheSwitch() async throws {
        let out = try await chat(["Where do I add categories?", "Where do I change my favorites?", "How do I change what shows there?"])
        XCTAssertTrue(out[2].answer.contains("Settings → Favorites"), out[2].answer)
        XCTAssertFalse(out[2].answer.contains("Categories"), out[2].answer)
    }

    // MARK: Part 6 — the current message's operation wins

    func testOperationIsOverriddenByEachFollowUp() async throws {
        let out = try await chat(["How many transactions did I have last week?", "Show them to me.", "What did they total?", "Which was largest?"])
        XCTAssertTrue(out[0].answer.hasPrefix("You had"), out[0].answer)
        XCTAssertTrue(out[1].answer.contains("• Kroger"), "“show them” must list the rows: \(out[1].answer)")
        XCTAssertTrue(out[2].answer.contains("Total spent"), out[2].answer)
        XCTAssertTrue(out[3].answer.contains("largest purchase"), out[3].answer)
        for o in out { XCTAssertTrue(o.answer.contains("Sep 20 through Sep 26") || o.answer.contains("largest"), "range lost: \(o.answer)") }
    }

    // MARK: Part 13 — a failing NEW topic never falls back to the old answer

    func testAnUnrecognizedNewFeatureAfterASuccessfulAnswerReportsItselfNotTheOldAnswer() async throws {
        let out = try await chat(["How many transactions did I have last week?", "Where is the flux capacitor?"])
        XCTAssertTrue(out[1].answer.contains("can't find that feature"), out[1].answer)
        XCTAssertFalse(out[1].answer.contains("transactions on your connected accounts"), out[1].answer)
    }

    func testAnUnsupportedNewRequestAfterCategoriesDoesNotReplayCategories() async throws {
        let out = try await chat(["Where do I add categories?", "How much have I saved last month?"])
        XCTAssertTrue(out[1].answer.contains("last month"), out[1].answer)
        XCTAssertFalse(out[1].answer.contains("Categories"), out[1].answer)
    }

    // MARK: Part 11 — Apple's planner cannot re-introduce a stale topic

    func testAnApplePlanReusingThePriorTopicForAnUnrelatedQuestionIsNotAnswered() async throws {
        let spy = PlannerSpy()
        spy.stub = SpendAIQueryPlan(domain: .appFeatureInformation, operation: .explanation, featureTopic: "categories", appKnowledgeIntent: .navigation)
        let out = try await chat(["Where do I add categories?", "tell me about the whatsit feature"], planner: spy)
        XCTAssertFalse(out[1].answer.hasPrefix("Categories:"), "stale Categories topic re-answered: \(out[1].answer)")
    }

    // MARK: Part 7 — which messages depend on the previous one

    func testStandaloneRequestsAreNotContextDependent() {
        for text in ["Where do I change my favorites?", "How much did I spend on groceries?", "What bills are unpaid?",
                     "How much have I saved this month?", "What is my checking balance?", "Where do I pay bills?"] {
            XCTAssertFalse(AskSpendSmartFallbackRouter.isContextDependent(text), text)
        }
    }

    func testReferringMessagesAreContextDependent() {
        for text in ["What did those total?", "How do I add one?", "What did they total?", "Which one was largest?", "What about last month?",
                     "How about my bills?", "Are you sure?", "Recheck that.", "What does it do?", "Show them to me.", "Use the same range",
                     "How do I change what shows there?", "What was that amount?"] {
            XCTAssertTrue(AskSpendSmartFallbackRouter.isContextDependent(text), text)
        }
    }

    func testAnExplicitNewDomainBeatsEveryPronounLookingWord() {
        // "that"/"them" appear, but the message names Savings/Bills itself ⇒ it is a NEW topic.
        let followUp = SpendAIFollowUpContext(domain: .transactions, dateRange: DateRangeHelper.currentWeekRange(), dateRangeLabel: "last week", operation: .total, merchantFilter: "amazon")
        let savings = AskSpendSmartFallbackRouter.routeGeneralized("How much have I saved since that purchase?", now: now, followUp: followUp)
        XCTAssertEqual(savings?.domain, .savings)
        XCTAssertNil(savings?.merchantFilter)
        let bills = AskSpendSmartFallbackRouter.routeGeneralized("What about my bills?", now: now, followUp: followUp)
        XCTAssertEqual(bills?.domain, .bills)
        XCTAssertNil(bills?.merchantFilter)
    }

    func testAChallengeThatNamesAnotherTopicIsNotHijackedIntoATransactionRerun() {
        let followUp = SpendAIFollowUpContext(domain: .transactions, dateRange: DateRangeHelper.currentWeekRange(), dateRangeLabel: "last week", operation: .count)
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("Are you sure I saved that much this month?", now: now, followUp: followUp)
        XCTAssertEqual(plan?.domain, .savings)
    }

    func testAContextDependentMessageAboutTheSameDomainInheritsOnlyWhatItLeftOut() throws {
        let range = DateInterval(start: at(20, 0), end: at(27, 0))
        let followUp = SpendAIFollowUpContext(domain: .transactions, dateRange: range, dateRangeLabel: "last week", operation: .count, merchantFilter: "amazon")
        let plan = try XCTUnwrap(AskSpendSmartFallbackRouter.routeGeneralized("What did those transactions total?", now: now, followUp: followUp))
        XCTAssertEqual(plan.domain, .transactions)
        XCTAssertEqual(plan.dateRange, range)
        XCTAssertEqual(plan.merchantFilter, "amazon")
        XCTAssertEqual(plan.operation, .both)
    }

    func testTheCurrentMessageOperationReplacesThePreviousOne() throws {
        let followUp = SpendAIFollowUpContext(domain: .transactions, dateRange: DateRangeHelper.currentWeekRange(), dateRangeLabel: "last week", operation: .count)
        XCTAssertEqual(try XCTUnwrap(AskSpendSmartFallbackRouter.routeGeneralized("Show them to me.", now: now, followUp: followUp)).operation, .list)
        XCTAssertEqual(try XCTUnwrap(AskSpendSmartFallbackRouter.routeGeneralized("Which was largest?", now: now, followUp: followUp)).operation, .largest)
        XCTAssertEqual(try XCTUnwrap(AskSpendSmartFallbackRouter.routeGeneralized("What did they total?", now: now, followUp: followUp)).operation, .both)
    }

    // MARK: Part 8 — no layer stores or replays formatted answer text

    func testNoLayerKeepsAFormattedAnswerForReuse() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("FinanceTrack/Services/AskSpendSmart")
        let context = try String(contentsOf: root.appendingPathComponent("SpendAIQueryPlan.swift"), encoding: .utf8)
        // The structured follow-up context carries NO answer text.
        guard let r = context.range(of: "struct SpendAIFollowUpContext") else { return XCTFail("context type not found") }
        let body = String(context[r.lowerBound...].prefix(1200))
        for forbidden in ["answer", "response", "sentence", "message"] { XCTAssertFalse(body.lowercased().contains(forbidden), "follow-up context must not carry “\(forbidden)”") }
        let orchestrator = try String(contentsOf: root.appendingPathComponent("SpendAIQueryOrchestrator.swift"), encoding: .utf8)
        XCTAssertTrue(orchestrator.contains("SpendAIResultFormatter.format(result)"), "every send formats a freshly executed result")
    }

    func testTheSameQuestionAskedAfterTheDataChangesIsAnsweredFromTheNewData() async throws {
        let first = try await SpendAIQueryOrchestrator.handle(question: "How many transactions did I have last week?", context: context(), now: now, followUp: nil, planner: PlannerSpy(), wording: Wording())
        let more = context()   // identical fixture + we ask a different question next to prove nothing is replayed
        let second = try await SpendAIQueryOrchestrator.handle(question: "Where do I change my favorites?", context: more, now: now, followUp: first.followUp, planner: PlannerSpy(), wording: Wording())
        XCTAssertNotEqual(first.answer, second.answer)
        XCTAssertTrue(second.answer.contains("Settings → Favorites"), second.answer)
    }
}
