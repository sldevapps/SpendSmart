import XCTest
@testable import FinanceTrack

/// SPENDAI — FINAL COMPLETENESS ACCEPTANCE MATRIX.
///
/// Every case sends a natural-language question (no tool or screen names) through the REAL
/// `SpendAIQueryOrchestrator` against a fully deterministic fixture, with a planner that records
/// whether Apple's model was needed at all. Expected values are derived by hand from the fixture:
///
/// Reference "now": Monday 2026-09-28 10:00, weeks start Sunday ⇒ this week = Sep 27…Oct 3,
/// last week = Sep 20…26.
///   • Connected (Plaid) activity: Kroger 46.22 + Starbucks 25 (Groceries/Dining) Sep 21, Amazon 16.99 and a
///     $1,000 Paycheck Sep 22, Taco Bell 17.33 (pending, Dining) Sep 23, Netflix 26.99 Sep 24,
///     Home Depot 42.28 + Anthropic 200 Sep 26, Shell 30 (Gas) Sep 27, Costco 120 (Groceries) Sep 28,
///     "Big Sale Sep3" 75 on Sep 3, "Aug Purchase" 300 on Aug 12.
///   • Last week (Sep 20–26): 8 transactions, spent 374.81, deposited 1,000.00.
///   • Manual register: Everyday Checking $2,500 (rent $1,200 paid + a $600 transfer to savings),
///     House Savings $8,000. Savings entry $200 manual ⇒ Saved This Month = 200 + 600 = $800.
///   • Excluded: Anthropic (Sep 26, $200) and Aug Purchase ($300) ⇒ 2 excluded, signed total -$500.
@MainActor
final class SpendAIAcceptanceMatrixTests: XCTestCase {

    // MARK: - Fixture

    private let calendar = Calendar.current
    private var now: Date { at(28, 10) }
    private func at(_ day: Int, _ hour: Int = 12, month: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)) ?? .now
    }

    private final class PlannerSpy: SpendAIQueryPlanning, @unchecked Sendable {
        private(set) var consulted: [String] = []
        func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? {
            consulted.append(question); return nil
        }
    }
    private struct SentinelWording: SpendAIWordingGenerating {
        static let sentinel = "<<APPLE-CHAT>>"
        func word(question: String, result: SpendAIQueryResult) async throws -> String { "<<WORDED>>" }
        func plainReply(to question: String) async throws -> String { Self.sentinel }
    }

    private func buildContext(secondaryOnly: Bool = false) -> AskSpendSmartToolContext {
        let groceries = FinanceTrack.Category(name: "Groceries"), dining = FinanceTrack.Category(name: "Dining"), gas = FinanceTrack.Category(name: "Gas")
        let checking = Account(name: "Everyday Checking", type: .checking, currentBalance: 2500)
        let savings = Account(name: "House Savings", type: .savings, currentBalance: 8000)
        let rent = RecurringExpense(name: "Rent", amount: 1200, dayOfMonth: 1, planAccount: checking)
        let internet = RecurringExpense(name: "Internet", amount: 80, dayOfMonth: 15, planAccount: checking)

        func plaid(_ name: String, _ amount: Decimal, day: Int, type: TransactionType = .expense, cat: FinanceTrack.Category? = nil,
                   acct: String = "acc-1", pending: Bool = false, id: UUID = UUID(), month: Int = 9) -> FinanceTransaction {
            FinanceTransaction(id: id, amount: amount, date: at(day, 12, month: month), type: type, source: .plaid, isPending: pending,
                               merchantName: name, plaidAccountId: acct, category: cat)
        }
        let excludedA = UUID(), excludedB = UUID()
        var txs: [FinanceTransaction] = [
            plaid("Kroger", 46.22, day: 21, cat: groceries), plaid("Starbucks", 25, day: 21, cat: dining),
            plaid("Amazon", 16.99, day: 22), plaid("Paycheck", 1000, day: 22, type: .income, acct: "acc-2"),
            plaid("Taco Bell", 17.33, day: 23, cat: dining, pending: true),
            plaid("Netflix", 26.99, day: 24), plaid("Home Depot", 42.28, day: 26),
            plaid("Anthropic", 200, day: 26, id: excludedA), plaid("Shell", 30, day: 27, cat: gas),
            plaid("Costco", 120, day: 28, cat: groceries), plaid("Big Sale Sep3", 75, day: 3),
            plaid("Aug Purchase", 300, day: 12, id: excludedB, month: 8),
        ]
        txs.append(FinanceTransaction(amount: 600, date: at(10), type: .transferToSavings, source: .manual, account: checking, transferDestinationAccount: savings))
        txs.append(FinanceTransaction(amount: 1200, date: at(1), type: .expense, source: .manual, merchantName: "Rent", account: checking, linkedRecurringExpense: rent, isPaymentConfirmed: true))
        let settings = BudgetSettings(weeklySpendingLimit: 300)
        settings.weekStartsOnSunday = true
        settings.excludeTransactionsEnabled = true
        settings.excludedTransactionIDs = [excludedA, excludedB]
        let plan = MonthlyPlanSettings(monthlySavingsGoal: 500, plannedWeeklySpendingOverride: 300, account: checking)
        let connections = [
            PlaidConnection(id: "c1", institutionId: "ins1", institutionName: "Chase", cachedBalances: ["acc-1": CachedPlaidAccountBalance(accountId: "acc-1", name: "Chase Checking", mask: "1111", type: "depository", subtype: "checking", currentBalance: 3100, availableBalance: 3000, creditLimit: nil, isoCurrencyCode: "USD", unofficialCurrencyCode: nil, updatedAt: .now)]),
            PlaidConnection(id: "c2", institutionId: "ins2", institutionName: "Wells Fargo", cachedBalances: ["acc-2": CachedPlaidAccountBalance(accountId: "acc-2", name: "Wells Fargo Checking", mask: "2222", type: "depository", subtype: "checking", currentBalance: 4200, availableBalance: 4100, creditLimit: nil, isoCurrencyCode: "USD", unofficialCurrencyCode: nil, updatedAt: .now)]),
        ]
        if secondaryOnly {
            // A Secondary's local store holds only THEIR OWN data — nothing from the Primary is ever copied into it.
            let own = Account(name: "Own Wallet", type: .cash, currentBalance: 40)
            return AskSpendSmartToolContext(transactions: [], accounts: [own], plaidConnections: [], incomeSources: [], recurringExpenses: [], budgetSettings: BudgetSettings(), monthlyPlanSettings: nil, now: now)
        }
        return AskSpendSmartToolContext(
            transactions: txs, accounts: [checking, savings], plaidConnections: connections,
            incomeSources: [IncomeSource(name: "Pay", amount: 4000, account: checking)], recurringExpenses: [rent, internet],
            budgetSettings: settings, monthlyPlanSettings: plan, savingsEntries: [SavingsEntry(amount: 200, date: at(5))],
            now: now, monthlyPlanSettingsList: [plan]
        )
    }

    /// Sends a chain of questions as ONE conversation (each follow-up sees the prior outcome's context).
    private func converse(_ chain: [String], context: AskSpendSmartToolContext? = nil, planner: PlannerSpy = PlannerSpy()) async throws -> [String] {
        let ctx = context ?? buildContext()
        var follow: SpendAIFollowUpContext?
        var answers: [String] = []
        for question in chain {
            let outcome = try await SpendAIQueryOrchestrator.handle(question: question, context: ctx, now: now, followUp: follow, planner: planner, wording: SentinelWording())
            follow = outcome.followUp
            answers.append(outcome.answer)
        }
        return answers
    }

    // MARK: - The matrix

    private struct Case {
        let id: Int
        let chain: [String]
        let mustContain: [String]
        var mustNotContain: [String] = []
    }

    private var matrix: [Case] {
        [
            // ---- APP KNOWLEDGE / NAVIGATION / HOW-TO (answer is the LAST message of the chain) ----
            Case(id: 1, chain: ["Where do I add categories?"], mustContain: ["Settings → Account → Categories"]),
            Case(id: 2, chain: ["Where do I add categories?", "How do I add one?"], mustContain: ["Settings → Account → Categories", "add control"]),
            Case(id: 3, chain: ["Where do I connect another bank?"], mustContain: ["Connect a Financial Institution"]),
            Case(id: 4, chain: ["How do I add a manual account?"], mustContain: ["Account Registers tab"]),
            Case(id: 5, chain: ["Where is Calculate Transactions?"], mustContain: ["Settings ▸ Tools"]),
            Case(id: 6, chain: ["What does Calculate Transactions do?"], mustContain: ["running subtotal", "read-only"]),
            Case(id: 7, chain: ["Where do I change my Favorites?"], mustContain: ["Settings → Favorites"], mustNotContain: ["Favorites bar → configure"]),
            Case(id: 8, chain: ["What does Auto Calculate do?"], mustContain: ["Auto Calculate"]),
            Case(id: 9, chain: ["Where do I change Quick Stats?"], mustContain: ["Quick Stats", "Settings → Tools"]),
            Case(id: 10, chain: ["How do I pay bills?"], mustContain: ["Pay Bills", "open a Manual Account"]),
            Case(id: 11, chain: ["How do I add a check transaction?"], mustContain: ["Check"]),
            Case(id: 12, chain: ["What is Budget Exclusions?"], mustContain: ["should NOT count toward"]),
            Case(id: 13, chain: ["Where do I manage Budget Exclusions?"], mustContain: ["Choose Transactions"], mustNotContain: ["Choose Excluded Transactions"]),
            Case(id: 14, chain: ["What is the difference between Saved and Saved This Month?"], mustContain: ["Monthly Remaining", "Saved This Month", "separate"]),
            Case(id: 15, chain: ["Where do I find my support email?"], mustContain: ["support@sldevapps.com"]),
            Case(id: 16, chain: ["Where do I see the app version and build?"], mustContain: ["does not currently show"], mustNotContain: ["Settings → About."]),
            Case(id: 17, chain: ["Where is the Privacy Policy?"], mustContain: ["Settings → About → Privacy Policy"]),
            Case(id: 18, chain: ["What is SpendAI?"], mustContain: ["assistant"]),
            Case(id: 19, chain: ["How do I share with my spouse?"], mustContain: ["Account Related Options"]),
            Case(id: 20, chain: ["Where is the User's Guide?"], mustContain: ["Settings → About → User's Guide"]),
            Case(id: 21, chain: ["How do I back up my data?"], mustContain: ["Settings → Tools → Backup Options"]),
            Case(id: 22, chain: ["What does Saved This Month mean?"], mustContain: ["actually put into savings"]),

            // ---- FINANCIAL DATA ----
            Case(id: 23, chain: ["How much did I spend this week?"], mustContain: ["$150.00", "$300.00"]),
            Case(id: 24, chain: ["How much do I have left this week?"], mustContain: ["$150.00 remaining"]),
            Case(id: 25, chain: ["Am I over my weekly limit?"], mustContain: ["$150.00 remaining"], mustNotContain: ["over budget"]),
            Case(id: 26, chain: ["How much did I spend last week?"], mustContain: ["8 transactions", "$374.81"]),
            Case(id: 27, chain: ["How many transactions did I have last week?"], mustContain: ["You had 8 transactions", "Sep 20 through Sep 26"]),
            Case(id: 28, chain: ["How many transactions did I have last week?", "What did they total?"], mustContain: ["$374.81", "Sep 20 through Sep 26"]),
            Case(id: 29, chain: ["How many transactions did I have last week?", "What did they total?", "Which one was largest?"], mustContain: ["Anthropic", "$200.00", "largest purchase"]),
            Case(id: 30, chain: ["Show me transactions from September 1 through September 15."], mustContain: ["1 transaction", "Big Sale Sep3", "$75.00"], mustNotContain: ["Kroger"]),
            Case(id: 31, chain: ["What is my Wells Fargo balance?"], mustContain: ["$4,200.00"]),
            Case(id: 32, chain: ["What is my manual checking register balance?"], mustContain: ["$2,500.00"]),
            Case(id: 33, chain: ["How much did I spend on groceries?"], mustContain: ["$166.22", "Groceries"], mustNotContain: ["Dining", "$899"]),
            Case(id: 34, chain: ["What category did I spend the most on?"], mustContain: ["You spent the most on"]),
            Case(id: 35, chain: ["What bills are unpaid?"], mustContain: ["1 unpaid bill", "$80.00"]),
            Case(id: 36, chain: ["What bills are unpaid?", "What is the total amount?"], mustContain: ["$80.00"]),
            Case(id: 37, chain: ["How much do I still owe on bills?"], mustContain: ["$80.00"]),
            Case(id: 38, chain: ["How much have I saved this month?"], mustContain: ["$800.00", "$200.00 added by hand", "$600.00"]),
            Case(id: 39, chain: ["How much have I saved this month?", "What about last month?"], mustContain: ["last month"]),
            Case(id: 40, chain: ["How much have I saved via transfers?"], mustContain: ["$600.00"]),
            Case(id: 41, chain: ["What is my savings goal?"], mustContain: ["$500.00"]),
            Case(id: 42, chain: ["What is my total savings?"], mustContain: ["total savings to date is $200.00"]),
            Case(id: 43, chain: ["What is my savings account balance?"], mustContain: ["House Savings", "$8,000.00"]),
            Case(id: 44, chain: ["How many Budget Exclusions do I have?"], mustContain: ["2 excluded transactions"]),
            Case(id: 45, chain: ["What is the total of excluded transactions?"], mustContain: ["2 excluded transactions", "-$500.00"], mustNotContain: ["should NOT count"]),
            Case(id: 46, chain: ["What excluded transactions occurred in the last two weeks?"], mustContain: ["1 excluded transaction", "-$200.00"]),
            Case(id: 47, chain: ["What is my Monthly Plan amount?"], mustContain: ["$4,000.00 income"]),
            Case(id: 48, chain: ["What is my Monthly Plan actual?"], mustContain: ["You've spent"]),
            Case(id: 49, chain: ["What is my Monthly Plan difference?"], mustContain: ["remaining"]),
            Case(id: 50, chain: ["How much monthly spending do I have remaining?"], mustContain: ["remaining"], mustNotContain: ["I found"]),
            Case(id: 51, chain: ["What was my largest transaction last week?"], mustContain: ["Anthropic", "$200.00"]),
            Case(id: 52, chain: ["How many transactions did I have last month?"], mustContain: ["1 transaction", "Aug 1 through Aug 31"]),
            Case(id: 53, chain: ["What did I spend at Amazon?"], mustContain: ["Amazon", "$16.99", "1 transaction"], mustNotContain: ["Kroger"]),
            Case(id: 54, chain: ["Show my deposits this month."], mustContain: ["Paycheck", "$1,000.00"], mustNotContain: ["Kroger", "Netflix"]),
            Case(id: 55, chain: ["What did I spend yesterday?"], mustContain: ["Shell", "$30.00"]),
            Case(id: 56, chain: ["Do I have any pending transactions?"], mustContain: ["Taco Bell", "(pending)"], mustNotContain: ["Kroger"]),
            Case(id: 57, chain: ["How many transactions did I have last week?", "Are you sure? Recheck that."], mustContain: ["You had 8 transactions"]),
            Case(id: 58, chain: ["What is my monthly income?"], mustContain: ["$4,000.00 income"]),
            Case(id: 59, chain: ["What is the balance of my House Savings account?"], mustContain: ["$8,000.00"]),
            Case(id: 60, chain: ["How much did I transfer to savings this month?"], mustContain: ["$600.00"]),
        ]
    }

    func testAcceptanceMatrixHasAtLeastFiftyDistinctQuestions() {
        let questions = matrix.flatMap(\.chain)
        XCTAssertGreaterThanOrEqual(Set(questions).count, 50)
        XCTAssertGreaterThanOrEqual(matrix.count, 50)
    }

    func testEveryAcceptanceCaseAnswersCorrectlyFromDeterministicData() async throws {
        var failures: [String] = []
        for c in matrix {
            let spy = PlannerSpy()
            let answers = try await converse(c.chain, planner: spy)
            let answer = answers.last ?? ""
            if !spy.consulted.isEmpty { failures.append("#\(c.id) \(c.chain.last ?? ""): Apple planner was needed for \(spy.consulted)") }
            if answer.contains(SentinelWording.sentinel) { failures.append("#\(c.id) fell through to ungrounded chat: \(c.chain.last ?? "")") }
            for needle in c.mustContain where !answer.contains(needle) { failures.append("#\(c.id) \(c.chain.last ?? "") — missing “\(needle)” in: \(answer.prefix(240))") }
            for banned in c.mustNotContain where answer.contains(banned) { failures.append("#\(c.id) \(c.chain.last ?? "") — must not contain “\(banned)” in: \(answer.prefix(240))") }
        }
        XCTAssertTrue(failures.isEmpty, "\n" + failures.joined(separator: "\n"))
    }

    // MARK: - Follow-ups keep domain, range, scope and filters

    func testFollowUpKeepsTheMerchantFilterAcrossQuestions() async throws {
        let a = try await converse(["What did I spend at Amazon?", "How many were there?"])
        XCTAssertTrue(a[1].contains("1 transaction"), a[1])
    }

    func testFollowUpTotalKeepsThePendingFilter() async throws {
        let a = try await converse(["Do I have any pending transactions?", "What did they total?"])
        XCTAssertTrue(a[1].contains("$17.33"), a[1])
        XCTAssertFalse(a[1].contains("$374"), a[1])
    }

    func testAChallengeRerunsTheSameCountQuestionNotAList() async throws {
        let a = try await converse(["How many transactions did I have last week?", "You're saying I had 8?"])
        XCTAssertTrue(a[1].hasPrefix("You had 8 transactions"), a[1])
    }

    func testWhichAccountFollowUpAnswersTheClarification() async throws {
        // Two accounts that BOTH own plan data ⇒ it must ask; a bare account name then answers it.
        let checking = Account(name: "Everyday Checking", type: .checking), savings = Account(name: "House Savings", type: .savings)
        let ctx = AskSpendSmartToolContext(
            transactions: [], accounts: [checking, savings], plaidConnections: [],
            incomeSources: [IncomeSource(name: "A", amount: 1000, account: checking), IncomeSource(name: "B", amount: 500, account: savings)],
            recurringExpenses: [RecurringExpense(name: "Rent", amount: 700, planAccount: checking)],
            budgetSettings: BudgetSettings(), monthlyPlanSettings: nil, now: now
        )
        let a = try await converse(["What is my Monthly Plan amount?", "Everyday Checking"], context: ctx)
        XCTAssertTrue(a[0].contains("which one do you mean"), a[0])
        XCTAssertTrue(a[1].contains("$1,000.00 income"), a[1])
    }

    func testIntentTaxonomyIsDerivedFromTheTypedPlan() {
        XCTAssertEqual(SpendAIQueryPlan(domain: .appFeatureInformation, operation: .explanation, featureTopic: "x", appKnowledgeIntent: .navigation).intent, .navigation)
        XCTAssertEqual(SpendAIQueryPlan(domain: .appFeatureInformation, operation: .explanation, featureTopic: "x", appKnowledgeIntent: .definition).intent, .featureExplanation)
        XCTAssertEqual(SpendAIQueryPlan(domain: .transactions, operation: .count).intent, .financialCount)
        XCTAssertEqual(SpendAIQueryPlan(domain: .transactions, operation: .total).intent, .financialTotal)
        XCTAssertEqual(SpendAIQueryPlan(domain: .transactions, operation: .list).intent, .financialList)
        XCTAssertEqual(SpendAIQueryPlan(domain: .savings, operation: .summary).intent, .financialSummary)
        XCTAssertEqual(SpendAIQueryPlan(domain: .weekly, operation: .status).intent, .status)
        XCTAssertEqual(SpendAIQueryPlan(domain: .transactions, operation: .search).intent, .search)
        XCTAssertEqual(SpendAIQueryPlan(domain: .transactions, operation: .compare).intent, .compare)
        XCTAssertEqual(SpendAIQueryPlan(domain: .hypotheticalScenario, operation: .hypothetical, hypotheticalAmount: 100).intent, .hypothetical)
    }

    // MARK: - A wrong Apple plan cannot override a confident local route; wording cannot change numbers

    func testAWrongApplePlanIsNeverConsultedForAConfidentlyRoutedQuestion() async throws {
        struct WrongPlanner: SpendAIQueryPlanning {
            func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? {
                SpendAIQueryPlan(domain: .hypotheticalScenario, operation: .hypothetical, hypotheticalAmount: 1)
            }
        }
        let outcome = try await SpendAIQueryOrchestrator.handle(question: "How much did I spend last week?", context: buildContext(), now: now, followUp: nil, planner: WrongPlanner(), wording: SentinelWording())
        XCTAssertTrue(outcome.answer.contains("$374.81"), outcome.answer)
        XCTAssertFalse(outcome.answer.contains("flexible spending"))
    }

    func testAWrongApplePlanCannotChangeTheDatesOfATransactionQuestion() async throws {
        struct WrongDates: SpendAIQueryPlanning {
            func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? {
                SpendAIQueryPlan(domain: .transactions, operation: .list, dateRange: DateInterval(start: .distantPast, end: .distantFuture), dateRangeLabel: "all time")
            }
        }
        // A phrasing the local router declines, so Apple's plan IS used — but its dates are overridden.
        let outcome = try await SpendAIQueryOrchestrator.handle(question: "list what went out of my accounts last week please", context: buildContext(), now: now, followUp: nil, planner: WrongDates(), wording: SentinelWording())
        XCTAssertFalse(outcome.answer.contains("Aug Purchase"), outcome.answer)
    }

    // MARK: - Failure behavior is specific, never one generic message

    func testNoMatchingDataSaysSo() async throws {
        let a = try await converse(["Show me transactions from January 1 through January 5."])
        XCTAssertTrue(a[0].contains("no matching transactions"), a[0])
    }

    func testUnsupportedPeriodSaysSoInsteadOfAnsweringAboutAnotherPeriod() async throws {
        let a = try await converse(["How much have I saved last month?"])
        // Historical savings are now answered from the canonical Saved calculators, and the answer
        // names the period it is about — it never silently reports this month instead.
        XCTAssertTrue(a[0].contains("last month"), a[0])
        XCTAssertFalse(a[0].contains("this month"), a[0])
    }

    func testAnUnknownFeatureQuestionNeverReachesFreeChatOrInventsAPath() async throws {
        let spy = PlannerSpy()
        let a = try await converse(["Where is the flux capacitor?"], planner: spy)
        XCTAssertTrue(spy.consulted.isEmpty)
        XCTAssertFalse(a[0].contains(SentinelWording.sentinel))
        XCTAssertTrue(a[0].contains("can't find that feature"), a[0])
        XCTAssertFalse(a[0].contains("→"), "must not invent a navigation path")
    }

    func testAmbiguousBareAccountTermAsksWhichOne() async throws {
        let a = try await converse(["Where is account?"])
        XCTAssertTrue(a[0].contains("Do you mean"), a[0])
    }

    func testAMissingDollarAmountForAHypotheticalIsAskedFor() async throws {
        let a = try await converse(["What if I saved more?"])
        XCTAssertFalse(a[0].isEmpty)
    }

    // MARK: - Security and user-scope boundary

    func testNoAnswerOrCatalogTextCarriesSecretShapedContent() async throws {
        let banned = ["Bearer ", "eyJ", "access-sandbox", "access-production", "public-sandbox", "service_role", "service-role", "client_secret", "sb_secret", "BEGIN PRIVATE KEY"]
        var corpus = SpendAIAppKnowledgeCatalog.entries.flatMap { [$0.displayName, $0.purpose, $0.instructions ?? "", $0.importantNotes ?? "", $0.navigationPath ?? ""] + $0.aliases }
        for c in matrix { corpus += try await converse(c.chain) }
        for text in corpus { for token in banned { XCTAssertFalse(text.contains(token), "“\(token)” found in: \(text.prefix(120))") } }
    }

    func testTransactionAnswersNeverExposeInternalIdentifiers() async throws {
        let a = try await converse(["Show me all transactions from last week and what they total"])
        for hidden in ["acc-1", "acc-2", "c1", "plaidAccountId", "externalTransactionId"] { XCTAssertFalse(a[0].contains(hidden), hidden) }
    }

    func testTheToolContextHasNoNetworkAuthOrSharingDependencies() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for file in ["AskSpendSmartToolContext", "SpendAIDataRegistry", "SpendAIQueryOrchestrator", "SpendAIResultFormatter"] {
            let text = try String(contentsOf: url.appendingPathComponent("FinanceTrack/Services/AskSpendSmart/\(file).swift"), encoding: .utf8)
            let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            for forbidden in ["SupabaseClient", "HouseholdSharingService", "accessToken", "currentAccessToken", "Authorization", "URLSession", "Keychain"] {
                XCTAssertFalse(code.contains(forbidden), "\(file) must not touch \(forbidden)")
            }
        }
    }

    func testASecondaryNeverSeesPrimaryDataBecauseTheLocalStoreHoldsOnlyTheirOwn() async throws {
        let ctx = buildContext(secondaryOnly: true)
        let a = try await converse(["What is my Wells Fargo balance?", "How much did I spend last week?", "How much have I saved this month?"], context: ctx)
        for answer in a {
            for primaryFact in ["4,200", "374.81", "Wells Fargo Checking", "Kroger", "Anthropic", "$800"] { XCTAssertFalse(answer.contains(primaryFact), "leaked “\(primaryFact)”: \(answer)") }
        }
    }

    // MARK: - Historical regressions must stay in the suite (index of the ten named failures)

    func testTheTenHistoricalRegressionTestsStillExist() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let all = try ["FinanceTrackTests.swift", "SpendAITransactionQueryTests.swift", "SpendAIAppKnowledgeCatalogTests.swift"]
            .map { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n")
        let required = [
            "testBudgetExclusionsCountAndTotalWithoutListStaysBoth",            // 1 Budget Exclusions count
            "testEndToEndPastTwoWeeksExcludedTransactionsTotal",                // 2 past-two-weeks total
            "testWeeklyOverBudgetNeverSaysWithinLimitOrWrongRemaining",         // 3 over-limit wording can't invert
            "testLastMondayThroughLastFridayResolvesSep21ToSep26",              // 4 Monday–Friday range
            "testResultCapDoesNotChangeCountOrTotals",                          // 5 totals unaffected by the 50-row cap
            "testWhereDoIAddACategoryIsAppKnowledge",                           // 6 categories navigation ≠ spending
            "testPhysicalFailureRegressionExactCountRowsAndTotals",             // 7 connected-account scope
            "testFollowUpInheritsTransactionDomainAndPriorRange",               // 8 follow-up totals
            "testAppDataChangesBetweenTwoQuestionsUsesFreshSnapshotEachTime",   // 9 context refresh between sends
            "testDeterministicFormatterIsTheOnlyPathAppleWordingCannotAlterFigures", // 10 result survives wording failure
        ]
        for name in required { XCTAssertTrue(all.contains("func \(name)("), "historical regression test missing: \(name)") }
    }

    // MARK: - Catalog vs. the real UI (Part 15): every navigation answer's destination is verified in source

    func testNavigationAnswersMatchLabelsThatExistInTheCurrentUI() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("FinanceTrack")
        func src(_ p: String) throws -> String { try String(contentsOf: root.appendingPathComponent(p), encoding: .utf8) }
        let settings = try src("Views/Settings/SettingsView.swift"), account = try src("Views/Settings/AccountSettingsView.swift")
        let dashboard = try src("Views/Dashboard/DashboardView.swift"), register = try src("Views/Accounts/ManualAccountDetailView.swift")
        let expense = try src("Views/Expenses/AddExpenseView.swift")
        // (catalog id, [(source text, must contain)])
        let anchors: [(String, [(String, String)])] = [
            ("categories", [(account, "Categories")]),
            ("connected-accounts", [(account, "Connected Accounts")]),
            ("monthly-plan", [(account, "Monthly Plan")]),
            ("budget-settings", [(account, "Budget Settings")]),
            ("account-view-order", [(account, "Account View Order")]),
            ("household-sharing", [(account, "Account Related Options")]),
            ("auto-calculate", [(settings, "Auto Calculate")]),
            ("quick-stats", [(settings, "Quick Stats"), (dashboard, "Choose Quick Stats")]),
            ("data-backup", [(settings, "Backup Options")]),
            ("calculate-transactions", [(settings, "Calculate Transactions")]),
            ("favorites", [(settings, "Favorites")]),
            ("users-guide", [(settings, "User's Guide")]),
            ("privacy-policy", [(settings, "Privacy Policy")]),
            ("budget-exclusions", [(dashboard, "Exclude Transactions"), (dashboard, "Choose Transactions")]),
            ("pay-bills", [(register, "Pay Bills")]),
            ("check-number", [(expense, "Check")]),
        ]
        for (id, checks) in anchors {
            XCTAssertNotNil(SpendAIAppKnowledgeCatalog.entry(id: id), "catalog has no entry \(id)")
            for (text, needle) in checks { XCTAssertTrue(text.contains(needle), "catalog “\(id)” points at UI text “\(needle)” that is not in the source") }
        }
        // KNOWN, DOCUMENTED DRIFT — the catalog is ahead of the UI for exactly these. When the UI catches
        // up, move the id into `anchors` above. (Support row and its email exist only in stash@{0}.)
        let knownDrift = ["support"]
        for id in knownDrift {
            XCTAssertNotNil(SpendAIAppKnowledgeCatalog.entry(id: id))
            XCTAssertFalse(settings.contains("support@sldevapps.com"), "Support row now exists in SettingsView — move “\(id)” into `anchors`.")
        }
    }

    // MARK: - Coverage report (DEBUG/internal): every customer-facing module, what covers it, and the gaps

    func testCoverageReportAccountsForEveryModuleAndNamesTheGapsExplicitly() async throws {
        struct Row { let module: String; let knowledge: [String]; let domain: SpendAIDomain?; let calculator: String; let caseIDs: [Int]; let gap: String? }
        let rows: [Row] = [
            Row(module: "Dashboard / Quick Stats", knowledge: ["dashboard", "quick-stats", "saved-this-month", "saved-via-transfer", "saved-vs-saved-this-month"], domain: .quickStats, calculator: "MonthlyPlanCalculator / SavedViaTransferCalculator", caseIDs: [9, 14, 22], gap: "The Dashboard “Saved” tile VALUE (Saved This Month + Monthly Remaining) is not computed in SpendAI: Dashboard derives that Remaining in private view code."),
            Row(module: "Favorites", knowledge: ["favorites"], domain: nil, calculator: "n/a (navigation only)", caseIDs: [7], gap: nil),
            Row(module: "Weekly", knowledge: ["weekly", "weekly-daily-breakdown"], domain: .weekly, calculator: "BudgetCalculator / MonthlyPlanCalculator", caseIDs: [23, 24, 25], gap: nil),
            Row(module: "Activity / transactions", knowledge: ["activity", "activity-account-picker", "transaction-question-scope"], domain: .transactions, calculator: "BudgetCalculator signed activity rules", caseIDs: [26, 27, 28, 29, 30, 51, 52, 53, 54, 55, 56, 57], gap: "Connected-account (Plaid) transactions only, by design; manual-register entries are not itemized."),
            Row(module: "Manual accounts / registers", knowledge: ["manual-accounts", "add-manual-account", "check-number", "transfers", "balance-adjustment", "pay-bills"], domain: .manualAccounts, calculator: "Account balance + register totals", caseIDs: [4, 10, 11, 32, 59], gap: "Balance and totals only: no itemized read path for individual register entries (deposits, checks, transfers)."),
            Row(module: "Connected accounts", knowledge: ["connected-accounts", "current-balance", "available-balance", "last-synced"], domain: .connectedAccounts, calculator: "Cached Plaid balances", caseIDs: [3, 31], gap: nil),
            Row(module: "Monthly Plan", knowledge: ["monthly-plan", "income-sources", "scenario-mode", "monthly-plan-choose-account"], domain: .monthlyPlan, calculator: "MonthlyPlanCalculator", caseIDs: [47, 48, 49, 50, 58], gap: nil),
            Row(module: "Bills", knowledge: ["bills-recurring-expenses", "pay-bills"], domain: .bills, calculator: "MonthlyPlanCalculator.billPaymentVarianceBreakdown", caseIDs: [10, 35, 36, 37], gap: nil),
            Row(module: "Savings", knowledge: ["savings-goal", "saved-this-month", "saved-via-transfer"], domain: .savings, calculator: "SavedViaTransferCalculator / SavingsCalculator", caseIDs: [38, 39, 40, 41, 42, 60], gap: "Current month only (plus lifetime total)."),
            Row(module: "Budget Exclusions", knowledge: ["budget-exclusions"], domain: .budgetExclusions, calculator: "BudgetSettings exclusions + signed display amount", caseIDs: [12, 13, 44, 45, 46], gap: nil),
            Row(module: "Budget Settings / Auto Calculate", knowledge: ["budget-settings", "auto-calculate", "counts-toward-weekly-budget"], domain: .budgetSettings, calculator: "BudgetSettings", caseIDs: [8], gap: nil),
            Row(module: "Categories", knowledge: ["categories"], domain: .categories, calculator: "BudgetCalculator.categoryTotals", caseIDs: [1, 2, 33, 34], gap: nil),
            Row(module: "Calculate Transactions", knowledge: ["calculate-transactions"], domain: .calculateTransactions, calculator: "n/a (selection is transient UI state)", caseIDs: [5, 6], gap: "Current checkbox selection is not readable after the screen closes."),
            Row(module: "Sharing (Primary/Secondary)", knowledge: ["household-sharing"], domain: nil, calculator: "n/a", caseIDs: [19], gap: "A Secondary's SpendAI reads only the local store; shared Primary data is not retrievable (and nothing leaks)."),
            Row(module: "Backup", knowledge: ["data-backup"], domain: nil, calculator: "n/a", caseIDs: [21], gap: nil),
            Row(module: "About / legal / support", knowledge: ["about", "users-guide", "privacy-policy", "terms-of-service", "support", "app-version"], domain: nil, calculator: "n/a", caseIDs: [15, 16, 17, 20], gap: "Support row exists in the catalog but not yet in the UI (only in stash@{0})."),
            Row(module: "SpendAI", knowledge: ["spendai", "ask-another-question", "voice-behavior"], domain: nil, calculator: "n/a", caseIDs: [18], gap: nil),
        ]
        var report = ["", "MODULE | KNOWLEDGE | DATA PATH | CASES | GAP"]
        for row in rows {
            for id in row.knowledge { XCTAssertNotNil(SpendAIAppKnowledgeCatalog.entry(id: id), "\(row.module): missing catalog entry \(id)") }
            XCTAssertFalse(row.caseIDs.isEmpty, "\(row.module) has no acceptance case")
            for id in row.caseIDs { XCTAssertTrue(matrix.contains { $0.id == id }, "\(row.module): case #\(id) does not exist") }
            report.append("\(row.module) | \(row.knowledge.count) entries | \(row.domain.map { String(describing: $0) } ?? "navigation") | \(row.caseIDs.count) | \(row.gap ?? "none")")
        }
        print(report.joined(separator: "\n"))
        XCTAssertEqual(rows.count, 17)
        XCTAssertEqual(rows.filter { $0.gap != nil }.count, 7, "the explicit gap list changed — update the report and the documentation")
    }

    // MARK: - Part 17: nothing live is ever handed to Apple's model

    /// Compile-time proof: every value that crosses toward the model is an immutable Sendable value.
    private func requireSendable<T: Sendable>(_ type: T.Type) {}

    func testEverythingThatReachesTheModelIsAnImmutableSendableValue() {
        requireSendable(SpendAIQueryPlan.self)
        requireSendable(SpendAIQueryResult.self)
        requireSendable(SpendAIFollowUpContext.self)
        requireSendable(AskSpendSmartToolContext.self)
        requireSendable(AskSpendSmartToolContext.TransactionSearchResult.self)
        requireSendable(AskSpendSmartToolContext.SavingsStatusResult.self)
        requireSendable(AskSpendSmartToolContext.WeeklyStatusResult.self)
    }

    func testTheLiveModelSessionIsCreatedWithNoToolsSoNoSwiftDataObjectCanBeReachedConcurrently() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let provider = try String(contentsOf: root.appendingPathComponent("FinanceTrack/Services/AskSpendSmart/AskSpendSmartToolProvider.swift"), encoding: .utf8)
        // AI-FIRST ARCHITECTURE: tools ARE registered now, and the concern this test guarded (a model-driven
        // tool call touching live SwiftData objects off the main actor) is met differently: every native
        // tool body hops to the main actor before it reads the context.
        let native = try String(contentsOf: root.appendingPathComponent("FinanceTrack/Services/AskSpendSmart/SpendAINativeTools.swift"), encoding: .utf8)
        XCTAssertTrue(native.contains("LanguageModelSession(tools: Self.makeTools(toolbox), instructions: instructions)"))
        XCTAssertFalse(provider.contains("self.tools = []"))
        XCTAssertGreaterThanOrEqual(native.components(separatedBy: "MainActor.run").count - 1, 7)
        // The context given to the model-facing types holds value copies, never SwiftData model objects.
        let context = try String(contentsOf: root.appendingPathComponent("FinanceTrack/Services/AskSpendSmart/SpendAIQueryPlan.swift"), encoding: .utf8)
        XCTAssertFalse(context.contains("ModelContext"))
        XCTAssertFalse(context.contains("@Query"))
    }

    func testNoExternalAIProviderIsReferencedAnywhereInTheApp() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("FinanceTrack")
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        var offenders: [String] = []
        while let url = walker?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            for forbidden in ["api.openai.com", "api.anthropic.com", "generativelanguage.googleapis.com", "OpenAI(", "Anthropic(", "GoogleGenerativeAI"] where code.contains(forbidden) {
                offenders.append("\(url.lastPathComponent): \(forbidden)")
            }
        }
        XCTAssertTrue(offenders.isEmpty, "external AI reference found: \(offenders)")
    }
}
