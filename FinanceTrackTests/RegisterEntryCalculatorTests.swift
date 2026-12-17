import XCTest
@testable import FinanceTrack

/// REGISTER "CALCULATE ENTRIES" — the calculation layer behind the register/Activity Calculate mode.
/// Uses the same fixtures shape as SpendAI's acceptance suite and asserts IDENTICAL results, since
/// both run through `TransactionQueryEngine`.
@MainActor
final class RegisterEntryCalculatorTests: XCTestCase {
    private let cal = Calendar.current
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) ?? .now }

    private func entries() -> (all: [FinanceTransaction], byName: [String: FinanceTransaction]) {
        let acct = Account(name: "Everyday Checking", type: .checking, currentBalance: 0)
        let mortgage = RecurringExpense(name: "Mortgage", amount: 1400, timing: .midMonth)
        func e(_ payee: String, _ amount: Decimal, _ m: Int, _ d: Int, type: TransactionType = .expense, bill: PlanTiming? = nil,
               linked: RecurringExpense? = nil, check: String? = nil) -> FinanceTransaction {
            FinanceTransaction(amount: amount, date: day(2026, m, d), type: type, source: .manual, note: payee, account: acct,
                               linkedRecurringExpense: linked, billTiming: bill, checkNumber: check)
        }
        let list = [
            e("Mortgage", 1400, 8, 15, linked: mortgage),
            e("Water Utility", 90, 8, 16, bill: .midMonth),
            e("Car Insurance", 160, 8, 30, bill: .endMonth),
            e("Claudia", 350, 8, 14, check: "001284"),
            e("Claudia", 300, 6, 10, check: "001270"),
            e("Paycheck", 2000, 8, 1, type: .income),
        ]
        return (list, Dictionary(uniqueKeysWithValues: list.enumerated().map { ("\($0.offset)", $0.element) }))
    }

    func testTotalsDirectionAndCount() {
        let c = RegisterEntryCalculation.make(from: entries().all)
        XCTAssertEqual(c.aggregate.count, 6)
        XCTAssertEqual(c.aggregate.moneyOut, 2300)      // 1400+90+160+350+300
        XCTAssertEqual(c.aggregate.moneyIn, 2000)
        XCTAssertEqual(c.aggregate.net, -300)
        XCTAssertEqual(c.aggregate.moneyOutCount, 5)
        XCTAssertEqual(c.aggregate.moneyInCount, 1)
    }

    func testExtremesAndCheckNumbers() {
        let c = RegisterEntryCalculation.make(from: entries().all)
        XCTAssertEqual(c.aggregate.largestOut?.payee, "Mortgage")
        XCTAssertEqual(c.aggregate.smallestOut?.payee, "Water Utility")
        XCTAssertEqual(c.aggregate.latest?.payee, "Car Insurance")
        XCTAssertEqual(c.aggregate.earliest?.payee, "Claudia")
        XCTAssertEqual(c.aggregate.earliest?.checkNumber, "001270")
    }

    func testClassificationGroupsCountEachEntryOnceInTheRightOrder() {
        let c = RegisterEntryCalculation.make(from: entries().all)
        XCTAssertEqual(c.classGroups.map(\.label), ["Mid-Month", "End of Month", RegisterEntryCalculation.notClassifiedLabel])
        XCTAssertEqual(c.classGroups[0].aggregate.moneyOut, 1490)   // linked bill + direct tag, once each
        XCTAssertEqual(c.classGroups[0].aggregate.count, 2)
        XCTAssertEqual(c.classGroups[1].aggregate.moneyOut, 160)
        XCTAssertEqual(c.classGroups[2].aggregate.count, 3)          // two checks + the paycheck
        XCTAssertEqual(c.classGroups.reduce(0) { $0 + $1.aggregate.count }, c.aggregate.count)
    }

    func testPayeeGroupsAreCaseInsensitiveAndLargestFirst() {
        let c = RegisterEntryCalculation.make(from: entries().all)
        XCTAssertEqual(c.payeeGroups.first?.name, "Mortgage")
        let claudia = c.payeeGroups.first { $0.name == "Claudia" }
        XCTAssertEqual(claudia?.aggregate.moneyOut, 650)
        XCTAssertEqual(claudia?.aggregate.count, 2)
    }

    func testSelectionRecalculatesFromTheTickedEntriesOnly() {
        let all = entries().all
        let picked = Set([all[0].id, all[3].id])
        let c = RegisterEntryCalculation.make(from: all, selectedIDs: picked)
        XCTAssertEqual(c.aggregate.count, 2)
        XCTAssertEqual(c.aggregate.moneyOut, 1750)
        XCTAssertTrue(RegisterEntryCalculation.make(from: all, selectedIDs: []).isEmpty)
    }

    func testADuplicateConnectedTransactionInTheSelectionIsCountedOnce() {
        let a = FinanceTransaction(amount: 25, date: day(2026, 9, 1), type: .expense, source: .plaid, note: "", externalTransactionId: "x1", merchantName: "Cafe Uno", plaidAccountId: "p")
        let b = FinanceTransaction(amount: 25, date: day(2026, 9, 1), type: .expense, source: .plaid, note: "", externalTransactionId: "x1", merchantName: "Cafe Uno", plaidAccountId: "p")
        XCTAssertEqual(RegisterEntryCalculation.make(from: [a, b]).aggregate.moneyOut, 25)
    }

    /// The calculator and SpendAI must give identical results for equivalent records.
    func testCalculatorMatchesSpendAIForTheSameRecords() {
        let all = entries().all
        let calc = RegisterEntryCalculation.make(from: all)
        let ctx = AskSpendSmartToolContext(transactions: all, accounts: [], plaidConnections: [], incomeSources: [], recurringExpenses: [],
                                           budgetSettings: BudgetSettings(), monthlyPlanSettings: nil, now: day(2026, 9, 28))
        var q = TransactionQuery()
        q.billTimings = [.midMonth]
        let spendAI = ctx.recordAnswer(for: SpendAIRecordRequest(query: q, focus: .total, subject: "Mid-Month bills", rangeLabel: "all time"))
        XCTAssertEqual(spendAI.aggregate, calc.classGroups.first { $0.id == PlanTiming.midMonth.rawValue }?.aggregate)
        let everything = ctx.recordAnswer(for: SpendAIRecordRequest(query: TransactionQuery(), focus: .total, subject: "all", rangeLabel: "all time"))
        XCTAssertEqual(everything.aggregate, calc.aggregate)
    }
}
