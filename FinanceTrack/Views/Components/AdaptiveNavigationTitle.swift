import SwiftUI

/// RESPONSIVE UI — an inline navigation title that is allowed to use a second line.
///
/// The system's own inline title is a single line that truncates ("Add Acco…", "Exclude Transacti…")
/// when the bar's leading and trailing buttons are wide, which is the normal case on a 375pt phone.
/// This places the same text, in the same font the system uses for an inline title (`.headline` —
/// semibold 17pt), in the `.principal` slot with room to wrap at a word boundary instead. When the
/// title fits on one line (every wide phone) it renders on one line exactly like the system title.
/// The wording is unchanged and nothing here depends on the device or on measured geometry.
private struct AdaptiveNavigationTitle: ViewModifier {
    let title: String

    private func titleText(_ text: String) -> some View {
        Text(text)
            .font(.headline)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.center)
    }

    /// The title split once, at the space nearest its middle, so both lines are whole words.
    private var balancedLines: [String] {
        let words = title.split(separator: " ").map(String.init)
        guard words.count > 1 else { return [title] }
        let half = Double(title.count) / 2
        var best = 1
        var bestGap = Double.infinity
        for split in 1..<words.count {
            let firstLength = Double(words[..<split].joined(separator: " ").count)
            if abs(firstLength - half) < bestGap { bestGap = abs(firstLength - half); best = split }
        }
        return [words[..<best].joined(separator: " "), words[best...].joined(separator: " ")]
    }

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)            // still the screen's accessibility/back-stack title
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    ViewThatFits(in: .horizontal) {
                        titleText(title)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        VStack(spacing: 0) {
                            ForEach(Array(balancedLines.enumerated()), id: \.offset) { _, line in
                                titleText(line).lineLimit(1)
                            }
                        }
                        .minimumScaleFactor(0.85)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(.isHeader)
                }
            }
    }
}

extension View {
    /// Inline navigation title that wraps to two lines at natural word boundaries when the
    /// toolbar buttons leave too little room, instead of truncating.
    func adaptiveInlineNavigationTitle(_ title: String) -> some View {
        modifier(AdaptiveNavigationTitle(title: title))
    }
}
