#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// RUNTIME RELIABILITY PHASE — the "high-confidence deterministic fallback router" this feature's
/// own reliability brief calls for: a narrow, keyword/phrase-based interpreter for domains where
/// natural-language ambiguity is low and getting a wrong/missing answer is especially bad (Budget
/// Exclusions, at minimum, per that brief). This is NOT a replacement for Apple's on-device model —
/// `SystemAskSpendSmartService.send(_:)` still tries this router FIRST for a confident match (so the
/// literal reported failure, "give me the total of excluded transactions in the past two weeks,"
/// is answered with zero dependency on the model's own tool-selection judgment), and falls through
/// to the model unchanged for anything it doesn't recognize. Deliberately never imports
/// `FoundationModels` — plain Swift, directly unit-testable on every deployment target, exactly
/// like `AskSpendSmartToolContext` itself.
///
/// This intentionally does NOT attempt every domain in `AskSpendSmartToolContext` — only Budget
/// Exclusions, the domain with a concrete, reported, reproducible failure. Extending it to another
/// domain is a future, separately-scoped phase; adding one here "because it's easy" without a
/// concrete failure to fix would be exactly the kind of scope creep this app's own conventions
/// avoid.
enum AskSpendSmartFallbackRouter {
    enum Operation: Sendable, Equatable {
        case count
        case amount
        case both
        case list
        /// COMPOUND-REQUEST PHASE — a single question that asks for more than one distinct kind of
        /// answer at once ("how many excluded transactions this week, show me all of them, and a
        /// total") used to silently collapse to whichever keyword `matchOperationKeyword` happened
        /// to check first, discarding the rest of what was actually asked — not a data-access gap
        /// (`BudgetExclusionsResult` already carries count/total/list together on every fetch), a
        /// pure "which one do I mention" bug. `.all` means "present count, total, AND the list
        /// together," and is only ever produced when 2+ of those keyword categories are present in
        /// the same question.
        case all
    }

    struct RoutedBudgetExclusionsQuery: Sendable, Equatable {
        let operation: Operation
        /// `nil` means all-time — no date restriction, matching
        /// `AskSpendSmartToolContext.budgetExclusions(dateRange:)`'s own "nil = all-time" default.
        let dateRange: DateInterval?
        let dateRangeLabel: String
    }

    // MARK: - Domain recognition

    private static let budgetExclusionsKeywords = ["exclusion", "excluded"]

    /// Ordinary wording, not exact preset phrases — "budget exclusions," "excluded transactions,"
    /// "transactions I excluded," "excluded from my budget," "checked exclusions" all contain one
    /// of these two substrings. No other SpendSmart domain uses either word, so this carries
    /// negligible false-positive risk within this app's own vocabulary.
    static func matchesBudgetExclusionsDomain(_ text: String) -> Bool {
        let normalized = text.lowercased()
        return budgetExclusionsKeywords.contains { normalized.contains($0) }
    }

    /// Returns `nil` when `text` doesn't confidently match the Budget Exclusions domain at all —
    /// the caller must fall through to the on-device model in that case, never treat `nil` as "zero
    /// exclusions."
    static func routeBudgetExclusions(_ text: String, now: Date, calendar: Calendar = .current) -> RoutedBudgetExclusionsQuery? {
        guard matchesBudgetExclusionsDomain(text) else { return nil }
        let normalized = text.lowercased()
        let operation = parseOperation(normalized)
        let (range, label) = parseDateRange(normalized, now: now, calendar: calendar)
        return RoutedBudgetExclusionsQuery(operation: operation, dateRange: range, dateRangeLabel: label)
    }

    // MARK: - Operation recognition

    /// HONEST-MATCH PHASE — returns `nil` when NO operation keyword is present at all, so the
    /// caller can tell a genuine match from a silent default. Scott's own explicit requirement:
    /// "You have 12 excluded transactions totaling $847" is a true statement and a non-answer to
    /// "what are my excluded transactions" — presenting a default as if it were the answer is
    /// worse than admitting the question wasn't understood. "total" is deliberately its OWN
    /// confident match (not the fallthrough) — a bare "total of X" was already reasoned through as
    /// a genuine, intentional ambiguity between count and dollar total (see
    /// `testEndToEndPastTwoWeeksExcludedTransactionsTotal`'s own comment), not a failure to
    /// classify, so it must never trigger the "I'm not sure what you're asking" wording.
    /// COMPOUND-REQUEST PHASE — checks every category rather than returning on the first match, so
    /// a question naming more than one ("how many excluded transactions this week, show me all of
    /// them, and a total") is recognized as genuinely asking for all of them (`.all`) instead of
    /// silently collapsing to whichever category happened to be checked first.
    private static func matchOperationKeyword(_ normalized: String) -> Operation? {
        let hasCount = normalized.contains("how many") || normalized.contains("number of") || normalized.contains("count")
        let hasList = normalized.contains("list") || normalized.contains("show me") || normalized.contains("show my")
            || normalized.contains("show them") || normalized.contains("show those")
            || normalized.contains("which transaction") || normalized.contains("what transaction")
            || normalized.contains("what are") || normalized.contains("what were")
            || normalized.contains("break down") || normalized.contains("breakdown") || normalized.contains("itemize")
            || normalized.contains("for each") || normalized.contains("each one") || normalized.contains("of each")
            || normalized.contains("every one") || normalized.contains("individual") || normalized.contains("amounts")
        let hasAmount = normalized.contains("how much")
        let hasTotalWord = normalized.contains("total")

        // "list" alongside ANY numeric ask (count/amount/"total") is the genuine compound case —
        // the user wants the itemized list AND a number, never just one or the other.
        if hasList && (hasCount || hasAmount || hasTotalWord) {
            return .all
        }
        // "total" ahead of a bare "how many" (no list): `.both`'s wording already states BOTH the
        // count and the dollar total, so "how many ... and what's the total" is already fully
        // answered by `.both` — checking it before `hasCount` here avoids re-introducing the exact
        // same "silently drop the total" bug this phase exists to fix, just for this pair instead
        // of pairing with `.list`.
        if hasTotalWord {
            return .both
        }
        if hasCount {
            return .count
        }
        if hasList {
            return .list
        }
        if hasAmount {
            return .amount
        }
        return nil
    }

    /// Preserves the exact prior behavior (no keyword → `.both`) for the ONE caller that doesn't
    /// need to distinguish a genuine match from a silent default — the follow-up-context path
    /// below, where a bare "what was that?" after an already-answered Budget Exclusions question
    /// defaulting to both is pre-existing behavior Scott did not ask to change. The Budget
    /// Exclusions plan-building branch calls `matchOperationKeyword` directly instead, specifically
    /// so it CAN tell the difference (see `operationWasExplicit` on `SpendAIQueryPlan`).
    private static func parseOperation(_ normalized: String) -> Operation {
        matchOperationKeyword(normalized) ?? .both
    }

    // MARK: - Date-range recognition (rolling windows are LOCAL to this router — see this type's
    // own header on why `DateRangeHelper` itself is never modified for this)

    private static func parseDateRange(
        _ normalized: String,
        now: Date,
        calendar: Calendar,
        weekStartsOnSunday: Bool = true,
        priorRange: DateInterval? = nil
    ) -> (DateInterval?, String) {
        SpendAIDateRangeResolver.resolve(normalized, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday, priorRange: priorRange)
    }

    private static func containsAny(_ text: String, _ needles: [String]) -> Bool {
        needles.contains { text.contains($0) }
    }

    // MARK: - Deterministic response formatting
    //
    // Used both (1) as the immediate answer when this router confidently recognizes the query, and
    // (2) per this feature's own "Part 5 STEP 4" requirement — if the on-device model's FINAL
    // WORDING call fails after a tool already executed successfully, the app formats the verified
    // result itself rather than discarding it behind a generic error.

    static func formatBudgetExclusionsAnswer(
        result: AskSpendSmartToolContext.BudgetExclusionsResult,
        operation: Operation,
        operationWasExplicit: Bool = true,
        dateRangeLabel: String
    ) -> String {
        guard result.isEnabled else {
            return "Budget Exclusions isn't turned on right now, so there are no excluded transactions."
        }
        guard result.totalMatchCount > 0 else {
            return dateRangeLabel == "all time"
                ? "You don't have any Budget Excluded transactions checked."
                : "I found no Budget Excluded transactions in \(dateRangeLabel)."
        }
        let rangePhrase = dateRangeLabel == "all time" ? "" : " in \(dateRangeLabel)"
        let plural = result.totalMatchCount == 1 ? "" : "s"
        switch operation {
        case .count:
            return "You have \(result.totalMatchCount) excluded transaction\(plural)\(rangePhrase)."
        case .amount:
            return "Your excluded transactions\(rangePhrase) total \(formattedAmount(result.totalAmount))."
        case .both:
            // HONEST-MATCH PHASE — `.both` is reached two different ways: a confident "total of X"
            // match (see `matchOperationKeyword`) and a genuine no-keyword-matched-at-all default.
            // `operationWasExplicit` distinguishes them so the second case never presents a default
            // as if it were a considered answer to the actual question asked.
            let uncertaintyPrefix = operationWasExplicit ? "" : "I'm not sure exactly what you're asking for, so here's the count and total: "
            return "\(uncertaintyPrefix)You have \(result.totalMatchCount) excluded transaction\(plural)\(rangePhrase), totaling \(formattedAmount(result.totalAmount))."
        case .list:
            // CAP RAISED FROM 5 TO 50 — matches `AskSpendSmartToolContext.budgetExclusions`'s own
            // `resultLimit: Int = 50` fetch cap exactly (Part 1c); `result.totalMatchCount` above
            // was ALREADY the true, uncapped total even before this change (verified directly
            // against that function's own `matched.count`, computed before any `resultLimit`
            // truncation) — only the itemized listing itself was ever short.
            let names = result.transactions.prefix(50).map { "\($0.description) (\(formattedAmount($0.amount)))" }.joined(separator: ", ")
            let more = result.truncated ? " — showing \(result.transactions.count) of \(result.totalMatchCount)" : ""
            return "You have \(result.totalMatchCount) excluded transaction\(plural)\(rangePhrase): \(names)\(more)."
        case .all:
            // COMPOUND-REQUEST PHASE — count, total, AND the itemized list together, never just
            // one of the three. Same 50-item cap and truncation wording as `.list` above.
            // Laid out as a list: a count line, one line per transaction with its amount, and the
            // final total last, so "list them and then give me a total" reads in that order.
            let lines = result.transactions.prefix(50).map { "\u{2022} \($0.description) \u{2014} \(formattedAmount($0.amount))" }.joined(separator: "\n")
            let more = result.truncated ? "\nShowing \(result.transactions.count) of \(result.totalMatchCount) transactions." : ""
            return "You have \(result.totalMatchCount) excluded transaction\(plural)\(rangePhrase):\n\(lines)\(more)\nFinal total: \(formattedAmount(result.totalAmount))"
        }
    }

    private static func formattedAmount(_ amountString: String) -> String {
        guard let decimal = Decimal(string: amountString, locale: Locale(identifier: "en_US_POSIX")) else { return amountString }
        return CurrencyFormat.string(from: decimal)
    }

    // MARK: - GENERALIZED ORCHESTRATOR PHASE — multi-domain routing

    /// Domain keywords, checked in this ORDER (most specific/unambiguous first) — this is what
    /// keeps e.g. "what does Budget Exclusions do" (App Feature) from being misrouted ahead of
    /// "how many Budget Exclusions do I have" (Budget Exclusions itself). Not an exhaustive NLP
    /// classifier — a narrow, high-precision reliability layer per Phase E's own "high-confidence"
    /// framing; anything genuinely ambiguous is intentionally left for Apple's model to plan.
    static func routeGeneralized(
        _ text: String,
        now: Date,
        calendar: Calendar = .current,
        followUp: SpendAIFollowUpContext? = nil,
        weekStartsOnSunday: Bool = true,
        screenContext: AskSpendSmartScreenContext? = nil
    ) -> SpendAIQueryPlan? {
        let normalized = text.lowercased()

        // Doubting a transaction answer ("you're saying I had 59?") or narrowing it ("just Monday to
        // Friday") re-runs the SAME transaction query with the prior range, refined by any new
        // wording. It is never turned into a merchant or amount search.
        if let followUp, followUp.domain == .transactions,
           !matchesBudgetExclusionsDomain(normalized),
           isTransactionChallenge(normalized) || SpendAIDateRangeResolver.containsWeekdaySpan(normalized),
           // "Are you sure I saved $800?" names Savings — a different topic, which wins.
           (routeFresh(normalized, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday, screenContext: screenContext)?.domain ?? .transactions) == .transactions {
            let (range, label) = parseDateRange(normalized, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday, priorRange: followUp.dateRange)
            // A challenge ("are you sure?") re-asks the SAME question — same operation (count stays a
            // count), same filters — it never turns into a different one.
            return SpendAIQueryPlan(
                domain: .transactions,
                operation: followUp.operation ?? .all,
                dateRange: range ?? followUp.dateRange,
                dateRangeLabel: range != nil ? label : followUp.dateRangeLabel,
                accountFilter: followUp.accountFilter,
                merchantFilter: followUp.merchantFilter,
                categoryFilter: followUp.categoryFilter,
                pendingFilter: followUp.pendingFilter,
                direction: followUp.direction
            )
        }

        // PRECEDENCE: the CURRENT message is understood FIRST. If it names its own feature or financial
        // topic, that topic wins outright and nothing is inherited (so incompatible filters cannot
        // follow it). Only a message that is genuinely underspecified inherits the previous context.
        let fresh = routeFresh(normalized, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday, screenContext: screenContext)
        guard let followUp else { return fresh }
        return resolveAgainstContext(fresh: fresh, normalized: normalized, followUp: followUp, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday)
    }

    /// Routes a message on its OWN wording alone — no conversation context. This is the original
    /// ordered keyword chain, unchanged in order; it used to sit below the follow-up branches, which is
    /// why a new feature question ("where do I change my favorites") could be absorbed by them.
    private static func routeFresh(
        _ normalized: String,
        now: Date,
        calendar: Calendar,
        weekStartsOnSunday: Bool,
        screenContext: AskSpendSmartScreenContext?
    ) -> SpendAIQueryPlan? {
        // SPENDAI APP KNOWLEDGE PHASE — "where do I find X"/"how do I do X" (navigation) and "what
        // does X mean"/"what is X"/"explain X"/"why does X" (definition) are both checked here,
        // BEFORE every data-domain check below — exactly the same reasoning the pre-existing "what
        // does Budget Exclusions do" check already established (a feature-knowledge question about
        // a domain's NAME must never be misrouted to that domain's own DATA lookup). Deliberately
        // requires the question to START WITH a recognized trigger phrase (never a bare `contains`
        // anywhere in the sentence) — see `matchAppKnowledgeIntent`'s own header for why this is
        // what keeps "What is my checking balance?" (financial) from colliding with "What does
        // Current Balance mean?" (app knowledge), and "How much did I save?"/"How many transactions
        // did I have?" (financial "how much"/"how many") from ever being mistaken for "how do
        // I"/"how can I" (navigation).
        if let plan = matchAppKnowledge(normalized, screenContext: screenContext) {
            return plan
        }

        if matchesBudgetExclusionsDomain(normalized) {
            let matchedOperation = matchOperationKeyword(normalized)
            let (range, label) = parseDateRange(normalized, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday)
            return SpendAIQueryPlan(
                domain: .budgetExclusions,
                operation: generalizedOperation(from: matchedOperation ?? .both, domain: .budgetExclusions),
                dateRange: range,
                dateRangeLabel: label,
                operationWasExplicit: matchedOperation != nil
            )
        }

        if containsAny(normalized, ["what if", "hypothetical"]) || (normalized.contains("if i") && (normalized.contains("save") || normalized.contains("saved"))) {
            guard let amount = extractDollarAmount(normalized) else { return nil }
            return SpendAIQueryPlan(domain: .hypotheticalScenario, operation: .hypothetical, hypotheticalAmount: amount)
        }

        if normalized.contains("calculate transactions") || normalized.contains("the calculator") || containsAny(normalized, ["signed versus absolute", "signed vs absolute", "multi-account selection", "multi account selection"]) {
            return SpendAIQueryPlan(domain: .calculateTransactions, operation: .explanation)
        }

        if normalized.contains("auto calculate") || normalized.contains("autocalculate") {
            return SpendAIQueryPlan(domain: .autoCalculate, operation: .status)
        }

        // "Monthly Plan"-flavored phrasing is checked BEFORE the generic Bills keyword, so "how
        // much can I spend this month after bills and savings" (a Monthly Plan question that
        // happens to mention "bills") isn't misrouted to the Bills domain.
        // PER-ACCOUNT MONTHLY PLAN PHASE — a named account ("Checking"/"Savings"/etc.) is a SCOPE
        // on the Monthly Plan/Bills question, never a domain change (same domain-vs-scope
        // precedent the transaction-query phase established) — `SpendAIDataRegistry` resolves it
        // against the user's real Manual Accounts and asks for clarification if it's still
        // ambiguous, rather than the router guessing.
        // The generic month phrasings below ("left this month", "monthly income"…) are Monthly Plan questions
        // ONLY when the question is not explicitly about bills: "what bills do I still have left this month?"
        // is a Bills question, and the word "bill" decides it. The original, bill-aware phrases (e.g. "after
        // bills") are unaffected.
        let genericMonthlyPlanPhrases = ["monthly spending", "monthly income", "my income", "left this month", "remaining this month"]
        if containsAny(normalized, ["monthly plan", "flexible spending", "after bills", "monthly remaining", "what can i spend this month", "left to spend"])
            || (!normalized.contains("bill") && containsAny(normalized, genericMonthlyPlanPhrases)) {
            return SpendAIQueryPlan(domain: .monthlyPlan, operation: .summary, accountFilter: extractAccountName(normalized))
        }

        if containsAny(normalized, ["bill", "pay bills"]) {
            return SpendAIQueryPlan(domain: .bills, operation: .status, accountFilter: extractAccountName(normalized))
        }

        // "What's the balance of my House Savings account?" asks about an ACCOUNT, not the savings
        // totals — checked before the savings wording below, which would otherwise take it.
        if normalized.contains("balance"), !normalized.contains("transaction") {
            if containsAny(normalized, ["register", "manual"]) {
                return SpendAIQueryPlan(domain: .manualAccounts, operation: .status, accountFilter: extractAccountName(normalized))
            }
            return SpendAIQueryPlan(domain: .connectedAccounts, operation: .status, accountFilter: extractAccountName(normalized))
        }

        if containsAny(normalized, ["saving", "saved", "save more", "remaining to save", "need to save", "to save"]) {
            let (range, label) = parseDateRange(normalized, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday)
            return SpendAIQueryPlan(domain: .savings, operation: .status, dateRange: range, dateRangeLabel: label)
        }

        if normalized.contains("quick stat") || containsAny(normalized, ["planned versus actual", "planned vs actual", "planned and actual", "spending summary"]) {
            return SpendAIQueryPlan(domain: .quickStats, operation: .summary)
        }

        // "spend on" is as common as "spent on" ("how much did I spend on groceries?"), and used to fall
        // through to an UNFILTERED all-time transaction total. A date word after "on" ("what did I spend
        // on Monday") is a period, not a category.
        if let category = extractAfterAny(normalized, phrases: ["spent on", "spend on", "spending on"]),
           extractAccountName(category) == nil,
           !looksLikeDatePhrase(category, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday) {
            let (range, label) = parseDateRange(normalized, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday)
            return SpendAIQueryPlan(domain: .categories, operation: .summary, dateRange: range, dateRangeLabel: label, categoryFilter: category)
        }
        if normalized.contains("categor") {
            let (range, label) = parseDateRange(normalized, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday)
            return SpendAIQueryPlan(domain: .categories, operation: .summary, dateRange: range, dateRangeLabel: label)
        }

        if containsAny(normalized, [
            "this week", "weekly budget", "spent this week", "remaining this week", "over budget",
            "weekly limit", "weekly spending", "over my limit", "under my limit", "am i over", "weekly remaining",
        ]), followUpFreeWeeklyAsk(normalized) {
            return SpendAIQueryPlan(domain: .weekly, operation: .status)
        }

        if let merchant = extractAfterAny(normalized, phrases: ["spent at", "spend at", "spending at"]) {
            let (range, label) = parseDateRange(normalized, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday)
            return SpendAIQueryPlan(domain: .transactions, operation: .search, dateRange: range, dateRangeLabel: label, merchantFilter: merchant)
        }

        // DOMAIN VS SCOPE — "connected accounts"/"Wells Fargo"/"my checking account" name WHERE to
        // look, not WHAT the user is asking for. A question that is clearly about transactions (the
        // word "transaction" itself, "purchase"/"charge"/"deposit"/"spend"/"bought"/"activity", an
        // explicit date or date range, or an exact dollar amount) is the transactions domain even
        // when it also names an account/institution — the named account becomes `accountFilter`,
        // never the domain. Checked here, AFTER every more specific domain above (Monthly Plan,
        // Bills, Savings, Quick Stats, Categories, Weekly all still win on their own wording, since
        // several of them also use "spend"/"spent") but BEFORE the register/balance checks below —
        // this is what fixes the real physical-device failure: "show me all transactions on my
        // connected accounts..." used to be caught by the "connected account" balance keyword before
        // ever reaching a transaction check at all. Every `.transactions` plan is ALREADY
        // connected-accounts-only at the registry layer (`SpendAIDataRegistry.execute`'s own
        // `connectedAccountsOnly: true`), so "connected accounts" needs no separate scope field on
        // the plan — it is simply redundant, correct scope information once the domain is right.
        if let plan = transactionDomainPlan(normalized, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday) {
            return plan
        }

        if containsAny(normalized, ["register", "manual account", "manual checking", "check number"]) {
            return SpendAIQueryPlan(domain: .manualAccounts, operation: .status, accountFilter: extractAccountName(normalized))
        }

        if normalized.contains("balance") || containsAny(normalized, ["connected account", "last updated", "connection status"]) {
            return SpendAIQueryPlan(domain: .connectedAccounts, operation: .status, accountFilter: extractAccountName(normalized))
        }

        return nil
    }

    // MARK: - Conversation context (applied only AFTER the current message has been routed on its own)

    /// A message that depends on the previous one: pronouns and referring phrases. Explicit topic
    /// detection (`routeFresh`) is the primary safeguard; this only decides whether a message that
    /// shares its topic with the previous question may borrow the rest of that question.
    static func isContextDependent(_ text: String) -> Bool {
        let core = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "?.! "))
        guard !core.isEmpty else { return false }
        let padded = " " + core + " "
        let phrases = [
            " those ", " them ", " they ", " what about ", " how about ", " the same ", " which one ", " which was ",
            " are you sure ", " recheck ", " re-check ", " check again ", " double check ", " double-check ",
            " that amount ", " that total ", " this amount ", " that one ", " the previous ", " you're saying ",
            " you are saying ", " is that right ", " is that correct ",
        ]
        if phrases.contains(where: { padded.contains($0) }) { return true }
        // "What does it do?" / "Is it free?" — a short message with "it" points at the last subject. (Only
        // reached when the message named no topic of its own, or shares the previous one.)
        let words = core.split(separator: " ")
        if words.count <= 6, words.contains("it") { return true }
        let last = words.last.map(String.init) ?? ""
        return ["it", "one", "ones", "them", "those", "there", "that"].contains(last)
    }

    private static func resolveAgainstContext(
        fresh: SpendAIQueryPlan?,
        normalized: String,
        followUp: SpendAIFollowUpContext,
        now: Date,
        calendar: Calendar,
        weekStartsOnSunday: Bool
    ) -> SpendAIQueryPlan? {
        let contextual = isContextDependent(normalized)

        if let fresh {
            // The message named its own topic. A different domain is a NEW conversation topic: return the
            // plan exactly as parsed (no inherited topic, merchant, category, account or period). Only a
            // context-dependent message about the SAME domain ("what did those transactions total?")
            // fills the gaps it left from the previous question.
            guard contextual, fresh.domain == followUp.domain else { return fresh }
            return fillingGaps(of: fresh, from: followUp)
        }

        // Nothing explicit in this message — inherit only if it genuinely is underspecified.
        let isBarePeriod = normalized.split(separator: " ").count <= 4
        if normalized.hasPrefix("what about ") || normalized.hasPrefix("how about ") || isBarePeriod,
           [.transactions, .categories, .budgetExclusions, .savings].contains(followUp.domain) {
            let (range, label) = parseDateRange(normalized, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday, priorRange: followUp.dateRange)
            if let range {
                return SpendAIQueryPlan(
                    domain: followUp.domain, operation: followUp.operation ?? .both, dateRange: range, dateRangeLabel: label,
                    accountFilter: followUp.accountFilter, merchantFilter: followUp.merchantFilter, categoryFilter: followUp.categoryFilter,
                    pendingFilter: followUp.pendingFilter, direction: followUp.direction
                )
            }
        }

        // "How do I add one?" right after a "Where do I add categories?" answer stays on that feature.
        if followUp.domain == .appFeatureInformation,
           let topic = followUp.featureTopic, topic != SpendAIAppKnowledgeCatalog.ambiguousThisSentinel,
           let intent = pronounAppKnowledgeFollowUpIntent(normalized) {
            return SpendAIQueryPlan(domain: .appFeatureInformation, operation: .explanation, featureTopic: topic, appKnowledgeIntent: intent)
        }

        // A topic-free message that names an account ("which were on wells fargo", or a bare "Everyday
        // Checking" answering "which account?") narrows the previous question — but only for domains
        // that actually honor an account filter.
        let accountScoped: Set<SpendAIDomain> = [.transactions, .connectedAccounts, .manualAccounts, .monthlyPlan, .bills]
        let accountReply: String? = {
            guard accountScoped.contains(followUp.domain) else { return nil }
            if [.monthlyPlan, .bills].contains(followUp.domain) { return extractAccountName(normalized) ?? shortReply(normalized) }
            return extractAccountName(normalized)
        }()
        let hasOperationWord = matchOperationKeyword(normalized) != nil || extractExtremum(normalized) != nil
        guard contextual || hasOperationWord || accountReply != nil else { return nil }

        // The CURRENT message's operation wins; the previous one is not kept.
        let operation = extractExtremum(normalized) ?? generalizedOperation(from: parseOperation(normalized), domain: followUp.domain)
        return SpendAIQueryPlan(
            domain: followUp.domain,
            operation: operation,
            dateRange: followUp.dateRange,
            dateRangeLabel: followUp.dateRangeLabel,
            accountFilter: accountReply ?? followUp.accountFilter,
            merchantFilter: followUp.merchantFilter,
            categoryFilter: followUp.categoryFilter,
            pendingFilter: followUp.pendingFilter,
            direction: followUp.direction,
            featureTopic: followUp.featureTopic,
            appKnowledgeIntent: followUp.appKnowledgeIntent
        )
    }

    /// Fills ONLY what the message left unspecified; anything it did specify is kept as parsed.
    private static func fillingGaps(of plan: SpendAIQueryPlan, from followUp: SpendAIFollowUpContext) -> SpendAIQueryPlan {
        var merged = plan
        if merged.dateRange == nil {
            merged.dateRange = followUp.dateRange
            merged.dateRangeLabel = followUp.dateRangeLabel
        }
        if merged.accountFilter == nil { merged.accountFilter = followUp.accountFilter }
        if merged.merchantFilter == nil { merged.merchantFilter = followUp.merchantFilter }
        if merged.categoryFilter == nil { merged.categoryFilter = followUp.categoryFilter }
        if merged.pendingFilter == .all { merged.pendingFilter = followUp.pendingFilter }
        if merged.direction == .any { merged.direction = followUp.direction }
        if merged.featureTopic == nil { merged.featureTopic = followUp.featureTopic }
        return merged
    }

    /// Domain-defining transaction wording ("transaction", "purchase", "charge", "deposit",
    /// "spend"/"spent", "bought"/"buy", "activity", "find my"/"merchant"), an explicit calendar date
    /// or range, or an exact dollar amount — any of these means the user wants a transaction lookup,
    /// regardless of what account/institution/scope phrase ALSO appears in the same sentence. Any
    /// named institution ("Wells Fargo", "Amex", "checking") becomes `accountFilter`; a bare
    /// "connected account(s)" phrase names no specific institution and needs no filter at all, since
    /// `.transactions` is already connected-accounts-only.
    private static let transactionIntentWords = [
        "transaction", "purchase", "charge", "merchant", "find my", "activity",
        "spend", "spent", "bought", "buy", "deposit", "pending", "posted"
    ]

    private static func transactionDomainPlan(_ normalized: String, now: Date, calendar: Calendar, weekStartsOnSunday: Bool) -> SpendAIQueryPlan? {
        let explicitDateRange = parseExplicitDate(normalized, now: now, calendar: calendar)
        let exactAmount = extractTransactionAmount(normalized)
        guard containsAny(normalized, transactionIntentWords) || explicitDateRange != nil || exactAmount != nil else { return nil }
        let (fallbackRange, fallbackLabel) = parseDateRange(normalized, now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday)
        let range = explicitDateRange ?? fallbackRange
        let label = explicitDateRange != nil ? "that date" : fallbackLabel
        let wantsDeposits = normalized.contains("deposit") && !containsAny(normalized, ["spend", "spent"])
        let pending: SpendAIQueryPlan.PendingFilterSpec = normalized.contains("pending") ? .pendingOnly : (normalized.contains("posted") ? .postedOnly : .all)
        return SpendAIQueryPlan(
            domain: .transactions,
            operation: extractExtremum(normalized) ?? generalizedOperation(from: matchOperationKeyword(normalized) ?? .list, domain: .transactions),
            dateRange: range,
            dateRangeLabel: label,
            accountFilter: extractAccountName(normalized),
            exactAmount: exactAmount,
            pendingFilter: pending,
            direction: wantsDeposits ? .depositsOnly : .any
        )
    }

    // MARK: - Several asks in one question

    /// A question that asks for more than one thing ("how many excluded transactions do I have, and
    /// what are my bills?") is split into its parts and each part routed on its own. Returns `nil`
    /// unless there are at least two parts AND every part routes to a plan by itself, so a question
    /// that only looks like two asks (one clause with no subject of its own) is left to the ordinary
    /// single-plan path rather than guessed at.
    static func routeMultiple(_ text: String, now: Date, calendar: Calendar = .current, weekStartsOnSunday: Bool = true) -> [SpendAIQueryPlan]? {
        // One transaction question that already asks for count, itemized rows and a total is a
        // single compound plan, never several separate asks.
        if let whole = routeGeneralized(text, now: now, calendar: calendar, followUp: nil, weekStartsOnSunday: weekStartsOnSunday),
           whole.domain == .transactions,
           whole.operation == .all || SpendAIDateRangeResolver.hasExplicitDateRange(text.lowercased(), now: now, calendar: calendar) {
            return nil
        }
        let parts = splitIntoAsks(text)
        guard parts.count >= 2 else { return nil }
        var plans: [SpendAIQueryPlan] = []
        for part in parts {
            guard let plan = routeGeneralized(part, now: now, calendar: calendar, followUp: nil, weekStartsOnSunday: weekStartsOnSunday),
                  SpendAIQueryPlanValidator.validate(plan)
            else { return nil }
            plans.append(plan)
        }
        return plans
    }

    static func splitIntoAsks(_ text: String) -> [String] {
        var working = text
        for separator in ["?", ";", " and then ", " then ", " and also ", " also ", " as well as ", ", and ", " and "] {
            working = working.replacingOccurrences(of: separator, with: "|", options: .caseInsensitive)
        }
        return working
            .split(separator: "|")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }


    /// Maps the Budget-Exclusions-era `Operation` enum onto the generalized `SpendAIOperation` —
    /// kept as a small translation rather than unifying the two enums, so the original 55 tests
    /// exercising `Operation`/`routeBudgetExclusions` never need to change.
    private static func generalizedOperation(from operation: Operation, domain: SpendAIDomain) -> SpendAIOperation {
        switch operation {
        case .count: return .count
        case .amount: return .total
        case .both: return .both
        case .list: return .list
        case .all: return .all
        }
    }

    /// SPENDAI APP KNOWLEDGE PHASE — ordered, longest-first trigger prefixes for the two supported
    /// intents. Checked with `hasPrefix`, never a bare `contains`, so "How MUCH did I save" and "How
    /// MANY transactions" (financial "how much"/"how many" questions) never match "how do I"/"how
    /// can I" — this single structural choice is what makes Part 10's domain-precedence examples
    /// work correctly without any special-casing per example.
    private static let navigationTriggerPrefixes = [
        "where do i find ", "where can i find ", "where do i ", "where can i ", "where is ", "where are ",
        "how do i ", "how can i ",
    ]
    private static let definitionTriggerPrefixes = [
        "what does ", "what is ", "what's ", "explain ", "why does ", "why is ",
    ]

    /// "Who built SpendSmart?"/"Who made this app?" — a fixed, narrow prefix set that always
    /// resolves straight to the "About" entry (developer credit). Deliberately NOT implemented as a
    /// generic "spendsmart"/"this app" catalog alias: a bare "spendsmart" alias matched via
    /// substring-contains would wrongly fire on any unrelated topic string that happens to mention
    /// the app's own name (e.g. the existing "something SpendSmart has never heard of" honest-miss
    /// fixture) — this hardcoded mapping avoids that collision entirely.
    private static let whoBuiltTriggerPrefixes = [
        "who built ", "who made ", "who created ", "who developed ", "who is behind ",
    ]

    /// The screen-context → catalog-entry-id map for a bare "what does THIS mean" — the ONLY use
    /// `screenContext` is put to in this router (Part 9's own "no invasive global screen tracking"
    /// boundary: this reuses the SAME `AskSpendSmartScreenContext` every screen already threads
    /// through for the model's instructions hint, never a new tracking mechanism).
    /// Returns plain natural-language text (never a raw catalog id) — the registry always resolves
    /// `featureTopic` through the SAME `SpendAIAppKnowledgeCatalog.lookup` text-matching path every
    /// other topic goes through, so this must match that entry's own `displayName`/alias exactly.
    private static func catalogTopicText(for screenContext: AskSpendSmartScreenContext) -> String {
        switch screenContext {
        case .dashboard: return "Dashboard"
        case .weekly: return "Weekly"
        case .activity: return "Activity"
        case .manualAccounts: return "Manual Accounts"
        case .monthlyPlan: return "Monthly Plan"
        case .settings: return "Account Settings"
        }
    }

    /// Strips one recognized trailing token ("mean"/"do"/"used for") if the remainder actually ends
    /// with it, then trims trailing punctuation/whitespace — e.g. "auto calculate do" → "auto
    /// calculate", "current balance mean" → "current balance". A remainder that doesn't end with any
    /// of these (e.g. "signed mean in calculate transactions") is left as-is; the catalog's own
    /// substring matching still finds the real topic inside it.
    private static func stripKnownTrailingWords(_ remainder: String) -> String {
        var result = remainder.trimmingCharacters(in: CharacterSet(charactersIn: "?.")).trimmingCharacters(in: .whitespaces)
        for suffix in [" mean", " do", " used for"] where result.hasSuffix(suffix) {
            result = String(result.dropLast(suffix.count))
            break
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// Rejects the match if `remainder` contains the standalone word "my" — the one rule that keeps
    /// "What is my checking balance?" (a financial-data question about the user's OWN account) from
    /// being mistaken for "What does Current Balance mean?" (an app-knowledge question about the
    /// term). Only applied to DEFINITION-intent questions: "my" is completely normal and expected in
    /// a legitimate navigation question ("Where do I add a category for my manual account?" —
    /// Part 20's own required test 1), so navigation-intent matching never applies this rule.
    private static func containsPossessiveMy(_ remainder: String) -> Bool {
        remainder.split(separator: " ").contains("my")
    }

    /// SPENDAI APP KNOWLEDGE PHASE — the one place a natural-language question becomes an
    /// `.appFeatureInformation` plan. Returns `nil` (never routes here) whenever: no trigger prefix
    /// matches at all, a definition-intent remainder contains a possessive "my", or the extracted
    /// topic matches nothing in `SpendAIAppKnowledgeCatalog` — in every one of those cases the rest
    /// of `routeGeneralized`'s existing domain chain (or, failing that, Apple's own on-device
    /// planner) still gets a chance, exactly Part 11's "not a naive catch-all" requirement.
    private static func matchAppKnowledge(_ normalized: String, screenContext: AskSpendSmartScreenContext?) -> SpendAIQueryPlan? {
        if whoBuiltTriggerPrefixes.contains(where: { normalized.hasPrefix($0) }) {
            return SpendAIQueryPlan(domain: .appFeatureInformation, operation: .explanation, featureTopic: "About", appKnowledgeIntent: .definition)
        }

        let intent: SpendAIAppKnowledgeIntent
        var remainder: String?
        if let prefix = navigationTriggerPrefixes.first(where: { normalized.hasPrefix($0) }) {
            intent = .navigation
            remainder = String(normalized.dropFirst(prefix.count))
        } else if let prefix = definitionTriggerPrefixes.first(where: { normalized.hasPrefix($0) }) {
            intent = .definition
            remainder = String(normalized.dropFirst(prefix.count))
        } else {
            return nil
        }
        guard let rawRemainder = remainder else { return nil }
        let topic = stripKnownTrailingWords(rawRemainder)
        guard !topic.isEmpty else { return nil }

        // "What does THIS mean?" / "What's this?" — resolves against the screen SpendAI was opened
        // from if one is known; otherwise this is an honest ambiguity, never a guess.
        if topic == "this" || topic == "that" {
            guard intent == .definition else { return nil }
            guard let screenContext else {
                return SpendAIQueryPlan(domain: .appFeatureInformation, operation: .explanation, featureTopic: SpendAIAppKnowledgeCatalog.ambiguousThisSentinel, appKnowledgeIntent: .definition)
            }
            return SpendAIQueryPlan(domain: .appFeatureInformation, operation: .explanation, featureTopic: catalogTopicText(for: screenContext), appKnowledgeIntent: .definition)
        }

        if intent == .definition, containsPossessiveMy(topic) { return nil }
        // "What is the TOTAL of excluded transactions?" asks for a number about a subject; it is not a
        // request to define one. (Subject vs. intent.)
        if intent == .definition, startsWithQuantityWord(topic) { return nil }

        switch SpendAIAppKnowledgeCatalog.lookup(topic, includeDebugOnly: false) {
        case .notFound:
            // A question about WHERE something is ("where is the flux capacitor?") must never reach
            // Apple's free chat, which could invent a screen that doesn't exist. The registry answers
            // an unknown topic with the catalog's own "I can't find that feature" message instead.
            // ("how do I ..." stays open, since that is often a general money question, not the app.)
            if intent == .navigation, normalized.hasPrefix("where "), !topic.isEmpty,
               !["it", "one", "ones", "that", "this", "them", "those", "there"].contains(topic),
               !containsAny(topic, ["my money", "my spending", "my savings", "my balance"]) {
                return SpendAIQueryPlan(domain: .appFeatureInformation, operation: .explanation, featureTopic: topic, appKnowledgeIntent: .navigation)
            }
            return nil
        case .found(let entry) where entry.id == "calculate-transactions":
            // PRE-EXISTING BEHAVIOR PRESERVED — the generic "what does Calculate Transactions do"/
            // "the calculator" phrasing is still owned by the `.calculateTransactions` DOMAIN check
            // later in this same function (its own explanation string already includes a "Settings
            // ▸ Tools" breadcrumb), exactly as it was before this phase. Only the narrower Signed/
            // Absolute definitions above are new `.appFeatureInformation` entries — this bare
            // "Calculate Transactions" match defers, never duplicates.
            return nil
        case .found, .ambiguous:
            return SpendAIQueryPlan(domain: .appFeatureInformation, operation: .explanation, featureTopic: topic, appKnowledgeIntent: intent)
        }
    }

    private static let quantityLeads = [
        "the total", "total of", "the amount", "the sum", "the number", "number of", "the count",
        "the balance", "the largest", "the biggest", "the most",
    ]

    private static func startsWithQuantityWord(_ topic: String) -> Bool {
        quantityLeads.contains { topic.hasPrefix($0) }
    }

    /// "how do I add one" / "where is it" / "what does it do" — a question about the thing JUST discussed.
    private static func pronounAppKnowledgeFollowUpIntent(_ normalized: String) -> SpendAIAppKnowledgeIntent? {
        let text = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "?.! "))
        let pronouns: Set<String> = ["one", "it", "that", "this", "them", "there"]
        let last = text.split(separator: " ").last.map(String.init) ?? ""
        for prefix in ["how do i ", "how can i ", "where do i ", "where can i ", "where is ", "where are "] where text.hasPrefix(prefix) {
            return pronouns.contains(last) ? .navigation : nil
        }
        for prefix in ["what does ", "what is ", "what's ", "explain "] where text.hasPrefix(prefix) {
            // "what does it do", "what is it", "what does that mean" — a pronoun, not a new subject.
            let words = Set(text.split(separator: " ").map(String.init))
            return words.isDisjoint(with: ["it", "that", "this"]) ? nil : .definition
        }
        return nil
    }

    /// "Which one was largest?" / "the smallest purchase" — a pick over every match.
    private static func extractExtremum(_ normalized: String) -> SpendAIOperation? {
        if containsAny(normalized, ["largest", "biggest", "highest", "most expensive", "greatest"]) { return .largest }
        if containsAny(normalized, ["smallest", "lowest", "cheapest", "least expensive"]) { return .smallest }
        return nil
    }

    /// A very short reply with no question words ("Everyday Checking"), used to answer a "which one?" ask.
    private static func shortReply(_ normalized: String) -> String? {
        let text = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "?.! "))
        let words = text.split(separator: " ")
        guard !words.isEmpty, words.count <= 4, !containsAny(text, ["how", "what", "which", "total", "much", "many"]) else { return nil }
        return text
    }

    private static func looksLikeDatePhrase(_ phrase: String, now: Date, calendar: Calendar, weekStartsOnSunday: Bool) -> Bool {
        SpendAIDateRangeResolver.resolve(phrase.lowercased(), now: now, calendar: calendar, weekStartsOnSunday: weekStartsOnSunday, priorRange: nil).0 != nil
    }

    private static func extractAfterAny(_ normalized: String, phrases: [String]) -> String? {
        for phrase in phrases where normalized.contains(phrase) {
            if let found = extractAfter(normalized, phrase: phrase) { return found }
        }
        return nil
    }

    /// The weekly branch is for questions ABOUT the week's budget, not "show me transactions this week".
    private static func followUpFreeWeeklyAsk(_ normalized: String) -> Bool {
        !containsAny(normalized, ["transaction", "purchase", "charge", "deposit"])
    }

    private static func extractAccountName(_ normalized: String) -> String? {
        let knownNames = ["american express", "amex", "chase", "wells fargo", "checking", "savings"]
        return knownNames.first { normalized.contains($0) }
    }

    private static func extractAfter(_ normalized: String, phrase: String) -> String? {
        guard let range = normalized.range(of: phrase) else { return nil }
        let after = normalized[range.upperBound...].trimmingCharacters(in: .whitespaces)
        let stopWords = [" this", " last", " during", " in", " on", " since", " for", "?", "."]
        var word = after
        for stopWord in stopWords {
            if let stopRange = word.range(of: stopWord) {
                word = String(word[..<stopRange.lowerBound])
            }
        }
        let trimmed = word.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Wording that questions or double-checks the previous answer rather than asking something new.
    private static func isTransactionChallenge(_ normalized: String) -> Bool {
        containsAny(normalized, [
            "you're saying", "you are saying", "youre saying", "you said", "are you sure", "is that right",
            "is that correct", "that many", "really", "double check", "double-check", "verify",
            "doesn't seem right", "does not seem right", "that can't be", "you're telling me"
        ])
    }

    /// A dollar amount for a transaction search. A bare count like the 59 in "59 transactions" is
    /// NOT an amount: it needs a "$", cents, or the word dollars.
    private static func extractTransactionAmount(_ normalized: String) -> Decimal? {
        let patterns = [
            #"\$\s?([0-9][0-9,]*(?:\.[0-9]{1,2})?)"#,
            #"\b([0-9]+\.[0-9]{2})\b"#,
            #"\b([0-9][0-9,]*(?:\.[0-9]{1,2})?)\s*(?:dollars|bucks)\b"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
                  let numberRange = Range(match.range(at: 1), in: normalized) else { continue }
            let cleaned = normalized[numberRange].replacingOccurrences(of: ",", with: "")
            if let value = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")) { return value }
        }
        return nil
    }

    /// Extracts the first dollar figure mentioned, e.g. "$34.75" or "1,000" → `1000`. Used for
    /// both an exact-transaction-amount filter and a hypothetical-scenario amount.
    private static func extractDollarAmount(_ normalized: String) -> Decimal? {
        guard let regex = try? NSRegularExpression(pattern: #"\$?([0-9]{1,3}(?:,[0-9]{3})*(?:\.[0-9]{1,2})?)"#) else { return nil }
        let range = NSRange(normalized.startIndex..., in: normalized)
        guard let match = regex.firstMatch(in: normalized, range: range),
              let numberRange = Range(match.range(at: 1), in: normalized) else { return nil }
        let cleaned = normalized[numberRange].replacingOccurrences(of: ",", with: "")
        return Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Explicit "August 23"-style single-day dates (Phase K's own required "explicit month/day"
    /// support). Resolves against `now`'s year — this router has no year context beyond that.
    private static func parseExplicitDate(_ normalized: String, now: Date, calendar: Calendar) -> DateInterval? {
        if let range = SpendAIDateRangeResolver.explicitDateRange(normalized, now: now, calendar: calendar) { return range }
        let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
        for (index, month) in monthNames.enumerated() {
            guard let monthRange = normalized.range(of: month) else { continue }
            let afterMonth = String(normalized[monthRange.upperBound...])
            // The day must immediately follow the month and stand alone: "october 5" is a day, but
            // "october 2026" is a month and year (its "20" is not a day), and a number later in the
            // sentence is not the day either.
            guard let dayRegex = try? NSRegularExpression(pattern: #"^\.?\s*(\d{1,2})(?:st|nd|rd|th)?(?!\d)"#),
                  let dayMatch = dayRegex.firstMatch(in: afterMonth, range: NSRange(afterMonth.startIndex..., in: afterMonth)),
                  let dayRange = Range(dayMatch.range(at: 1), in: afterMonth),
                  let day = Int(afterMonth[dayRange]) else { continue }
            var components = calendar.dateComponents([.year], from: now)
            components.month = index + 1
            components.day = day
            guard let date = calendar.date(from: components) else { continue }
            return DateRangeHelper.dayRangeContaining(date, calendar: calendar)
        }
        return nil
    }
}
#endif
