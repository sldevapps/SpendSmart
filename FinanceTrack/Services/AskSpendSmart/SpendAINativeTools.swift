#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation
import FoundationModels

// Native Apple Foundation Models tool calling. Each tool is a thin, typed adapter over `SpendAIToolbox`
// (which validates, authorizes and computes). The model chooses which tools to call and with what
// arguments; it never touches data. Tool bodies run on the main actor because the context holds live
// SwiftData objects, while model generation itself stays off the main thread.

@available(iOS 26.0, *)
struct SpendAISearchRecordsTool: Tool {
    let name = "searchRecords"
    let description = """
        Searches the user's money entries and computes counts, totals, averages, extremes, latest/earliest and \
        groupings from them. DATA SOURCES: 'register' = the manual check-book style registers the user keeps \
        by hand (a "checkbook" or "checking register" is a register whose accountType is checking); \
        'connected' = transactions imported from linked bank accounts; 'all' = both. If the user says register, \
        checkbook or manual account, use source register — never connected. \
        FILTER TYPES ARE DISTINCT: dollar AMOUNTS go only in amountComparison + amount (and amountUpper); \
        payee, merchant, memo or description WORDS go only in payeeOrText; a CHECK NUMBER goes only in \
        checkNumber. Never put a number or dollar figure in payeeOrText. \
        OPERATION: set operation to what is being asked — count for 'how many', sum for 'how much', list, \
        average, minimum, maximum, latest, earliest, group, compare. The result leads with the answer to that \
        operation. Leave any filter empty to not restrict by it.
        """
    let toolbox: SpendAIToolbox

    @Generable
    struct Arguments {
        @Guide(description: "What to compute: count (how many entries), sum (how much in total), list, average, minimum, maximum, latest, earliest, group (needs groupBy) or compare (needs a comparison period).")
        var operation: String?
        @Guide(description: "Where to look: register (the user's manual registers / checkbook), connected (linked-bank transactions only) or all (default). Use register whenever the user says register, checkbook or manual.")
        var source: String?
        @Guide(description: "The kind of manual register account: checking, savings, creditCard, cash or other. A checkbook / checking register is checking.")
        var accountType: String?
        @Guide(description: "A specific account name as the user said it. The app resolves it against real accounts and reports ambiguity.")
        var account: String?
        @Guide(description: "How the entry's dollar amount is compared to `amount`: equals, greaterThan, greaterThanOrEqual, lessThan, lessThanOrEqual, between (uses amountUpper) or approximately (only when the user says about/around/roughly). Use equals for 'transactions of $X' or '$X transactions'. Compares the absolute amount; direction is separate.")
        var amountComparison: String?
        @Guide(description: "The dollar amount to compare against, positive, in dollars (for between: the LOW end). Only with amountComparison. This is NOT text to search for.")
        var amount: Double?
        @Guide(description: "For between only: the HIGH end in dollars, inclusive.")
        var amountUpper: Double?
        @Guide(description: "For approximately only: how far either side counts as a match, in dollars. Leave empty to use one dollar.")
        var approximateTolerance: Double?
        @Guide(description: "Payee, merchant, memo or description WORDS only, as the user said them (e.g. a store name). Never a number or dollar amount.")
        var payeeOrText: String?
        @Guide(description: "An exact check number, kept as text (leading zeros preserved).")
        var checkNumber: String?
        @Guide(description: "true to restrict to entries that carry a check number.")
        var checksOnly: Bool?
        @Guide(description: "A category name.")
        var category: String?
        @Guide(description: "Stored bill classification: beginningOfMonth, midMonth, endOfMonth, weekly, customDate, or anyBill. Only when the user refers to a bill timing or bills; never derive it from dates.")
        var billClassification: String?
        @Guide(description: "Restrict to entry types, from: expense, income, refund, transferToSavings, transferWithdrawal, transferDeposit, creditCardPayment, transfer, balanceAdjustment, adjustmentIncrease, adjustmentDecrease.")
        var transactionTypes: [String]?
        @Guide(description: "pending or posted.")
        var pendingStatus: String?
        @Guide(description: "paid or unpaid — the register's own Paid checkbox.")
        var paidStatus: String?
        @Guide(description: "Start date YYYY-MM-DD. Use together with endDate.")
        var startDate: String?
        @Guide(description: "End date YYYY-MM-DD, inclusive.")
        var endDate: String?
        @Guide(description: "The period in the user's own words (a month, a quarter, a year, 'past 30 days', 'this week'). Used when no explicit dates are given. Leave empty for all time.")
        var periodPhrase: String?
        @Guide(description: "in (money in only) or out (money out only). Separate from the amount.")
        var direction: String?
        @Guide(description: "For sum/average/minimum/maximum: which measure — spending, income, refunds, grossOut, grossIn, net, savingsTransfers or count.")
        var measure: String?
        @Guide(description: "For operation group: group by payee, category, account, month, classification or type.")
        var groupBy: String?
        @Guide(description: "Order of the listed rows: newest (default), oldest, largest or smallest.")
        var sort: String?
        @Guide(description: "How many rows to list, 1 to 15.")
        var limit: Int?
        @Guide(description: "For compare: the second period's start date YYYY-MM-DD.")
        var compareStartDate: String?
        @Guide(description: "For compare: the second period's end date YYYY-MM-DD.")
        var compareEndDate: String?
        @Guide(description: "For compare: the second period in the user's own words.")
        var comparePeriodPhrase: String?
    }

    func call(arguments a: Arguments) async throws -> String {
        let args = SpendAIRecordSearchArguments(
            source: a.source, accountType: a.accountType, account: a.account, payeeOrText: a.payeeOrText, checkNumber: a.checkNumber,
            checksOnly: a.checksOnly, category: a.category, billClassification: a.billClassification, transactionTypes: a.transactionTypes,
            pendingStatus: a.pendingStatus, paidStatus: a.paidStatus, startDate: a.startDate, endDate: a.endDate, periodPhrase: a.periodPhrase,
            direction: a.direction, operation: a.operation, amountComparison: a.amountComparison, amount: a.amount,
            amountUpper: a.amountUpper, approximateTolerance: a.approximateTolerance,
            measure: a.measure, groupBy: a.groupBy, sort: a.sort, limit: a.limit,
            compareStartDate: a.compareStartDate, compareEndDate: a.compareEndDate, comparePeriodPhrase: a.comparePeriodPhrase
        )
        let toolbox = self.toolbox
        return await MainActor.run { toolbox.searchRecords(args).text }
    }
}

@available(iOS 26.0, *)
struct SpendAIListAccountsTool: Tool {
    let name = "listAccounts"
    let description = "Lists the user's accounts with type, whether it is a manual register or a connected account, and current balance. Optionally filter by part of a name."
    let toolbox: SpendAIToolbox

    @Generable
    struct Arguments {
        @Guide(description: "Part of an account or institution name to filter by. Leave empty for every account.")
        var nameQuery: String?
    }

    func call(arguments a: Arguments) async throws -> String {
        let toolbox = self.toolbox, q = a.nameQuery
        return await MainActor.run { toolbox.listAccounts(nameQuery: q).text }
    }
}

@available(iOS 26.0, *)
struct SpendAIResolvePeriodTool: Tool {
    let name = "resolvePeriod"
    let description = "Converts a period phrase (a named month, quarter, year, 'last week', 'past N days', a date range) into exact start and end dates using the app's calendar and the user's week-start setting."
    let toolbox: SpendAIToolbox

    @Generable
    struct Arguments {
        @Guide(description: "The period in the user's own words.")
        var phrase: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let toolbox = self.toolbox, p = a.phrase
        return await MainActor.run { toolbox.resolvePeriodTool(phrase: p).text }
    }
}

@available(iOS 26.0, *)
struct SpendAIBillsStatusTool: Tool {
    let name = "billsStatus"
    let description = "Scheduled Monthly Plan bills for the current month: which are paid, unpaid, upcoming or overdue, with planned amounts, stored classifications and due days."
    let toolbox: SpendAIToolbox

    @Generable
    struct Arguments {
        @Guide(description: "all (default), paid, unpaid, upcoming or overdue.")
        var filter: String?
        @Guide(description: "Restrict to a stored classification: beginningOfMonth, midMonth, endOfMonth, weekly or customDate.")
        var classification: String?
    }

    func call(arguments a: Arguments) async throws -> String {
        let toolbox = self.toolbox, f = a.filter, c = a.classification
        return await MainActor.run { toolbox.billsStatus(filter: f, classification: c).text }
    }
}

@available(iOS 26.0, *)
struct SpendAIBudgetAndPlanTool: Tool {
    let name = "budgetAndPlan"
    let description = "The app's canonical budget figures, computed with its own budget rules: weekly status, Monthly Plan (income, planned and actual spending, remaining), budget settings, Budget Exclusions, and category spending for a period."
    let toolbox: SpendAIToolbox

    @Generable
    struct Arguments {
        @Guide(description: "One of: weeklyStatus, monthlyPlan, budgetSettings, budgetExclusions, categorySpending.")
        var section: String
        @Guide(description: "Period start YYYY-MM-DD (budgetExclusions and categorySpending).")
        var startDate: String?
        @Guide(description: "Period end YYYY-MM-DD, inclusive.")
        var endDate: String?
        @Guide(description: "The period in the user's own words, when no dates are given.")
        var periodPhrase: String?
    }

    func call(arguments a: Arguments) async throws -> String {
        let toolbox = self.toolbox, s = a.section, st = a.startDate, en = a.endDate, p = a.periodPhrase
        return await MainActor.run { toolbox.budgetAndPlan(section: s, startDate: st, endDate: en, periodPhrase: p).text }
    }
}

@available(iOS 26.0, *)
struct SpendAISavingsTool: Tool {
    let name = "savings"
    let description = "Savings from the app's canonical Saved calculations: this month's status, progress and remaining toward the monthly goal, or saved over a past period."
    let toolbox: SpendAIToolbox

    @Generable
    struct Arguments {
        @Guide(description: "One of: status, goalProgress, history.")
        var section: String
        @Guide(description: "Period start YYYY-MM-DD (history).")
        var startDate: String?
        @Guide(description: "Period end YYYY-MM-DD, inclusive.")
        var endDate: String?
        @Guide(description: "The period in the user's own words (history), when no dates are given.")
        var periodPhrase: String?
    }

    func call(arguments a: Arguments) async throws -> String {
        let toolbox = self.toolbox, s = a.section, st = a.startDate, en = a.endDate, p = a.periodPhrase
        return await MainActor.run { toolbox.savings(section: s, startDate: st, endDate: en, periodPhrase: p).text }
    }
}

@available(iOS 26.0, *)
struct SpendAIAppKnowledgeTool: Tool {
    let name = "appKnowledge"
    let description = "Looks up how SpendSmart itself works: what a feature or term means, and where a screen or setting is. Answers come from the app's own feature guide."
    let toolbox: SpendAIToolbox

    @Generable
    struct Arguments {
        @Guide(description: "The feature, screen, setting or term the user is asking about, in a few words.")
        var topic: String
        @Guide(description: "true when the user wants to know WHERE something is or HOW to do it; false when they want to know what it is.")
        var wantsNavigation: Bool
    }

    func call(arguments a: Arguments) async throws -> String {
        let toolbox = self.toolbox, t = a.topic, n = a.wantsNavigation
        return await MainActor.run { toolbox.appKnowledge(topic: t, wantsNavigation: n).text }
    }
}

@available(iOS 26.0, *)
struct SpendAISharedHouseholdTool: Tool {
    let name = "sharedHousehold"
    let description = "The savings totals a household Primary has explicitly shared with the signed-in user. Never returns records."
    let toolbox: SpendAIToolbox

    @Generable
    struct Arguments {}

    func call(arguments: Arguments) async throws -> String {
        await toolbox.sharedHousehold().text
    }
}

/// The production responder: one `LanguageModelSession` that owns the multi-turn transcript (including
/// tool results) and the registered tools.
@available(iOS 26.0, *)
final class AppleToolCallingResponder: SpendAIToolCallingResponder, @unchecked Sendable {
    private let toolbox: SpendAIToolbox
    private let instructions: String
    private let lock = NSLock()
    private var session: LanguageModelSession

    static func makeTools(_ toolbox: SpendAIToolbox) -> [any Tool] {
        [SpendAISearchRecordsTool(toolbox: toolbox), SpendAIListAccountsTool(toolbox: toolbox), SpendAIResolvePeriodTool(toolbox: toolbox),
         SpendAIBillsStatusTool(toolbox: toolbox), SpendAIBudgetAndPlanTool(toolbox: toolbox), SpendAISavingsTool(toolbox: toolbox),
         SpendAIAppKnowledgeTool(toolbox: toolbox), SpendAISharedHouseholdTool(toolbox: toolbox)]
    }

    init(toolbox: SpendAIToolbox, instructions: String) {
        self.toolbox = toolbox
        self.instructions = instructions
        self.session = LanguageModelSession(tools: Self.makeTools(toolbox), instructions: instructions)
    }

    private var current: LanguageModelSession { lock.lock(); defer { lock.unlock() }; return session }

    func resetTranscript() {
        lock.lock(); defer { lock.unlock() }
        session = LanguageModelSession(tools: Self.makeTools(toolbox), instructions: instructions)
    }

    func respond(to question: String) async throws -> String {
        do {
            let response = try await current.respond(to: question, options: GenerationOptions(temperature: 0.2))
            return response.content
        } catch let error as LanguageModelSession.GenerationError {
            if case .exceededContextWindowSize = error { throw SpendAIResponderError.contextExceeded }
            throw SpendAIResponderError.failed(String(describing: AskSpendSmartError.map(error)))
        }
    }
}
#endif
