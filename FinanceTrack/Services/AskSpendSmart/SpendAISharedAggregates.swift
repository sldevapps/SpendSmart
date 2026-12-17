#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// SPENDAI — SHARED HOUSEHOLD AGGREGATES (read-only).
///
/// A Secondary's SpendAI is built from the signed-in user's OWN local data, so it can never see the
/// Primary's transactions — and it still doesn't. What a Secondary CAN already see elsewhere in the
/// app are the aggregate figures the Primary has explicitly shared (Dashboard's shared Saved cards).
/// This reads exactly those, through the SAME existing authorized endpoints the Dashboard uses
/// (`get-account-related-options` → `primaryUserId`, `get-monthly-savings-summary`,
/// `get-saved-via-transfer-summary`). It adds no endpoint, no permission and no write; the server
/// remains the only authority on what is shared, and an unshared or nonexistent summary comes back
/// as the same `nil` (the endpoints' own anti-enumeration contract), which is reported identically.
struct SpendAISharedAggregates: Sendable, Equatable {
    let savedThisMonth: Decimal?
    let totalSavingsToDate: Decimal?
    let savedViaTransferThisMonth: Decimal?

    var hasAnything: Bool { savedThisMonth != nil || totalSavingsToDate != nil || savedViaTransferThisMonth != nil }
}

protocol SpendAISharedAggregateProviding: Sendable {
    /// `nil` when the user is not an active Secondary, nothing is shared with them, or the shared
    /// data is unavailable right now. Those cases are deliberately not distinguished.
    func load() async -> SpendAISharedAggregates?
}

struct HouseholdSpendAISharedAggregateProvider: SpendAISharedAggregateProviding, @unchecked Sendable {
    let backend: HouseholdSharingService

    init(backend: HouseholdSharingService = SupabaseHouseholdSharingService()) { self.backend = backend }

    func load() async -> SpendAISharedAggregates? {
        guard let options = try? await backend.getAccountRelatedOptions(), let primaryUserId = options.primaryUserId else { return nil }
        async let savings = try? backend.getMonthlySavingsSummary(ownerUserId: primaryUserId)
        async let transfers = try? backend.getSavedViaTransferSummary(ownerUserId: primaryUserId)
        let monthly = await savings?.summary
        let viaTransfer = await transfers?.summary
        let aggregates = SpendAISharedAggregates(
            savedThisMonth: monthly?.savedThisMonth,
            totalSavingsToDate: monthly?.totalSavingsToDate,
            savedViaTransferThisMonth: viaTransfer?.savedViaTransferThisMonth
        )
        return aggregates.hasAnything ? aggregates : nil
    }
}

enum SpendAISharedQuestion {
    /// "How much has my partner saved?", "what does the Primary share about savings?" — a savings
    /// question that is explicitly about someone else in the household.
    static func isSharedSavingsQuestion(_ q: String) -> Bool {
        let padded = " " + q + " "
        let aboutSomeoneElse = [" shared ", " primary ", " household ", " partner ", " spouse ", " husband ", " wife ", " partner s ", " primary s "].contains { padded.contains($0) }
        let savings = [" saved ", " save ", " savings ", " saving "].contains { padded.contains($0) }
        return aboutSomeoneElse && savings
    }

    static func format(_ aggregates: SpendAISharedAggregates?) -> String {
        guard let aggregates else {
            return "I don't have any shared savings information to show you. Only figures your household's Primary has chosen to share can appear here."
        }
        var parts: [String] = []
        if let value = aggregates.savedThisMonth { parts.append("saved \(CurrencyFormat.string(from: value)) this month") }
        if let value = aggregates.savedViaTransferThisMonth { parts.append("saved \(CurrencyFormat.string(from: value)) through transfers this month") }
        if let value = aggregates.totalSavingsToDate { parts.append("\(CurrencyFormat.string(from: value)) in total savings to date") }
        return "Your household's Primary has shared these totals with you: " + parts.joined(separator: ", ") + ". These are only the totals they chose to share — I can't see their individual transactions."
    }
}
#endif
