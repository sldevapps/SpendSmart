import Foundation
import SwiftData

/// PER-ACCOUNT MONTHLY PLAN PHASE — no longer a true app-wide singleton: one instance now exists
/// PER Manual Account (see `account` below), each independently editable. `BudgetSettings` remains
/// the one genuinely global singleton (Scott's own explicit decision — weekly limit, warning
/// threshold, pending setting, Budget Exclusions, and Auto Calculate account selection are NOT
/// account-scoped by this phase). A row with `account == nil` is a pre-this-phase row not yet
/// backfilled (see `MonthlyPlanAccountMigrationService`) — never treated as "the global plan."
@Model
final class MonthlyPlanSettings {
    var id: UUID
    var monthlySavingsGoal: Decimal
    /// Extra cushion subtracted from flexible spending before dividing into a weekly limit —
    /// optional, defaults to none.
    var bufferAmount: Decimal?
    /// Whether the Monthly Plan screen should present the recommended weekly limit as the
    /// "primary" number (display preference only; does not by itself change `BudgetSettings`).
    var useRecommendedWeeklyBudget: Bool
    /// When true, applying the Monthly Plan (or any recalculation) writes the recommended weekly
    /// limit straight into `BudgetSettings.weeklySpendingLimit`. When false (default), the user
    /// must tap "Use Recommended Weekly Limit" explicitly.
    var autoUpdateWeeklyBudgetFromPlan: Bool
    /// MONTHLY PLAN + SCENARIO CORRECTIONS PHASE (new, additive, defaults to `nil`) — the user's
    /// manually-set Planned Weekly Spending amount, distinct from `BudgetSettings.weeklySpendingLimit`
    /// (a DERIVED, non-user-editable actual-spending figure — see that field's own header;
    /// investigation confirmed it is not the same concept and manual editing of it was
    /// intentionally removed in a prior phase). `nil` OR any value `<= 0` means "automatic"
    /// (Average Monthly Flexible Spending ÷ 4, see `MonthlyPlanCalculator.automaticPlannedWeeklySpending`)
    /// — PLANNED WEEKLY AUTOMATIC/ZERO CORRECTION: only a positive value is ever treated as a real
    /// Custom override (see `MonthlyPlanCalculator.effectivePlannedWeeklySpending`, the one
    /// authoritative place this condition is evaluated). A deliberate `$0.00` entry is product-level
    /// shorthand for "clear the override," never a distinct "$0/week" Custom plan — the editor never
    /// persists a non-positive value here.
    var plannedWeeklySpendingOverride: Decimal?
    var createdAt: Date
    var updatedAt: Date

    /// The Supabase auth user UUID that locally owns this row on this device. `nil` for any row
    /// created before per-user local data isolation existed (or not yet backfilled) — a `nil`
    /// value must never be treated as "belongs to the current user." Optional in this phase by
    /// design (see `UserDataStoreManager`/`LegacyDataMigrator`); not yet enforced or required.
    var ownerUserID: UUID?

    /// PER-ACCOUNT MONTHLY PLAN PHASE — which Manual Account this Monthly Plan belongs to.
    /// Optional, unidirectional, no relationship change to `Account` itself — same pattern
    /// `RecurringExpense.paymentAccount` already established.
    var account: Account?

    init(
        id: UUID = UUID(),
        monthlySavingsGoal: Decimal = 0,
        bufferAmount: Decimal? = nil,
        useRecommendedWeeklyBudget: Bool = false,
        autoUpdateWeeklyBudgetFromPlan: Bool = false,
        plannedWeeklySpendingOverride: Decimal? = nil,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        ownerUserID: UUID? = nil,
        account: Account? = nil
    ) {
        self.id = id
        self.monthlySavingsGoal = monthlySavingsGoal
        self.bufferAmount = bufferAmount
        self.useRecommendedWeeklyBudget = useRecommendedWeeklyBudget
        self.autoUpdateWeeklyBudgetFromPlan = autoUpdateWeeklyBudgetFromPlan
        self.plannedWeeklySpendingOverride = plannedWeeklySpendingOverride
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.ownerUserID = ownerUserID
        self.account = account
    }
}
