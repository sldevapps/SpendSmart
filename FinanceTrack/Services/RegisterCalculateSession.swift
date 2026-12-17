import Foundation

/// REGISTER "CALCULATE ENTRIES" — filtering and selection state, kept pure so it is testable and
/// shared by the register and Activity. Filtering delegates to `TransactionQueryEngine.matches`
/// (the same engine SpendAI uses), so a filtered register selection and the equivalent SpendAI
/// question select identical records. Nothing here is persisted or modifies any entry.
struct RegisterCalculateFilters: Equatable {
    enum Period: String, CaseIterable, Identifiable {
        case allDates = "All Dates", thisMonth = "This Month", lastMonth = "Last Month", thisYear = "This Year", custom = "Custom"
        var id: String { rawValue }
    }

    var period: Period = .allDates
    /// Inclusive day range, used only when `period == .custom`.
    var customStart: Date = .now
    var customEnd: Date = .now
    var payeeText = ""
    var categoryName: String?
    /// A stored classification — direct `billTiming` or the linked bill's timing. `nil` = any.
    var classification: PlanTiming?
    var direction: TransactionDirection = .any

    var isActive: Bool {
        period != .allDates || !payeeText.trimmingCharacters(in: .whitespaces).isEmpty
            || categoryName != nil || classification != nil || direction != .any
    }

    func dateInterval(now: Date, calendar: Calendar = .current) -> DateInterval? {
        switch period {
        case .allDates: return nil
        case .thisMonth: return DateRangeHelper.monthRangeContaining(now, calendar: calendar)
        case .lastMonth:
            let previous = calendar.date(byAdding: .month, value: -1, to: now) ?? now
            return DateRangeHelper.monthRangeContaining(previous, calendar: calendar)
        case .thisYear: return calendar.dateInterval(of: .year, for: now)
        case .custom:
            let start = calendar.startOfDay(for: min(customStart, customEnd))
            let lastDay = calendar.startOfDay(for: max(customStart, customEnd))
            let end = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
            return DateInterval(start: start, end: end)
        }
    }

    func query(now: Date, calendar: Calendar = .current) -> TransactionQuery {
        var q = TransactionQuery()
        q.dateRange = dateInterval(now: now, calendar: calendar)
        let text = payeeText.trimmingCharacters(in: .whitespaces)
        q.text = text.isEmpty ? nil : text
        q.categoryName = categoryName
        if let classification { q.billTimings = [classification] }
        q.direction = direction
        return q
    }

    /// Short human description, e.g. "This Month · Mid-Month · Withdrawals".
    func summary(now: Date) -> String {
        var parts: [String] = []
        if period != .allDates { parts.append(period.rawValue) }
        if let classification { parts.append(classification.label) }
        switch direction {
        case .any: break
        case .moneyOut: parts.append("Withdrawals")
        case .moneyIn: parts.append("Deposits")
        }
        if let categoryName { parts.append(categoryName) }
        let text = payeeText.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty { parts.append("“\(text)”") }
        return parts.isEmpty ? "All entries" : parts.joined(separator: " · ")
    }
}

/// The selection made during one Calculate Entries session. Selected ids survive filter changes;
/// `hiddenSelectedCount` says how many selected entries the current filter is hiding. Leaving the
/// mode (or switching account, which rebuilds the owning view) discards all of it.
struct RegisterCalculateSession: Equatable {
    var filters = RegisterCalculateFilters()
    private(set) var selectedIDs: Set<UUID> = []

    init(filters: RegisterCalculateFilters = RegisterCalculateFilters(), selectedIDs: Set<UUID> = []) {
        self.filters = filters
        self.selectedIDs = selectedIDs
    }

    /// Entries that pass the current filters — what the list shows and what "Select All" selects.
    func visible(in all: [FinanceTransaction], now: Date, calendar: Calendar = .current) -> [FinanceTransaction] {
        TransactionQueryEngine.matches(in: all, query: filters.query(now: now, calendar: calendar))
    }

    func isSelected(_ transaction: FinanceTransaction) -> Bool { selectedIDs.contains(transaction.id) }

    mutating func toggle(_ transaction: FinanceTransaction) {
        if selectedIDs.contains(transaction.id) { selectedIDs.remove(transaction.id) } else { selectedIDs.insert(transaction.id) }
    }

    /// Adds every entry matching the CURRENT filter (never unrelated history). Existing selections stay.
    mutating func selectAllVisible(in all: [FinanceTransaction], now: Date, calendar: Calendar = .current) {
        selectedIDs.formUnion(visible(in: all, now: now, calendar: calendar).map(\.id))
    }

    /// Clears the COMPLETE selection, including entries hidden by the current filter.
    mutating func clearAll() { selectedIDs.removeAll() }

    struct Counts: Equatable { let visible: Int; let selected: Int; let hiddenSelected: Int; let visibleSelected: Int }

    func counts(in all: [FinanceTransaction], now: Date, calendar: Calendar = .current) -> Counts {
        let visibleIDs = Set(visible(in: all, now: now, calendar: calendar).map(\.id))
        let present = Set(all.map(\.id)).intersection(selectedIDs)   // ignore ids of entries deleted meanwhile
        let visibleSelected = present.intersection(visibleIDs).count
        return Counts(visible: visibleIDs.count, selected: present.count, hiddenSelected: present.count - visibleSelected, visibleSelected: visibleSelected)
    }

    /// For screens (Activity) that keep their own list filtering: select exactly the entries they show.
    mutating func select(_ entries: [FinanceTransaction]) { selectedIDs.formUnion(entries.map(\.id)) }

    /// Counts when the caller supplies its own visible list (Activity's current scope and date filter).
    func counts(visibleEntries: [FinanceTransaction], allEntries: [FinanceTransaction]) -> Counts {
        let visibleIDs = Set(visibleEntries.map(\.id))
        let present = Set(allEntries.map(\.id)).intersection(selectedIDs)
        let visibleSelected = present.intersection(visibleIDs).count
        return Counts(visible: visibleIDs.count, selected: present.count, hiddenSelected: present.count - visibleSelected, visibleSelected: visibleSelected)
    }

    /// Totals for the full selection, visible or hidden.
    func calculation(in all: [FinanceTransaction]) -> RegisterEntryCalculation {
        RegisterEntryCalculation.make(from: all, selectedIDs: selectedIDs)
    }
}
