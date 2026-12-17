import SwiftUI

/// Standard currency display used everywhere a dollar amount is shown.
struct AmountText: View {
    let amount: Decimal
    var font: Font = Theme.headlineFont
    var color: Color = Theme.textPrimary
    /// e.g. "-" or "+" for signed rows like transaction lists.
    var prefix: String = ""

    /// RESPONSIVE UI — a dollar amount is one unit and must never be split across lines. On a
    /// 375pt-wide phone a negative figure beside the 140pt progress ring rendered as "-" on one line
    /// and "$11,929.10" on the next, and a transaction row's "-$12,345.67" broke into three lines.
    /// So: one line always; if it truly cannot fit, shrink the font a little (never below 70%)
    /// before anything gives up; and win width over neighbouring labels (`layoutPriority`), which
    /// truncate instead — money is the part of a row that must stay whole. At sizes where the value
    /// already fit, none of this changes anything visible.
    private static let minimumScale: CGFloat = 0.7

    var body: some View {
        Text(prefix + CurrencyFormat.string(from: amount))
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(Self.minimumScale)
            .layoutPriority(1)
    }
}

enum CurrencyFormat {
    static func string(from amount: Decimal) -> String {
        amount.formatted(.currency(code: "USD").precision(.fractionLength(2)))
    }
}
