import SwiftUI

/// RESPONSIVE UI — the account Type choice. Wide phones keep today's native segmented control
/// exactly. When the five labels cannot all fit on one row (a 375pt phone clipped "Chec…" and
/// "Credi…"), `ViewThatFits` falls back to a two-row selector with every full label visible and
/// selectable. The choice is made purely from the width actually offered — no device check, no
/// measurement feedback. All five options remain, with their full wording.
struct AccountTypeSelector: View {
    @Binding var selection: AccountType

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Picker("Type", selection: $selection) {
                ForEach(AccountType.allCases) { candidate in
                    Text(candidate.label).tag(candidate)
                }
            }
            .pickerStyle(.segmented)
            // Ideal (unsqueezed) width, so ViewThatFits can tell when the labels do not fit.
            .fixedSize(horizontal: true, vertical: false)

            twoRowSelector
        }
    }

    private var twoRowSelector: some View {
        let all = AccountType.allCases
        let firstRow = Array(all.prefix(3))
        let secondRow = Array(all.dropFirst(3))
        return VStack(spacing: 6) {
            row(firstRow)
            row(secondRow)
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))
    }

    private func row(_ types: [AccountType]) -> some View {
        HStack(spacing: 6) {
            ForEach(types) { candidate in
                Button {
                    selection = candidate
                } label: {
                    Text(candidate.label)
                        .font(.system(size: 13, weight: selection == candidate ? .semibold : .regular))
                        .foregroundStyle(selection == candidate ? Color.white : Theme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(selection == candidate ? Color.white.opacity(0.22) : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == candidate ? .isSelected : [])
            }
        }
    }
}
