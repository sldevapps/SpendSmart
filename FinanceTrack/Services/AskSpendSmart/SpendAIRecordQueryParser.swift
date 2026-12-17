#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// SPENDAI RECORD QUESTIONS — the deterministic, data-driven interpreter for questions about
/// individual entries: a check, a payee, a register search, a bill classification ("Mid-Month").
///
/// It is the local fallback that runs without Apple's model, and it never contains a payee, an
/// account or a category name: those are looked up in the signed-in user's OWN data
/// (`AskSpendSmartToolContext.RecordEntities`), so it behaves identically for any payee, check
/// number or account. It only claims a question on a STRONG signal (a check noun, a known payee plus
/// a transaction operation, an explicit "register" lookup, a bill classification, or a follow-up to a
/// previous record answer); everything else returns `.notARecordQuestion` and falls through to the
/// existing routing unchanged.
enum SpendAIRecordQueryParser {
    enum Outcome: Equatable {
        case plan(SpendAIQueryPlan)
        /// The question named a period (or something else) that could not be resolved. Ask — never
        /// silently answer for a different one.
        case clarify(String)
        case notARecordQuestion
    }

    // MARK: Entry point

    static func parse(
        question: String,
        entities: AskSpendSmartToolContext.RecordEntities,
        followUp: SpendAIFollowUpContext?,
        now: Date,
        calendar: Calendar = .current,
        weekStartsOnSunday: Bool = true
    ) -> Outcome {
        let q = normalizeQuestion(question)
        guard !q.isEmpty else { return .notARecordQuestion }
        let padded = " " + q + " "

        // Navigation / definition questions belong to the app-knowledge path.
        let knowledgePrefixes = ["how do i ", "how can i ", "how to ", "where do i ", "where can i ", "where is ", "where are ", "what does ", "what do ", "explain ", "what is a ", "what is an ", "what are the ", "what s the difference"]
        if knowledgePrefixes.contains(where: { q.hasPrefix($0) }) { return .notARecordQuestion }

        // A period that was clearly asked for but can't be resolved must be asked about — never
        // silently answered for all time. (Only for questions that are about money.)
        if SpendAIDateRangeResolver.resolve(q, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday, priorRange: followUp?.dateRange).0 == nil,
           let phrase = SpendAIDateRangeResolver.unresolvedPeriodPhrase(q),
           containsAny(padded, [" spend ", " spent ", " spending ", " paid ", " pay ", " saved ", " save ", " total ", " how much ", " how many ", " largest ", " smallest ", " earned ", " income ", " bills ", " checks ", " check "]) {
            return .clarify("I couldn't work out which period you mean by \"\(phrase)\". Try a month, a year, a quarter like \"last quarter\", or dates like \"January 1 to March 31\".")
        }

        let classifications = detectClassifications(in: q)
        let hasCheckNoun = containsCheckNoun(q)
        let registerLookup = isRegisterLookup(q)
        let payeeMatch = bestMatch(in: q, candidates: entities.registerPayees)
        let operationWord = hasTransactionOperation(padded)

        // A follow-up that only refines the previous record answer ("how much was that check?",
        // "show me those bills", "what did they total last month?").
        let referring = isReferring(padded)
        if let prior = followUp?.record, referring || (payeeMatch == nil && classifications.isEmpty && !hasCheckNoun && !registerLookup && onlyRefinement(q)) {
            if !(payeeMatch != nil || !classifications.isEmpty) {
                return refine(prior: prior, q: q, padded: padded, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday)
            }
        }

        // A plain spending question over a year or a quarter ("how much did I spend last quarter",
        // "in 2025", "largest expense this year") covers EVERYTHING the user tracks — register and
        // connected accounts, each real transaction once — not only connected activity.
        let (earlyRange, earlyLabel) = SpendAIDateRangeResolver.resolve(q, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday, priorRange: nil)
        let genericSpend = earlyRange != nil && isLongPeriodLabel(earlyLabel) && isGenericSpendingQuestion(q: q, padded: padded)
            && bestMatch(in: q, candidates: entities.categoryNames, minimumTokenLength: 4) == nil

        let strong = hasCheckNoun || !classifications.isEmpty || registerLookup || (payeeMatch != nil && operationWord) || genericSpend
        guard strong else { return .notARecordQuestion }

        // A pure account-balance ask that merely mentions "check"/"checking" is not a record question.
        if !hasCheckNoun, classifications.isEmpty, payeeMatch == nil, q.contains("balance") { return .notARecordQuestion }

        var query = TransactionQuery()
        var subjectParts: [String] = []

        // Source.
        var sourceExplicit = false
        if registerLookup || containsAny(padded, [" in my register ", " my register ", " the register ", " in the register ", " register entries ", " register transactions "]) {
            query.source = .registerOnly
            sourceExplicit = true
        } else if containsAny(padded, [" connected accounts ", " connected account ", " bank feed ", " plaid "]) {
            query.source = .connectedOnly
            sourceExplicit = true
        }

        // Account scope — a real account name, never a keyword list.
        var consumed: [String] = []
        if let account = bestMatch(in: q, candidates: entities.accountNames, minimumTokenLength: 4), account.phrase != payeeMatch?.phrase {
            query.accountNames = [account.candidate]
            consumed.append(account.phrase)
        }

        // Payee / free text.
        var text: String?
        if let payeeMatch {
            text = payeeMatch.phrase
            subjectParts.append(payeeMatch.candidate)
            consumed.append(payeeMatch.phrase)
        } else if classifications.isEmpty, let free = freeTextTarget(in: q), !free.isEmpty, !entities.accountNames.contains(where: { TransactionQueryEngine.normalize($0) == free }) {
            text = free
            subjectParts.append(free)
            consumed.append(free)
        }
        query.text = text

        // Checks.
        var checkNumber: String?
        if let number = checkNumberToken(in: question) {
            checkNumber = number
            query.checkNumber = number
        } else if hasCheckNoun {
            query.checksOnly = true
        }

        // Classification (Mid-Month, …) — stored data, never a date window.
        var classificationLabel: String?
        if !classifications.isEmpty {
            query.billTimings = Set(classifications.map(\.timing))
            query.billsOnly = true
            classificationLabel = classifications.map(\.timing.label).joined(separator: " / ")
        } else if registerLookup, containsAny(padded, [" bills ", " bill "]) {
            query.billsOnly = true
        }

        // Category named by the user (only when something stronger already claimed the question).
        if let category = bestMatch(in: q, candidates: entities.categoryNames, minimumTokenLength: 4), category.phrase != text, !consumed.contains(category.phrase) {
            query.categoryName = category.candidate
        }

        // Direction.
        query.direction = direction(padded: padded, hasCheck: hasCheckNoun, billsOnly: query.billsOnly)
        // "How much did I spend…" with no payee counts what was SPENT: ordinary expenses. A transfer to
        // your own savings or a credit-card payment moves money, it isn't spending.
        if genericSpend, text == nil, classifications.isEmpty, !hasCheckNoun { query.types = [.expense] }

        // Paid state ("unpaid bills", "uncleared checks") — the register's Paid checkbox.
        if containsAny(padded, [" uncleared ", " not cleared ", " outstanding ", " unpaid ", " not paid ", " haven t cleared ", " hasn t cleared "]) {
            query.paidState = .unpaidOnly
        } else if containsAny(padded, [" cleared checks ", " paid checks ", " already paid ", " that are paid ", " that have been paid ", " marked paid ", " marked as paid "]) {
            query.paidState = .paidOnly
        }

        // Period.
        let (range, label) = SpendAIDateRangeResolver.resolve(q, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday, priorRange: nil)
        if range == nil, let phrase = SpendAIDateRangeResolver.unresolvedPeriodPhrase(q) {
            return .clarify("I couldn't work out which period you mean by \"\(phrase)\". Try a month, a year, a quarter like \"last quarter\", or dates like \"January 1 to March 31\".")
        }
        query.dateRange = range

        // What to report.
        var (focus, fields) = focusAndFields(q: q, padded: padded, hasCheck: hasCheckNoun)
        var compareRange: DateInterval?
        var compareLabel = ""
        if focus == .compare {
            (compareRange, compareLabel) = comparisonPeriod(q: q, primary: range, primaryLabel: label, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday)
            if compareRange == nil { focus = .total }
        }

        var subject = subjectText(parts: subjectParts, classificationLabel: classificationLabel, query: query, hasCheck: hasCheckNoun)
        if genericSpend, subjectParts.isEmpty, classifications.isEmpty, !hasCheckNoun { subject = SpendAIRecordRequest.allSpendingSubject }
        let request = SpendAIRecordRequest(
            query: query, focus: focus, fields: fields, subject: subject, rangeLabel: range == nil ? "all time" : label,
            rangeWasAssumed: range == nil && (focus == .total || focus == .count) && !isPlainLookup(q),
            sourceWasExplicit: sourceExplicit, compareRange: compareRange, compareLabel: compareLabel,
            classificationLabel: classificationLabel
        )
        return .plan(plan(for: request))
    }

    // MARK: Follow-ups

    private static func refine(prior: SpendAIRecordRequest, q: String, padded: String, now: Date, calendar: Calendar, weekStartsOnSunday: Bool) -> Outcome {
        var request = prior
        let (range, label) = SpendAIDateRangeResolver.resolve(q, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday, priorRange: prior.query.dateRange)
        if range == nil, let phrase = SpendAIDateRangeResolver.unresolvedPeriodPhrase(q) {
            return .clarify("I couldn't work out which period you mean by \"\(phrase)\". Try a month, a year, or a quarter.")
        }
        if let range {
            request.query.dateRange = range
            request.rangeLabel = label
            request.rangeWasAssumed = false
        }
        let (focus, fields) = focusAndFields(q: q, padded: padded, hasCheck: prior.query.checksOnly || prior.query.checkNumber != nil)
        let asksField = !fields.isEmpty
        var namedFocus = explicitFocus(q: q, padded: padded)
        // "How much was that check?" is a question ABOUT the entry just discussed, not a request for a total.
        if asksField, namedFocus == .total, !containsAny(padded, [" spend ", " spent ", " total ", " paid ", " altogether ", " add up "]) { namedFocus = nil }
        if let namedFocus {
            request.focus = namedFocus
        } else if range != nil, !asksField {
            // "What about last month?" keeps the previous operation.
        } else if !asksField {
            request.focus = focus
        }
        if asksField {
            request.fields = fields
            // "How much was that check?" asks about THE entry we just talked about.
            if namedFocus == nil, request.focus == .total || request.focus == .summary || request.focus == .list { request.focus = prior.focus == .list || prior.focus == .total ? .latest : prior.focus }
        } else if namedFocus != nil {
            request.fields = []
        }
        if request.focus == .compare {
            let (otherRange, otherLabel) = comparisonPeriod(q: q, primary: request.query.dateRange, primaryLabel: request.rangeLabel, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday)
            request.compareRange = otherRange
            request.compareLabel = otherLabel
            if otherRange == nil { request.focus = .total }
        }
        if containsAny(padded, [" uncleared ", " unpaid ", " not paid ", " not cleared "]) { request.query.paidState = .unpaidOnly }
        return .plan(plan(for: request))
    }

    // MARK: Plan

    static func plan(for request: SpendAIRecordRequest) -> SpendAIQueryPlan {
        let operation: SpendAIOperation
        switch request.focus {
        case .count: operation = .count
        case .total: operation = .total
        case .list: operation = .list
        case .latest, .earliest: operation = .search
        case .largest: operation = .largest
        case .smallest: operation = .smallest
        case .compare: operation = .compare
        case .summary: operation = .summary
        }
        return SpendAIQueryPlan(
            domain: .records, operation: operation, dateRange: request.query.dateRange, dateRangeLabel: request.rangeLabel,
            accountFilter: request.query.accountNames.first, merchantFilter: request.query.text,
            categoryFilter: request.query.categoryName, record: request
        )
    }

    // MARK: Signals

    private static func normalizeQuestion(_ question: String) -> String {
        // Keep "#" long enough to recognise "check #1284", then collapse punctuation like the engine does.
        TransactionQueryEngine.normalize(question.replacingOccurrences(of: "#", with: " number "))
    }

    private static func containsAny(_ text: String, _ needles: [String]) -> Bool { needles.contains { text.contains($0) } }

    /// "check" used as a NOUN ("last check", "a check", "check number", "checks") — never the verb
    /// ("check my balance", "can you check if").
    static func containsCheckNoun(_ q: String) -> Bool {
        let patterns = [
            #"\b(checks|cheques)\b"#,
            #"\b(a|the|last|latest|first|earliest|that|this|which|each|any|every|my|recent|recently|largest|biggest|smallest|uncleared|outstanding|unpaid|written|issued|one|another|next|previous|prior)\s+(check|cheque)\b"#,
            #"\b(check|cheque)\s+(number|no|num|amount|date|to|for|payable|written|i|that|was|were|cleared|from)\b"#,
            #"\b(wrote|write|written|cut|issue|issued|mailed|sent|cashed|deposited)\s+(?:a\s+|the\s+|that\s+|my\s+)?(check|cheque)\b"#,
            #"\b(check|cheque)\s+\d"#,
        ]
        return patterns.contains { q.range(of: $0, options: .regularExpression) != nil }
    }

    private static func isRegisterLookup(_ q: String) -> Bool {
        guard q.range(of: #"\bregister\b"#, options: .regularExpression) != nil else { return false }
        if q.contains("balance") && !q.contains("entries") { return false }
        return q.range(of: #"\b(for|find|search|look|looking|show|list|entries|entry|transactions|spent|spend|paid|pay|total|how many|how much|largest|smallest|last|latest|first|about|with)\b"#, options: .regularExpression) != nil
    }

    private static func hasTransactionOperation(_ padded: String) -> Bool {
        containsAny(padded, [
            " spend ", " spent ", " spending ", " paid ", " pay ", " paying ", " payments ", " payment ", " wrote ", " total ", " how much ", " how many ",
            " last ", " latest ", " first ", " earliest ", " when ", " list ", " show ", " find ", " look ", " search ", " history ", " every ", " all ",
            " largest ", " biggest ", " smallest ", " count ", " charged ", " bought ", " deposit ", " deposited ", " received ", " transactions ", " entries ",
        ])
    }

    /// Pronouns that point at the previous answer.
    private static func isReferring(_ padded: String) -> Bool {
        containsAny(padded, [" that ", " those ", " them ", " they ", " it ", " these ", " this one ", " the same ", " that one "])
    }

    /// A short message that is only a period or a field ("what about last month", "how much was it").
    private static func onlyRefinement(_ q: String) -> Bool {
        let words = q.split(separator: " ")
        return words.count <= 6 && (q.hasPrefix("what about") || q.hasPrefix("how about") || q.hasPrefix("and "))
    }

    // MARK: Classification (every PlanTiming, natural variations)

    struct DetectedClassification: Equatable {
        let timing: PlanTiming
        let phrase: String
    }

    /// The five stored classifications and the ways people name them. The phrases are matched on
    /// normalized text (lowercased, punctuation and hyphens collapsed to spaces).
    private static let classificationPhrases: [(PlanTiming, [String])] = [
        (.midMonth, ["mid month", "midmonth", "middle of the month", "middle of month", "middle of each month", "mid of the month", "middle month", "mid cycle", "half way through the month", "halfway through the month"]),
        (.beginningMonth, ["beginning of the month", "beginning of month", "beginning month", "start of the month", "start of month", "early month", "early in the month", "first of the month", "begin month", "beginning of each month", "start of each month"]),
        (.endMonth, ["end of the month", "end of month", "end month", "late month", "late in the month", "month end", "end of each month", "last of the month"]),
        (.weekly, ["weekly bill", "weekly bills", "weekly timing", "weekly classification", "weekly recurring"]),
        (.customDate, ["custom date", "custom dated", "custom timing", "custom classification"]),
    ]

    static func detectClassifications(in q: String) -> [DetectedClassification] {
        let padded = " " + q + " "
        let billish = containsAny(padded, [" bill ", " bills ", " payment ", " payments ", " expense ", " expenses ", " recurring ", " fixed ", " paid ", " spend ", " spent ", " total ", " largest ", " smallest ", " how much ", " how many ", " show ", " list "])
        guard billish else { return [] }
        var found: [DetectedClassification] = []
        for (timing, phrases) in classificationPhrases {
            // "last of the month"/"end of the month" are also ordinary time words: they only count as a
            // classification when the question is about bills/payments, not about money left at month end.
            let strictlyBills = timing == .midMonth ? true : containsAny(padded, [" bill ", " bills ", " recurring ", " fixed ", " payments ", " payment "])
            guard strictlyBills else { continue }
            if let phrase = phrases.first(where: { padded.contains(" " + $0 + " ") }) { found.append(DetectedClassification(timing: timing, phrase: phrase)) }
        }
        return found
    }

    // MARK: Entity matching against the user's own data

    private static let genericTokens: Set<String> = [
        "the", "a", "an", "of", "to", "for", "and", "at", "my", "on", "in", "from", "with", "me", "i", "did", "do", "does", "how", "much", "many",
        "what", "when", "which", "who", "was", "were", "is", "are", "have", "has", "had", "show", "list", "find", "look", "search", "total", "spend", "spent",
        "paid", "pay", "last", "latest", "first", "this", "that", "those", "these", "year", "month", "week", "day", "quarter", "check", "checks", "number",
        "bill", "bills", "register", "account", "accounts", "all", "every", "any", "time", "ago", "since", "during", "between", "through", "january",
        "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december", "monday", "tuesday", "wednesday",
        "thursday", "friday", "saturday", "sunday", "today", "yesterday", "payment", "payments", "transaction", "transactions", "entry", "entries", "cleared",
        "largest", "smallest", "biggest", "amount", "date", "written", "wrote", "write", "give", "tell", "about", "it", "them", "you", "your", "can",
        "ytd", "mid", "middle", "beginning", "end", "start", "early", "late", "weekly", "custom", "uncleared", "unpaid", "outstanding", "money", "deposit",
        "deposits", "income", "balance", "spending", "expense", "expenses", "cost", "costs", "charge", "charges", "name", "named", "called", "there", "here",
        "much", "also", "just", "only", "ever", "again", "other", "same", "one", "ones", "next", "previous", "past", "current", "so", "far", "not", "no",
    ]

    struct EntityMatch: Equatable {
        /// The stored name that matched ("Claudia Rossi").
        let candidate: String
        /// The words from the question that matched ("claudia").
        let phrase: String
    }

    /// The longest run of the question's words that appears, in order, inside one of the user's own
    /// names. Edges must be meaningful words, so "the last" never matches a payee called "The Last Bite".
    static func bestMatch(in q: String, candidates: [String], minimumTokenLength: Int = 3) -> EntityMatch? {
        let questionTokens = q.split(separator: " ").map(String.init)
        guard !questionTokens.isEmpty, !candidates.isEmpty else { return nil }
        let normalizedCandidates = candidates.map { (original: $0, tokens: TransactionQueryEngine.normalize($0).split(separator: " ").map(String.init)) }
        var best: (length: Int, tokenCount: Int, match: EntityMatch)?
        for size in stride(from: min(4, questionTokens.count), through: 1, by: -1) {
            for start in 0...(questionTokens.count - size) {
                let gram = Array(questionTokens[start..<(start + size)])
                guard let first = gram.first, let last = gram.last,
                      !genericTokens.contains(first), !genericTokens.contains(last),
                      gram.contains(where: { $0.count >= minimumTokenLength && !genericTokens.contains($0) }) else { continue }
                if size == 1, first.count < minimumTokenLength { continue }
                for candidate in normalizedCandidates where contains(candidate.tokens, gram) {
                    let length = gram.joined(separator: " ").count
                    if best == nil || length > best!.length || (length == best!.length && candidate.tokens.count < best!.tokenCount) {
                        best = (length, candidate.tokens.count, EntityMatch(candidate: candidate.original, phrase: gram.joined(separator: " ")))
                    }
                }
            }
            if best != nil { break }
        }
        return best?.match
    }

    private static func contains(_ haystack: [String], _ needle: [String]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        for start in 0...(haystack.count - needle.count) where Array(haystack[start..<(start + needle.count)]) == needle { return true }
        return false
    }

    /// For a payee the user has never recorded ("last check to Foo Bar", "look in my register for X"):
    /// the words after to/for/from/payee, cut at the first period or filler word. The lookup then runs
    /// and honestly reports nothing found, rather than substituting some other answer.
    static func freeTextTarget(in q: String) -> String? {
        let patterns = [
            #"\bregister\s+(?:for|about|to|with)\s+(.+)$"#,
            #"\b(?:check|checks|cheque|cheques)\s+(?:i\s+)?(?:wrote\s+|written\s+|made\s+|sent\s+|cut\s+)?(?:out\s+)?(?:to|for|payable to)\s+(.+)$"#,
            #"\b(?:wrote|write|written|cut|issued|sent|paid|pay)\s+(?:a\s+|the\s+|my\s+)?(?:check|cheque)?\s*(?:to|for)\s+(.+)$"#,
            #"\b(?:paid|pay|payments? to|spent at|spend at|spent on|spend on|spent with)\s+(.+)$"#,
        ]
        for pattern in patterns {
            guard let range = q.range(of: pattern, options: .regularExpression) else { continue }
            let tail = String(q[range])
            // Take everything after the matched lead-in.
            guard let leadEnd = tail.range(of: #"\b(?:for|about|to|with|at|on)\s+"#, options: .regularExpression) ?? tail.range(of: #"\b(?:paid|pay)\s+"#, options: .regularExpression) else { continue }
            var rest = String(tail[leadEnd.upperBound...])
            let stop = #"\s+(?:this|last|in|during|from|since|so far|for the|over|year|month|week|quarter|today|yesterday|ytd|all time|ever|total|altogether|and|how|that|which|who|please)\b.*$"#
            rest = rest.replacingOccurrences(of: stop, with: "", options: .regularExpression)
            let words = rest.split(separator: " ").map(String.init).filter { !genericTokens.contains($0) }
            let cleaned = words.prefix(5).joined(separator: " ")
            if cleaned.count >= 2, !genericTokens.contains(cleaned) { return cleaned }
        }
        return nil
    }

    /// A check number the person typed ("check number 001284", "check #1284", "check 1284"). Returned
    /// as written, never converted to a number, so leading zeros survive.
    static func checkNumberToken(in original: String) -> String? {
        let patterns = [
            #"(?i)\bcheque?\s*(?:number|no\.?|num\.?|#)\s*[:#]?\s*([A-Za-z]?\d[\dA-Za-z-]*)"#,
            #"(?i)\bcheque?\s+([A-Za-z]?\d{2,}[\dA-Za-z-]*)\b"#,
            #"(?i)#\s*(\d{2,}[\dA-Za-z-]*)\s*(?:check|cheque)"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: original, range: NSRange(original.startIndex..., in: original)),
                  match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: original) else { continue }
            let token = String(original[range])
            // A bare 4-digit year after "check" is a year, not a check number.
            if token.count == 4, token.hasPrefix("20") || token.hasPrefix("19"), original.lowercased().contains("in \(token)") { continue }
            return token
        }
        return nil
    }

    // MARK: Operation, direction, fields

    private static func direction(padded: String, hasCheck: Bool, billsOnly: Bool) -> TransactionDirection {
        if containsAny(padded, [" deposit ", " deposits ", " deposited ", " received ", " income ", " earned ", " came in ", " refund ", " refunds "]) && !hasCheck { return .moneyIn }
        if hasCheck || billsOnly || containsAny(padded, [" spend ", " spent ", " spending ", " paid ", " pay ", " paying ", " wrote ", " bought ", " charged ", " cost "]) { return .moneyOut }
        return .any
    }

    private static func explicitFocus(q: String, padded: String) -> SpendAIRecordRequest.Focus? {
        if containsAny(padded, [" compare ", " versus ", " vs ", " compared to ", " compared with ", " difference between "]) { return .compare }
        if containsAny(padded, [" largest ", " biggest ", " highest ", " most expensive ", " greatest "]) { return .largest }
        if containsAny(padded, [" smallest ", " lowest ", " least expensive ", " cheapest "]) { return .smallest }
        if containsAny(padded, [" last ", " latest ", " most recent ", " newest ", " recently "]) && !containsAny(padded, [" last month ", " last year ", " last week ", " last quarter "]) || q.range(of: #"\b(last|latest|most recent)\s+(check|cheque|payment|bill|one|entry|time)\b"#, options: .regularExpression) != nil { return .latest }
        if containsAny(padded, [" first ", " earliest ", " oldest "]) { return .earliest }
        if containsAny(padded, [" how many ", " count of ", " the number of ", " number of "]) { return .count }
        if containsAny(padded, [" list ", " show me ", " show ", " which ", " what are ", " what were ", " display ", " itemize ", " each ", " every ", " look in ", " look through ", " looking in ", " find ", " search ", " pull up ", " see "]) { return .list }
        if containsAny(padded, [" total ", " how much ", " add up ", " sum ", " altogether ", " spent ", " spend ", " paid ", " pay "]) { return .total }
        return nil
    }

    private static func focusAndFields(q: String, padded: String, hasCheck: Bool) -> (SpendAIRecordRequest.Focus, Set<SpendAIRecordRequest.Field>) {
        var fields = Set<SpendAIRecordRequest.Field>()
        if containsAny(padded, [" check number ", " check no ", " check num ", " number was it ", " what number "]) || q.range(of: #"\bcheck\s+number\b"#, options: .regularExpression) != nil { fields.insert(.checkNumber) }
        if containsAny(padded, [" how much was ", " what amount ", " what was the amount ", " amount of ", " how much did that ", " how much is it ", " how much was it "]) { fields.insert(.amount) }
        if containsAny(padded, [" when did ", " what date ", " what day ", " which day ", " when was ", " date of ", " what was the date "]) { fields.insert(.date) }
        if containsAny(padded, [" cleared ", " clear ", " paid yet ", " been paid ", " marked paid ", " is it paid ", " was it paid "]) { fields.insert(.paidStatus) }
        if fields.contains(.amount), !q.contains("how much was"), fields.count == 1, q.contains("total") { fields.remove(.amount) }

        let explicit = explicitFocus(q: q, padded: padded)
        // "How much was the last check…" asks for one entry's amount, not a total.
        if explicit == .total, !fields.isEmpty, hasCheck, !containsAny(padded, [" spend ", " spent ", " paid ", " total "]) { return (.latest, fields) }
        if let explicit { return (explicit, fields) }
        if !fields.isEmpty { return (.latest, fields) }
        return (.summary, fields)
    }

    private static func isLongPeriodLabel(_ label: String) -> Bool {
        label.range(of: #"^(this year|last year|year to date|\d{4}|q[1-4] \d{4}|last quarter|this quarter)$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func isGenericSpendingQuestion(q: String, padded: String) -> Bool {
        let excluded = [" budget ", " plan ", " limit ", " goal ", " save ", " saved ", " saving ", " savings ", " balance ", " bills ", " bill ", " exclusion ", " exclusions ", " income ", " paycheck ", " weekly ", " category ", " categories ", " left ", " remaining ", " afford ", " if "]
        if containsAny(padded, excluded) { return false }
        let spendVerb = containsAny(padded, [" how much did i spend ", " how much have i spent ", " how much i spent ", " what did i spend ", " how much money did i spend ", " total spending ", " how much was i spending ", " what have i spent ", " how much did i pay out ", " how much have i spent "])
        let extreme = containsAny(padded, [" largest ", " biggest ", " smallest ", " highest ", " lowest "]) && containsAny(padded, [" expense ", " purchase ", " transaction ", " payment ", " spending ", " expenses ", " purchases "])
        let count = containsAny(padded, [" how many "]) && containsAny(padded, [" transactions ", " purchases ", " expenses ", " payments "])
        return spendVerb || extreme || count
    }

    private static func isPlainLookup(_ q: String) -> Bool {
        q.range(of: #"\b(look|find|search|show|list)\b"#, options: .regularExpression) != nil
    }

    private static func comparisonPeriod(q: String, primary: DateInterval?, primaryLabel: String, now: Date, calendar: Calendar, weekStartsOnSunday: Bool) -> (DateInterval?, String) {
        // "this month to last month", "this year versus last year": the primary period is the first named,
        // the comparison the second.
        let pairs: [(String, String)] = [("this month", "last month"), ("this year", "last year"), ("this quarter", "last quarter"), ("this week", "last week")]
        for (current, previous) in pairs where q.contains(current) && q.contains(previous) {
            let (other, label) = SpendAIDateRangeResolver.resolve(previous, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday)
            return (other, label)
        }
        guard let primary else { return (nil, "") }
        // Only one period named: compare it with the period just before it.
        let length = primary.end.timeIntervalSince(primary.start)
        guard length > 0, let months = calendar.dateComponents([.month], from: primary.start, to: primary.end).month, months >= 1,
              let start = calendar.date(byAdding: .month, value: -months, to: primary.start) else { return (nil, "") }
        return (DateInterval(start: start, end: primary.start), "the previous \(months == 1 ? "month" : "\(months) months")")
    }

    private static func subjectText(parts: [String], classificationLabel: String?, query: TransactionQuery, hasCheck: Bool) -> String {
        if let classificationLabel {
            let base = "\(classificationLabel) bills"
            return parts.isEmpty ? base : "\(base) (\(parts.joined(separator: ", ")))"
        }
        if let number = query.checkNumber { return "check #\(number)" }
        if hasCheck { return parts.isEmpty ? "checks" : "checks to \(parts.joined(separator: ", "))" }
        if !parts.isEmpty { return parts.joined(separator: ", ") }
        return "matching entries"
    }
}
#endif
