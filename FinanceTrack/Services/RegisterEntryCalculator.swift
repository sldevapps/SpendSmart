import Foundation

/// REGISTER "CALCULATE ENTRIES" — the pure calculation behind the register/Activity Calculate mode.
///
/// It uses the SAME `TransactionQueryEngine` SpendAI uses (money direction, de-duplication,
/// extremes, grouping), so the same entries always produce the same totals in both places. No AI,
/// no SwiftUI, no persistence: it only reads the entries it is handed.
struct RegisterEntryCalculation: Equatable {
    struct ClassGroup: Equatable, Identifiable {
        let id: String
        let label: String
        let aggregate: TransactionAggregate
    }

    let aggregate: TransactionAggregate
    /// Totals per bill classification, in the order Beginning → Mid → End → Weekly → Custom, with
    /// "Not classified" last (only when some selected entry has no classification).
    let classGroups: [ClassGroup]
    /// Totals per payee, largest money-out first.
    let payeeGroups: [TransactionGroupTotal]

    static let notClassifiedLabel = "Not classified"

    var isEmpty: Bool { aggregate.count == 0 }

    static func make(from entries: [FinanceTransaction]) -> RegisterEntryCalculation {
        let unique = TransactionQueryEngine.uniqueTransactions(entries)
        let records = unique.map { TransactionRecord($0, accountName: nil) }
        let byClass = TransactionQueryEngine.totalsByClassification(records)
        var groups: [ClassGroup] = PlanTiming.allCases.compactMap { timing in
            byClass[timing].map { ClassGroup(id: timing.rawValue, label: timing.label, aggregate: $0) }
        }
        let unclassified = records.filter { $0.classification == nil }
        if !unclassified.isEmpty {
            groups.append(ClassGroup(id: "none", label: notClassifiedLabel, aggregate: TransactionQueryEngine.aggregate(unclassified)))
        }
        return RegisterEntryCalculation(
            aggregate: TransactionQueryEngine.aggregate(records),
            classGroups: groups,
            payeeGroups: TransactionQueryEngine.totalsByPayee(records)
        )
    }

    /// The entries of `all` whose ids are in `selected` — so the live bar recalculates from the
    /// current rows each time, never from a stale copy.
    static func make(from all: [FinanceTransaction], selectedIDs: Set<UUID>) -> RegisterEntryCalculation {
        make(from: all.filter { selectedIDs.contains($0.id) })
    }
}
