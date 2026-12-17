#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// SPENDAI RECORD QUESTIONS — the typed, validated request for "find these actual entries and
/// tell me about them" (a check, a payee, a bill classification, a register search). It wraps a
/// `TransactionQuery` — the shared, AI-independent selection model — plus WHAT the person wants to
/// know about the matches. Produced either by Apple's on-device planner (`GeneratedQueryPlan`) or by
/// the deterministic `SpendAIRecordQueryParser`; executed only by `SpendAIDataRegistry`.
struct SpendAIRecordRequest: Sendable, Equatable {
    /// What to report about the matching entries.
    enum Focus: String, Sendable, Equatable, CaseIterable {
        case summary, count, total, list, latest, earliest, largest, smallest, compare
    }

    /// Specific facts the person asked for, so the answer leads with them.
    enum Field: String, Sendable, Equatable, CaseIterable {
        case amount, date, checkNumber, payee, account, paidStatus
    }

    /// Subject marker for "everything the user tracks" (a plain spending question with no payee).
    static let allSpendingSubject = "all spending"

    var query: TransactionQuery
    var focus: Focus = .summary
    var fields: Set<Field> = []
    /// Human wording for what was looked up: "checks to Claudia", "Mid-Month bills", "Termite Bond".
    var subject: String = "matching entries"
    var rangeLabel: String = "all time"
    /// True when nobody said which period; the answer then states the period that was assumed.
    var rangeWasAssumed = false
    /// True when the person named the source ("in my register", "on my connected accounts").
    var sourceWasExplicit = false
    /// For `.compare`: the period to compare against.
    var compareRange: DateInterval?
    var compareLabel: String = ""
    /// The classification wording used in the question ("Mid-Month"), for the answer.
    var classificationLabel: String?
}

/// The verified outcome of a record question: every number here was computed by
/// `TransactionQueryEngine` over every match — the list is only capped for display.
struct SpendAIRecordAnswer: Sendable, Equatable {
    let request: SpendAIRecordRequest
    /// Matching entries, newest first, capped at `displayLimit`.
    let records: [TransactionRecord]
    let aggregate: TransactionAggregate
    let compareAggregate: TransactionAggregate?
    /// Entries found for the same text on the OTHER side of the source boundary (never counted in
    /// the totals), so a miss in one place can honestly point at the other.
    let otherSourceMatchCount: Int
    /// When nothing matched inside the requested period: how many entries match with NO date limit,
    /// so "none this year" can honestly say "but there are 3 earlier ones".
    let outsideRangeMatchCount: Int
    /// Planned (scheduled) bills of the asked classification that have no paid entry yet — reported
    /// separately from, and never added to, the paid register entries.
    let scheduledBills: [ScheduledBill]
    let didTruncate: Bool

    struct ScheduledBill: Sendable, Equatable {
        let name: String
        let amount: Decimal
        let classification: PlanTiming
    }

    static let displayLimit = 25
}
#endif
