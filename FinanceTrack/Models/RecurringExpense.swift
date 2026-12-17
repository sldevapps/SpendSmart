import Foundation
import SwiftData

/// A recurring (or one-time) fixed bill used to plan a month — e.g. rent, a car payment, or
/// insurance. Purely for forecasting: this never creates `FinanceTransaction` records or pays
/// anything on its own. `category`/`paymentAccount` are optional, unidirectional references to
/// the existing `Category`/`Account` models — no relationship changes were made to those models.
@Model
final class RecurringExpense {
    var id: UUID
    var name: String
    var amount: Decimal
    var category: Category?
    var frequency: PlanFrequency
    var timing: PlanTiming
    /// Day of the month this is typically due (1...31), when relevant to `timing`.
    var dayOfMonth: Int?
    /// For `.oneTime` expenses, the specific due date — required for it to count toward any
    /// particular month. For recurring expenses, an optional "next known due date" reference.
    var dueDate: Date?
    var paymentAccount: Account?
    /// Essential bills (rent, insurance) vs. discretionary recurring costs (a subscription) —
    /// shown in the UI as a badge; not used in the money math itself.
    var isEssential: Bool
    var isActive: Bool
    var note: String
    var createdAt: Date
    var updatedAt: Date

    /// The Supabase auth user UUID that locally owns this row on this device. `nil` for any row
    /// created before per-user local data isolation existed (or not yet backfilled) — a `nil`
    /// value must never be treated as "belongs to the current user." Optional in this phase by
    /// design (see `UserDataStoreManager`/`LegacyDataMigrator`); not yet enforced or required.
    var ownerUserID: UUID?

    /// BILL PAYMENT TAGGING — Manual Account register transactions that paid this bill, linked
    /// either automatically by Pay Bills or manually via the "Is this a Bill?" picker on a Manual
    /// Account entry — see `FinanceTransaction.linkedRecurringExpense`'s own header for why a
    /// linked payment never counts twice toward Weekly/Monthly Spending. `.nullify` on delete:
    /// removing this bill must never delete its payment history, only detach it (those payments
    /// then count as ordinary spending going forward, same as any other Manual Account entry).
    @Relationship(deleteRule: .nullify, inverse: \FinanceTransaction.linkedRecurringExpense)
    var billPayments: [FinanceTransaction]? = []

    /// PER-ACCOUNT MONTHLY PLAN PHASE — which Manual Account's Monthly Plan this bill belongs to.
    /// Deliberately a SEPARATE field from `paymentAccount` above, never a repurposing of it —
    /// `paymentAccount` means "which account this bill is usually paid FROM" (a Pay Bills
    /// convenience hint), while `planAccount` means "which account's Monthly Plan owns this bill,"
    /// an entirely different concept; the two may even point at different accounts (e.g. a bill
    /// planned under Checking's Monthly Plan but usually paid from a shared account). Optional,
    /// unidirectional, no relationship change to `Account` itself — same pattern `paymentAccount`
    /// already established. `nil` only for a row that predates this phase and hasn't yet been
    /// backfilled (see `MonthlyPlanAccountMigrationService`).
    var planAccount: Account?

    init(
        id: UUID = UUID(),
        name: String,
        amount: Decimal,
        category: Category? = nil,
        frequency: PlanFrequency = .monthly,
        timing: PlanTiming = .beginningMonth,
        dayOfMonth: Int? = nil,
        dueDate: Date? = nil,
        paymentAccount: Account? = nil,
        isEssential: Bool = true,
        isActive: Bool = true,
        note: String = "",
        createdAt: Date = .now,
        updatedAt: Date = .now,
        ownerUserID: UUID? = nil,
        planAccount: Account? = nil
    ) {
        self.id = id
        self.name = name
        self.amount = amount
        self.category = category
        self.frequency = frequency
        self.timing = timing
        self.dayOfMonth = dayOfMonth
        self.dueDate = dueDate
        self.paymentAccount = paymentAccount
        self.isEssential = isEssential
        self.isActive = isActive
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.ownerUserID = ownerUserID
        self.planAccount = planAccount
    }
}
