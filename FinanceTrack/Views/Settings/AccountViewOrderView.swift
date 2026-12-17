import SwiftUI
import SwiftData

/// ACCOUNT VIEW ORDER PHASE — lets Scott define one persisted display order for account-selection
/// UI (Dashboard Recent Activity, Weekly Daily Breakdown — see `AccountViewOrderResolver`, the one
/// place either surface reads this order back). Operates on the exact same `ActivityTab` set/
/// identity those surfaces already use — never a second naming/identity scheme — so a reorder here
/// is guaranteed to apply cleanly to both.
struct AccountViewOrderView: View {
    @Query(sort: \FinanceTransaction.date, order: .reverse) private var transactions: [FinanceTransaction]
    @Query(sort: \FavoritesSettings.id) private var favoritesSettingsList: [FavoritesSettings]

    @Environment(\.modelContext) private var modelContext
    @Environment(PlaidConnectionManager.self) private var plaidConnection
    @Environment(\.dismiss) private var dismiss

    /// The screen's own working copy — `.onMove` mutates this directly, and it's written back to
    /// `FavoritesSettings` only on an explicit user action (`persistOrder()`), never passively
    /// during render, matching this model's established "no passive write during render" rule.
    @State private var orderedTabs: [ActivityTab] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(orderedTabs) { tab in
                        HStack(spacing: Theme.Spacing.sm) {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.textTertiary)
                            Text(tab.label)
                                .font(Theme.bodyFont)
                                .foregroundStyle(Theme.textPrimary)
                        }
                        .listRowBackground(Theme.cardSurface)
                    }
                    .onMove { fromOffsets, toOffset in
                        orderedTabs.move(fromOffsets: fromOffsets, toOffset: toOffset)
                    }
                } footer: {
                    if orderedTabs.count > 1 {
                        Text("Drag to set the order these accounts appear in on the Dashboard and Weekly.")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.backgroundGradient.ignoresSafeArea())
            .navigationTitle("Account View Order")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Only show the drag affordance when there's actually more than one account to
                // reorder — an explicit part of the brief ("no confusing reorder affordance" with
                // just one account).
                if orderedTabs.count > 1 {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        EditButton()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        persistOrder()
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear(perform: loadOrder)
    }

    private func loadOrder() {
        let tabs = ActivityTabPresenter.tabs(transactions: transactions, connections: plaidConnection.connections)
        let preferredKeys = favoritesSettingsList.first?.orderedAccountKeys ?? []
        orderedTabs = AccountViewOrderResolver.ordered(tabs, preferredKeys: preferredKeys, key: \.id)
    }

    private func persistOrder() {
        let record = FavoritesSettings.resolveCanonicalRecord(existing: favoritesSettingsList, in: modelContext)
        record.setAccountOrder(orderedTabs.map(\.id))
        try? modelContext.save()
    }
}
