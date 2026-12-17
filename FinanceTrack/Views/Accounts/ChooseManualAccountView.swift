import SwiftUI

/// ACCOUNT REGISTER — CHOOSE ACCOUNT PHASE — lets Scott switch which Manual Account
/// `ManualAccountDetailView` is currently displaying. Mirrors `CheckingRegisterAccountPickerView`'s
/// established shape (a thin selection list, never a second copy of the register UI itself), with
/// two additions: a checkmark on the account currently being viewed, and a trailing "Add Account"
/// row so a second/third register is always one tap away from here — reusing the existing
/// `AddAccountView` flow, never a duplicate of it.
struct ChooseManualAccountView: View {
    let accounts: [Account]
    /// Compared by `Account.id` (a stable `UUID`), never by array index or name — see
    /// `ManualAccountDetailView`'s own header on why selection must survive a rename.
    let selectedAccountID: UUID
    var onSelect: (Account) -> Void
    var onAddAccount: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(accounts) { account in
                        Button {
                            onSelect(account)
                        } label: {
                            row(for: account)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Theme.cardSurface)
                    }
                }
                Section {
                    Button(action: onAddAccount) {
                        Label("Add Account", systemImage: "plus.circle.fill")
                            .font(Theme.bodyFont)
                            .foregroundStyle(Theme.accent)
                    }
                    .listRowBackground(Theme.cardSurface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.backgroundGradient.ignoresSafeArea())
            .navigationTitle("Choose Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func row(for account: Account) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            Image(systemName: account.type.systemIconName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(account.name)
                    .font(Theme.bodyFont)
                    .foregroundStyle(Theme.textPrimary)
                Text(subtitle(for: account))
                    .font(Theme.captionFont)
                    .foregroundStyle(Theme.textTertiary)
            }

            Spacer()

            if account.id == selectedAccountID {
                Image(systemName: "checkmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
        .contentShape(Rectangle())
    }

    /// Type plus institution/last-four when present, so two accounts with similar or identical
    /// names (e.g. two "Checking" accounts at different banks) are still distinguishable, per
    /// Scott's own explicit requirement for this picker.
    private func subtitle(for account: Account) -> String {
        var parts = [account.type.label]
        if let institution = account.institutionName, !institution.isEmpty {
            parts.append(institution)
        }
        if let lastFour = account.lastFourDigits, !lastFour.isEmpty {
            parts.append("\u{2022}\u{2022}\u{2022}\u{2022} \(lastFour)")
        }
        return parts.joined(separator: " \u{00B7} ")
    }
}

#Preview {
    ChooseManualAccountView(
        accounts: [
            Account(name: "Checking", type: .checking, currentBalance: 1234.56),
            Account(name: "Savings", type: .savings, currentBalance: 5000),
        ],
        selectedAccountID: UUID(),
        onSelect: { _ in },
        onAddAccount: {}
    )
}
