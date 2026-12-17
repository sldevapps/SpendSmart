import SwiftUI

/// REGISTER "CALCULATE ENTRIES" — the shared pieces of the Calculate mode used by the manual
/// register and Activity: a per-row checkbox, the live totals bar, and the grouped results sheet.
/// All numbers come from `RegisterEntryCalculation` (the shared `TransactionQueryEngine`).

struct CalculateEntryCheckbox: View {
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(isSelected ? Theme.accent : Theme.textTertiary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, Theme.Spacing.xs)
        .accessibilityLabel(isSelected ? "Deselect entry" : "Select entry to calculate")
    }
}

/// Live totals for the entries ticked so far. Pinned above the bottom safe area.
struct CalculateEntriesBar: View {
    let calculation: RegisterEntryCalculation
    let counts: RegisterCalculateSession.Counts
    /// Where the numbers come from, e.g. "Checking register" or "Activity · Manual Transactions".
    let scopeText: String
    let isPrivacyModeEnabled: Bool
    let onShowTotals: () -> Void

    private func money(_ amount: Decimal) -> String {
        isPrivacyModeEnabled ? "•••••" : CurrencyFormat.string(from: amount)
    }

    var body: some View {
        let a = calculation.aggregate
        VStack(spacing: Theme.Spacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(counts.selected) selected")
                        .font(Theme.bodyFont.weight(.semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(counts.hiddenSelected > 0
                         ? "\(counts.hiddenSelected) hidden by the current filter · \(scopeText)"
                         : scopeText)
                        .font(Theme.captionFont)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Theme.Spacing.sm)
                Button("Totals", action: onShowTotals)
                    .font(Theme.bodyFont.weight(.semibold))
                    .foregroundStyle(Theme.accent)
                    .disabled(calculation.isEmpty)
            }
            HStack(spacing: Theme.Spacing.md) {
                figure("Withdrawals", money(a.moneyOut))
                figure("Deposits", money(a.moneyIn))
                figure("Net", isPrivacyModeEnabled ? "•••••" : (a.net < 0 ? "-" : "") + CurrencyFormat.string(from: abs(a.net)))
            }
        }
        .padding(Theme.Spacing.md)
        // The app is dark-only; pin the material so it can never render light under a light system appearance.
        .background { Rectangle().fill(.ultraThinMaterial).ignoresSafeArea(edges: .bottom) }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(Theme.captionFont).foregroundStyle(Theme.textTertiary)
            Text(value).font(Theme.bodyFont).foregroundStyle(Theme.textPrimary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Done / Select All Shown / Clear All plus the "showing N · M selected" status line.
struct CalculateControlsRow: View {
    let counts: RegisterCalculateSession.Counts
    /// Optional scope reminder shown under the status line (Activity uses it).
    var scopeNote: String? = nil
    let onDone: () -> Void
    let onSelectAllShown: () -> Void
    let onClearAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            HStack(spacing: Theme.Spacing.md) {
                Button("Done", action: onDone)
                    .accessibilityLabel("Done calculating")
                Spacer(minLength: 0)
                Button("Select All Shown", action: onSelectAllShown).disabled(counts.visible == 0 || counts.visibleSelected == counts.visible)
                Button("Clear All", action: onClearAll).disabled(counts.selected == 0)
            }
            .font(Theme.bodyFont)
            .foregroundStyle(Theme.accent)
            Text("Showing \(counts.visible) · \(counts.selected) selected" + (counts.hiddenSelected > 0 ? " (\(counts.hiddenSelected) hidden by filter)" : ""))
                .font(Theme.captionFont)
                .foregroundStyle(Theme.textTertiary)
            if let scopeNote {
                Text(scopeNote)
                    .font(Theme.captionFont)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Theme.Spacing.lg)
    }
}

/// Date / classification / direction / category / payee filters for Calculate Entries.
struct CalculateFilterPanel: View {
    @Binding var filters: RegisterCalculateFilters
    let categoryOptions: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            WrappingHStack(spacing: Theme.Spacing.sm, lineSpacing: Theme.Spacing.sm) {
                chip(filters.period.rawValue, active: filters.period != .allDates) {
                    Picker("Date", selection: $filters.period) {
                        ForEach(RegisterCalculateFilters.Period.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                chip(filters.classification?.label ?? "Classification", active: filters.classification != nil) {
                    Picker("Classification", selection: $filters.classification) {
                        Text("Any Classification").tag(PlanTiming?.none)
                        ForEach(PlanTiming.allCases, id: \.self) { Text($0.label).tag(PlanTiming?.some($0)) }
                    }
                }
                chip(directionLabel, active: filters.direction != .any) {
                    Picker("Direction", selection: $filters.direction) {
                        Text("Withdrawals & Deposits").tag(TransactionDirection.any)
                        Text("Withdrawals").tag(TransactionDirection.moneyOut)
                        Text("Deposits").tag(TransactionDirection.moneyIn)
                    }
                }
                if !categoryOptions.isEmpty {
                    chip(filters.categoryName ?? "Category", active: filters.categoryName != nil) {
                        Picker("Category", selection: $filters.categoryName) {
                            Text("Any Category").tag(String?.none)
                            ForEach(categoryOptions, id: \.self) { Text($0).tag(String?.some($0)) }
                        }
                    }
                }
                if filters.isActive {
                    Button("Reset Filters") { filters = RegisterCalculateFilters() }
                        .font(Theme.captionFont)
                        .foregroundStyle(Theme.accent)
                        .frame(minHeight: 36)
                }
            }
            if filters.period == .custom {
                HStack {
                    DatePicker("From", selection: $filters.customStart, displayedComponents: .date)
                    DatePicker("To", selection: $filters.customEnd, displayedComponents: .date)
                }
                .font(Theme.captionFont)
                .foregroundStyle(Theme.textSecondary)
            }
            TextField("Payee, memo or check number", text: $filters.payeeText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(Theme.bodyFont)
                .padding(.horizontal, Theme.Spacing.md)
                .frame(minHeight: 40)
                .background(Theme.cardStroke.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(.horizontal, Theme.Spacing.lg)
    }

    private var directionLabel: String {
        switch filters.direction {
        case .any: return "All Entries"
        case .moneyOut: return "Withdrawals"
        case .moneyIn: return "Deposits"
        }
    }

    private func chip<Content: View>(_ title: String, active: Bool, @ViewBuilder content: () -> Content) -> some View {
        Menu { content() } label: {
            HStack(spacing: 4) {
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .font(Theme.captionFont.weight(.semibold))
            .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
            .padding(.horizontal, Theme.Spacing.md)
            .frame(minHeight: 36)
            .background(active ? Theme.accent.opacity(0.35) : Theme.cardStroke.opacity(0.35), in: Capsule())
        }
    }
}

/// Grouped results: overall totals and extremes, then by classification, then by payee.
struct CalculateEntriesResultsView: View {
    let calculation: RegisterEntryCalculation
    let isPrivacyModeEnabled: Bool
    @Environment(\.dismiss) private var dismiss

    private func money(_ amount: Decimal) -> String {
        isPrivacyModeEnabled ? "•••••" : CurrencyFormat.string(from: amount)
    }

    private static let dateFormat: Date.FormatStyle = .dateTime.month(.abbreviated).day().year()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                    overallSection
                    if !calculation.classGroups.isEmpty { classificationSection }
                    if !calculation.payeeGroups.isEmpty { payeeSection }
                }
                .padding(.vertical, Theme.Spacing.lg)
            }
            .background(Theme.backgroundGradient.ignoresSafeArea())
            .navigationTitle("Totals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var overallSection: some View {
        let a = calculation.aggregate
        return VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            DashboardSectionHeader(title: "Selected entries")
            CardBackground {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    row("Entries", "\(a.count)")
                    row("Total withdrawals", money(a.moneyOut), detail: "\(a.moneyOutCount) entr\(a.moneyOutCount == 1 ? "y" : "ies")")
                    row("Total deposits", money(a.moneyIn), detail: "\(a.moneyInCount) entr\(a.moneyInCount == 1 ? "y" : "ies")")
                    if a.neutralCount > 0 {
                        row("Not counted", "\(a.neutralCount)", detail: "Transfers, card payments and balance adjustments are listed but not added to withdrawals or deposits")
                    }
                    row("Net", isPrivacyModeEnabled ? "•••••" : (a.net < 0 ? "-" : "") + CurrencyFormat.string(from: abs(a.net)))
                    if let latest = a.latest { row("Latest", describe(latest)) }
                    if let earliest = a.earliest { row("Earliest", describe(earliest)) }
                    if let largest = a.largestOut { row("Largest withdrawal", describe(largest)) }
                    if let smallest = a.smallestOut { row("Smallest withdrawal", describe(smallest)) }
                }
            }
            .padding(.horizontal, Theme.Spacing.lg)
        }
    }

    private var classificationSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            DashboardSectionHeader(title: "By classification")
            CardBackground {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    ForEach(calculation.classGroups) { group in
                        groupRow(group.label, group.aggregate)
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.lg)
        }
    }

    private var payeeSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            DashboardSectionHeader(title: "By payee")
            CardBackground {
                VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                    ForEach(Array(calculation.payeeGroups.enumerated()), id: \.offset) { _, group in
                        groupRow(group.name.isEmpty ? "(no description)" : group.name, group.aggregate)
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.lg)
        }
    }

    private func groupRow(_ title: String, _ a: TransactionAggregate) -> some View {
        let parts = [a.moneyOutCount > 0 ? "out \(money(a.moneyOut))" : nil, a.moneyInCount > 0 ? "in \(money(a.moneyIn))" : nil].compactMap { $0 }
        return row(title, parts.joined(separator: " · "), detail: "\(a.count) entr\(a.count == 1 ? "y" : "ies")")
    }

    private func describe(_ record: TransactionRecord) -> String {
        let check = record.checkNumber.map { " #\($0)" } ?? ""
        return "\(record.payee.isEmpty ? "Entry" : record.payee)\(check) · \(money(record.amount)) · \(record.date.formatted(Self.dateFormat))"
    }

    private func row(_ title: String, _ value: String, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Theme.bodyFont).foregroundStyle(Theme.textPrimary)
                if let detail { Text(detail).font(Theme.captionFont).foregroundStyle(Theme.textTertiary) }
            }
            Spacer(minLength: Theme.Spacing.sm)
            Text(value).font(Theme.bodyFont).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
