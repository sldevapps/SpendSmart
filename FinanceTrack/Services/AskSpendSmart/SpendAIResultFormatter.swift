#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// PHASE J — a deterministic, app-generated sentence for EVERY `SpendAIQueryResult` case, used
/// two ways: (1) as the immediate answer for whatever wasn't sent through Apple's wording step
/// at all, and (2) as the required fallback when Apple's final-wording call fails AFTER the
/// registry already produced a verified result — the result itself is never discarded (Part 5's
/// own "STEP 4" requirement). Deliberately plain Foundation — same testability rationale as
/// `SpendAIQueryPlan.swift`.
enum SpendAIResultFormatter {
    static func format(_ result: SpendAIQueryResult) -> String {
        switch result {
        case .budgetExclusions(let exclusions, let operation, let operationWasExplicit, let dateRangeLabel):
            return formatBudgetExclusions(exclusions, operation: operation, operationWasExplicit: operationWasExplicit, dateRangeLabel: dateRangeLabel)
        case .budgetSettings(let settings):
            return formatBudgetSettings(settings)
        case .weeklyStatus(let weekly):
            return formatWeeklyStatus(weekly)
        case .monthlyPlanStatus(let summary):
            return formatMonthlyPlanStatus(summary)
        case .transactionList(let search, let operation, let dateRangeLabel):
            return formatTransactionList(search, operation: operation, dateRangeLabel: dateRangeLabel)
        case .accountBalances(let balances):
            return formatAccountBalances(balances)
        case .manualRegisters(let registers):
            return formatManualRegisters(registers)
        case .billsStatus(let bills):
            return formatBillsStatus(bills)
        case .savingsStatus(let savings):
            return formatSavingsStatus(savings)
        case .categoryTotals(let totals, let dateRangeLabel):
            return formatCategoryTotals(totals, dateRangeLabel: dateRangeLabel)
        case .periodComparison(let comparison):
            return formatPeriodComparison(comparison)
        case .featureExplanation(let name, let description):
            return "\(name): \(description)"
        case .hypotheticalSavingsGoal(let hypothetical):
            return formatHypotheticalSavingsGoal(hypothetical)
        case .calculateTransactionsExplanation(let text):
            return text
        case .noMatches(let message):
            return message
        case .unsupported(let message):
            return message
        case .records(let answer):
            return formatRecords(answer)
        case .savingsHistory(let history):
            return formatSavingsHistory(history)
        }
    }

    // MARK: - Budget Exclusions (reuses the exact wording already proven in AskSpendSmartFallbackRouter)

    /// ROOT-CAUSE FIX — this used to hardcode `operation: .both`, discarding whatever the router or
    /// Apple's model actually chose (count/total/both/list/all) — see `SpendAIQueryResult.budgetExclusions`'s
    /// own header for the full explanation. `SpendAIOperation` has more cases than this domain ever
    /// produces (only count/total/both/list/all ever reach here, via `generalizedOperation`), so the
    /// `default: .both` branch below is unreachable in practice, not a silent behavior change.
    private static func formatBudgetExclusions(_ result: AskSpendSmartToolContext.BudgetExclusionsResult, operation: SpendAIOperation, operationWasExplicit: Bool, dateRangeLabel: String) -> String {
        let localOperation: AskSpendSmartFallbackRouter.Operation
        switch operation {
        case .count: localOperation = .count
        case .total: localOperation = .amount
        case .list: localOperation = .list
        case .all: localOperation = .all
        default: localOperation = .both
        }
        return AskSpendSmartFallbackRouter.formatBudgetExclusionsAnswer(result: result, operation: localOperation, operationWasExplicit: operationWasExplicit, dateRangeLabel: dateRangeLabel)
    }

    // MARK: - Budget Settings

    private static func formatBudgetSettings(_ settings: AskSpendSmartToolContext.BudgetSettingsResult) -> String {
        let pending = settings.includePendingTransactions ? "included" : "not included"
        let exclusions = settings.excludeTransactionsEnabled ? "on (\(settings.excludedTransactionsCount) transaction\(settings.excludedTransactionsCount == 1 ? "" : "s") excluded)" : "off"
        let autoCalc = settings.autoCalculateAccountNames.isEmpty ? "no connected accounts" : settings.autoCalculateAccountNames.joined(separator: ", ")
        return "Pending transactions are \(pending) in your budget totals. Budget Exclusions is \(exclusions). Your warning threshold is \(settings.warningThresholdPercent)%. Auto Calculate is using: \(autoCalc)."
    }

    // MARK: - Weekly

    private static func formatWeeklyStatus(_ weekly: AskSpendSmartToolContext.WeeklyStatusResult) -> String {
        let overOrUnder = weekly.isOverBudget ? "You are over budget by \(money(weekly.overBudgetAmount))." : "You have \(money(weekly.remaining)) remaining."
        return "You have spent \(money(weekly.actualSpentThisWeek)) this week out of a \(money(weekly.weeklyLimit)) limit. \(overOrUnder)"
    }

    // MARK: - Monthly Plan

    private static func formatMonthlyPlanStatus(_ summary: AskSpendSmartToolContext.FinancialSummaryResult) -> String {
        "This month: \(money(summary.monthlyIncome)) income, \(money(summary.fixedBillsTotal)) in fixed bills, and a \(money(summary.monthlySavingsGoal)) savings goal, leaving \(money(summary.flexibleSpendingAvailable)) flexible spending available. You've spent \(money(summary.monthlyActualSpending)) so far, with \(money(summary.monthlyRemaining)) remaining."
    }

    // MARK: - Transactions

    /// Count, itemized rows and totals all come from `TransactionSearchResult`, which computed them
    /// over every match. The row cap only limits how many rows are printed, never a count or total.
    private static func formatTransactionList(_ search: AskSpendSmartToolContext.TransactionSearchResult, operation: SpendAIOperation, dateRangeLabel: String) -> String {
        let range = rangePhrase(search, fallbackLabel: dateRangeLabel)
        guard search.totalMatchCount > 0 else {
            return "I found no matching transactions on your connected accounts \(range)."
        }
        let count = search.totalMatchCount
        let noun = "transaction\(count == 1 ? "" : "s")"

        // "Which one was largest / smallest?" — chosen over EVERY match, not the capped detail rows.
        if operation == .largest || operation == .smallest {
            return formatExtreme(search, largest: operation == .largest, range: range)
        }

        let wantsTotal = [.total, .both, .all, .summary, .compare].contains(operation)
        let wantsRows = [.list, .all, .search, .explanation].contains(operation)

        if operation == .count {
            return "You had \(count) \(noun) on your connected accounts \(range)."
        }
        if !wantsRows {
            return "I found \(count) \(noun) on your connected accounts \(range). \(totalsSentence(search))"
        }

        var lines = ["I found \(count) \(noun) on your connected accounts \(range)."]
        let ordered = search.transactions.sorted { $0.date < $1.date }
        var currentDay: String?
        for row in ordered {
            if row.date != currentDay {
                currentDay = row.date
                lines.append("")
                lines.append(shortDate(row.date))
            }
            var text = "• \(row.description) — \(money(row.amount))"
            if row.direction == "deposit" { text += " (deposit)" }
            if row.isPending { text += " (pending)" }
            lines.append(text)
        }
        if search.truncated {
            lines.append("")
            lines.append("Showing the most recent \(search.resultsReturned) of \(count); the totals cover all \(count).")
        }
        if wantsTotal {
            lines.append("")
            lines.append(totalsSentence(search))
        }
        return lines.joined(separator: "\n")
    }

    private static func formatExtreme(_ search: AskSpendSmartToolContext.TransactionSearchResult, largest: Bool, range: String) -> String {
        func describe(_ row: AskSpendSmartToolContext.TransactionResult) -> String {
            "\(row.description) — \(money(row.amount)) on \(shortDate(row.date))\(row.isPending ? " (pending)" : "")"
        }
        let purchase = largest ? search.largestSpent : search.smallestSpent
        var sentence: String
        if let purchase {
            sentence = "Your \(largest ? "largest" : "smallest") purchase \(range) was \(describe(purchase))."
        } else {
            sentence = "I found no purchases \(range)."
        }
        if largest, let deposit = search.largestDeposit {
            sentence += " The largest deposit was \(describe(deposit))."
        }
        return sentence
    }

    private static func totalsSentence(_ search: AskSpendSmartToolContext.TransactionSearchResult) -> String {
        let spent = Decimal(string: search.spendingTotal, locale: Locale(identifier: "en_US_POSIX")) ?? 0
        let deposited = Decimal(string: search.depositTotal, locale: Locale(identifier: "en_US_POSIX")) ?? 0
        if deposited == 0 { return "Total spent: \(money(search.spendingTotal))" }
        if spent == 0 { return "Total deposited: \(money(search.depositTotal))" }
        return "Total spent: \(money(search.spendingTotal)). Total deposited: \(money(search.depositTotal)). Net activity: \(money(search.netTotal))."
    }

    private static func rangePhrase(_ search: AskSpendSmartToolContext.TransactionSearchResult, fallbackLabel: String) -> String {
        guard let start = search.appliedRangeStart, let end = search.appliedRangeEnd else { return "across all time" }
        return start == end ? "on \(shortDate(start))" : "from \(shortDate(start)) through \(shortDate(end))"
    }

    /// "2026-09-21" becomes "Sep 21".
    private static func shortDate(_ isoDate: String) -> String {
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        let parts = isoDate.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]), (1...12).contains(month) else { return isoDate }
        return "\(months[month - 1]) \(day)"
    }

    // MARK: - Account balances (connected + manual)

    private static func formatAccountBalances(_ balances: [AskSpendSmartToolContext.AccountBalanceResult]) -> String {
        guard !balances.isEmpty else {
            return "I couldn't find that account."
        }
        if balances.count == 1, let only = balances.first {
            return "Your \(only.name) balance is \(money(only.currentBalance))."
        }
        let lines = balances.map { "\($0.name): \(money($0.currentBalance))" }.joined(separator: "; ")
        return "Here are your account balances: \(lines)."
    }

    // MARK: - Manual registers

    private static func formatManualRegisters(_ registers: [AskSpendSmartToolContext.ManualRegisterResult]) -> String {
        guard !registers.isEmpty else {
            return "I couldn't find that Account Register."
        }
        if registers.count == 1, let only = registers.first {
            return "Your \(only.accountName) balance is \(money(only.currentBalance)), across \(only.transactionCount) transaction\(only.transactionCount == 1 ? "" : "s")."
        }
        let lines = registers.map { "\($0.accountName): \(money($0.currentBalance))" }.joined(separator: "; ")
        return "Here are your Account Register balances: \(lines)."
    }

    // MARK: - Bills

    private static func formatBillsStatus(_ bills: AskSpendSmartToolContext.BillsStatusResult) -> String {
        guard bills.unpaidCount > 0 else {
            return "All of your bills are paid this month."
        }
        return "You have \(bills.unpaidCount) unpaid bill\(bills.unpaidCount == 1 ? "" : "s") remaining this month, totaling \(money(bills.unpaidTotal))."
    }

    // MARK: - Savings

    private static func formatSavingsStatus(_ savings: AskSpendSmartToolContext.SavingsStatusResult) -> String {
        guard !savings.savedThisMonthCombined.isEmpty else {
            return "You've saved \(money(savings.savedThisMonthManualEntries)) this month manually, plus \(money(savings.savedViaTransferThisMonth)) via transfer, toward a \(money(savings.monthlySavingsGoal)) goal."
        }
        let goal = Decimal(string: savings.monthlySavingsGoal, locale: Locale(identifier: "en_US_POSIX")) ?? 0
        var sentence = "You've saved \(money(savings.savedThisMonthCombined)) this month — \(money(savings.savedThisMonthManualEntries)) added by hand and \(money(savings.savedViaTransferThisMonth)) from transfers into savings (net of transfers back out)."
        if goal > 0 { sentence += " Your monthly savings goal is \(money(savings.monthlySavingsGoal))." }
        sentence += " Your total savings to date is \(money(savings.totalSavingsToDate))."
        return sentence
    }

    // MARK: - Categories

    private static func formatCategoryTotals(_ totals: [AskSpendSmartToolContext.CategoryTotalResult], dateRangeLabel: String) -> String {
        guard !totals.isEmpty else {
            return "I found no category spending for \(dateRangeLabel)."
        }
        let rangePhrase = dateRangeLabel == "all time" ? "" : " for \(dateRangeLabel)"
        if totals.count == 1, let only = totals.first {
            let when = dateRangeLabel == "all time" ? "across all time" : "for \(dateRangeLabel)"
            return "You spent \(money(only.total)) on \(only.categoryName) \(when)."
        }
        let lines = totals.prefix(5).map { "\($0.categoryName): \(money($0.total))" }.joined(separator: "; ")
        let top = totals.max { (Decimal(string: $0.total, locale: Locale(identifier: "en_US_POSIX")) ?? 0) < (Decimal(string: $1.total, locale: Locale(identifier: "en_US_POSIX")) ?? 0) }
        let lead = top.map { "You spent the most on \($0.categoryName) (\(money($0.total))). " } ?? ""
        return "\(lead)Category spending\(rangePhrase): \(lines)."
    }

    // MARK: - Period comparison

    private static func formatPeriodComparison(_ comparison: AskSpendSmartToolContext.PeriodComparisonResult) -> String {
        "Period A: \(money(comparison.periodASpent)), Period B: \(money(comparison.periodBSpent)), a difference of \(money(comparison.difference))."
    }

    // MARK: - Hypothetical

    private static func formatHypotheticalSavingsGoal(_ hypothetical: AskSpendSmartToolContext.HypotheticalSavingsGoalResult) -> String {
        "If your monthly savings goal were \(money(hypothetical.hypotheticalSavingsGoal)), you'd have \(money(hypothetical.hypotheticalFlexibleSpendingAvailable)) flexible spending available, with a recommended weekly spending limit of \(money(hypothetical.hypotheticalRecommendedWeeklySpending))."
    }

    // MARK: - Money

    /// `amountString` is already an `AskSpendSmartMoneyFormat`-style plain decimal string
    /// ("482.19" or "-482.19") — this renders it the same way `CurrencyFormat` does everywhere
    /// else in the app, never a second money-formatting convention.
    private static func money(_ amountString: String) -> String {
        guard let decimal = Decimal(string: amountString, locale: Locale(identifier: "en_US_POSIX")) else { return amountString }
        return CurrencyFormat.string(from: decimal)
    }
}
#endif
