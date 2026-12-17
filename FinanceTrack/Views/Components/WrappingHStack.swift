import SwiftUI

/// RESPONSIVE UI — a left-to-right row that WRAPS onto further lines when its children do not fit
/// the width it is offered, instead of overflowing the screen.
///
/// Built for rows of content-sized controls (e.g. the register's Add Transaction / Pay Bills / Edit /
/// Calculator pills). A plain `HStack` of `.fixedSize()` children has no way to give ground, so when
/// their combined natural width exceeded the screen the whole surrounding scroll view grew wider
/// than the display and everything on that screen was pushed off both edges (confirmed at 375pt and
/// 414pt, and marginal even at 440pt). This lays children out at their natural size, left to right,
/// and starts a new line only when the next child would not fit — so on a wide enough screen it is
/// visually identical to the `HStack` it replaces.
///
/// Pure layout: no `GeometryReader`, no `PreferenceKey`, no state, and no dependency on device model
/// or screen size — it reacts only to the width its parent proposes.
struct WrappingHStack: Layout {
    var spacing: CGFloat = Theme.Spacing.sm
    var lineSpacing: CGFloat = Theme.Spacing.sm

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(maxWidth: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = arrange(maxWidth: bounds.width, subviews: subviews)
        for (index, frame) in arrangement.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(maxWidth: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            // Start a new line only if something is already on this one — a child wider than the
            // whole row still gets placed (on its own line) rather than looping forever.
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (frames, CGSize(width: widest, height: y + lineHeight))
    }
}
