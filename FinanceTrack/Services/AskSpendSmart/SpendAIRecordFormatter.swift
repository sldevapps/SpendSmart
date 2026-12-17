#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// Deterministic wording for `SpendAIQueryResult.records`. Every number and name comes from the
/// verified `SpendAIRecordAnswer`; nothing here recomputes, estimates, or consults a model.
extension SpendAIResultFormatter {
    static func formatRecords(_ answer: SpendAIRecordAnswer) -> String {
        let request = answer.request
        guard answer.aggregate.count > 0 else { return notFoundText(answer) }

        var text: String
        switch request.focus {
        case .latest, .earliest:
            let record = request.focus == .latest ? answer.aggregate.latest : answer.aggregate.earliest
            text = record.map { describeSingle($0, request: request, which: request.focus == .latest ? "most recent" : "earliest", answer: answer) } ?? notFoundText(answer)
        case .largest, .smallest:
            let wantsIn = request.query.direction == .moneyIn
            let record: TransactionRecord?
            if request.focus == .largest { record = wantsIn ? answer.aggregate.largestIn : answer.aggregate.largestOut }
            else { record = wantsIn ? answer.aggregate.smallestIn : answer.aggregate.smallestOut }
            text = record.map { describeSingle($0, request: request, which: request.focus == .largest ? "largest" : "smallest", answer: answer) }
                ?? notFoundText(answer)
        case .count:
            text = "I found \(entries(answer.aggregate.count)) for \(request.subject) \(rangeText(request.rangeLabel))."
        case .compare:
            text = compareText(answer)
        case .list:
            text = listText(answer)
        case .total, .summary:
            text = totalText(answer)
        }
        if request.focus != .list, !answer.scheduledBills.isEmpty { text += "\n\n" + scheduledText(answer) }
        if request.rangeWasAssumed { text += " (You didn't name a period, so I used \(request.rangeLabel).)" }
        return text
    }

    // MARK: - Single entry

    private static func describeSingle(_ record: TransactionRecord, request: SpendAIRecordRequest, which: String, answer: SpendAIRecordAnswer) -> String {
        let fields = request.fields
        let isCheck = record.checkNumber != nil
        let who = record.payee.isEmpty ? "that entry" : record.payee
        let when = dateText(record.date)
        let amount = money(record.amount)
        let place = record.accountName.map { " from \($0)" } ?? ""
        let noun = isCheck ? "check" : "entry"
        var lead: String

        if fields.contains(.checkNumber), let number = record.checkNumber {
            lead = "Check #\(number) is your \(which) check to \(who) — \(amount) on \(when)\(place)."
        } else if fields.contains(.amount), !fields.contains(.date), !fields.contains(.checkNumber) {
            lead = "Your \(which) \(noun) to \(who)\(record.checkNumber.map { " (check #\($0))" } ?? "") was \(amount), dated \(when)."
        } else if fields.contains(.date), !fields.contains(.amount), !fields.contains(.checkNumber) {
            lead = "Your \(which) \(noun) to \(who)\(record.checkNumber.map { " (check #\($0))" } ?? "") was dated \(when)."
        } else {
            let number = record.checkNumber.map { " #\($0)" } ?? ""
            lead = "Your \(which) \(noun)\(isCheck ? number : "") to \(who) was \(amount) on \(when)\(place)."
            if !isCheck { lead = "Your \(which) match for \(who) was \(amount) on \(when)\(place)." }
        }
        if fields.contains(.paidStatus) { lead += " " + paidSentence(record) }
        if answer.aggregate.count > 1, request.focus == .latest || request.focus == .earliest {
            lead += " (I found \(answer.aggregate.count) matching \(answer.aggregate.count == 1 ? "entry" : "entries") \(rangeText(request.rangeLabel)).)"
        }
        return lead
    }

    /// SpendSmart has no "cleared" state: the register has a Paid checkbox, and connected activity is
    /// either pending or posted. Say exactly that instead of implying bank-clearing data exists.
    private static func paidSentence(_ record: TransactionRecord) -> String {
        let label = record.checkNumber.map { "check #\($0)" } ?? "this entry"
        if record.source == .plaid {
            return record.isPending ? "It's still pending on your connected account." : "It has posted on your connected account."
        }
        let state = record.isPaid ? "marked as paid" : "not marked as paid"
        return "SpendSmart doesn't track whether a check has cleared your bank — I can only tell you that \(label) is \(state) in your register."
    }

    // MARK: - Totals, lists, comparisons

    private static func totalText(_ answer: SpendAIRecordAnswer) -> String {
        let a = answer.aggregate, request = answer.request
        let range = rangeText(request.rangeLabel)
        let subject = request.subject
        if subject == SpendAIRecordRequest.allSpendingSubject, request.query.direction != .moneyIn {
            return "You spent \(money(a.moneyOut)) across your register and connected accounts \(range) (\(entries(a.moneyOutCount)))."
        }
        switch request.query.direction {
        case .moneyIn:
            return "You received \(money(a.moneyIn)) from \(subject) \(range) (\(entries(a.moneyInCount)))."
        case .moneyOut:
            return "You spent \(money(a.moneyOut)) on \(subject) \(range) (\(entries(a.moneyOutCount)))."
        case .any:
            if a.moneyInCount == 0 { return "You spent \(money(a.moneyOut)) on \(subject) \(range) (\(entries(a.moneyOutCount)))." }
            if a.moneyOutCount == 0 { return "You received \(money(a.moneyIn)) from \(subject) \(range) (\(entries(a.moneyInCount)))." }
            return "For \(subject) \(range): \(money(a.moneyOut)) out (\(entries(a.moneyOutCount))), \(money(a.moneyIn)) in (\(entries(a.moneyInCount))), net \(signedMoney(a.net))."
        }
    }

    private static func listText(_ answer: SpendAIRecordAnswer) -> String {
        let request = answer.request, a = answer.aggregate
        var lines = ["I found \(entries(a.count)) for \(request.subject) \(rangeText(request.rangeLabel))."]
        for record in answer.records.sorted(by: { $0.date < $1.date }) {
            var line = "• \(dateText(record.date)) — \(record.payee.isEmpty ? "(no description)" : record.payee)"
            if let number = record.checkNumber { line += ", check #\(number)" }
            line += " — \(money(record.amount))"
            if !record.isMoneyOut { line += " (deposit)" }
            if let account = record.accountName { line += " · \(account)" }
            lines.append(line)
        }
        if answer.didTruncate { lines.append("Showing the most recent \(answer.records.count) of \(a.count); the totals cover all \(a.count).") }
        lines.append(totalLine(a))
        if !answer.scheduledBills.isEmpty { lines.append(""); lines.append(scheduledText(answer)) }
        if request.rangeWasAssumed { lines.append("(You didn't name a period, so I used \(request.rangeLabel).)") }
        return lines.joined(separator: "\n")
    }

    private static func totalLine(_ a: TransactionAggregate) -> String {
        if a.moneyInCount == 0 { return "Total: \(money(a.moneyOut))." }
        if a.moneyOutCount == 0 { return "Total deposited: \(money(a.moneyIn))." }
        return "Out: \(money(a.moneyOut)). In: \(money(a.moneyIn)). Net: \(signedMoney(a.net))."
    }

    private static func compareText(_ answer: SpendAIRecordAnswer) -> String {
        let request = answer.request
        guard let other = answer.compareAggregate else { return totalText(answer) }
        let now = request.query.direction == .moneyIn ? answer.aggregate.moneyIn : answer.aggregate.moneyOut
        let before = request.query.direction == .moneyIn ? other.moneyIn : other.moneyOut
        let nowCount = request.query.direction == .moneyIn ? answer.aggregate.moneyInCount : answer.aggregate.moneyOutCount
        let beforeCount = request.query.direction == .moneyIn ? other.moneyInCount : other.moneyOutCount
        let difference = now - before
        let trend: String
        if difference == 0 { trend = "the same" }
        else { trend = "\(money(abs(difference))) \(difference > 0 ? "higher" : "lower")" }
        return "\(request.subject.prefix(1).uppercased() + request.subject.dropFirst()): \(money(now)) \(rangeText(request.rangeLabel)) (\(entries(nowCount))) versus \(money(before)) \(rangeText(request.compareLabel)) (\(entries(beforeCount))) — \(trend)."
    }

    private static func scheduledText(_ answer: SpendAIRecordAnswer) -> String {
        let total = answer.scheduledBills.reduce(Decimal(0)) { $0 + $1.amount }
        let names = answer.scheduledBills.map { "\($0.name) \(money($0.amount))" }.joined(separator: ", ")
        return "Still scheduled and not yet paid this month: \(names) (\(money(total)) planned). That isn't included in the paid total above."
    }

    // MARK: - Nothing found (honest, relevant, never a balance)

    private static func notFoundText(_ answer: SpendAIRecordAnswer) -> String {
        let request = answer.request
        let searched: String
        switch request.query.source {
        case .all: searched = "your register and connected accounts"
        case .registerOnly: searched = "your register"
        case .connectedOnly: searched = "your connected accounts"
        }
        var text = "I couldn't find any \(request.subject) \(rangeText(request.rangeLabel)) in \(searched)."
        if answer.outsideRangeMatchCount > 0 {
            text += " There \(answer.outsideRangeMatchCount == 1 ? "is 1 matching entry" : "are \(answer.outsideRangeMatchCount) matching entries") in other periods — ask me about all time to see \(answer.outsideRangeMatchCount == 1 ? "it" : "them")."
        }
        if answer.otherSourceMatchCount > 0 {
            let other = request.query.source == .registerOnly ? "your connected accounts" : "your register"
            text += " I did find \(answer.otherSourceMatchCount) matching \(answer.otherSourceMatchCount == 1 ? "entry" : "entries") in \(other)."
        }
        if !answer.scheduledBills.isEmpty { text += "\n\n" + scheduledText(answer) }
        return text
    }

    // MARK: - Saved over a period

    static func formatSavingsHistory(_ history: AskSpendSmartToolContext.SavingsHistoryResult) -> String {
        let range = rangeText(history.rangeLabel)
        var text = "You saved \(money(history.total)) \(range)."
        if history.pieces.count > 1 {
            text += " That's the Saved figure for each month added up: " + history.pieces.map { "\($0.label) \(money($0.saved))" }.joined(separator: ", ") + "."
        }
        if history.clippedToToday { text += " Only the part of the period up to today is counted." }
        return text
    }

    // MARK: - Helpers

    private static func entries(_ count: Int) -> String { "\(count) \(count == 1 ? "entry" : "entries")" }

    private static func money(_ amount: Decimal) -> String { CurrencyFormat.string(from: amount) }

    private static func signedMoney(_ amount: Decimal) -> String {
        amount < 0 ? "-" + CurrencyFormat.string(from: abs(amount)) : CurrencyFormat.string(from: amount)
    }

    static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar.current
        formatter.timeZone = Calendar.current.timeZone
        formatter.dateFormat = "MMMM d, yyyy"
        return formatter.string(from: date)
    }

    /// "this year", "last month", "in October 2026", "from Sep 21 through Sep 25", "across all time".
    static func rangeText(_ label: String) -> String {
        let l = label.trimmingCharacters(in: .whitespaces)
        if l.isEmpty || l == "all time" { return "across all time" }
        if l == "year to date" { return "so far this year" }
        if l.hasPrefix("the past") || l.hasPrefix("this ") || l.hasPrefix("last ") || l == "today" || l == "yesterday" { return l }
        if l.contains(" through ") { return "from \(l)" }
        if l.range(of: #"^[A-Z][a-z]{2} \d{1,2}$"#, options: .regularExpression) != nil { return "on \(l)" }
        return "in \(l)"
    }
}
#endif
