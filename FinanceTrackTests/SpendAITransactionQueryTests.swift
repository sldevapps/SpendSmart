import XCTest
@testable import FinanceTrack

/// SpendAI transaction questions: the date range, the count, the itemized rows, the totals and the
/// follow-up behaviour, all resolved by deterministic Swift. Reference date is Monday 2026-09-28.
@MainActor
final class SpendAITransactionQueryTests: XCTestCase {

    // MARK: Fixture

    private let calendar = Calendar.current
    private var now: Date { at(28, 10) }

    private func at(_ day: Int, _ hour: Int = 12, month: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)) ?? .now
    }

    /// A connected-account (Plaid) transaction unless `source` says otherwise.
    private func txn(_ name: String, _ amount: Decimal, day: Int, hour: Int = 12, type: TransactionType = .expense,
                     pending: Bool = false, account: Account? = nil, id: UUID = UUID(), external: String? = nil,
                     source: TransactionSource = .plaid, plaidAccount: String? = "acc-1", importedFrom: UUID? = nil) -> FinanceTransaction {
        FinanceTransaction(id: id, amount: amount, date: at(day, hour), type: type, source: source, isPending: pending,
                           externalTransactionId: external, merchantName: name,
                           plaidAccountId: source == .plaid ? plaidAccount : nil, account: account, importedFromTransactionId: importedFrom)
    }

    private func connection(_ id: String, _ institution: String, account: String) -> PlaidConnection {
        PlaidConnection(
            id: id, institutionId: "ins_\(id)", institutionName: institution,
            cachedBalances: [account: CachedPlaidAccountBalance(accountId: account, name: "\(institution) Checking", mask: "1234", type: "depository", subtype: "checking", currentBalance: 100, availableBalance: 100, creditLimit: nil, isoCurrencyCode: "USD", unofficialCurrencyCode: nil, updatedAt: .now)]
        )
    }

    private let checking = Account(name: "Everyday Checking", type: .checking)

    private func fixture() -> [FinanceTransaction] {
        [
            txn("Sun20 A", 10, day: 20), txn("Sun20 B", 5, day: 20),
            txn("Kroger", 46.22, day: 21), txn("Starbucks", 25, day: 21),
            txn("Amazon", 16.99, day: 22), txn("Paycheck", 1000, day: 22, type: .income, plaidAccount: "acc-2"),
            // Register and dashboard entries: never part of a transaction answer.
            txn("Register Rent", 800, day: 22, account: checking, source: .manual),
            txn("Cash Lunch", 12, day: 23, source: .manual),
            txn("Taco Bell", 17.33, day: 23, pending: true),
            txn("Netflix", 26.99, day: 24, hour: 21), txn("Store Refund", 10, day: 24, type: .refund),
            txn("Apple", 3.99, day: 25), txn("To Savings", 100, day: 25, type: .transferToSavings),
            txn("Home Depot", 42.28, day: 26), txn("Anthropic", 200, day: 26),
            txn("Shell", 30, day: 27),
            txn("Amazon", 20.01, day: 28), txn("Netflix", 26.99, day: 28)
        ]
    }

    private func context(_ transactions: [FinanceTransaction]? = nil, weekStartsOnSunday: Bool = true) -> AskSpendSmartToolContext {
        let settings = BudgetSettings()
        settings.weekStartsOnSunday = weekStartsOnSunday
        return AskSpendSmartToolContext(
            transactions: transactions ?? fixture(), accounts: [checking],
            plaidConnections: [connection("conn-1", "Chase", account: "acc-1"), connection("conn-2", "Wells Fargo", account: "acc-2")], incomeSources: [],
            recurringExpenses: [], budgetSettings: settings, monthlyPlanSettings: nil, now: now
        )
    }

    private func plan(_ question: String, followUp: SpendAIFollowUpContext? = nil, sunday: Bool = true) -> SpendAIQueryPlan? {
        AskSpendSmartFallbackRouter.routeGeneralized(question, now: now, followUp: followUp, weekStartsOnSunday: sunday)
    }

    private func search(_ plan: SpendAIQueryPlan, _ ctx: AskSpendSmartToolContext? = nil) -> AskSpendSmartToolContext.TransactionSearchResult {
        guard case .transactionList(let result, _, _) = SpendAIDataRegistry.execute(plan, using: ctx ?? context()) else {
            XCTFail("expected a transaction list"); fatalError()
        }
        return result
    }

    private let q3 = "Show me the transactions from last Monday through last Friday and what the amounts are for each and what is the total of all those"

    // MARK: Date resolution

    func testLastMondayThroughLastFridayResolvesSep21ToSep26() throws {
        let range = try XCTUnwrap(plan(q3)?.dateRange)
        XCTAssertEqual(range.start, at(21, 0))
        XCTAssertEqual(range.end, at(26, 0))
    }

    func testSep27Sep28AndSep20AreExcludedFromMondayThroughFriday() throws {
        let result = search(try XCTUnwrap(plan(q3)))
        let dates = Set(result.transactions.map(\.date))
        XCTAssertTrue(dates.isDisjoint(with: ["2026-09-20", "2026-09-26", "2026-09-27", "2026-09-28"]))
    }

    func testPhysicalFailureRegressionExactCountRowsAndTotals() throws {
        let result = search(try XCTUnwrap(plan(q3)))
        XCTAssertEqual(result.totalMatchCount, 9)
        XCTAssertEqual(result.transactions.count, 9)
        XCTAssertEqual(result.spendingTotal, "236.52")
        XCTAssertEqual(result.depositTotal, "1010.00")
        XCTAssertEqual(result.netTotal, "773.48")
        XCTAssertEqual(result.appliedRangeStart, "2026-09-21")
        XCTAssertEqual(result.appliedRangeEnd, "2026-09-25")
        XCTAssertEqual(Set(result.transactions.map(\.description)),
                       ["Kroger", "Starbucks", "Amazon", "Paycheck", "Taco Bell", "Netflix", "Store Refund", "Apple", "To Savings"])
    }

    func testReturnedDetailDatesAllInsideTheRange() throws {
        let result = search(try XCTUnwrap(plan(q3)))
        for row in result.transactions { XCTAssertTrue((row.date >= "2026-09-21") && (row.date <= "2026-09-25"), row.date) }
    }

    func testLocalDateOfAnEveningPurchaseIsNotShiftedByUTC() throws {
        let result = search(try XCTUnwrap(plan(q3)))
        XCTAssertEqual(result.transactions.first { $0.description == "Netflix" }?.date, "2026-09-24")
    }

    func testLastWeekUsesTheWeekStartPreference() throws {
        let sunday = try XCTUnwrap(plan("how many transactions did I have last week", sunday: true)?.dateRange)
        XCTAssertEqual(sunday.start, at(20, 0)); XCTAssertEqual(sunday.end, at(27, 0))
        let monday = try XCTUnwrap(plan("how many transactions did I have last week", sunday: false)?.dateRange)
        XCTAssertEqual(monday.start, at(21, 0)); XCTAssertEqual(monday.end, at(28, 0))
    }

    func testLastWeekDiffersFromPastSevenDays() throws {
        let lastWeek = try XCTUnwrap(plan("show my transactions last week")?.dateRange)
        let rolling = try XCTUnwrap(plan("show my transactions in the past 7 days")?.dateRange)
        XCTAssertNotEqual(lastWeek, rolling)
        XCTAssertEqual(rolling.start, at(22, 0)); XCTAssertEqual(rolling.end, at(29, 0))
    }

    func testOtherNaturalDatesResolve() throws {
        let calendar = self.calendar
        func range(_ text: String) -> DateInterval? { SpendAIDateRangeResolver.resolve(text, now: now, calendar: calendar, weekStartsOnSunday: true).0 }
        XCTAssertEqual(range("transactions today"), DateRangeHelper.dayRangeContaining(now))
        XCTAssertEqual(range("transactions yesterday")?.start, at(27, 0))
        XCTAssertEqual(range("transactions last friday")?.start, at(25, 0))
        XCTAssertEqual(range("transactions last monday")?.start, at(21, 0))
        XCTAssertEqual(range("transactions this month"), DateRangeHelper.monthRangeContaining(now))
        XCTAssertEqual(range("transactions last month"), DateRangeHelper.lastMonthRange(relativeTo: now))
        XCTAssertEqual(range("transactions past two weeks")?.start, at(15, 0))
        XCTAssertEqual(range("transactions last 14 days")?.start, at(15, 0))
    }

    func testMondayToFridayLastWeekStaysInsideThatWeek() throws {
        let range = try XCTUnwrap(plan("transactions monday to friday last week")?.dateRange)
        XCTAssertEqual(range.start, at(21, 0)); XCTAssertEqual(range.end, at(26, 0))
    }

    // MARK: Count, totals, cap

    func testCountEqualsFixtureCountForLastWeek() throws {
        let result = search(try XCTUnwrap(plan("how many transactions did I have last week")))
        XCTAssertEqual(result.totalMatchCount, 13)
        XCTAssertEqual(result.spendingTotal, "493.80")
    }

    func testResultCapDoesNotChangeCountOrTotals() {
        let many = (0..<59).map { txn("Coffee \($0)", 1, day: 22, hour: 8 + ($0 % 10)) }
        let capped = SpendAIQueryPlan(domain: .transactions, operation: .all, dateRange: DateInterval(start: at(21, 0), end: at(26, 0)), resultLimit: 50)
        let result = search(capped, context(many))
        XCTAssertEqual(result.totalMatchCount, 59)
        XCTAssertEqual(result.transactions.count, 50)
        XCTAssertTrue(result.truncated)
        XCTAssertEqual(result.spendingTotal, "59.00")
        XCTAssertEqual(result.netTotal, "-59.00")
    }

    func testTruncatedAnswerStillStatesTheTotal() {
        let many = (0..<59).map { txn("Coffee \($0)", 1, day: 22) }
        let plan = SpendAIQueryPlan(domain: .transactions, operation: .all, dateRange: DateInterval(start: at(21, 0), end: at(26, 0)))
        let answer = SpendAIResultFormatter.format(SpendAIDataRegistry.execute(plan, using: context(many)))
        XCTAssertTrue(answer.contains("I found 59 transactions"))
        XCTAssertTrue(answer.contains("Showing the most recent 50 of 59"))
        XCTAssertTrue(answer.contains("Total spent: $59.00"))
    }

    func testCountItemsAndTotalAllComeBack() async throws {
        let outcome = try await SpendAIQueryOrchestrator.handle(
            question: q3, context: context(), now: now, followUp: nil, planner: NeverPlanner(), wording: NoWording())
        XCTAssertTrue(outcome.answer.contains("I found 9 transactions on your connected accounts from Sep 21 through Sep 25."))
        XCTAssertTrue(outcome.answer.contains("• Kroger — $46.22"))
        XCTAssertTrue(outcome.answer.contains("• Paycheck — $1,000.00 (deposit)"))
        XCTAssertTrue(outcome.answer.contains("• Taco Bell — $17.33 (pending)"))
        XCTAssertTrue(outcome.answer.contains("Total spent: $236.52. Total deposited: $1,010.00. Net activity: $773.48."))
        XCTAssertFalse(outcome.answer.contains("Sep 27")); XCTAssertFalse(outcome.answer.contains("Sep 28"))
    }

    func testHowManyAmountsAndTotalQuestionIsOneCompoundPlan() throws {
        let p = try XCTUnwrap(plan("How many transactions did I have last week what is the amount for each and what is it total up to"))
        XCTAssertEqual(p.domain, .transactions)
        XCTAssertEqual(p.operation, .all)
        XCTAssertNil(AskSpendSmartFallbackRouter.routeMultiple("How many transactions did I have last week what is the amount for each and what is it total up to", now: now))
    }

    func testOnlyOutgoingMatchesGiveASingleSpendingTotal() {
        let plan = SpendAIQueryPlan(domain: .transactions, operation: .all, dateRange: DateInterval(start: at(21, 0), end: at(22, 0)))
        let answer = SpendAIResultFormatter.format(SpendAIDataRegistry.execute(plan, using: context()))
        XCTAssertTrue(answer.hasSuffix("Total spent: $71.22"))
    }

    func testZeroMatchesIsAnHonestZero() {
        let plan = SpendAIQueryPlan(domain: .transactions, operation: .all, dateRange: DateInterval(start: at(1, 0, month: 3), end: at(2, 0, month: 3)))
        let answer = SpendAIResultFormatter.format(SpendAIDataRegistry.execute(plan, using: context()))
        XCTAssertTrue(answer.hasPrefix("I found no matching transactions"))
    }

    // MARK: Filters combined with the date range

    private var weekdays: DateInterval { DateInterval(start: at(21, 0), end: at(26, 0)) }

    func testPendingFilterWithDateRange() {
        let result = search(SpendAIQueryPlan(domain: .transactions, operation: .list, dateRange: weekdays, pendingFilter: .pendingOnly))
        XCTAssertEqual(result.transactions.map(\.description), ["Taco Bell"])
    }

    func testAccountFilterWithDateRange() {
        let result = search(SpendAIQueryPlan(domain: .transactions, operation: .list, dateRange: weekdays, accountFilter: "Wells"))
        XCTAssertEqual(result.transactions.map(\.description), ["Paycheck"])
    }

    func testMerchantFilterWithDateRange() {
        let result = search(SpendAIQueryPlan(domain: .transactions, operation: .list, dateRange: weekdays, merchantFilter: "Amazon"))
        XCTAssertEqual(result.totalMatchCount, 1)
        XCTAssertEqual(result.transactions.first?.date, "2026-09-22")
    }

    func testAmountFilterWithDateRange() {
        let inside = search(SpendAIQueryPlan(domain: .transactions, operation: .list, dateRange: weekdays, exactAmount: 46.22))
        XCTAssertEqual(inside.totalMatchCount, 1)
        let outside = search(SpendAIQueryPlan(domain: .transactions, operation: .list, dateRange: weekdays, exactAmount: 42.28))
        XCTAssertEqual(outside.totalMatchCount, 0)
    }

    // MARK: Identity / duplicates

    func testNoDuplicateIdentityInResults() throws {
        let sourceId = UUID()
        let all = fixture() + [
            txn("Kroger", 46.22, day: 21, id: sourceId, external: "ext-1", source: .plaid),
            txn("Kroger", 46.22, day: 21, external: "ext-1", source: .plaid),
            txn("Kroger (register copy)", 46.22, day: 21, source: .manual, importedFrom: sourceId)
        ]
        let result = search(try XCTUnwrap(plan(q3)), context(all))
        let ids = result.transactions.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count)
        XCTAssertEqual(result.transactions.filter { $0.description.hasPrefix("Kroger") }.count, 2)
        XCTAssertEqual(result.totalMatchCount, 10)
    }

    func testSeparateTransactionsWithTheSameAmountMerchantAndDateAreBothKept() throws {
        let all = [txn("Starbucks", 5, day: 22), txn("Starbucks", 5, day: 22)]
        XCTAssertEqual(search(try XCTUnwrap(plan(q3)), context(all)).totalMatchCount, 2)
    }

    // MARK: Follow-ups

    private func ranContext() throws -> SpendAIFollowUpContext {
        let first = try XCTUnwrap(plan("How many transactions did I have last week"))
        return SpendAIFollowUpContext(domain: first.domain, dateRange: first.dateRange, dateRangeLabel: first.dateRangeLabel)
    }

    func testFollowUpInheritsTransactionDomainAndPriorRange() throws {
        let p = try XCTUnwrap(plan("you're saying I had that many?", followUp: try ranContext()))
        XCTAssertEqual(p.domain, .transactions)
        XCTAssertEqual(p.dateRange, try ranContext().dateRange)
        XCTAssertNil(p.merchantFilter); XCTAssertNil(p.exactAmount)
    }

    func testMondayToFridayFollowUpRefinesThePriorRange() throws {
        let p = try XCTUnwrap(plan("You're saying I had 59 transactions just from Monday to Friday?", followUp: try ranContext()))
        XCTAssertEqual(p.domain, .transactions)
        XCTAssertNil(p.exactAmount)
        XCTAssertEqual(p.dateRange?.start, at(21, 0)); XCTAssertEqual(p.dateRange?.end, at(26, 0))
    }

    func testChallengeReRunsTheRegistryInsteadOfSearchingForANumber() async throws {
        let outcome = try await SpendAIQueryOrchestrator.handle(
            question: "You're saying I had 59 transactions just from Monday to Friday?", context: context(), now: now,
            followUp: try ranContext(), planner: NeverPlanner(), wording: NoWording())
        XCTAssertFalse(outcome.answer.contains("no matching"))
        XCTAssertTrue(outcome.answer.contains("I found 9 transactions on your connected accounts from Sep 21 through Sep 25."))
        XCTAssertEqual(outcome.followUp?.domain, .transactions)
    }

    func testBareCountIsNeverTreatedAsADollarAmount() throws {
        XCTAssertNil(plan("show me 59 transactions from last week")?.exactAmount)
        XCTAssertEqual(plan("find my $34.75 charge")?.exactAmount, 34.75)
    }


    // MARK: Connected accounts only

    func testRegisterAndDashboardEntriesNeverAppear() throws {
        let result = search(try XCTUnwrap(plan("show me all my transactions from september 21 to september 25")))
        XCTAssertFalse(result.transactions.contains { $0.description == "Register Rent" || $0.description == "Cash Lunch" })
        let allTime = search(SpendAIQueryPlan(domain: .transactions, operation: .list))
        XCTAssertEqual(allTime.totalMatchCount, 16)
    }

    func testRegisterOnlyDataGivesAnHonestZero() {
        let registerOnly = [txn("Register Rent", 800, day: 22, account: checking, source: .manual)]
        let answer = SpendAIResultFormatter.format(SpendAIDataRegistry.execute(
            SpendAIQueryPlan(domain: .transactions, operation: .all, dateRange: weekdays), using: context(registerOnly)))
        XCTAssertTrue(answer.hasPrefix("I found no matching transactions on your connected accounts"))
    }

    // MARK: Explicit date ranges

    func testExplicitNamedRangeIsInclusiveOfBothDays() throws {
        let range = try XCTUnwrap(plan("show me transactions from september 21 to september 23")?.dateRange)
        XCTAssertEqual(range.start, at(21, 0)); XCTAssertEqual(range.end, at(24, 0))
    }

    func testExplicitRangeVariants() throws {
        func range(_ text: String) -> DateInterval? { plan(text)?.dateRange }
        XCTAssertEqual(range("transactions between sep 3 and sep 7")?.start, at(3, 0))
        XCTAssertEqual(range("transactions between sep 3 and sep 7")?.end, at(8, 0))
        XCTAssertEqual(range("transactions september 1st through 15th")?.end, at(16, 0))
        XCTAssertEqual(range("transactions 9/21 to 9/23")?.start, at(21, 0))
        XCTAssertEqual(range("transactions 9/21 - 9/23")?.end, at(24, 0))
        XCTAssertEqual(range("transactions from august 30 to september 2")?.start, at(30, 0, month: 8))
        XCTAssertEqual(range("transactions from august 30 to september 2")?.end, at(3, 0))
    }

    func testExplicitRangeCountsOnlyThoseDays() throws {
        let result = search(try XCTUnwrap(plan("how many transactions between september 21 and september 23")))
        XCTAssertEqual(result.totalMatchCount, 5)
        XCTAssertEqual(result.appliedRangeStart, "2026-09-21")
        XCTAssertEqual(result.appliedRangeEnd, "2026-09-23")
    }

    func testAndInsideARangeDoesNotSplitTheQuestion() {
        XCTAssertNil(AskSpendSmartFallbackRouter.routeMultiple("show me transactions between september 21 and september 23", now: now))
    }

    func testBackwardsRangeIsNotTreatedAsARange() {
        XCTAssertNil(SpendAIDateRangeResolver.explicitDateRange("transactions from september 23 to september 21", now: now, calendar: calendar))
    }

    func testExplicitRangeAnswerStatesTheRange() async throws {
        let outcome = try await SpendAIQueryOrchestrator.handle(
            question: "show me transactions from september 21 to september 23", context: context(), now: now, followUp: nil,
            planner: NeverPlanner(), wording: NoWording())
        XCTAssertTrue(outcome.answer.contains("from Sep 21 through Sep 23"))
        XCTAssertFalse(outcome.answer.contains("Sep 24"))
    }

    // MARK: Guarantees

    func testPlannerDatesCannotOverrideTheWordedRange() async throws {
        struct WrongDates: SpendAIQueryPlanning {
            let wrong: DateInterval
            func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? {
                SpendAIQueryPlan(domain: .transactions, operation: .list, dateRange: wrong, dateRangeLabel: "that range")
            }
        }
        let outcome = try await SpendAIQueryOrchestrator.handle(
            question: "what did I buy monday to friday last week", context: context(), now: now, followUp: nil,
            planner: WrongDates(wrong: DateInterval(start: at(27, 0), end: at(29, 0))), wording: NoWording())
        XCTAssertTrue(outcome.answer.contains("from Sep 21 through Sep 25"))
    }

    func testAppleWordingCannotChangeNumbers() async throws {
        struct Corrupting: SpendAIWordingGenerating {
            func word(question: String, result: SpendAIQueryResult) async throws -> String { "$1.00 total" }
            func plainReply(to question: String) async throws -> String { "hi" }
        }
        let outcome = try await SpendAIQueryOrchestrator.handle(
            question: q3, context: context(), now: now, followUp: nil, planner: NeverPlanner(), wording: Corrupting())
        XCTAssertTrue(outcome.answer.contains("$236.52"))
        XCTAssertFalse(outcome.answer.contains("$1.00 total"))
    }

    func testBudgetExclusionsRoutingIsUnchanged() throws {
        let p = try XCTUnwrap(plan("how many excluded transactions do I have this week"))
        XCTAssertEqual(p.domain, .budgetExclusions)
    }

    func testWeeklyDomainRoutingIsUnchanged() throws {
        XCTAssertEqual(plan("how much have I spent this week")?.domain, .weekly)
    }

    func testNoNetworkOrExternalAIIsReferenced() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        for name in ["SpendAIDateRangeResolver", "SpendAIResultFormatter", "SpendAIDataRegistry", "SpendAIQueryOrchestrator"] {
            let source = try String(contentsOf: root.appendingPathComponent("FinanceTrack/Services/AskSpendSmart/\(name).swift"), encoding: .utf8)
            for banned in ["URLSession", "openai", "anthropic.com", "gemini"] {
                XCTAssertFalse(source.lowercased().contains(banned.lowercased()), "\(name) mentions \(banned)")
            }
        }
    }

    // MARK: Domain vs scope — "connected accounts" is a filter, never the domain

    private let physicalQuestion = "Show me all transactions on my connected accounts from September 21 through September 25 tell me how many there were show me each amount and give me the total"

    func testPhysicalQueryRoutesToTransactionsNotConnectedAccounts() throws {
        let p = try XCTUnwrap(plan(physicalQuestion))
        XCTAssertEqual(p.domain, .transactions)
        XCTAssertNotEqual(p.domain, .connectedAccounts)
    }

    func testPhysicalQueryResolvesTheExactRangeAndCompoundOutput() throws {
        let p = try XCTUnwrap(plan(physicalQuestion))
        XCTAssertEqual(p.dateRange?.start, at(21, 0))
        XCTAssertEqual(p.dateRange?.end, at(26, 0))
        XCTAssertEqual(p.operation, .all)
    }

    func testPhysicalQueryExecutesTheTransactionPathNotTheBalancePath() throws {
        let p = try XCTUnwrap(plan(physicalQuestion))
        let result = SpendAIDataRegistry.execute(p, using: context())
        guard case .transactionList = result else {
            return XCTFail("expected .transactionList, the connected-account balance path ran instead")
        }
    }

    func testPhysicalQueryAnswerIsNeverAnAccountBalanceParagraph() throws {
        let p = try XCTUnwrap(plan(physicalQuestion))
        let answer = SpendAIResultFormatter.format(SpendAIDataRegistry.execute(p, using: context()))
        XCTAssertFalse(answer.contains("Here are your account balances"))
        XCTAssertTrue(answer.contains("I found 9 transactions"))
    }

    /// ARCHITECTURAL GUARANTEE — a `.transactions` plan can never be executed or formatted as an
    /// account-balance result, regardless of wording. Exercises the registry/formatter directly, not
    /// just this one sentence.
    func testTransactionDomainPlanCanNeverProduceAnAccountBalanceResult() {
        let plans = [
            SpendAIQueryPlan(domain: .transactions, operation: .all, dateRange: weekdays),
            SpendAIQueryPlan(domain: .transactions, operation: .count),
            SpendAIQueryPlan(domain: .transactions, operation: .list, accountFilter: "connected accounts")
        ]
        for plan in plans {
            let result = SpendAIDataRegistry.execute(plan, using: context())
            guard case .transactionList = result else { return XCTFail("a .transactions plan produced \(result)") }
            let answer = SpendAIResultFormatter.format(result)
            XCTAssertFalse(answer.contains("account balances"))
        }
    }

    // MARK: Legitimate balance queries still route to connectedAccounts (Part 10)

    func testWellsFargoBalanceQuestionStillRoutesToConnectedAccounts() {
        XCTAssertEqual(plan("What is my Wells Fargo balance?")?.domain, .connectedAccounts)
    }

    func testAmexBalanceQuestionStillRoutesToConnectedAccounts() {
        XCTAssertEqual(plan("What is my Amex balance?")?.domain, .connectedAccounts)
    }

    func testConnectedAccountBalancesQuestionStillRoutesToConnectedAccounts() {
        XCTAssertEqual(plan("Show my connected account balances.")?.domain, .connectedAccounts)
    }

    func testSavingsBalanceQuestionRoutesToSavings() {
        XCTAssertEqual(plan("How much money is in savings?")?.domain, .savings)
    }

    // MARK: Transaction + account-filter questions route to transactions (Part 11)

    func testTransactionsOnWellsFargoRoutesToTransactionsWithFilter() throws {
        let p = try XCTUnwrap(plan("Show transactions on Wells Fargo."))
        XCTAssertEqual(p.domain, .transactions)
        XCTAssertEqual(p.accountFilter, "wells fargo")
    }

    func testSpentOnAmexLastWeekRoutesToTransactionsWithFilter() throws {
        let p = try XCTUnwrap(plan("What did I spend on Amex last week?"))
        XCTAssertEqual(p.domain, .transactions)
        XCTAssertEqual(p.accountFilter, "amex")
    }

    func testAllTransactionsOnConnectedAccountsRoutesToTransactions() throws {
        let p = try XCTUnwrap(plan("Show all transactions on my connected accounts."))
        XCTAssertEqual(p.domain, .transactions)
    }

    func testTransactionsOnCheckingWithExplicitRangeRoutesToTransactions() throws {
        let p = try XCTUnwrap(plan("What transactions did I have on my checking account September 1 through September 15?"))
        XCTAssertEqual(p.domain, .transactions)
        XCTAssertEqual(p.accountFilter, "checking")
        XCTAssertEqual(p.dateRange?.start, at(1, 0))
        XCTAssertEqual(p.dateRange?.end, at(16, 0))
    }

    func testChargesOnCreditCardLastMonthRoutesToTransactions() {
        XCTAssertEqual(plan("How many charges were on my credit card last month?")?.domain, .transactions)
    }

    // MARK: Follow-up adds an account filter without losing domain/range (Part 14)

    func testFollowUpNarrowingToAnAccountKeepsDomainAndRange() throws {
        let first = try XCTUnwrap(plan(physicalQuestion))
        let followUp = SpendAIFollowUpContext(domain: first.domain, dateRange: first.dateRange, dateRangeLabel: first.dateRangeLabel)
        // No domain wording of its own — inherits domain/range per the existing follow-up rule,
        // and the account name is recognized as a filter on that same follow-up call.
        let p = try XCTUnwrap(plan("which were on wells fargo", followUp: followUp))
        XCTAssertEqual(p.domain, .transactions)
        XCTAssertEqual(p.dateRange, first.dateRange)
    }

    // MARK: Readability (Part 15)

    func testFormatterNeverPacksTransactionsIntoASemicolonParagraph() throws {
        let answer = SpendAIResultFormatter.format(SpendAIDataRegistry.execute(try XCTUnwrap(plan(physicalQuestion)), using: context()))
        XCTAssertFalse(answer.contains("; "))
    }

    func testFormatterGroupsByDateOnSeparateLines() throws {
        let answer = SpendAIResultFormatter.format(SpendAIDataRegistry.execute(try XCTUnwrap(plan(physicalQuestion)), using: context()))
        let lines = answer.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertTrue(lines.contains("Sep 21"))
        XCTAssertTrue(lines.contains("Sep 22"))
        XCTAssertTrue(lines.contains(where: { $0.hasPrefix("• Kroger") }))
    }

    func testFormatterPutsTotalsOnTheirOwnLine() throws {
        let answer = SpendAIResultFormatter.format(SpendAIDataRegistry.execute(try XCTUnwrap(plan(physicalQuestion)), using: context()))
        let lines = answer.split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.last?.contains("Total spent") == true)
    }

    func testDepositsAreVisiblyMarked() throws {
        let answer = SpendAIResultFormatter.format(SpendAIDataRegistry.execute(try XCTUnwrap(plan(physicalQuestion)), using: context()))
        XCTAssertTrue(answer.contains("• Paycheck — $1,000.00 (deposit)"))
    }

    // MARK: Fakes

    private struct NeverPlanner: SpendAIQueryPlanning {
        func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? {
            XCTFail("the deterministic router should have handled this"); return nil
        }
    }

    private struct NoWording: SpendAIWordingGenerating {
        func word(question: String, result: SpendAIQueryResult) async throws -> String { "" }
        func plainReply(to question: String) async throws -> String { "" }
    }
}
