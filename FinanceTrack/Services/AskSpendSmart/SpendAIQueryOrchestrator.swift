#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// GENERALIZED ORCHESTRATOR PHASE — the injectable seam between "how a plan gets produced"/"how a
/// verified result gets worded" and the orchestration logic itself, so
/// `SpendAIQueryOrchestrator.handle(...)` is testable with zero `FoundationModels` dependency and
/// without ever invoking the real on-device model. Production conformers
/// (`AppleFoundationModelQueryPlanner`/`AppleFoundationModelWordingService`) live in
/// `AskSpendSmartToolProvider.swift` (`@available(iOS 26.0, *)`); tests use fakes conforming to
/// these same two protocols.
protocol SpendAIQueryPlanning: Sendable {
    /// Returns `nil` when the question is confidently NOT about the user's own SpendSmart data
    /// (a greeting, small talk, something with no matching domain at all) — safe to answer
    /// directly and ungrounded in that case. A genuine PLANNING FAILURE (context size, guardrail,
    /// etc.) must throw, never silently return `nil` — `nil` and "failed to plan" are not the same
    /// thing, and conflating them would let a real factual question slip through ungrounded.
    func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan?
}

protocol SpendAIWordingGenerating: Sendable {
    /// Turns an already-verified `SpendAIQueryResult` into a natural conversational reply. Must
    /// never be given raw source data (transactions/accounts) — only the already-computed,
    /// already-Sendable result, per Phase I's own "do not send the complete database" requirement.
    func word(question: String, result: SpendAIQueryResult) async throws -> String
    /// For the genuinely non-factual case (`makePlan` returned `nil`) — an ordinary conversational
    /// reply with no grounding data, since there is nothing about SpendSmart's own data to verify.
    func plainReply(to question: String) async throws -> String
}

/// PHASE H's own central guarantee, expressed as one function: a factual SpendSmart-data question
/// NEVER reaches an ungrounded `session.respond(originalQuestion)` — it either resolves to a
/// `SpendAIQueryPlan` (via the local router FIRST, then Apple's model) and executes through
/// `SpendAIDataRegistry` before any wording happens, or it is confidently classified as non-factual
/// by the planner and answered directly. There is no third path.
enum SpendAIQueryOrchestrator {
    struct Outcome: Sendable, Equatable {
        let answer: String
        let followUp: SpendAIFollowUpContext?
    }

    static func handle(
        question: String,
        context: AskSpendSmartToolContext,
        now: Date,
        followUp: SpendAIFollowUpContext?,
        planner: any SpendAIQueryPlanning,
        wording: any SpendAIWordingGenerating,
        sharedAggregates: (any SpendAISharedAggregateProviding)? = nil
    ) async throws -> Outcome {
        // SHARED HOUSEHOLD TOTALS — only the aggregates already shared with this user, via the
        // existing authorized read path. Never the Primary's records.
        if SpendAISharedQuestion.isSharedSavingsQuestion(TransactionQueryEngine.normalize(question)) {
            let loaded = await sharedAggregates?.load()
            return Outcome(answer: SpendAISharedQuestion.format(loaded), followUp: followUp)
        }

        // RECORD QUESTIONS FIRST — a check, a payee, a register lookup or a bill classification is
        // interpreted from the user's OWN data (never a keyword list) before the older keyword chain
        // can mistake it for a balance question. It only claims a question on a strong signal; a
        // period it cannot resolve is asked about, never silently widened to all time.
        switch SpendAIRecordQueryParser.parse(
            question: question, entities: context.recordEntities(), followUp: followUp, now: now,
            weekStartsOnSunday: context.weekStartsOnSundayPreference
        ) {
        case .plan(let plan):
            return execute(plan, context: context)
        case .clarify(let message):
            return Outcome(answer: message, followUp: followUp)
        case .notARecordQuestion:
            break
        }

        // 0. A question with several distinct asks is answered part by part, each through the same
        // deterministic path, and the answers are put together in the order asked.
        if let plans = AskSpendSmartFallbackRouter.routeMultiple(question, now: now, weekStartsOnSunday: context.weekStartsOnSundayPreference), plans.count >= 2 {
            let outcomes = plans.map { execute($0, context: context) }
            return Outcome(
                answer: outcomes.map(\.answer).joined(separator: "\n\n"),
                followUp: outcomes.last?.followUp
            )
        }

        // 1. High-confidence local classification FIRST (Phase D's own preferred order) — fast,
        // free, and doesn't depend on the model's own tool-selection/planning judgment at all.
        if let plan = AskSpendSmartFallbackRouter.routeGeneralized(question, now: now, followUp: followUp, weekStartsOnSunday: context.weekStartsOnSundayPreference, screenContext: context.screenContext) {
            return execute(plan, context: context)
        }

        // 2. Otherwise, ask Apple's on-device model to produce a validated typed plan.
        guard let plan = try await planner.makePlan(for: question, now: now, followUp: followUp) else {
            // Confidently non-factual — safe to answer directly, ungrounded (Phase H's own
            // explicit carve-out: "general non-data conversation... only if it does not make
            // claims about current SpendSmart data"). This is the ONLY remaining use of `wording`
            // — see `execute(_:context:)`'s own header for why a VERIFIED result never reaches it.
            let reply = try await wording.plainReply(to: question)
            return Outcome(answer: reply, followUp: followUp)
        }
        return execute(
            deterministicallyDated(
                upgradingToRecords(reconcilingStaleTopic(plan, question: question, followUp: followUp), context: context),
                question: question, now: now, followUp: followUp, weekStartsOnSunday: context.weekStartsOnSundayPreference
            ),
            context: context
        )
    }

    /// A model plan that searches `.transactions` for a text the user's REGISTER also contains would
    /// otherwise only look at connected accounts and report "none". When the text matches a register
    /// payee, search everything through the shared engine instead.
    private static func upgradingToRecords(_ plan: SpendAIQueryPlan, context: AskSpendSmartToolContext) -> SpendAIQueryPlan {
        guard plan.domain == .transactions, let text = plan.merchantFilter?.trimmingCharacters(in: .whitespaces), !text.isEmpty,
              plan.accountFilter == nil || plan.accountFilter?.isEmpty == true,
              context.recordEntities().registerPayees.contains(where: { TransactionQueryEngine.textMatches([$0], needle: text) })
        else { return plan }
        var query = TransactionQuery()
        query.text = text
        query.dateRange = plan.dateRange
        query.categoryName = plan.categoryFilter
        query.exactAmount = plan.exactAmount
        switch plan.direction {
        case .any: break
        case .depositsOnly: query.direction = .moneyIn
        case .spendingOnly: query.direction = .moneyOut
        }
        let focus: SpendAIRecordRequest.Focus
        switch plan.operation {
        case .count: focus = .count
        case .total, .both: focus = .total
        case .largest: focus = .largest
        case .smallest: focus = .smallest
        case .list, .all, .search: focus = .list
        default: focus = .summary
        }
        let request = SpendAIRecordRequest(query: query, focus: focus, subject: text, rangeLabel: plan.dateRangeLabel)
        return SpendAIRecordQueryParser.plan(for: request)
    }

    /// Apple's planner is shown the previous topic as OPTIONAL context. If its plan simply repeats that
    /// topic for a question that does not refer back to it ("it", "one", "those"…), the plan inherited
    /// rather than interpreted — so the question itself is looked up instead, and the old topic is
    /// never re-answered.
    private static func reconcilingStaleTopic(_ plan: SpendAIQueryPlan, question: String, followUp: SpendAIFollowUpContext?) -> SpendAIQueryPlan {
        guard let followUp,
              plan.domain == .appFeatureInformation, followUp.domain == .appFeatureInformation,
              let prior = followUp.featureTopic, let proposed = plan.featureTopic,
              !AskSpendSmartFallbackRouter.isContextDependent(question),
              case .found(let priorEntry) = SpendAIAppKnowledgeCatalog.lookup(prior, includeDebugOnly: false),
              case .found(let proposedEntry) = SpendAIAppKnowledgeCatalog.lookup(proposed, includeDebugOnly: false),
              priorEntry.id == proposedEntry.id
        else { return plan }
        // Same feature as before. That is only legitimate if the question itself mentions it.
        if case .found(let own) = SpendAIAppKnowledgeCatalog.lookup(question, includeDebugOnly: false), own.id == priorEntry.id { return plan }
        var corrected = plan
        corrected.featureTopic = question
        return corrected
    }

    /// The model only classifies. Where the question's own wording resolves to a date range, that
    /// deterministic range replaces whatever dates the model wrote down for date-driven domains.
    private static func deterministicallyDated(
        _ plan: SpendAIQueryPlan,
        question: String,
        now: Date,
        followUp: SpendAIFollowUpContext?,
        weekStartsOnSunday: Bool
    ) -> SpendAIQueryPlan {
        guard plan.domain == .transactions || plan.domain == .categories || plan.domain == .records else { return plan }
        let (range, label) = SpendAIDateRangeResolver.resolve(
            question.lowercased(), now: now, calendar: .current, weekStartsOnSunday: weekStartsOnSunday, priorRange: followUp?.dateRange
        )
        guard let range else { return plan }
        var dated = plan
        dated.dateRange = range
        dated.dateRangeLabel = label
        if var record = dated.record {
            record.query.dateRange = range
            record.rangeLabel = label
            record.rangeWasAssumed = false
            dated.record = record
        }
        return dated
    }

    private static func execute(_ plan: SpendAIQueryPlan, context: AskSpendSmartToolContext) -> Outcome {
        guard SpendAIQueryPlanValidator.validate(plan) else {
            return Outcome(answer: "I can't quite tell what to look up for that yet — could you rephrase it?", followUp: nil)
        }

        // THE REGISTRY EXECUTES HERE — before any wording call, for every recognized domain,
        // unconditionally. This line is what Phase H's guarantee actually is, in code.
        let result = SpendAIDataRegistry.execute(plan, using: context)
        #if DEBUG
        // DEBUG-only diagnostic trace: which plan ran and how big the result was. Never compiled into
        // Release, and never prints amounts or payee names.
        if case .records(let answer) = result {
            let q = answer.request.query
            print("[SpendAI] records focus=\(answer.request.focus.rawValue) source=\(q.source.rawValue) classified=\(!q.billTimings.isEmpty) text=\(q.text != nil) check=\(q.checksOnly || q.checkNumber != nil) matches=\(answer.aggregate.count) range=\(answer.request.rangeLabel)")
        } else {
            print("[SpendAI] domain=\(plan.domain.rawValue) operation=\(plan.operation.rawValue) range=\(plan.dateRangeLabel)")
        }
        #endif
        let newFollowUp = SpendAIFollowUpContext(
            domain: plan.domain, dateRange: plan.dateRange, dateRangeLabel: plan.dateRangeLabel,
            operation: plan.operation, accountFilter: plan.accountFilter, merchantFilter: plan.merchantFilter,
            categoryFilter: plan.categoryFilter, pendingFilter: plan.pendingFilter, direction: plan.direction,
            featureTopic: plan.featureTopic, appKnowledgeIntent: plan.appKnowledgeIntent,
            record: plan.record
        )

        // FINANCIAL DATA CORRECTNESS PHASE — root-caused Scott's reported "You've spent $720.76
        // this week, which is within your $500.00 limit. You still have $1,220.76 left." bug to
        // EXACTLY this call: the deterministic result was correct (over budget by $220.76, per
        // `BudgetCalculator.remaining`/`status` — verified by direct audit, not assumed), but
        // Apple's wording pass, asked to rephrase "over budget by $220.76," independently
        // recomputed its own (wrong) arithmetic — $500.00 − (−$720.76) = $1,220.76, and inverted
        // the over/under status — despite an explicit "do not change or invent any number"
        // instruction. On-device guided/plain generation has no mechanism to GUARANTEE arithmetic
        // fidelity, so per this feature's own "AUTHORITATIVE SPENDAI RESPONSE" requirement, Option
        // A (the safest of the two offered): every verified `SpendAIQueryResult` is now answered
        // with `SpendAIResultFormatter`'s OWN deterministic sentence directly, unconditionally —
        // Apple's model is NEVER given the chance to alter a figure, a sign, or an over/under
        // status once the registry has produced a verified result. `wording` (still injected,
        // still exercised by tests) is now used ONLY for the genuinely non-factual `plainReply`
        // path in `handle(...)` above, where there is no verified figure to protect.
        return Outcome(answer: SpendAIResultFormatter.format(result), followUp: newFollowUp)
    }
}
#endif
