#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// GENERALIZED ORCHESTRATOR PHASE — the typed, validated shape EVERY factual SpendSmart-data
/// question is normalized into before any data lookup happens, whether it was produced by the
/// local deterministic router (`AskSpendSmartFallbackRouter`) or by Apple's on-device model
/// (`AppleFoundationModelQueryPlanner`, in `AskSpendSmartToolProvider.swift`). Deliberately plain
/// Foundation — no `FoundationModels` dependency — so it's directly unit-testable on every
/// deployment target this app supports, exactly like `AskSpendSmartToolContext` itself. The
/// `@Generable` mirror the model actually produces (`GeneratedQueryPlan`) lives in the
/// `@available(iOS 26.0, *)`-gated file and converts INTO this type — this type itself never
/// changes based on what SDK is installed.
enum SpendAIDomain: String, Sendable, Equatable, CaseIterable {
    case budgetExclusions
    case budgetSettings
    case weekly
    case monthlyPlan
    case transactions
    case connectedAccounts
    case manualAccounts
    case bills
    case savings
    case quickStats
    case categories
    case autoCalculate
    case calculateTransactions
    case appFeatureInformation
    case hypotheticalScenario
    /// Individual register / transaction entries (a check, a payee, a bill classification) —
    /// executed through the shared `TransactionQueryEngine`.
    case records
}

enum SpendAIOperation: String, Sendable, Equatable, CaseIterable {
    case count
    case total
    case both
    case list
    /// COMPOUND-REQUEST PHASE — a single question asking for more than one of count/total/list at
    /// once (currently only produced for `.budgetExclusions`, by
    /// `AskSpendSmartFallbackRouter.matchOperationKeyword`). Means "present all of them together,"
    /// never "pick one."
    case all
    case search
    case summary
    case status
    case compare
    case explanation
    case hypothetical
    /// "Which one was largest / smallest?" — answered over EVERY match, never the capped detail list.
    case largest
    case smallest
}

/// Which side of the money a transaction question is about. `.any` keeps today's behavior exactly.
enum SpendAIDirectionFilter: String, Sendable, Equatable {
    case any
    case depositsOnly
    case spendingOnly
}

/// The kind of thing being asked, independent of which module holds the answer. Derived from the
/// typed plan (never from free text), so subject ("categories") and intent ("where do I add
/// them" vs. "how much did I spend on them") stay separate.
enum SpendAIIntent: String, Sendable, Equatable, CaseIterable {
    case navigation, howTo, featureExplanation
    case financialCount, financialTotal, financialList, financialSummary
    case compare, search, status, hypothetical
}

/// A validated, structured request for exactly ONE deterministic data lookup. Never executed
/// directly by the model — only `SpendAIDataRegistry.execute(_:using:)` is allowed to turn a plan
/// into a real result (Phase F's own "the registry must be the only authoritative execution path"
/// requirement).
struct SpendAIQueryPlan: Sendable, Equatable {
    enum PendingFilterSpec: Sendable, Equatable {
        case all
        case pendingOnly
        case postedOnly
    }

    let domain: SpendAIDomain
    var operation: SpendAIOperation
    /// `nil` means "all time" — no date restriction. Half-open `[start, end)`, always resolved in
    /// the LOCAL calendar (see `AskSpendSmartFallbackRouter`'s own header on why UTC boundaries are
    /// never used here).
    var dateRange: DateInterval?
    /// A short, human-readable label for `dateRange` ("the past 14 days", "this month", "all
    /// time") — used by both the deterministic formatter and as grounding text for the model's
    /// final wording call, so the stated range in the sentence always matches what was ACTUALLY
    /// queried.
    var dateRangeLabel: String
    var accountFilter: String?
    var merchantFilter: String?
    var categoryFilter: String?
    var exactAmount: Decimal?
    var pendingFilter: PendingFilterSpec = .all
    var direction: SpendAIDirectionFilter = .any
    var resultLimit: Int = 50
    /// Only meaningful for `.hypotheticalScenario` — the hypothetical dollar amount being tested
    /// (a new monthly savings goal, in the one scenario this phase's registry wires up; see that
    /// domain's own case in `SpendAIDataRegistry` for the documented, honest scope limit).
    var hypotheticalAmount: Decimal?
    /// Only meaningful for `.appFeatureInformation` — the feature/topic name being asked about. A
    /// raw natural-language phrase, never a pre-resolved catalog id — `SpendAIDataRegistry` is the
    /// one place `SpendAIAppKnowledgeCatalog.lookup` is ever called, so router and registry can
    /// never disagree about what a topic resolves to.
    var featureTopic: String?
    /// SPENDAI APP KNOWLEDGE PHASE — only meaningful for `.appFeatureInformation`. Distinguishes a
    /// "where do I find X" question (answer with navigation path + instructions) from a "what does
    /// X mean" question (answer with the plain definition). Defaults to `.definition`, which is
    /// exactly the behavior every pre-existing `.appFeatureInformation` plan already had before this
    /// field existed (including every plan Apple's on-device planner produces — its schema has no
    /// navigation concept, so it always gets the definition-style answer; the local deterministic
    /// router is what actually detects "where do I"/"how do I" phrasing and sets `.navigation`).
    var appKnowledgeIntent: SpendAIAppKnowledgeIntent = .definition
    /// SPEND AI ROUTING HONESTY PHASE — only meaningful for `.budgetExclusions`, and only ever set
    /// `false` by the local deterministic router (`AskSpendSmartFallbackRouter`), when the question
    /// contained no operation-specific keyword ("list", "how many", "how much", "total", etc.) at
    /// all — meaning `operation` above was silently defaulted to `.both` rather than genuinely
    /// chosen. Always `true` for a plan Apple's on-device model produces itself (it always chooses
    /// an explicit operation value, never a silent fallback) and for every other domain, which
    /// don't read this field at all. Used by `SpendAIResultFormatter`/`formatBudgetExclusionsAnswer`
    /// to decide whether to answer plainly or to first say the question wasn't clearly understood —
    /// Scott's own explicit "a confident non-answer is worse than a stated uncertainty" requirement.
    var operationWasExplicit: Bool = true
    /// Only meaningful for `.records` — what to find and what to report about it.
    var record: SpendAIRecordRequest?

    init(
        domain: SpendAIDomain,
        operation: SpendAIOperation,
        dateRange: DateInterval? = nil,
        dateRangeLabel: String = "all time",
        accountFilter: String? = nil,
        merchantFilter: String? = nil,
        categoryFilter: String? = nil,
        exactAmount: Decimal? = nil,
        pendingFilter: PendingFilterSpec = .all,
        direction: SpendAIDirectionFilter = .any,
        resultLimit: Int = 50,
        hypotheticalAmount: Decimal? = nil,
        featureTopic: String? = nil,
        appKnowledgeIntent: SpendAIAppKnowledgeIntent = .definition,
        operationWasExplicit: Bool = true,
        record: SpendAIRecordRequest? = nil
    ) {
        self.domain = domain
        self.operation = operation
        self.dateRange = dateRange
        self.dateRangeLabel = dateRangeLabel
        self.accountFilter = accountFilter
        self.merchantFilter = merchantFilter
        self.categoryFilter = categoryFilter
        self.exactAmount = exactAmount
        self.pendingFilter = pendingFilter
        self.direction = direction
        self.resultLimit = resultLimit
        self.hypotheticalAmount = hypotheticalAmount
        self.featureTopic = featureTopic
        self.appKnowledgeIntent = appKnowledgeIntent
        self.operationWasExplicit = operationWasExplicit
        self.record = record
    }

    /// The kind of question this plan answers, derived only from its typed fields.
    var intent: SpendAIIntent {
        switch domain {
        case .hypotheticalScenario: return .hypothetical
        case .appFeatureInformation:
            return appKnowledgeIntent == .navigation ? .navigation : .featureExplanation
        case .calculateTransactions: return .featureExplanation
        case .records:
            switch record?.focus {
            case .count: return .financialCount
            case .total: return .financialTotal
            case .compare: return .compare
            case .summary: return .financialSummary
            default: return .financialList
            }
        default:
            switch operation {
            case .count: return .financialCount
            case .total, .both: return .financialTotal
            case .list, .all, .largest, .smallest: return .financialList
            case .summary: return .financialSummary
            case .search: return .search
            case .status: return .status
            case .compare: return .compare
            case .explanation: return .featureExplanation
            case .hypothetical: return .hypothetical
            }
        }
    }
}

/// PHASE C's own "validate every plan before executing it — an invalid or unsupported plan must
/// not reach a data adapter" requirement. Deliberately narrow: only checks the fields a domain
/// STRUCTURALLY cannot proceed without (a hypothetical with no amount, a feature lookup with no
/// topic) — anything else (a missing date range, an empty merchant filter) is a valid "no filter"
/// request, not an invalid plan.
enum SpendAIQueryPlanValidator {
    static func validate(_ plan: SpendAIQueryPlan) -> Bool {
        switch plan.domain {
        case .hypotheticalScenario:
            return plan.hypotheticalAmount != nil
        case .appFeatureInformation:
            return plan.featureTopic?.isEmpty == false
        case .records:
            return plan.record != nil
        default:
            return true
        }
    }
}

/// PHASE L — the minimal structured state carried from one answered question to the next so a
/// follow-up like "what was the total?" or "how much are they?" can be resolved without Scott
/// re-stating the domain/date range. Deliberately NOT a growing raw transcript — just the last
/// plan's domain + date range, discarded/replaced after every turn.
struct SpendAIFollowUpContext: Sendable, Equatable {
    let domain: SpendAIDomain
    let dateRange: DateInterval?
    let dateRangeLabel: String
    /// Everything else that defined the previous question, so a follow-up changes only what it
    /// names ("what did they total?", "which was largest?", "are you sure?") and keeps the rest.
    var operation: SpendAIOperation? = nil
    var accountFilter: String? = nil
    var merchantFilter: String? = nil
    var categoryFilter: String? = nil
    var pendingFilter: SpendAIQueryPlan.PendingFilterSpec = .all
    var direction: SpendAIDirectionFilter = .any
    var featureTopic: String? = nil
    var appKnowledgeIntent: SpendAIAppKnowledgeIntent = .definition
    /// The previous record question (payee, check, classification, period, focus), so "how much was
    /// that check?" / "show me those bills" / "what did they total last month?" change only what they name.
    var record: SpendAIRecordRequest? = nil
}

/// PHASE G — typed result cases sufficient for deterministic formatting, one per supported
/// registry domain/shape. Every payload REUSES an existing, already-tested, already-Sendable
/// result struct from `AskSpendSmartToolContext` (never a duplicate/parallel definition) — this is
/// what "map each domain to existing canonical logic" (Phase F) looks like at the type level: the
/// registry's job is choosing/calling the right existing method, never re-deriving its math.
enum SpendAIQueryResult: Sendable, Equatable {
    /// ROOT-CAUSE FIX — `operation`/`operationWasExplicit` were MISSING from this case entirely
    /// before this change: `SpendAIDataRegistry.execute` read `plan.dateRange` but never
    /// `plan.operation`, so no matter what the router correctly parsed (count/total/both/list),
    /// `SpendAIResultFormatter.formatBudgetExclusions` had nothing to format with except a
    /// hardcoded `.both` — every Budget Exclusions question, including an explicit "list my
    /// excluded transactions," was answered with count+total only. This is the actual bug behind
    /// Scott's reported "it can only tell me the count and the total" — broader than a keyword-
    /// matching gap.
    case budgetExclusions(AskSpendSmartToolContext.BudgetExclusionsResult, operation: SpendAIOperation, operationWasExplicit: Bool, dateRangeLabel: String)
    case budgetSettings(AskSpendSmartToolContext.BudgetSettingsResult)
    case weeklyStatus(AskSpendSmartToolContext.WeeklyStatusResult)
    case monthlyPlanStatus(AskSpendSmartToolContext.FinancialSummaryResult)
    case transactionList(AskSpendSmartToolContext.TransactionSearchResult, operation: SpendAIOperation, dateRangeLabel: String)
    case accountBalances([AskSpendSmartToolContext.AccountBalanceResult])
    case manualRegisters([AskSpendSmartToolContext.ManualRegisterResult])
    case billsStatus(AskSpendSmartToolContext.BillsStatusResult)
    case savingsStatus(AskSpendSmartToolContext.SavingsStatusResult)
    case categoryTotals([AskSpendSmartToolContext.CategoryTotalResult], dateRangeLabel: String)
    case periodComparison(AskSpendSmartToolContext.PeriodComparisonResult)
    case featureExplanation(name: String, description: String)
    case hypotheticalSavingsGoal(AskSpendSmartToolContext.HypotheticalSavingsGoalResult)
    case calculateTransactionsExplanation(String)
    case noMatches(String)
    case unsupported(String)
    case records(SpendAIRecordAnswer)
    case savingsHistory(AskSpendSmartToolContext.SavingsHistoryResult)
}
#endif
