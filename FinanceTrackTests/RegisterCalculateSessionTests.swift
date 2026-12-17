import XCTest
@testable import FinanceTrack

/// CALCULATE ENTRIES — filtering, selection semantics, financial semantics, entry-point routing.
@MainActor
final class RegisterCalculateSessionTests: XCTestCase {
    private let cal = Calendar.current
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) ?? .now }
    private var now: Date { day(2026, 9, 28) }

    private let acct = Account(name: "Everyday Checking", type: .checking, currentBalance: 0)
    private lazy var mortgage = RecurringExpense(name: "Mortgage", amount: 1400, timing: .midMonth)

    private func e(_ payee: String, _ amount: Decimal, _ y: Int, _ m: Int, _ d: Int, type: TransactionType = .expense,
                   bill: PlanTiming? = nil, linked: RecurringExpense? = nil, check: String? = nil) -> FinanceTransaction {
        FinanceTransaction(amount: amount, date: day(y, m, d), type: type, source: .manual, note: payee, account: acct,
                           linkedRecurringExpense: linked, billTiming: bill, checkNumber: check)
    }

    private func register() -> [FinanceTransaction] {
        [
            e("Mortgage", 1400, 2026, 9, 15, linked: mortgage),
            e("Mortgage", 1400, 2026, 8, 15, linked: mortgage),
            e("Internet", 70, 2026, 9, 14, bill: .midMonth),
            e("Car Insurance", 160, 2026, 9, 30, bill: .endMonth),
            e("Storage", 200, 2026, 9, 2, bill: .beginningMonth),
            e("Coffee Roasters", 12, 2026, 9, 15),                    // on the 15th, NOT Mid Month
            e("Claudia", 350, 2026, 8, 14, check: "001284"),
            e("Paycheck", 2000, 2026, 9, 1, type: .income),
        ]
    }

    // MARK: Filtering

    func testClassificationFilterUsesStoredClassificationsAndCountsEachEntryOnce() {
        var s = RegisterCalculateSession()
        s.filters.classification = .midMonth
        let names = s.visible(in: register(), now: now).map(\.displayName)
        XCTAssertEqual(Set(names), ["Mortgage", "Internet"])
        XCTAssertEqual(names.count, 3, "two linked Mortgage payments + one tagged Internet, each once")
        XCTAssertFalse(names.contains("Coffee Roasters"), "never inferred from the date")
    }

    func testEveryClassificationCanBeFilteredNotJustMidMonth() {
        for timing in PlanTiming.allCases {
            var s = RegisterCalculateSession()
            s.filters.classification = timing
            let visible = s.visible(in: register(), now: now)
            XCTAssertTrue(visible.allSatisfy { TransactionQueryEngine.classification(of: $0) == timing }, "\(timing)")
        }
        var s = RegisterCalculateSession(); s.filters.classification = .endMonth
        XCTAssertEqual(s.visible(in: register(), now: now).map(\.displayName), ["Car Insurance"])
    }

    func testPaidMidMonthBillsThisMonthTotal() {
        // The user's worked example: current month + Mid Month + Select All → total paid.
        var s = RegisterCalculateSession()
        s.filters.period = .thisMonth
        s.filters.classification = .midMonth
        let all = register()
        s.selectAllVisible(in: all, now: now)
        let calc = s.calculation(in: all)
        XCTAssertEqual(calc.aggregate.moneyOut, 1470)
        XCTAssertEqual(calc.aggregate.count, 2)
        XCTAssertEqual(calc.aggregate.moneyIn, 0)
    }

    func testPeriodPresetsAndDirectionAndPayeeAndCategoryFilters() {
        var s = RegisterCalculateSession()
        s.filters.period = .lastMonth
        XCTAssertEqual(s.visible(in: register(), now: now).map(\.displayName).sorted(), ["Claudia", "Mortgage"])
        s.filters = RegisterCalculateFilters(); s.filters.direction = .moneyIn
        XCTAssertEqual(s.visible(in: register(), now: now).map(\.displayName), ["Paycheck"])
        s.filters = RegisterCalculateFilters(); s.filters.payeeText = "001284"
        XCTAssertEqual(s.visible(in: register(), now: now).map(\.displayName), ["Claudia"], "check number is searchable")
        s.filters = RegisterCalculateFilters(); s.filters.period = .custom
        s.filters.customStart = day(2026, 9, 14); s.filters.customEnd = day(2026, 9, 15)
        XCTAssertEqual(Set(s.visible(in: register(), now: now).map(\.displayName)), ["Mortgage", "Internet", "Coffee Roasters"], "custom range end is inclusive")
        XCTAssertFalse(RegisterCalculateFilters().isActive)
        XCTAssertTrue(s.filters.isActive)
    }

    // MARK: Selection behavior

    func testSelectionSurvivesFilterChangesAndHiddenSelectionIsReported() {
        let all = register()
        var s = RegisterCalculateSession()
        s.filters.classification = .midMonth
        s.selectAllVisible(in: all, now: now)
        XCTAssertEqual(s.counts(in: all, now: now), .init(visible: 3, selected: 3, hiddenSelected: 0, visibleSelected: 3))
        s.filters.classification = .endMonth                          // change filter inside the same session
        let c = s.counts(in: all, now: now)
        XCTAssertEqual(c.visible, 1)
        XCTAssertEqual(c.selected, 3)
        XCTAssertEqual(c.hiddenSelected, 3)
        XCTAssertEqual(c.visibleSelected, 0)
        XCTAssertEqual(s.calculation(in: all).aggregate.moneyOut, 2870, "hidden selected entries still count toward the totals")
        s.selectAllVisible(in: all, now: now)                         // adds Car Insurance, keeps the rest
        XCTAssertEqual(s.counts(in: all, now: now).selected, 4)
    }

    func testSelectAllSelectsOnlyTheCurrentFilterNotUnrelatedHistory() {
        let all = register()
        var s = RegisterCalculateSession()
        s.filters.payeeText = "Claudia"
        s.selectAllVisible(in: all, now: now)
        XCTAssertEqual(s.counts(in: all, now: now).selected, 1)
        XCTAssertEqual(s.calculation(in: all).aggregate.moneyOut, 350)
    }

    func testClearAllClearsEverythingIncludingHiddenSelections() {
        let all = register()
        var s = RegisterCalculateSession()
        s.selectAllVisible(in: all, now: now)
        s.filters.payeeText = "Claudia"
        s.clearAll()
        XCTAssertEqual(s.counts(in: all, now: now).selected, 0)
        XCTAssertTrue(s.calculation(in: all).isEmpty)
    }

    func testToggleAndSelectionOfDeletedEntriesIsIgnored() {
        var all = register()
        var s = RegisterCalculateSession()
        s.toggle(all[0]); s.toggle(all[1])
        s.toggle(all[1])
        XCTAssertEqual(s.counts(in: all, now: now).selected, 1)
        all.removeFirst()                                              // entry deleted elsewhere
        XCTAssertEqual(s.counts(in: all, now: now).selected, 0)
    }

    func testANewSessionStartsEmptyAndUnfiltered() {
        // Leaving Calculate Entries (or switching account, which rebuilds the owning view) discards state.
        let fresh = RegisterCalculateSession()
        XCTAssertTrue(fresh.selectedIDs.isEmpty)
        XCTAssertFalse(fresh.filters.isActive)
    }

    // MARK: Financial semantics

    func testTransfersRefundsAndAdjustmentsAreNeverSilentlySpendingOrDeposits() {
        let list = [
            e("Groceries", 100, 2026, 9, 1),
            e("Refund", 20, 2026, 9, 2, type: .refund),
            e("To Savings", 300, 2026, 9, 3, type: .transferToSavings),
            e("Adjust down", 5, 2026, 9, 4, type: .adjustmentDecrease),
            e("Adjust up", 8, 2026, 9, 5, type: .adjustmentIncrease),
            e("Card payment", 400, 2026, 9, 6, type: .creditCardPayment),
            e("Legacy transfer", 50, 2026, 9, 7, type: .transfer),
            e("Reconcile", 999, 2026, 9, 8, type: .balanceAdjustment),
        ]
        let a = RegisterEntryCalculation.make(from: list).aggregate
        XCTAssertEqual(a.moneyOut, 405)          // 100 + 300 + 5
        XCTAssertEqual(a.moneyIn, 28)            // 20 + 8
        XCTAssertEqual(a.net, -377)
        XCTAssertEqual(a.count, 8)
        XCTAssertEqual(a.neutralCount, 3, "card payment, transfer and balance adjustment are listed but not totalled")
        var q = TransactionQuery(); q.direction = .moneyIn
        XCTAssertEqual(Set(TransactionQueryEngine.matches(in: list, query: q).map(\.displayName)), ["Refund", "Adjust up"])
    }

    func testScheduledUnpaidBillsAreNotRegisterEntriesSoNeverAddedToTotals() {
        // A scheduled bill is a RecurringExpense, not a FinanceTransaction — it cannot appear in a
        // register selection at all, so it can never be summed as spending.
        let planned = RecurringExpense(name: "Gym", amount: 45, timing: .midMonth)
        XCTAssertEqual(planned.amount, 45)
        XCTAssertEqual(RegisterEntryCalculation.make(from: register()).aggregate.moneyOut, 3592)
        XCTAssertFalse(RegisterEntryCalculation.make(from: register()).payeeGroups.contains { $0.name == "Gym" })
    }

    func testPlaidEntriesCanBeCalculatedEvenThoughTheyCannotBeDeleted() {
        let plaid = FinanceTransaction(amount: 60, date: day(2026, 9, 1), type: .expense, source: .plaid, note: "", externalTransactionId: "p1", merchantName: "Fresh Market", plaidAccountId: "a")
        XCTAssertNotEqual(ManualTransactionDeletionService.eligibility(for: plaid), .eligible)
        var s = RegisterCalculateSession()
        s.toggle(plaid)
        XCTAssertEqual(s.calculation(in: [plaid]).aggregate.moneyOut, 60)
    }

    func testMoneyKeepsFullDecimalPrecision() {
        let list = [e("A", Decimal(string: "10.10")!, 2026, 9, 1), e("B", Decimal(string: "0.20")!, 2026, 9, 2)]
        XCTAssertEqual(RegisterEntryCalculation.make(from: list).aggregate.moneyOut, Decimal(string: "10.30"))
    }

    // MARK: Entry point, privacy and the standard calculator (source-level routing checks)

    private func source(_ relative: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../FinanceTrack/\(relative)").standardized
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testCalculatorIconOffersCalculatorAndCalculateEntriesAndKeepsTheStandardCalculator() throws {
        let src = try source("Views/Accounts/ManualAccountDetailView.swift")
        let start = try XCTUnwrap(src.range(of: "private var calculatorButton: some View"))
        let body = String(src[start.lowerBound...].prefix(1100))
        XCTAssertTrue(body.contains("Menu {"))
        XCTAssertTrue(body.contains("Button(\"Calculator\"") && body.contains("isPresentingCalculator = true"))
        XCTAssertTrue(body.contains("Button(\"Calculate Entries\"") && body.contains("startCalculatingEntries()"))
        XCTAssertTrue(body.contains("Image(\"CalculatorIcon\")"), "the existing icon is kept")
        XCTAssertTrue(src.contains("CalculatorView()"), "the standard calculator is still presented")
        XCTAssertFalse(src.contains("Button(isCalculatingEntries ? \"Done\" : \"Calculate\")"), "no permanent Calculate button in the register header")
    }

    func testCalculateEntriesDoesNotOpenTheStandardCalculatorOrChangeBalances() throws {
        let src = try source("Views/Accounts/ManualAccountDetailView.swift")
        let start = try XCTUnwrap(src.range(of: "private func startCalculatingEntries()"))
        let body = String(src[start.lowerBound...].prefix(400))
        XCTAssertFalse(body.contains("isPresentingCalculator"))
        XCTAssertFalse(body.contains("currentBalance"))
        let calc = try source("Services/RegisterCalculateSession.swift") + (try source("Services/RegisterEntryCalculator.swift"))
        XCTAssertFalse(calc.contains("modelContext") || calc.contains("ModelContext") || calc.contains(".save()") || calc.contains("currentBalance"), "calculation never writes")
    }

    func testTotalsAndBarMaskEveryFigureInPrivacyMode() throws {
        let src = try source("Views/Components/CalculateEntriesViews.swift")
        XCTAssertGreaterThanOrEqual(src.components(separatedBy: "isPrivacyModeEnabled ? \"•••••\"").count - 1, 4)
        XCTAssertFalse(src.contains("CurrencyFormat.string(from: a.moneyOut)"), "no unmasked money formatting")
    }

    func testActivityCalculateIsSeparateFromImportSelectionAndStatesItsScope() throws {
        let src = try source("Views/Expenses/ExpenseListView.swift")
        XCTAssertTrue(src.contains("calculateSession"))
        XCTAssertTrue(src.contains("Totals cover only the entries you select here, not all account history."))
        XCTAssertTrue(src.contains("isCalculatingEntries = true\n                    isSelectingTransactions = false"))
    }

    func testStandardCalculatorEngineStillWorks() {
        var engine = CalculatorEngine()
        engine.inputDigit(7); engine.setOperation(.add); engine.inputDigit(3); engine.equals()
        XCTAssertEqual(engine.entryText, "10")
    }
}
