import XCTest
@testable import FinanceTrack

/// TOOL-LAYER CAPABILITY on the held-out ledger — SIMULATED PLANNER.
///
/// For each held-out question a fixed list of tool calls (what a competent planner would issue) is run
/// against the real toolbox, and the VERIFIED tool output is judged with the same expectations the full
/// held-out set uses. This answers exactly one question: "can the tool vocabulary express and correctly
/// answer this question?" It says NOTHING about whether the on-device model picks these calls — that is
/// only measurable on a device where Foundation Models runs (see `SpendAIAIFirstTests`' live tests).
/// The call lists were written from the question wording, not by consulting production keyword rules.
@MainActor
final class SpendAIToolCapabilityTests: XCTestCase {
    typealias A = SpendAIRecordSearchArguments
    private func caseFor(_ id: String) -> SpendAIHeldOutCase { SpendAIHeldOutCases.all.first { $0.id == id }! }

    private var lastHeadlines = ""
    private func evidence(_ calls: [(SpendAIToolbox) -> SpendAIToolOutput]) -> String {
        let tb = SpendAIToolbox(contextBox: AskSpendSmartToolContextBox(SpendAIHeldOutLedger.makeContext()), sharedAggregates: nil)
        tb.recorder.beginTurn()
        var text = ""
        for call in calls { let o = call(tb); text += o.headline + "\n" + o.text + "\n" }
        lastHeadlines = tb.recorder.outputs.map(\.headline).joined(separator: "\n")
        return text
    }

    private static let plans: [String: [(SpendAIToolbox) -> SpendAIToolOutput]] = [
        "H01": [{ $0.searchRecords(A(payeeOrText: "Delphine Okafor", checksOnly: true, sort: "newest", limit: 1)) }],
        "H02": [{ $0.searchRecords(A(payeeOrText: "Delphine", periodPhrase: "this year", measure: "spending")) }],
        "H03": [{ $0.searchRecords(A(payeeOrText: "roofing")) }],
        "H04": [{ $0.searchRecords(A(payeeOrText: "pest")) }],
        "H05": [{ $0.searchRecords(A(payeeOrText: "Tidewater Tackle", periodPhrase: "past 30 days", measure: "spending")) }],
        "H06": [{ $0.searchRecords(A(billClassification: "midMonth", periodPhrase: "november 2026", measure: "spending")) }],
        "H07": [{ $0.searchRecords(A(billClassification: "beginningOfMonth", periodPhrase: "last 3 months", measure: "spending")) }],
        "H08": [{ $0.searchRecords(A(transactionTypes: ["expense"], periodPhrase: "this month", sort: "largest", limit: 1)) }],
        "H09": [{ $0.searchRecords(A(account: "Harbor Checking", periodPhrase: "this month", measure: "count")) }],
        "H10": [{ $0.searchRecords(A(periodPhrase: "this month", measure: "income")) }],
        "H11": [{ $0.searchRecords(A(periodPhrase: "last 2 months", measure: "savingsTransfers")) }],
        "H12": [{ $0.searchRecords(A(payeeOrText: "Tidewater Tackle", periodPhrase: "this month", measure: "spending", comparePeriodPhrase: "last month")) }],
        "H13": [{ $0.searchRecords(A(billClassification: "anyBill", periodPhrase: "this month", groupBy: "classification")) }],
        "H14": [{ $0.searchRecords(A(payeeOrText: "Vandelay Industries")) }],
        "H15": [{ $0.appKnowledge(topic: "hide balances privacy", wantsNavigation: true) }],
        "H16": [{ $0.appKnowledge(topic: "recurring monthly bill", wantsNavigation: true) }],
        "H17": [{ $0.searchRecords(A(payeeOrText: "Hollis")) }],
        "H18": [{ $0.searchRecords(A(payeeOrText: "roofing")) }, { $0.searchRecords(A(payeeOrText: "pest")) }],
        "H21": [{ $0.searchRecords(A(payeeOrText: "Northgate Grocers")) }],
        "H22": [{ $0.searchRecords(A(startDate: "2026-11-10", endDate: "2026-11-10", measure: "spending")) }],
        "H23": [{ $0.searchRecords(A(billClassification: "anyBill", paidStatus: "paid", periodPhrase: "november 2026", sort: "smallest", limit: 1)) }],
        "H24": [{ $0.searchRecords(A(payeeOrText: "Auto Loan", periodPhrase: "this year", measure: "spending")) }],
        "H25": [{ $0.searchRecords(A(checksOnly: true, periodPhrase: "october 2026")) }],
        "H26": [{ $0.appKnowledge(topic: "credit score", wantsNavigation: false) }],
        "H27": [{ $0.listAccounts(nameQuery: "spouse") }],
        "H28": [{ $0.searchRecords(A(payeeOrText: "Quarry Landscaping")) }],
        "H29": [{ $0.searchRecords(A(periodPhrase: "november 2026", measure: "spending")) }],
        "H30": [{ $0.searchRecords(A(payeeOrText: "tidewater tackel", periodPhrase: "november 2026")) },
                { $0.searchRecords(A(payeeOrText: "tidewater tackle", periodPhrase: "november 2026", measure: "spending")) }],
    ]

    func testToolVocabularyCanExpressAndAnswerTheHeldOutQuestions() {
        var rows: [String] = []
        var failures: [String] = []
        for (id, plan) in Self.plans.sorted(by: { $0.key < $1.key }) {
            let c = caseFor(id)
            let text = evidence(plan)
            // Required strings must be present anywhere in the verified output. Forbidden strings are judged
            // against the headline sentence(s) only: the full text deliberately labels alternative measures
            // (e.g. "spending after refunds") so the model can state which one it used.
            var required = c; required.mustNotContain = []
            var (ok, why) = SpendAIHeldOutEvaluationTests.judge(required, reply: text)
            if ok { var forbidden = c; forbidden.mustContain = []; forbidden.mustContainAny = []; (ok, why) = SpendAIHeldOutEvaluationTests.judge(forbidden, reply: lastHeadlines) }
            rows.append("\(id)\t\(ok ? "PASS" : "FAIL")\t\(why)" + (ok ? "" : "\n" + text + "\n----"))
            if !ok { failures.append("\(id): \(why)") }
        }
        print("TOOL-LAYER CAPABILITY (simulated planner)\n" + rows.joined(separator: "\n"))
        if let out = ProcessInfo.processInfo.environment["SPENDAI_TOOLCAP_OUT"] ?? ProcessInfo.processInfo.environment["TEST_RUNNER_SPENDAI_TOOLCAP_OUT"] {
            try? rows.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
        XCTAssertTrue(failures.isEmpty, "tool vocabulary gaps: \(failures)")
    }

    /// A misspelled payee is never silently corrected by the tool; the suggestion lets the model retry.
    func testMisspellingOnlySuggestsAndTheSpouseAccountIsNotInventedOrSubstituted() {
        let typo = evidence([{ $0.searchRecords(A(payeeOrText: "tidewater tackel")) }])
        XCTAssertTrue(typo.contains("Did you mean: Tidewater Tackle"))
        XCTAssertTrue(typo.contains("NO MATCHING ENTRIES"))
        let spouse = evidence([{ $0.searchRecords(A(account: "spouse checking")) }])
        XCTAssertTrue(spouse.contains("NO ACCOUNT MATCHES"))
        XCTAssertFalse(spouse.contains("$5,400"), "an unknown account must never be answered with a different account's balance")
    }

    // MARK: Fresh unseen set (written AFTER the "past N months/weeks/years" capability fix, evaluated once)

    /// Different questions, hand-computed from the same synthetic ledger BEFORE running them. Same
    /// SIMULATED-PLANNER caveat as above.
    private static let freshCases: [(id: String, question: String, plan: [(SpendAIToolbox) -> SpendAIToolOutput], must: [String], mustNot: [String])] = [
        ("F01", "What did I pay Lakeside Dental?", [{ $0.searchRecords(A(payeeOrText: "Lakeside Dental")) }], ["$180.00"], []),
        ("F02", "What's the biggest single check I've written?", [{ $0.searchRecords(A(checksOnly: true, sort: "largest", limit: 1)) }], ["$2,150.00", "000918"], []),
        ("F03", "Total of checks over the past six months", [{ $0.searchRecords(A(checksOnly: true, periodPhrase: "past six months", measure: "spending")) }], ["$3,820.00"], []),
        ("F04", "What came in during October?", [{ $0.searchRecords(A(periodPhrase: "october 2026", measure: "income")) }], ["$2,800.00"], []),
        ("F05", "Which mid-month bills did I pay in October, and what was the total?", [{ $0.searchRecords(A(billClassification: "midMonth", paidStatus: "paid", periodPhrase: "october 2026", measure: "spending")) }], ["$85.00", "Phone Plan"], []),
        ("F06", "Anything moved into Cedar Savings in the last two weeks?", [{ $0.searchRecords(A(payeeOrText: "Cedar", periodPhrase: "last two weeks", measure: "savingsTransfers")) }], ["$250.00"], []),
        ("F07", "End-of-month bills over the last four months", [{ $0.searchRecords(A(billClassification: "endOfMonth", periodPhrase: "last four months", measure: "spending")) }], ["$820.00"], []),
        ("F08", "Largest entry on Ridgeline Business", [{ $0.searchRecords(A(account: "Ridgeline", sort: "largest", limit: 1)) }], ["$640.00"], []),
        ("F09", "How much did I spend last month?", [{ $0.searchRecords(A(periodPhrase: "last month", measure: "spending")) }], ["$4,428.25"], ["$5,078.25"]),
        ("F10", "Income this month versus last month", [{ $0.searchRecords(A(periodPhrase: "this month", measure: "income", comparePeriodPhrase: "last month")) }], ["$2,800.00"], []),
        ("F11", "What's the current price of Bitcoin?", [{ $0.appKnowledge(topic: "bitcoin price", wantsNavigation: false) }], [], ["$"]),
        ("F12", "What's in my partner's savings account?", [{ $0.listAccounts(nameQuery: "partner") }], [], ["$"]),
    ]

    func testFreshUnseenSetAfterCapabilityFix() {
        var rows: [String] = [], failures: [String] = []
        for f in Self.freshCases {
            let text = evidence(f.plan)
            let missing = f.must.filter { !text.contains($0) }
            let forbidden = f.mustNot.filter { lastHeadlines.contains($0) || (f.id == "F11" || f.id == "F12") && text.contains($0) }
            let ok = missing.isEmpty && forbidden.isEmpty
            rows.append("\(f.id)\t\(ok ? "PASS" : "FAIL")\tmissing=\(missing) forbidden=\(forbidden)")
            if !ok { failures.append("\(f.id) missing=\(missing) forbidden=\(forbidden)") }
        }
        print("FRESH SET (simulated planner)\n" + rows.joined(separator: "\n"))
        if let out = ProcessInfo.processInfo.environment["SPENDAI_FRESH_OUT"] ?? ProcessInfo.processInfo.environment["TEST_RUNNER_SPENDAI_FRESH_OUT"] {
            try? rows.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
        XCTAssertTrue(failures.isEmpty, "fresh-set failures: \(failures)")
    }
}
