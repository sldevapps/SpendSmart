import XCTest
@testable import FinanceTrack

/// SPENDAI RUNTIME ACCURACY — generic financial-engine tests.
///
/// Everything here runs the REAL toolbox, engine and verifier over a synthetic ledger ("Lindenmere") that was
/// built to reproduce the failure shape seen on a physical iPhone: several entries sharing one amount, an
/// unrelated payee whose text contains that number, registers AND connected activity, and entries on more than
/// one register. No amount, payee or phrase from that report appears anywhere in production code. The amount
/// used here (220.00) is arbitrary and every behaviour is also exercised with other amounts.
///
/// SIMULATED tests (marked) drive the coordinator with a scripted responder; they prove the safety net, not
/// the model.
@MainActor
final class SpendAIRuntimeAccuracyTests: XCTestCase {

    private let cal = Calendar.current
    private func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12)) ?? .now }
    private var now: Date { day(2027, 6, 15) }

    private struct Ledger {
        let toolbox: SpendAIToolbox
        let context: AskSpendSmartToolContext
        let checking: Account
        let savings: Account
        let transactions: [FinanceTransaction]
    }

    private func tx(_ payee: String, _ amount: Decimal, _ y: Int, _ m: Int, _ d: Int, type: TransactionType = .expense, check: String? = nil,
                    account: Account?, memo: String? = nil, destination: Account? = nil, source: TransactionSource = .manual,
                    pending: Bool = false, bill: PlanTiming? = nil, plaidAccount: String? = nil) -> FinanceTransaction {
        FinanceTransaction(amount: amount, date: day(y, m, d), type: type, source: source, note: memo ?? payee, isPending: pending,
                           merchantName: payee, plaidAccountId: plaidAccount, account: account, transferDestinationAccount: destination,
                           billTiming: bill, checkNumber: check)
    }

    private func ledger(withRegisterEntries: Bool = true) -> Ledger {
        let checking = Account(name: "Lindenmere Checking", type: .checking, currentBalance: 900)
        let savings = Account(name: "Lindenmere Reserve", type: .savings, currentBalance: 5000)
        var all: [FinanceTransaction] = []
        if withRegisterEntries {
            all += [
                // Five entries of exactly 220.00 on the checking register, of mixed kinds and dates.
                tx("Orchard Supply", 220, 2027, 1, 5, check: "001284", account: checking, bill: .beginningMonth),
                tx("Fenwick Utilities", 220, 2027, 2, 9, account: checking, bill: .midMonth),
                tx("Quill Books", 220, 2027, 4, 20, account: checking, pending: true),
                tx("Marlow Payroll", 220, 2027, 3, 1, type: .income, account: checking),
                tx("Tidewater Refund", 220, 2027, 5, 2, type: .refund, account: checking),
                // One 220.00 on the OTHER register, one 220.00 neutral card payment, one 220.00 transfer into savings.
                tx("Orchard Supply", 220, 2027, 5, 11, account: savings),
                tx("Lindenmere Card", 220, 2027, 5, 12, type: .creditCardPayment, account: checking),
                tx("To Reserve", 220, 2027, 5, 13, type: .transferToSavings, account: checking, destination: savings),
                // Near misses that must never match 220.00 exactly.
                tx("Pine Cafe", 22, 2027, 5, 14, account: checking),
                tx("Pine Cafe", 2200, 2027, 5, 15, account: checking),
                tx("Pine Cafe", Decimal(string: "220.01")!, 2027, 5, 16, account: checking),
                tx("Pine Cafe", Decimal(string: "219.99")!, 2027, 5, 17, account: checking),
                // The bug shape: a small amount whose TEXT contains the number (store #2201, memo "ref 220").
                tx("Garden Cafe #2201", Decimal(string: "19.10")!, 2027, 5, 18, account: checking, memo: "Garden Cafe #2201 ref 220"),
                tx("Hollis Hardware", 35, 2027, 5, 19, account: checking, memo: "invoice 220 corrected"),
                tx("Leading Zero", 40, 2027, 5, 20, check: "000220", account: checking),
            ]
        }
        // Connected (Plaid) activity: no manual account, one with amount 220.00.
        all += [
            tx("Bank Grocer", 220, 2027, 5, 21, account: nil, source: .plaid, plaidAccount: "acct-1"),
            tx("Bank Fuel", 61, 2027, 5, 22, account: nil, source: .plaid, plaidAccount: "acct-1"),
        ]
        let context = AskSpendSmartToolContext(transactions: all, accounts: withRegisterEntries ? [checking, savings] : [], plaidConnections: [], incomeSources: [],
                                               recurringExpenses: [], budgetSettings: BudgetSettings(), monthlyPlanSettings: nil, savingsEntries: [], now: now)
        return Ledger(toolbox: SpendAIToolbox(contextBox: AskSpendSmartToolContextBox(context)), context: context, checking: checking, savings: savings, transactions: all)
    }

    /// Each call is its own question (the toolbox caps tool calls per question).
    private func search(_ l: Ledger, _ a: SpendAIRecordSearchArguments) -> SpendAIToolOutput {
        l.toolbox.recorder.beginTurn()
        return l.toolbox.searchRecords(a)
    }

    // MARK: 1. Reproduction of the physical-iPhone failure shape

    func testNumericTextSearchNeverMatchesAmountsOrLongerNumbers() {
        // The old behaviour: text "220" matched "Garden Cafe #2201" ($19.10). Engine-level proof.
        let l = ledger()
        var q = TransactionQuery(); q.text = "220"
        let hits = TransactionQueryEngine.matches(in: l.transactions, query: q)
        XCTAssertFalse(TransactionQueryEngine.textMatches(["Garden Cafe #2201"], needle: "220"), "a numeric text needle must match whole tokens only, never inside #2201")
        XCTAssertTrue(TransactionQueryEngine.textMatches(["Invoice 220 corrected"], needle: "220"))
        // It may still match the memo that contains the whole word 220 — text is text — but it can never produce an amount match.
        XCTAssertTrue(hits.allSatisfy { TransactionQueryEngine.textMatches(TransactionQueryEngine.searchableText($0), needle: "220") })
    }

    func testTool_NumberInTextFieldIsRejectedWithACorrectionHint() {
        let l = ledger()
        for text in ["220", "$220", "220.00", "$220.00", "220 dollars", " 1,220 "] {
            let out = search(l, .init(payeeOrText: text))
            XCTAssertTrue(out.isError, "'\(text)' must not be accepted as a text search")
            XCTAssertTrue(out.text.contains("amountComparison"), out.text)
            XCTAssertEqual(out.trace?.validation, "rejected before running")
        }
        // Words that merely contain digits are still legitimate text.
        XCTAssertFalse(search(l, .init(payeeOrText: "Garden Cafe")).isError)
    }

    func testTool_ExactAmountAcrossRegistersCountsEveryMatchAndNothingElse() {
        let l = ledger()
        let out = search(l, .init(source: "register", operation: "count", amountComparison: "equals", amount: 220))
        XCTAssertFalse(out.isError, out.text)
        // 5 on checking + 1 on savings + card payment + transfer = 8 register entries of exactly 220.00.
        XCTAssertEqual(out.recordCount, 8)
        XCTAssertTrue(out.text.contains("PRIMARY RESULT — number of matching entries: 8"), out.text)
        XCTAssertTrue(out.headline.hasPrefix("I found 8 matching entries"), out.headline)
        XCTAssertFalse(out.text.contains("Garden Cafe"), "a $19.10 entry whose text contains 220 must never appear")
        XCTAssertEqual(out.trace?.operation, "count")
        XCTAssertEqual(out.trace?.amountOperator, "equals")
        XCTAssertEqual(out.trace?.resolvedSource, "register")
        XCTAssertEqual(out.trace?.validation, "passed")
        // The connected 220.00 is NOT in a register search…
        XCTAssertFalse(out.text.contains("Bank Grocer"))
        // …and is found when the source is connected, or all.
        XCTAssertEqual(search(l, .init(source: "connected", operation: "count", amountComparison: "equals", amount: 220)).recordCount, 1)
        XCTAssertEqual(search(l, .init(source: "all", operation: "count", amountComparison: "equals", amount: 220)).recordCount, 9)
    }

    func testCountIsNeverSubstitutedByATotal() {
        let l = ledger()
        let out = search(l, .init(source: "register", accountType: "checking", direction: "out", operation: "count", amountComparison: "equals", amount: 220))
        // Money out on the checking register at exactly 220.00: Orchard, Fenwick, Quill and the transfer to savings.
        XCTAssertEqual(out.recordCount, 4)
        XCTAssertTrue(out.text.contains("PRIMARY RESULT — number of matching entries:"))
        XCTAssertFalse(out.headline.contains("$"), "a count answer must not lead with a dollar total: \(out.headline)")
    }

    // MARK: 2. Amount operators (generic)

    private func count(_ l: Ledger, _ cmp: String, _ amount: Double, upper: Double? = nil, tol: Double? = nil) -> Int? {
        let out = search(l, .init(source: "register", accountType: "checking", operation: "count", amountComparison: cmp, amount: amount, amountUpper: upper, approximateTolerance: tol))
        XCTAssertFalse(out.isError, out.text)
        return out.recordCount
    }

    func testAmountOperatorsAreExactAtTheCentAndUseAbsoluteMagnitude() {
        let l = ledger()
        func expected(_ keep: (Decimal) -> Bool) -> Int {
            l.transactions.filter { $0.source != .plaid && $0.account?.type == .checking || $0.transferDestinationAccount?.type == .checking }
                .filter { keep($0.amount) }.count
        }
        XCTAssertEqual(count(l, "equals", 220), expected { $0 == 220 })
        XCTAssertEqual(count(l, "equals", 219.99), 1)
        XCTAssertEqual(count(l, "equals", 220.01), 1)
        XCTAssertEqual(count(l, "greaterThan", 220), expected { $0 > 220 })
        XCTAssertEqual(count(l, "greaterThanOrEqual", 220), expected { $0 >= 220 })
        XCTAssertEqual(count(l, "lessThan", 220), expected { $0 < 220 })
        XCTAssertEqual(count(l, "lessThanOrEqual", 220), expected { $0 <= 220 })
        XCTAssertEqual(count(l, "between", 219.99, upper: 220.01), expected { $0 >= Decimal(string: "219.99")! && $0 <= Decimal(string: "220.01")! })
        XCTAssertEqual(count(l, "between", 220.01, upper: 219.99), count(l, "between", 219.99, upper: 220.01), "reversed bounds are the same range")
        // Approximately: documented default tolerance is one dollar either side.
        XCTAssertEqual(count(l, "approximately", 220), expected { abs($0 - 220) <= 1 })
        XCTAssertEqual(count(l, "approximately", 220, tol: 0), expected { $0 == 220 })
        // A negative number is compared by magnitude.
        XCTAssertEqual(count(l, "equals", -220), count(l, "equals", 220))
        // Floating-point sums must not break equality: 0.1 + 0.2 is 0.30000000000000004 as a Double.
        let l2 = Ledger(toolbox: l.toolbox, context: l.context, checking: l.checking, savings: l.savings, transactions: l.transactions)
        l2.toolbox.recorder.beginTurn()
        XCTAssertEqual(search(l2, .init(operation: "count", amountComparison: "equals", amount: 0.1 + 0.2)).recordCount, 0)
        XCTAssertEqual(search(l2, .init(operation: "count", amountComparison: "equals", amount: 19.1)).recordCount, 1)
    }

    func testAmountArgumentValidation() {
        let l = ledger()
        XCTAssertTrue(search(l, .init(amountComparison: "equals")).isError, "operator without an amount")
        XCTAssertTrue(search(l, .init(amount: 220)).isError, "amount without an operator")
        XCTAssertTrue(search(l, .init(amountComparison: "between", amount: 10)).isError, "between needs both ends")
        XCTAssertTrue(search(l, .init(amountComparison: "roughly", amount: 10)).isError, "unknown operator")
        XCTAssertTrue(search(l, .init(minAmount: 1, amountComparison: "equals", amount: 10)).isError, "mixing legacy and typed filters")
        XCTAssertTrue(search(l, .init(amountComparison: "equals", amount: .infinity)).isError)
        XCTAssertTrue(search(l, .init(operation: "tally")).isError)
        XCTAssertTrue(search(l, .init(operation: "group")).isError, "group needs groupBy")
        XCTAssertTrue(search(l, .init(operation: "count", groupBy: "payee")).isError, "groupBy with a non-group operation")
    }

    // MARK: 3. Combined filters, direction, neutral types, pending, checks

    func testCombinedAmountDateDirectionPayeeAndClassificationFilters() {
        let l = ledger()
        let byPayee = search(l, .init(payeeOrText: "Orchard", operation: "count", amountComparison: "equals", amount: 220))
        XCTAssertEqual(byPayee.recordCount, 2) // checking + savings register
        let dated = search(l, .init(periodPhrase: "may 2027", direction: "out", operation: "count", amountComparison: "equals", amount: 220))
        // May 2027 money-out 220s: Orchard (savings, 5/11), To Reserve (5/13); card payment is neutral; refund is money in.
        // May 2027, money out, exactly 220.00: Orchard (savings register), To Reserve, and the connected Bank Grocer.
        XCTAssertEqual(dated.recordCount, 3)
        let classified = search(l, .init(billClassification: "beginningOfMonth", operation: "count", amountComparison: "equals", amount: 220))
        XCTAssertEqual(classified.recordCount, 1)
        let incomeOnly = search(l, .init(direction: "in", operation: "count", amountComparison: "equals", amount: 220))
        XCTAssertEqual(incomeOnly.recordCount, 2) // income + refund
        let neutral = search(l, .init(transactionTypes: ["creditCardPayment"], operation: "count", amountComparison: "equals", amount: 220))
        XCTAssertEqual(neutral.recordCount, 1)
        XCTAssertEqual(search(l, .init(direction: "out", operation: "count", amountComparison: "equals", amount: 220, measure: "grossOut")).trace?.direction, "out")
    }

    func testPendingPostedAndLeadingZeroCheckNumbers() {
        let l = ledger()
        XCTAssertEqual(search(l, .init(pendingStatus: "pending", operation: "count", amountComparison: "equals", amount: 220)).recordCount, 1)
        XCTAssertEqual(search(l, .init(checkNumber: "1284", operation: "count")).recordCount, 1)
        let zero = search(l, .init(checkNumber: "000220", operation: "count"))
        XCTAssertEqual(zero.recordCount, 1)
        XCTAssertTrue(zero.text.contains("check #000220"), "leading zeros are preserved when displayed")
        // Check numbers are not amounts: check #220 equals an amount-220 query only through checkNumber.
        XCTAssertEqual(search(l, .init(checksOnly: true, operation: "count", amountComparison: "equals", amount: 220)).recordCount, 1)
    }

    func testOperationsLeadWithTheirOwnAnswer() {
        let l = ledger()
        let base = SpendAIRecordSearchArguments(source: "register", accountType: "checking", amountComparison: "between", amount: 200, amountUpper: 230)
        func run(_ op: String, measure: String? = nil) -> SpendAIToolOutput {
            var a = base; a.operation = op; a.measure = measure
            return search(l, a)
        }
        XCTAssertTrue(run("sum", measure: "spending").text.contains("PRIMARY RESULT — Spending"))
        XCTAssertTrue(run("average", measure: "spending").text.contains("PRIMARY RESULT — average of 5"))
        XCTAssertTrue(run("maximum", measure: "spending").text.contains("PRIMARY RESULT — largest"))
        XCTAssertTrue(run("minimum", measure: "spending").text.contains("PRIMARY RESULT — smallest"))
        XCTAssertTrue(run("latest").text.contains("PRIMARY RESULT — latest matching entry"))
        XCTAssertTrue(run("earliest").text.contains("PRIMARY RESULT — earliest matching entry"))
        var g = base; g.operation = "group"; g.groupBy = "payee"
        XCTAssertTrue(search(l, g).text.contains("GROUPED BY payee"))
        var c = base; c.operation = "compare"; c.periodPhrase = "march 2027"; c.comparePeriodPhrase = "may 2027"
        XCTAssertTrue(search(l, c).text.contains("COMPARISON PERIOD"))
    }

    // MARK: 4. Register / account scope resolution

    func testRegisterSourceNeverReturnsConnectedAndReportsWhatWasSearched() {
        let l = ledger()
        let out = search(l, .init(source: "register", operation: "count"))
        XCTAssertFalse(out.text.contains("Bank Grocer"))
        XCTAssertTrue(out.text.contains("Registers available: 2 manual register account(s)"), out.text)
        XCTAssertTrue(out.text.contains("ALL of them were searched"))
        XCTAssertEqual(out.trace?.manualRegisterRecords, 15)
        XCTAssertEqual(out.trace?.connectedRecords, 2)
        XCTAssertEqual(out.trace?.recordsSearched, 15)
    }

    func testAccountTypeAndNameScoping() {
        let l = ledger()
        let savings = search(l, .init(accountType: "savings", operation: "count", amountComparison: "equals", amount: 220))
        // savings register: its own Orchard entry + the transfer into it (listed in both registers).
        XCTAssertEqual(savings.recordCount, 2)
        let named = search(l, .init(account: "Lindenmere Reserve", operation: "count", amountComparison: "equals", amount: 220))
        XCTAssertEqual(named.recordCount, 2)
        XCTAssertTrue(search(l, .init(account: "Nonexistent Bank", operation: "count")).isError)
        XCTAssertTrue(search(l, .init(accountType: "yacht")).isError)
    }

    func testRegisterScreenAndSpendAIAgreeOnWhichEntriesBelongToARegister() {
        // The register screen's own rule: account == this OR transferDestinationAccount == this.
        let l = ledger()
        for account in [l.checking, l.savings] {
            let screen = Set(l.transactions.filter { $0.account?.id == account.id || $0.transferDestinationAccount?.id == account.id }.map(\.id))
            var q = TransactionQuery(); q.accountNames = [account.name]
            let spendAI = Set(l.context.matchingRecords(for: q).map(\.id))
            XCTAssertEqual(screen, spendAI, "\(account.name): SpendAI and the register screen must list the same entries")
            // …and the same totals Calculate Entries would produce for them.
            let calc = RegisterEntryCalculation.make(from: l.transactions.filter { screen.contains($0.id) }).aggregate
            let a = TransactionQueryEngine.aggregate(l.context.matchingRecords(for: q))
            XCTAssertEqual(a.count, calc.count); XCTAssertEqual(a.moneyOut, calc.moneyOut); XCTAssertEqual(a.moneyIn, calc.moneyIn)
            XCTAssertEqual(a.expenseTotal, calc.expenseTotal); XCTAssertEqual(a.incomeTotal, calc.incomeTotal); XCTAssertEqual(a.neutralCount, calc.neutralCount)
        }
    }

    func testUnavailableRegisterIsNotReportedAsZeroMatches() {
        let l = ledger(withRegisterEntries: false)
        let out = search(l, .init(source: "register", operation: "count", amountComparison: "equals", amount: 220))
        XCTAssertFalse(out.isError)
        XCTAssertNil(out.recordCount, "unavailable is not a count of zero")
        XCTAssertTrue(out.text.contains("REGISTER UNAVAILABLE"))
        XCTAssertTrue(out.trace?.sourceStatus.contains("unavailable") ?? false)
        let typed = search(l, .init(accountType: "checking", operation: "count"))
        XCTAssertNil(typed.recordCount)
        // A register that WAS searched and had no match says so, with how many records were searched.
        let l2 = ledger()
        let none = search(l2, .init(source: "register", operation: "count", amountComparison: "equals", amount: 99999))
        XCTAssertEqual(none.recordCount, 0)
        XCTAssertTrue(none.text.contains("NO MATCHING ENTRIES in 15 records searched"), none.text)
    }

    // MARK: 5. Query validator

    func testValidatorFlagsRecordsThatContradictTheirQuery() {
        let l = ledger()
        var all = TransactionQuery()
        let records = l.context.matchingRecords(for: all)
        all.amountFilter = .equals(220)
        XCTAssertFalse(SpendAIQueryValidator.violations(records: records, query: all).isEmpty, "unfiltered records must violate an exact-amount query")
        var good = TransactionQuery(); good.amountFilter = .equals(220); good.direction = .moneyOut; good.source = .registerOnly
        XCTAssertTrue(SpendAIQueryValidator.violations(records: l.context.matchingRecords(for: good), query: good).isEmpty)
        var dup = good; dup.source = .all
        let r = l.context.matchingRecords(for: good)
        XCTAssertFalse(SpendAIQueryValidator.violations(records: r + [r[0]], query: dup).isEmpty, "a repeated record is an engine error")
    }

    func testEveryAmountOperatorAgreesBetweenEngineAndIndependentValidator() {
        let l = ledger()
        let filters: [TransactionAmountFilter] = [.equals(220), .greaterThan(220), .greaterThanOrEqual(220), .lessThan(220), .lessThanOrEqual(220),
                                                  .between(20, 230), .approximately(220, tolerance: 1)]
        for f in filters {
            var q = TransactionQuery(); q.amountFilter = f
            let hits = l.context.matchingRecords(for: q)
            XCTAssertTrue(SpendAIQueryValidator.violations(records: hits, query: q).isEmpty, f.description)
            // Completeness: nothing that satisfies the filter was left out.
            let expected = TransactionQueryEngine.uniqueTransactions(l.transactions).filter { f.matches($0.amount) }.count
            XCTAssertEqual(hits.count, expected, f.description)
        }
    }

    // MARK: 6. Question constraints + answer verification

    func testQuestionConstraintsReadOnlyLiteralDollarAmounts() {
        XCTAssertEqual(SpendAIQuestionConstraints.statedAmounts(in: "how many $140 transactions"), [140])
        XCTAssertEqual(SpendAIQuestionConstraints.statedAmounts(in: "checks between $100.50 and $300"), [Decimal(string: "100.50")!, 300])
        XCTAssertEqual(SpendAIQuestionConstraints.statedAmounts(in: "payments of 75 dollars"), [75])
        XCTAssertTrue(SpendAIQuestionConstraints.statedAmounts(in: "what is check 1284 and the 3 bills").isEmpty, "bare numbers are not amounts")
        XCTAssertEqual(SpendAIQuestionConstraints.unpreservedAmounts(question: "$220 entries", appliedFilters: [nil], searchedRecords: true), [220])
        XCTAssertEqual(SpendAIQuestionConstraints.unpreservedAmounts(question: "$220 entries", appliedFilters: [.equals(220)], searchedRecords: true), [])
        XCTAssertEqual(SpendAIQuestionConstraints.unpreservedAmounts(question: "between $100 and $300", appliedFilters: [.between(100, 300)], searchedRecords: true), [])
        XCTAssertEqual(SpendAIQuestionConstraints.unpreservedAmounts(question: "over $200", appliedFilters: [.greaterThan(200)], searchedRecords: true), [])
        XCTAssertEqual(SpendAIQuestionConstraints.unpreservedAmounts(question: "$220 entries", appliedFilters: [], searchedRecords: false), [], "no record search → nothing to preserve")
    }

    private func recorderAfter(_ l: Ledger, _ args: SpendAIRecordSearchArguments) -> SpendAIToolRecorder {
        l.toolbox.recorder.beginTurn()
        _ = search(l, args)
        return l.toolbox.recorder
    }

    func testVerifierRejectsCountsAndChecksNoToolReturned() {
        let l = ledger()
        let rec = recorderAfter(l, .init(source: "register", operation: "count", amountComparison: "equals", amount: 220))
        // The tool returned 8. "only one" is a count claim the tool never made.
        XCTAssertEqual(SpendAIAnswerVerifier.verify(reply: "Only one transaction matches.", question: "q", recorder: rec), .unverifiedCounts([1]))
        XCTAssertEqual(SpendAIAnswerVerifier.verify(reply: "There are 8 matching transactions.", question: "q", recorder: rec), .verified)
        XCTAssertEqual(SpendAIAnswerVerifier.verify(reply: "There are eight transactions.", question: "q", recorder: rec), .verified)
        // A sub-measure count ("refunds across 1") must not vouch for "only one transaction".
        XCTAssertTrue(rec.outputs[0].text.contains("across 1"))
        XCTAssertEqual(SpendAIAnswerVerifier.verify(reply: "You have no matching entries.", question: "q", recorder: rec), .unverifiedCounts([0]))
        // A dollar amount is not a count: $19.10 appears in no result here, and "19 transactions" is not 8.
        XCTAssertEqual(SpendAIAnswerVerifier.verify(reply: "19 transactions.", question: "q", recorder: rec), .unverifiedCounts([19]))
        // Check numbers.
        let checks = recorderAfter(l, .init(checkNumber: "1284", operation: "count"))
        XCTAssertEqual(SpendAIAnswerVerifier.verify(reply: "That is check #001284.", question: "q", recorder: checks), .verified)
        XCTAssertEqual(SpendAIAnswerVerifier.verify(reply: "That is check #777.", question: "q", recorder: checks), .unverifiedChecks(["777"]))
    }

    func testVerifierAcceptsZeroOnlyWhenARegisterWasActuallySearchedWithNoMatch() {
        let l = ledger()
        let searched = recorderAfter(l, .init(source: "register", operation: "count", amountComparison: "equals", amount: 99999))
        XCTAssertEqual(SpendAIAnswerVerifier.verify(reply: "There are no matching transactions.", question: "q", recorder: searched), .verified)
        let none = ledger(withRegisterEntries: false)
        let unavailable = recorderAfter(none, .init(source: "register", operation: "count"))
        XCTAssertEqual(SpendAIAnswerVerifier.verify(reply: "There are no matching transactions.", question: "q", recorder: unavailable), .unverifiedCounts([0]),
                       "'none' is never accepted when the register was not searched")
    }

    // MARK: 7. SIMULATED coordinator behaviour (scripted responder — NOT the model)

    final class Scripted: SpendAIToolCallingResponder, @unchecked Sendable {
        var script: [(String) async throws -> String] = []
        private(set) var asked: [String] = []
        func respond(to question: String) async throws -> String { asked.append(question); return script.isEmpty ? "" : try await script.removeFirst()(question) }
        func resetTranscript() {}
    }

    private func coordinator(_ l: Ledger, _ r: Scripted) -> SpendAIAIFirstCoordinator {
        SpendAIAIFirstCoordinator(toolbox: l.toolbox, responder: r, timeoutSeconds: 5) { _, _ in SpendAIQueryOrchestrator.Outcome(answer: "FALLBACK", followUp: nil) }
    }

    func testSimulated_DroppedAmountTriggersOneBoundedCorrection() async throws {
        let l = ledger(); let r = Scripted(); let tb = l.toolbox
        r.script = [
            { _ in _ = tb.searchRecords(.init(source: "register", operation: "count")); return "There are 15 transactions." },   // drops the $220
            { _ in let o = tb.searchRecords(.init(source: "register", operation: "count", amountComparison: "equals", amount: 220)); return o.headline }
        ]
        let result = try await coordinator(l, r).answer("How many $220 entries are in my register?", followUp: nil)
        XCTAssertEqual(result.report.route, .aiFirst)
        XCTAssertEqual(result.report.correctionAttempts, 1)
        XCTAssertEqual(r.asked.count, 2)
        XCTAssertTrue(r.asked[1].contains("amountComparison"))
        XCTAssertTrue(result.answer.contains("8"), result.answer)
        XCTAssertEqual(result.report.queryValidation, "passed after one correction")
        XCTAssertFalse(result.report.traces.contains { $0.amountOperator == nil }, "the rejected attempt's trace must not survive the correction")
    }

    func testSimulated_AmountDemotedToTextIsRejectedThenCorrected() async throws {
        let l = ledger(); let r = Scripted(); let tb = l.toolbox
        r.script = [
            { _ in _ = tb.searchRecords(.init(source: "register", payeeOrText: "220")); return "No matches." },
            { _ in tb.searchRecords(.init(source: "register", operation: "count", amountComparison: "equals", amount: 220)).headline }
        ]
        let result = try await coordinator(l, r).answer("count my $220 transactions", followUp: nil)
        XCTAssertEqual(result.report.correctionAttempts, 1)
        XCTAssertEqual(result.report.route, .aiFirst)
    }

    func testSimulated_StubbornModelNeverGetsAConfidentAnswerAndIsLabelledFallback() async throws {
        let l = ledger(); let r = Scripted(); let tb = l.toolbox
        r.script = [
            { _ in _ = tb.searchRecords(.init(source: "register", operation: "count")); return "There are 15 transactions." },
            { _ in _ = tb.searchRecords(.init(source: "register", operation: "count")); return "There are 15 transactions." }
        ]
        let result = try await coordinator(l, r).answer("How many $220 entries are in my register?", followUp: nil)
        XCTAssertEqual(result.report.correctionAttempts, 1, "bounded: exactly one correction")
        guard case .fallback = result.report.route else { return XCTFail("expected fallback, got \(result.report.route)") }
        XCTAssertEqual(result.answer, "FALLBACK")
        XCTAssertTrue(result.report.queryValidation.hasPrefix("FAILED"))
    }

    func testSimulated_WrongCountWordingIsReplacedByTheToolSentence() async throws {
        let l = ledger(); let r = Scripted(); let tb = l.toolbox
        r.script = [{ _ in _ = tb.searchRecords(.init(source: "register", operation: "count", amountComparison: "equals", amount: 220)); return "Only one transaction includes $220." }]
        let result = try await coordinator(l, r).answer("How many $220 entries are in my register?", followUp: nil)
        guard case .aiFirstCorrected = result.report.route else { return XCTFail("expected corrected, got \(result.report.route)") }
        XCTAssertTrue(result.answer.contains("8 matching entries"), result.answer)
        XCTAssertFalse(result.answer.lowercased().contains("only one"))
    }

    func testSimulated_NoneWithoutAnyToolCallIsNeverAccepted() async throws {
        let l = ledger(); let r = Scripted()
        r.script = [{ _ in "None." }, { _ in "None." }]
        let result = try await coordinator(l, r).answer("How many $220 entries are in my register?", followUp: nil)
        guard case .fallback = result.report.route else { return XCTFail("expected fallback, got \(result.report.route)") }
    }

    // MARK: 8. Redacted diagnostics

    #if DEBUG
    func testRedactedSummaryContainsNoPrivateFinancialDetails() async throws {
        let l = ledger(); let r = Scripted(); let tb = l.toolbox
        r.script = [{ _ in tb.searchRecords(.init(source: "register", payeeOrText: "Orchard", operation: "count", amountComparison: "equals", amount: 220)).headline }]
        let result = try await coordinator(l, r).answer("How many $220 Orchard entries?", followUp: nil)
        let summary = SpendAIDiagnostics.redactedSummary(for: result.report)
        for secret in ["Orchard", "Lindenmere", "220", "Garden", "Quill", "$", "001284"] {
            XCTAssertFalse(summary.contains(secret), "redacted summary leaked '\(secret)':\n\(summary)")
        }
        XCTAssertTrue(summary.contains("amountOp=equals"))
        XCTAssertTrue(summary.contains("op=count"))
        XCTAssertTrue(summary.contains("registerRecords=15"))
        // The sensitive fields exist in memory for explicit reveal only.
        XCTAssertTrue(result.report.traces.first?.sensitiveArguments.contains("Orchard") ?? false)
    }
    #endif
}
