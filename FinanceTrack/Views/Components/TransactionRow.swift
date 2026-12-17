import SwiftUI

/// A single row in a transaction list: category icon, name, category/date/account line, amount,
/// and pending/excluded indicators. Used by the dashboard's Recent Activity list.
struct TransactionRow: View {
    let transaction: FinanceTransaction
    var isPrivacyModeEnabled: Bool = false
    /// Opt-in type badge (Expense/Refund/Credit Card Payment/Balance Adjustment/Transfer),
    /// shown next to the transaction name — used by Activity, where a mixed-type history needs
    /// to be scannable at a glance. Off by default so existing call sites (Dashboard, Weekly)
    /// keep their current, quieter appearance.
    var showsTypeBadge: Bool = false
    /// The safe display label for a connected account this general Manual Transaction is
    /// attributed to via "Paid With" (see `ConnectedAccountOptionPresenter`), resolved by the
    /// caller — this stays a pure view with no `PlaidConnectionManager` dependency. `nil` for a
    /// Plaid-imported row (shown via `ConnectedTransactionRow` instead), a Manual Account-owned
    /// row, or a legacy Manual Transaction with no attribution — the extra line is simply
    /// omitted, never a placeholder.
    var connectedAccountLabel: String? = nil
    /// CALCULATE TRANSACTIONS UX PHASE — opt-out only (default `true`, so Activity/Dashboard/
    /// Weekly keep their exact current appearance unchanged). Calculate Transactions passes
    /// `false`: paired with its own leading selection checkbox, a second circular icon
    /// immediately beside it read as visual clutter and ate into the merchant name's available
    /// width (Scott's own physical-device feedback) — reuse of this component's date/pending/
    /// sign/amount formatting is preserved either way, only the category glyph is omitted.
    var showsCategoryIcon: Bool = true
    /// CALCULATE TRANSACTIONS UX PHASE — opt-out only (default `true`, unchanged elsewhere).
    /// Calculate Transactions passes `false` and shows its OWN separate, subtler "Excluded"
    /// caption instead (driven by the Budget Exclusions ID list, a different concept from this
    /// icon's own `isExcludedFromReports` flag — see that screen's own header) — avoids two
    /// different "excluded" indicators competing for the same row.
    var showsExcludedFromReportsIcon: Bool = true
    /// CALCULATE TRANSACTIONS UX PHASE — an optional extra caption line, resolved by the caller
    /// (never computed here — this view has no `BudgetSettings` access, matching
    /// `connectedAccountLabel`'s own established "caller resolves, this view just renders"
    /// pattern). `nil` everywhere except Calculate Transactions with its Excluded Transactions
    /// option turned on.
    var budgetExcludedCaption: String? = nil

    private var accentColor: Color {
        Theme.categoryColor(named: transaction.category?.colorName ?? "")
    }

    private var typeBadgeColor: Color {
        switch transaction.type {
        case .expense, .transferWithdrawal, .transferToSavings, .adjustmentDecrease: return Theme.statusOver
        case .refund, .income, .transferDeposit, .adjustmentIncrease: return Theme.statusGood
        case .creditCardPayment: return Theme.accent
        case .transfer: return Theme.accentSecondary
        case .balanceAdjustment: return Theme.textTertiary
        }
    }

    private var signPrefix: String {
        switch transaction.type {
        case .expense, .transferWithdrawal, .transferToSavings, .adjustmentDecrease: return "-"
        case .refund, .income, .transferDeposit, .adjustmentIncrease: return "+"
        case .transfer, .creditCardPayment, .balanceAdjustment: return ""
        }
    }

    private var amountColor: Color {
        switch transaction.type {
        case .expense, .transferWithdrawal, .transferToSavings, .adjustmentDecrease: return Theme.textSecondary
        case .refund, .income, .transferDeposit, .adjustmentIncrease: return Theme.statusGood
        case .transfer, .creditCardPayment, .balanceAdjustment: return Theme.textTertiary
        }
    }

    private var subtitleParts: [String] {
        var parts: [String] = []
        if let categoryName = transaction.category?.name { parts.append(categoryName) }
        parts.append(transaction.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
        if let accountName = transaction.account?.name { parts.append(accountName) }
        return parts
    }

    // MARK: - Name + badges (adaptive)

    private var hasAccessoryBadges: Bool {
        transaction.isPending
            || (showsExcludedFromReportsIcon && transaction.isExcludedFromReports)
            || showsTypeBadge
    }

    private var nameLabel: some View {
        Text(transaction.displayName)
            .font(Theme.bodyFont)
            .foregroundStyle(Theme.textPrimary)
    }

    @ViewBuilder
    private var accessoryBadges: some View {
        if transaction.isPending {
            Text("Pending")
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(Theme.statusWarning)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Theme.statusWarning.opacity(0.15)))
                // The badge must never wrap letter by letter ("Pendi / ng").
                .lineLimit(1)
        }

        if showsExcludedFromReportsIcon && transaction.isExcludedFromReports {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.textTertiary)
        }

        if showsTypeBadge {
            Text(transaction.type.label)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(typeBadgeColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(typeBadgeColor.opacity(0.15)))
                .lineLimit(1)
        }
    }

    /// RESPONSIVE UI — on a wide row the name sits on one line with its badges beside it, exactly as
    /// before. When the full name plus badges cannot fit that way (the common case on a 375pt phone,
    /// where the icon, amount, badges and menu button leave the text column only ~80pt), the badges
    /// move beneath the name — wrapping among themselves if they must — and the name may use two
    /// lines. Previously the name was squeezed to "Bl…" next to an "E…" badge. `ViewThatFits`
    /// decides purely from the width actually offered; there is no device check and no measurement
    /// feedback.
    private var nameAndBadges: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                nameLabel.lineLimit(1)
                accessoryBadges
            }

            VStack(alignment: .leading, spacing: 3) {
                // A single long word ("Paycheck") wider than this narrow column would otherwise be
                // split mid-word ("Paychec / k"). Allow a modest shrink so it stays whole; the name
                // still wraps at spaces and truncates with an ellipsis only as a last resort.
                nameLabel.lineLimit(2).minimumScaleFactor(0.8)
                if hasAccessoryBadges {
                    WrappingHStack(spacing: 6, lineSpacing: 3) {
                        accessoryBadges
                    }
                }
            }
        }
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            if showsCategoryIcon {
                Image(systemName: transaction.category?.iconName ?? "circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(accentColor.opacity(0.16)))
            }

            VStack(alignment: .leading, spacing: 3) {
                nameAndBadges

                Text(subtitleParts.joined(separator: " \u{00B7} "))
                    .font(Theme.captionFont)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)

                // CHECK PAYMENT PHASE — a subtle secondary line, read directly off the
                // transaction (never a caller-supplied parameter, unlike `connectedAccountLabel`,
                // since a check number is intrinsic transaction data with no external lookup
                // needed). Omitted entirely for every non-check transaction — never a placeholder,
                // never clutter on an ordinary expense/deposit/transfer row.
                if let checkNumber = transaction.checkNumber, !checkNumber.isEmpty {
                    Text("Check #\(checkNumber)")
                        .font(Theme.captionFont)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }

                if let connectedAccountLabel {
                    Text(connectedAccountLabel)
                        .font(Theme.captionFont)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }

                if let budgetExcludedCaption {
                    Text(budgetExcludedCaption)
                        .font(Theme.captionFont)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: Theme.Spacing.sm)

            PrivacyAmountView(
                amount: transaction.amount,
                isPrivacyModeEnabled: isPrivacyModeEnabled,
                font: Theme.bodyFont,
                color: amountColor,
                prefix: signPrefix
            )
        }
    }
}

#Preview {
    VStack(spacing: Theme.Spacing.md) {
        TransactionRow(transaction: FinanceTransaction(amount: 42.18, type: .expense, note: "Trader Joe's"))
        TransactionRow(transaction: FinanceTransaction(amount: 30, type: .refund, note: "Shoes refund", isPending: true))
    }
    .padding()
    .background(Theme.backgroundGradient)
}
