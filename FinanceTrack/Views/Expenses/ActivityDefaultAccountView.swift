import SwiftUI
import SwiftData

/// ACTIVITY DEFAULT ACCOUNT PHASE — lets Scott pick which account Activity opens to initially
/// (`FavoritesSettings.activityDefaultAccountKey`), presented via the gear icon beside Activity's
/// "Account" label. Lists the ACTUAL currently-selectable owned Activity sources (Manual
/// Transactions + each of Scott's own connected accounts) — never a fabricated per-Manual-Account
/// list, since Activity itself has no such concept today. Deliberately excludes Primary-shared
/// accounts: this default is about which of Scott's OWN accounts Activity opens to, the same set
/// `ActivityTabPresenter.defaultTab` already falls back across.
struct ActivityDefaultAccountView: View {
    @Query(sort: \FinanceTransaction.date, order: .reverse) private var transactions: [FinanceTransaction]
    @Query(sort: \FavoritesSettings.id) private var favoritesSettingsList: [FavoritesSettings]

    @Environment(\.modelContext) private var modelContext
    @Environment(PlaidConnectionManager.self) private var plaidConnection
    @Environment(\.dismiss) private var dismiss

    private var ownedTabs: [ActivityTab] {
        ActivityTabPresenter.tabs(transactions: transactions, connections: plaidConnection.connections)
    }

    private var currentDefaultKey: String? {
        favoritesSettingsList.first?.activityDefaultAccountKey
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(ownedTabs) { tab in
                        Button {
                            setDefault(tab.id)
                        } label: {
                            HStack {
                                Text(tab.label)
                                    .font(Theme.bodyFont)
                                    .foregroundStyle(Theme.textPrimary)
                                Spacer()
                                if tab.id == currentDefaultKey {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Theme.cardSurface)
                    }
                } footer: {
                    Text("Activity will open to this account by default. Switching accounts while you're in Activity is never overridden — this only sets where a fresh visit starts.")
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.backgroundGradient.ignoresSafeArea())
            .navigationTitle("Activity Default Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func setDefault(_ key: String) {
        let record = FavoritesSettings.resolveCanonicalRecord(existing: favoritesSettingsList, in: modelContext)
        record.setActivityDefaultAccount(key)
        try? modelContext.save()
    }
}
