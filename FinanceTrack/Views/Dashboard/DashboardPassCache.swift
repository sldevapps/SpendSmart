import Foundation

/// Values the Dashboard needs several times in ONE redraw, computed once per redraw instead of once per use.
///
/// Each of these scans the whole transaction history. `spentThisWeek` was read three times per redraw,
/// `savedThisMonth` twice, and `activityTabs` about five times (it is read through `effectiveActivityTab`
/// and `recentTransactions` as well), so a single redraw repeated the same full scans over and over.
///
/// `reset()` is called at the very start of `DashboardView.body`, so a value is only ever reused within
/// the redraw that computed it — never across redraws and never across data changes. Nothing here is
/// observed, so storing a value does not itself cause a redraw. Main thread only, like `body`.
@MainActor
final class DashboardPassCache {
    private var spentThisWeekValue: Decimal?
    private var savedThisMonthValue: Decimal?
    private var activityTabsValue: [ActivityTab]?
    private var billPaymentVarianceValue: Decimal?

    func reset() {
        billPaymentVarianceValue = nil
        spentThisWeekValue = nil
        savedThisMonthValue = nil
        activityTabsValue = nil
    }

    func spentThisWeek(_ compute: () -> Decimal) -> Decimal {
        if let value = spentThisWeekValue { return value }
        let value = compute()
        spentThisWeekValue = value
        return value
    }

    func savedThisMonth(_ compute: () -> Decimal) -> Decimal {
        if let value = savedThisMonthValue { return value }
        let value = compute()
        savedThisMonthValue = value
        return value
    }

    func billPaymentVariance(_ compute: () -> Decimal) -> Decimal {
        if let value = billPaymentVarianceValue { return value }
        let value = compute()
        billPaymentVarianceValue = value
        return value
    }

    func activityTabs(_ compute: () -> [ActivityTab]) -> [ActivityTab] {
        if let value = activityTabsValue { return value }
        let value = compute()
        activityTabsValue = value
        return value
    }
}
