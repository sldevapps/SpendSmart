import Foundation
import SwiftData

/// PER-ACCOUNT MONTHLY PLAN PHASE — the one-time backfill that assigns every pre-existing
/// account-less `IncomeSource`/`RecurringExpense`/`MonthlyPlanSettings` row (from before this
/// phase, when Monthly Plan was a single global plan) onto Scott's existing Manual Account, plus
/// the ongoing "every Manual Account has its own `MonthlyPlanSettings` row" guarantee for new
/// accounts. Mirrors this app's own established "safe, idempotent, re-checked on every launch"
/// sweep pattern (e.g. `PlaidTransactionImportService`'s stale-UTC-midnight repair) — never a
/// one-shot flag that could silently skip a row added between runs.
enum MonthlyPlanAccountMigrationService {

    /// The account any account-less legacy row is backfilled onto, and the one whose own Monthly
    /// Plan drives the global `BudgetSettings` auto-calculate write-through (see
    /// `MonthlyPlanView.applyBudgetAutoCalculateIfNeeded`/
    /// `AccountSettingsView.syncBudgetSettingsFromMonthlyPlan`) now that Monthly Plan is no longer
    /// singular — the earliest-created non-archived, non-credit-card Manual Account. Deterministic,
    /// never an arbitrary `.first` off an unsorted fetch. `nil` only when no eligible Manual
    /// Account exists yet (a brand-new install with zero accounts).
    static func primaryAccount(in accounts: [Account]) -> Account? {
        accounts
            .filter { !$0.isArchived && $0.type != .creditCard }
            .min { $0.createdAt < $1.createdAt }
    }

    /// Assigns every account-less `IncomeSource`/`RecurringExpense`/`MonthlyPlanSettings` row to
    /// `primaryAccount(in: accounts)`. A no-op when no eligible Manual Account exists yet — nothing
    /// to backfill onto. Safe to call on every launch: only rows that are STILL account-less are
    /// touched, so this can never re-assign a row the user (or a future feature) deliberately moved
    /// to a different account, and never duplicates work across repeated calls.
    static func backfillLegacyDataIfNeeded(
        accounts: [Account],
        incomeSources: [IncomeSource],
        recurringExpenses: [RecurringExpense],
        monthlyPlanSettingsList: [MonthlyPlanSettings]
    ) {
        guard let target = primaryAccount(in: accounts) else { return }
        for source in incomeSources where source.account == nil {
            source.account = target
            source.updatedAt = .now
        }
        for expense in recurringExpenses where expense.planAccount == nil {
            expense.planAccount = target
            expense.updatedAt = .now
        }
        for settings in monthlyPlanSettingsList where settings.account == nil {
            settings.account = target
            settings.updatedAt = .now
        }
    }

    /// Ensures every non-archived, non-credit-card Manual Account has its own `MonthlyPlanSettings`
    /// row — creating a clean/default one (never a clone of any other account's plan) for whichever
    /// accounts don't have one yet. Safe to call on every launch and immediately after inserting a
    /// new Account; returns whatever it created (empty when every account already had a row).
    @discardableResult
    static func ensureSettingsExistForEveryAccount(
        accounts: [Account],
        monthlyPlanSettingsList: [MonthlyPlanSettings],
        context: ModelContext
    ) -> [MonthlyPlanSettings] {
        var created: [MonthlyPlanSettings] = []
        let eligibleAccounts = accounts.filter { !$0.isArchived && $0.type != .creditCard }
        let accountIdsWithSettings = Set(monthlyPlanSettingsList.compactMap { $0.account?.id })
        for account in eligibleAccounts where !accountIdsWithSettings.contains(account.id) {
            let settings = MonthlyPlanSettings(account: account)
            context.insert(settings)
            created.append(settings)
        }
        return created
    }
}
