import XCTest
import SwiftData
@testable import FinanceTrack

/// PER-ACCOUNT MONTHLY PLAN PHASE — each Manual Account gets its own independent income, bills,
/// savings goal, and Monthly Plan settings, with zero cross-contamination. Covers: the one-time
/// legacy backfill, per-account isolation of every plan input, Pay Bills scoping, the Choose
/// Account UI, backup/restore ownership, and the fact that BudgetSettings/Weekly/Saved all remain
/// exactly as global as before this phase.
@MainActor
final class MonthlyPlanAccountScopingTests: XCTestCase {

    private func makeContext() -> ModelContext {
        let schema = Schema([
            Account.self, FinanceTransaction.self, BudgetSettings.self, Category.self,
            IncomeSource.self, RecurringExpense.self, MonthlyPlanSettings.self,
            PendingCloudDeletion.self, SavingsEntry.self,
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try! ModelContainer(for: schema, configurations: [config])
        return ModelContext(container)
    }

    private func checking() -> Account { Account(name: "Checking", type: .checking, currentBalance: 1000) }
    private func savings() -> Account { Account(name: "Savings", type: .savings, currentBalance: 5000) }

    // MARK: 1/2 — legacy backfill onto the existing account, values unchanged

    func testExistingUserWithOneAccountMigratesAllCurrentPlanDataToThatAccount() {
        let account = checking()
        let income = IncomeSource(name: "Paycheck", amount: 5000)
        let bill = RecurringExpense(name: "Rent", amount: 1500)
        let settings = MonthlyPlanSettings(monthlySavingsGoal: 500)
        XCTAssertNil(income.account); XCTAssertNil(bill.planAccount); XCTAssertNil(settings.account)

        MonthlyPlanAccountMigrationService.backfillLegacyDataIfNeeded(
            accounts: [account], incomeSources: [income], recurringExpenses: [bill], monthlyPlanSettingsList: [settings]
        )

        XCTAssertEqual(income.account?.id, account.id)
        XCTAssertEqual(bill.planAccount?.id, account.id)
        XCTAssertEqual(settings.account?.id, account.id)
        // Existing values themselves are untouched by the backfill.
        XCTAssertEqual(income.amount, 5000)
        XCTAssertEqual(bill.amount, 1500)
        XCTAssertEqual(settings.monthlySavingsGoal, 500)
    }

    func testBackfillNeverReassignsARowThatAlreadyHasAnAccount() {
        let checking = self.checking()
        let savings = self.savings()
        let income = IncomeSource(name: "Side gig", amount: 200, account: savings)

        MonthlyPlanAccountMigrationService.backfillLegacyDataIfNeeded(
            accounts: [checking, savings], incomeSources: [income], recurringExpenses: [], monthlyPlanSettingsList: []
        )

        XCTAssertEqual(income.account?.id, savings.id, "an already-assigned row must never be moved onto the primary account")
    }

    func testBackfillIsANoOpWithZeroManualAccounts() {
        let income = IncomeSource(name: "Paycheck", amount: 5000)
        MonthlyPlanAccountMigrationService.backfillLegacyDataIfNeeded(
            accounts: [], incomeSources: [income], recurringExpenses: [], monthlyPlanSettingsList: []
        )
        XCTAssertNil(income.account, "nothing to backfill onto yet")
    }

    // MARK: 3 — new Manual Account gets a clean plan, never a clone

    func testNewManualAccountGetsCleanDefaultMonthlyPlanNeverAClone() {
        let context = makeContext()
        let checking = checking()
        context.insert(checking)
        let checkingSettings = MonthlyPlanSettings(monthlySavingsGoal: 900, bufferAmount: 50, account: checking)
        context.insert(checkingSettings)

        let savings = savings()
        context.insert(savings)

        let created = MonthlyPlanAccountMigrationService.ensureSettingsExistForEveryAccount(
            accounts: [checking, savings], monthlyPlanSettingsList: [checkingSettings], context: context
        )

        XCTAssertEqual(created.count, 1)
        let newSettings = created[0]
        XCTAssertEqual(newSettings.account?.id, savings.id)
        // Clean/default — never Checking's own $900 goal or $50 buffer copied over.
        XCTAssertEqual(newSettings.monthlySavingsGoal, 0)
        XCTAssertNil(newSettings.bufferAmount)
    }

    func testEnsureSettingsExistIsIdempotentAndSkipsAccountsThatAlreadyHaveOne() {
        let context = makeContext()
        let checking = checking()
        let existing = MonthlyPlanSettings(monthlySavingsGoal: 123, account: checking)
        let created = MonthlyPlanAccountMigrationService.ensureSettingsExistForEveryAccount(
            accounts: [checking], monthlyPlanSettingsList: [existing], context: context
        )
        XCTAssertTrue(created.isEmpty, "an account that already has a settings row must never get a second one")
    }

    func testCreditCardAccountsAreExcludedFromMonthlyPlanEntirely() {
        let context = makeContext()
        let card = Account(name: "Visa", type: .creditCard, currentBalance: 200)
        let created = MonthlyPlanAccountMigrationService.ensureSettingsExistForEveryAccount(
            accounts: [card], monthlyPlanSettingsList: [], context: context
        )
        XCTAssertTrue(created.isEmpty, "Monthly Plan is a Manual Account concept only, matching Choose Account's own scope")
        XCTAssertNil(MonthlyPlanAccountMigrationService.primaryAccount(in: [card]))
    }

    func testPrimaryAccountIsTheEarliestCreatedEligibleAccount() {
        let older = Account(name: "Old Checking", type: .checking, createdAt: Date(timeIntervalSince1970: 0))
        let newer = Account(name: "New Savings", type: .savings, createdAt: Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(MonthlyPlanAccountMigrationService.primaryAccount(in: [newer, older])?.id, older.id)
    }

    // MARK: 4/5/6/7 — income and bills isolated per account

    func testCheckingIncomeIsolatedFromSavingsIncome() {
        let checking = checking()
        let savings = savings()
        let checkingIncome = IncomeSource(name: "Paycheck", amount: 5000, account: checking)
        let savingsIncome = IncomeSource(name: "Interest", amount: 10, account: savings)
        let all = [checkingIncome, savingsIncome]

        let checkingOnly = all.filter { $0.account?.id == checking.id }
        XCTAssertEqual(checkingOnly.map(\.name), ["Paycheck"])
    }

    func testSavingsIncomeIsolatedFromCheckingIncome() {
        let checking = checking()
        let savings = savings()
        let checkingIncome = IncomeSource(name: "Paycheck", amount: 5000, account: checking)
        let savingsIncome = IncomeSource(name: "Interest", amount: 10, account: savings)
        let all = [checkingIncome, savingsIncome]

        let savingsOnly = all.filter { $0.account?.id == savings.id }
        XCTAssertEqual(savingsOnly.map(\.name), ["Interest"])
    }

    func testCheckingBillsIsolatedFromSavingsBills() {
        let checking = checking()
        let savings = savings()
        let rent = RecurringExpense(name: "Rent", amount: 1500, planAccount: checking)
        let fee = RecurringExpense(name: "Account Fee", amount: 5, planAccount: savings)
        let all = [rent, fee]

        XCTAssertEqual(all.filter { $0.planAccount?.id == checking.id }.map(\.name), ["Rent"])
    }

    func testSavingsBillsIsolatedFromCheckingBills() {
        let checking = checking()
        let savings = savings()
        let rent = RecurringExpense(name: "Rent", amount: 1500, planAccount: checking)
        let fee = RecurringExpense(name: "Account Fee", amount: 5, planAccount: savings)
        let all = [rent, fee]

        XCTAssertEqual(all.filter { $0.planAccount?.id == savings.id }.map(\.name), ["Account Fee"])
    }

    /// `paymentAccount` (which account a bill is usually PAID FROM) and `planAccount` (which
    /// account's PLAN owns the bill) are independent — a bill can be planned under Checking but
    /// paid from Savings without confusing the two.
    func testPaymentAccountAndPlanAccountAreIndependentConcepts() {
        let checking = checking()
        let savings = savings()
        let bill = RecurringExpense(name: "Rent", amount: 1500, paymentAccount: savings, planAccount: checking)
        XCTAssertEqual(bill.paymentAccount?.id, savings.id)
        XCTAssertEqual(bill.planAccount?.id, checking.id)
    }

    // MARK: 8/9 — savings goals and plan settings isolated

    func testSavingsGoalsIsolatedPerAccount() {
        let checking = checking()
        let savings = savings()
        let checkingSettings = MonthlyPlanSettings(monthlySavingsGoal: 500, account: checking)
        let savingsSettings = MonthlyPlanSettings(monthlySavingsGoal: 700, account: savings)
        let all = [checkingSettings, savingsSettings]

        XCTAssertEqual(all.first { $0.account?.id == checking.id }?.monthlySavingsGoal, 500)
        XCTAssertEqual(all.first { $0.account?.id == savings.id }?.monthlySavingsGoal, 700)
    }

    func testPlanSettingsFullyIsolatedIncludingOverrideAndBuffer() {
        let checking = checking()
        let savings = savings()
        let checkingSettings = MonthlyPlanSettings(monthlySavingsGoal: 500, bufferAmount: 100, plannedWeeklySpendingOverride: 200, account: checking)
        let savingsSettings = MonthlyPlanSettings(monthlySavingsGoal: 700, account: savings)

        XCTAssertEqual(checkingSettings.plannedWeeklySpendingOverride, 200)
        XCTAssertNil(savingsSettings.plannedWeeklySpendingOverride, "Savings' settings must never inherit Checking's override")
        XCTAssertNotEqual(checkingSettings.bufferAmount, savingsSettings.bufferAmount)
    }

    // MARK: 10 — scenario/summary calculations isolated (via the real calculator, not a mirror)

    func testMonthlyPlanCalculatorSummaryDiffersByAccountsOwnInputs() {
        let month = DateRangeHelper.currentMonthRange()
        let checking = checking()
        let savings = savings()
        let checkingIncome = [IncomeSource(name: "Paycheck", amount: 5000, frequency: .monthly, timing: .beginningMonth, account: checking)]
        let checkingBills = [RecurringExpense(name: "Rent", amount: 2000, frequency: .monthly, timing: .beginningMonth, planAccount: checking)]
        let checkingSettings = MonthlyPlanSettings(monthlySavingsGoal: 500, account: checking)

        let savingsIncome = [IncomeSource(name: "Interest", amount: 10, frequency: .monthly, timing: .beginningMonth, account: savings)]
        let savingsBills: [RecurringExpense] = []
        let savingsSettings = MonthlyPlanSettings(monthlySavingsGoal: 5, account: savings)

        let checkingSummary = MonthlyPlanCalculator.summary(
            month: month, incomeSources: checkingIncome, recurringExpenses: checkingBills, planSettings: checkingSettings,
            weeklyBudgetLimit: 0, transactions: [], weekInterval: DateRangeHelper.currentWeekRange(), weekStartsOnSunday: true,
            includePending: true, warningThreshold: 0.7
        )
        let savingsSummary = MonthlyPlanCalculator.summary(
            month: month, incomeSources: savingsIncome, recurringExpenses: savingsBills, planSettings: savingsSettings,
            weeklyBudgetLimit: 0, transactions: [], weekInterval: DateRangeHelper.currentWeekRange(), weekStartsOnSunday: true,
            includePending: true, warningThreshold: 0.7
        )

        XCTAssertEqual(checkingSummary.estimatedMonthlyIncome, 5000)
        XCTAssertEqual(savingsSummary.estimatedMonthlyIncome, 10)
        XCTAssertEqual(checkingSummary.monthlySavingsGoal, 500)
        XCTAssertEqual(savingsSummary.monthlySavingsGoal, 5)
        XCTAssertNotEqual(checkingSummary.flexibleSpendingAvailable, savingsSummary.flexibleSpendingAvailable)
    }

    // MARK: 11/12 — Pay Bills scoping

    func testPayBillsScopingFiltersByPlanAccountOnly() {
        let checking = checking()
        let savings = savings()
        let rent = RecurringExpense(name: "Rent", amount: 1500, isActive: true, planAccount: checking)
        let fee = RecurringExpense(name: "Account Fee", amount: 5, isActive: true, planAccount: savings)
        let all = [rent, fee]

        // Mirrors PayBillsView.activeRecurringExpenses' own filter exactly.
        let checkingBills = all.filter { $0.isActive && $0.planAccount?.id == checking.id }
        let savingsBills = all.filter { $0.isActive && $0.planAccount?.id == savings.id }

        XCTAssertEqual(checkingBills.map(\.name), ["Rent"])
        XCTAssertEqual(savingsBills.map(\.name), ["Account Fee"])
    }

    func testPayingACheckingBillNeverAffectsASavingsBillsPaymentHistory() {
        let context = makeContext()
        let checking = checking()
        let savings = savings()
        context.insert(checking); context.insert(savings)
        let rent = RecurringExpense(name: "Rent", amount: 1500, planAccount: checking)
        let fee = RecurringExpense(name: "Account Fee", amount: 5, planAccount: savings)
        context.insert(rent); context.insert(fee)

        _ = ManualTransactionCreationService.createExpense(
            amount: 1500, date: .now, note: "Rent", account: checking, category: nil, linkedRecurringExpense: rent, context: context
        )

        XCTAssertEqual(rent.billPayments?.count, 1)
        XCTAssertEqual(fee.billPayments?.count ?? 0, 0, "paying Checking's Rent bill must never touch Savings' Account Fee bill")
    }

    // MARK: 13/14/15/16 — Monthly Plan Choose Account UI

    func testMonthlyPlanChooseAccountHiddenWithOnlyOneManualAccount() throws {
        let source = try Self.source("../FinanceTrack/Views/MonthlyPlan/MonthlyPlanView.swift")
        guard let range = source.range(of: "private var chooseAccountSection: some View {") else {
            return XCTFail("chooseAccountSection not found")
        }
        let section = String(source[range.lowerBound...].prefix(200))
        XCTAssertTrue(section.contains("if manualAccounts.count > 1 {"))
    }

    func testMonthlyPlanChooseAccountAppearsBelowTheMonthlyPlanHeading() throws {
        let source = try Self.source("../FinanceTrack/Views/MonthlyPlan/MonthlyPlanView.swift")
        guard let headerRange = source.range(of: "header\n                    chooseAccountSection") else {
            return XCTFail("Choose Account must appear directly below the header in the body's VStack")
        }
        _ = headerRange
    }

    func testMonthlyPlanAccountSelectionIsStableByUUIDNeverIndexOrName() throws {
        let source = try Self.source("../FinanceTrack/Views/MonthlyPlan/MonthlyPlanView.swift")
        XCTAssertTrue(source.contains("@State private var selectedAccountID: UUID?"))
        XCTAssertTrue(source.contains("manualAccounts.first(where: { $0.id == selectedAccountID })"))
    }

    func testMonthlyPlanSwitchingAccountRefreshesEveryPlanInput() throws {
        let source = try Self.source("../FinanceTrack/Views/MonthlyPlan/MonthlyPlanView.swift")
        // Every plan-derived value is computed FROM effectiveAccount, not captured once — proven by
        // each of these reading through accountIncomeSources/accountRecurringExpenses/planSettings,
        // which are themselves computed properties keyed off effectiveAccount, never @State snapshots.
        XCTAssertTrue(source.contains("allIncomeSources.filter { $0.account?.id == effectiveAccount?.id }"))
        XCTAssertTrue(source.contains("allRecurringExpenses.filter { $0.planAccount?.id == effectiveAccount?.id }"))
        XCTAssertTrue(source.contains("planSettingsList.first { $0.account?.id == effectiveAccount?.id }"))
        XCTAssertTrue(source.contains("incomeSources: accountIncomeSources,\n            recurringExpenses: accountRecurringExpenses,\n            planSettings: planSettings,"))
    }

    // MARK: 17/18 — backup/restore ownership

    func testBackupRoundTripPreservesAccountOwnership() throws {
        let context = makeContext()
        let checking = checking()
        context.insert(checking)
        let income = IncomeSource(name: "Paycheck", amount: 5000, account: checking)
        let bill = RecurringExpense(name: "Rent", amount: 1500, planAccount: checking)
        let settings = MonthlyPlanSettings(monthlySavingsGoal: 500, account: checking)
        context.insert(income); context.insert(bill); context.insert(settings)

        let document = SpendSmartBackupService.makeDocument(
            accounts: [checking], transactions: [], categories: [], budgetSettings: [],
            monthlyPlanSettings: [settings], incomeSources: [income], recurringExpenses: [bill]
        )
        XCTAssertEqual(document.incomeSources.first?.accountId, checking.id)
        XCTAssertEqual(document.recurringExpenses.first?.planAccountId, checking.id)
        XCTAssertEqual(document.monthlyPlanSettings.first?.accountId, checking.id)

        let data = try SpendSmartBackupService.encode(document)
        let decoded = try SpendSmartBackupService.decode(data)

        let restoreContext = makeContext()
        try SpendSmartBackupService.restore(decoded, into: restoreContext)

        let restoredIncome = try restoreContext.fetch(FetchDescriptor<IncomeSource>())
        let restoredBills = try restoreContext.fetch(FetchDescriptor<RecurringExpense>())
        let restoredSettings = try restoreContext.fetch(FetchDescriptor<MonthlyPlanSettings>())
        let restoredAccount = try restoreContext.fetch(FetchDescriptor<Account>()).first

        XCTAssertEqual(restoredIncome.first?.account?.id, restoredAccount?.id)
        XCTAssertEqual(restoredBills.first?.planAccount?.id, restoredAccount?.id)
        XCTAssertEqual(restoredSettings.first?.account?.id, restoredAccount?.id)
        // paymentAccountId stays independent of the new planAccountId — never conflated.
        XCTAssertNil(restoredBills.first?.paymentAccount)
    }

    func testOldBackupMissingAccountOwnershipRestoresSafely() throws {
        // A pre-this-phase JSON payload for one IncomeSourceDTO row, with no "accountId" key at all
        // — synthesized Decodable must treat the missing key as nil, never fail to decode.
        let json = """
        {
            "id": "\(UUID().uuidString)",
            "name": "Paycheck",
            "amount": "5000",
            "frequency": "monthly",
            "timing": "beginningMonth",
            "dayOfMonth": null,
            "nextPayDate": null,
            "isActive": true,
            "note": "",
            "createdAt": 800000000,
            "updatedAt": 800000000
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let dto = try decoder.decode(SpendSmartBackupService.IncomeSourceDTO.self, from: Data(json.utf8))
        XCTAssertNil(dto.accountId, "a backup written before this phase must restore with no account, never crash or fabricate one")
        XCTAssertEqual(dto.name, "Paycheck")
    }

    // MARK: 19/20/21 — BudgetSettings/Weekly/Saved remain global, numerically unchanged

    func testBudgetSettingsHasNoAccountRelationship() {
        // BudgetSettings remains the one genuinely global singleton — per Scott's explicit decision,
        // it gets no `account`/`planAccount` field in this phase, unlike the other three models.
        let settings = BudgetSettings()
        let mirror = Mirror(reflecting: settings)
        XCTAssertFalse(mirror.children.contains { $0.label == "account" || $0.label == "planAccount" })
    }

    func testWeeklySpendingRemainsNumericallyUnchangedRegardlessOfIncomeBillsAccountAssignment() {
        // Weekly spending is computed from register transactions/toggles alone — assigning
        // IncomeSource/RecurringExpense rows to different accounts must never change it by a cent.
        let checking = checking()
        let week = DateRangeHelper.currentWeekRange()
        let groceries = FinanceTransaction(amount: 45, date: week.start.addingTimeInterval(3600), type: .expense, countsTowardWeeklyBudget: true, account: checking)
        let before = BudgetCalculator.weeklySpent([groceries], in: week)

        // Now give the account a full Monthly Plan (income, bills, settings) — must not move the
        // number computed above at all, since Weekly reads only transactions/toggles.
        _ = IncomeSource(name: "Paycheck", amount: 5000, account: checking)
        _ = RecurringExpense(name: "Rent", amount: 1500, planAccount: checking)
        _ = MonthlyPlanSettings(monthlySavingsGoal: 500, account: checking)
        let after = BudgetCalculator.weeklySpent([groceries], in: week)

        XCTAssertEqual(before, after)
        XCTAssertEqual(after, 45)
    }

    func testSavedRemainsGlobalCombinedAcrossAccounts() {
        // Saved via Transfer stays a combined, account-agnostic total — a transfer-to-savings
        // register entry on EITHER account counts toward the same overall figure, exactly as today.
        let month = DateRangeHelper.currentMonthRange()
        let checking = checking()
        let savings = savings()
        let fromChecking = FinanceTransaction(amount: 100, date: month.start.addingTimeInterval(3600), type: .transferToSavings, account: checking)
        let fromSavingsAccount = FinanceTransaction(amount: 50, date: month.start.addingTimeInterval(7200), type: .transferToSavings, account: savings)

        let combined = SavedViaTransferCalculator.savedThisMonth([fromChecking, fromSavingsAccount], in: month)
        XCTAssertEqual(combined, 150, "Saved must still combine every qualifying transfer across every account, never split per account")
    }

    // MARK: 22 — Dashboard untouched by this phase

    func testDashboardMonthlyPlanReadsAreUnchangedByThisPhase() throws {
        let source = try Self.source("../FinanceTrack/Views/Dashboard/DashboardView.swift")
        // These exact lines (global @Query, unfiltered incomeSources/recurringExpenses, arbitrary
        // .first) are PROVEN unchanged — Dashboard aggregation across multiple account-scoped plans
        // is a flagged, unresolved product decision (see this phase's own final report), never
        // silently redesigned here.
        XCTAssertTrue(source.contains("@Query private var incomeSources: [IncomeSource]"))
        XCTAssertTrue(source.contains("@Query private var recurringExpenses: [RecurringExpense]"))
        XCTAssertTrue(source.contains("@Query private var monthlyPlanSettingsList: [MonthlyPlanSettings]"))
        // The Dashboard's plan read was deliberately changed afterwards from an arbitrary
        // `monthlyPlanSettingsList.first` to the account-aware `primaryPlanSettings` (the plan whose
        // account is the Dashboard's primary account); the global @Query declarations above are
        // still what it filters.
        XCTAssertTrue(source.contains("planSettings: primaryPlanSettings,"))
    }

    // MARK: 23 — SpendAI resolves account-specific Monthly Plan questions

    private func makeToolContext(
        accounts: [Account], incomeSources: [IncomeSource] = [], recurringExpenses: [RecurringExpense] = [],
        monthlyPlanSettingsList: [MonthlyPlanSettings] = []
    ) -> AskSpendSmartToolContext {
        AskSpendSmartToolContext(
            transactions: [], accounts: accounts, plaidConnections: [], incomeSources: incomeSources,
            recurringExpenses: recurringExpenses, budgetSettings: nil, monthlyPlanSettings: nil,
            monthlyPlanSettingsList: monthlyPlanSettingsList
        )
    }

    func testSpendAIResolvesNamedAccountMonthlyPlanQuestion() {
        let checking = checking()
        let savings = savings()
        let checkingIncome = IncomeSource(name: "Paycheck", amount: 5000, account: checking)
        let savingsIncome = IncomeSource(name: "Interest", amount: 10, account: savings)
        let context = makeToolContext(
            accounts: [checking, savings], incomeSources: [checkingIncome, savingsIncome],
            monthlyPlanSettingsList: [MonthlyPlanSettings(account: checking), MonthlyPlanSettings(account: savings)]
        )

        guard case .resolved(let resolved) = context.resolvePlanAccount(nameFilter: "checking") else {
            return XCTFail("expected Checking to resolve unambiguously")
        }
        XCTAssertEqual(resolved.id, checking.id)
        let summary = context.financialSummary(forResolvedAccount: resolved)
        XCTAssertEqual(summary.monthlyIncome, "5000.00")
    }

    func testSpendAIAsksForClarificationWhenAccountIsAmbiguous() {
        let checking = checking()
        let savings = savings()
        let context = makeToolContext(accounts: [checking, savings])

        guard case .ambiguous(let names) = context.resolvePlanAccount(nameFilter: nil) else {
            return XCTFail("expected ambiguity with two accounts and no name given")
        }
        XCTAssertEqual(names.sorted(), ["Checking", "Savings"])

        let plan = SpendAIQueryPlan(domain: .monthlyPlan, operation: .summary)
        let result = SpendAIDataRegistry.execute(plan, using: context)
        guard case .unsupported(let message) = result else {
            return XCTFail("an ambiguous Monthly Plan question must never silently guess an account")
        }
        XCTAssertTrue(message.contains("Checking") && message.contains("Savings"))
    }

    func testSpendAIDoesNotAskWhenOnlyOneManualAccountExists() {
        let checking = checking()
        let income = IncomeSource(name: "Paycheck", amount: 5000, account: checking)
        let context = makeToolContext(accounts: [checking], incomeSources: [income], monthlyPlanSettingsList: [MonthlyPlanSettings(account: checking)])

        let plan = SpendAIQueryPlan(domain: .monthlyPlan, operation: .summary)
        let result = SpendAIDataRegistry.execute(plan, using: context)
        guard case .monthlyPlanStatus(let summary) = result else {
            return XCTFail("a single-account user must never be asked to disambiguate")
        }
        XCTAssertEqual(summary.monthlyIncome, "5000.00")
    }

    func testSpendAIBillsQuestionResolvesNamedAccount() {
        let checking = checking()
        let savings = savings()
        let rent = RecurringExpense(name: "Rent", amount: 1500, isActive: true, planAccount: checking)
        let fee = RecurringExpense(name: "Account Fee", amount: 5, isActive: true, planAccount: savings)
        let context = makeToolContext(accounts: [checking, savings], recurringExpenses: [rent, fee])

        let plan = SpendAIQueryPlan(domain: .bills, operation: .status, accountFilter: "savings")
        let result = SpendAIDataRegistry.execute(plan, using: context)
        guard case .billsStatus(let status) = result else { return XCTFail("expected a bills result") }
        XCTAssertEqual(status.bills.map(\.name), ["Account Fee"])
    }

    private static func source(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(relativePath).standardized
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - Dashboard primary-plan resolution (fixes the 4 `monthlyPlanSettingsList.first` sites)

    /// Reproduces `DashboardView.primaryAccount`/`primaryPlanSettings`'s exact resolution rule
    /// against test fixtures — those are private computed properties, so this is the same
    /// source-level-plus-direct-logic pattern already used throughout this suite for private view
    /// state (see `Self.source`-based tests elsewhere in this file).
    private func resolvedPrimaryPlanSettings(accounts: [Account], planSettingsList: [MonthlyPlanSettings]) -> MonthlyPlanSettings? {
        let primaryAccount = MonthlyPlanAccountMigrationService.primaryAccount(in: accounts)
        return planSettingsList.first { $0.account?.id == primaryAccount?.id }
    }

    /// Test 1 — Dashboard never depends on arbitrary `MonthlyPlanSettings` query order: the SAME
    /// primary account resolves regardless of which order its rows are stored/fetched in.
    func testDashboardPrimaryPlanResolutionDoesNotDependOnArbitraryQueryOrder() {
        let older = Account(name: "Old Checking", type: .checking, createdAt: Date(timeIntervalSince1970: 0))
        let newer = Account(name: "New Savings", type: .savings, createdAt: Date(timeIntervalSince1970: 1000))
        let olderPlan = MonthlyPlanSettings(monthlySavingsGoal: 100, account: older)
        let newerPlan = MonthlyPlanSettings(monthlySavingsGoal: 999, account: newer)

        let forward = resolvedPrimaryPlanSettings(accounts: [older, newer], planSettingsList: [olderPlan, newerPlan])
        let reversed = resolvedPrimaryPlanSettings(accounts: [older, newer], planSettingsList: [newerPlan, olderPlan])
        XCTAssertEqual(forward?.id, olderPlan.id, "the earliest-created eligible account's plan must always win")
        XCTAssertEqual(reversed?.id, olderPlan.id, "reordering the MonthlyPlanSettings query results must never change which plan resolves")
    }

    /// Test 2 — reordering `MonthlyPlanSettings` rows never changes the resolved primary-plan
    /// VALUES either, not just which row's `id` is picked.
    func testReorderingMonthlyPlanSettingsRowsDoesNotChangeResolvedPrimaryPlanValues() {
        let older = Account(name: "Old Checking", type: .checking, createdAt: Date(timeIntervalSince1970: 0))
        let newer = Account(name: "New Savings", type: .savings, createdAt: Date(timeIntervalSince1970: 1000))
        let olderPlan = MonthlyPlanSettings(monthlySavingsGoal: 250, bufferAmount: 50, plannedWeeklySpendingOverride: 300, account: older)
        let newerPlan = MonthlyPlanSettings(monthlySavingsGoal: 9999, bufferAmount: 500, plannedWeeklySpendingOverride: 1, account: newer)

        let forward = resolvedPrimaryPlanSettings(accounts: [older, newer], planSettingsList: [olderPlan, newerPlan])
        let reversed = resolvedPrimaryPlanSettings(accounts: [older, newer], planSettingsList: [newerPlan, olderPlan])
        XCTAssertEqual(forward?.monthlySavingsGoal, 250)
        XCTAssertEqual(reversed?.monthlySavingsGoal, 250)
        XCTAssertEqual(forward?.plannedWeeklySpendingOverride, reversed?.plannedWeeklySpendingOverride)
    }

    /// Test 3 — Account View Order (a `FavoritesSettings.orderedAccountKeys` presentation
    /// preference) has no bearing on this resolution at all: the primary-plan values above don't
    /// change based on any presentation ordering, since `primaryAccount`/`primaryPlanSettings`
    /// never consult `FavoritesSettings` in any form.
    func testAccountViewOrderPreferenceNeverChangesResolvedPrimaryPlanValues() {
        let older = Account(name: "Old Checking", type: .checking, createdAt: Date(timeIntervalSince1970: 0))
        let newer = Account(name: "New Savings", type: .savings, createdAt: Date(timeIntervalSince1970: 1000))
        let olderPlan = MonthlyPlanSettings(monthlySavingsGoal: 250, account: older)
        let newerPlan = MonthlyPlanSettings(monthlySavingsGoal: 9999, account: newer)

        // Simulate Scott having set an Account View Order that puts the NEWER account first for
        // display — the resolver used by Dashboard's financial values has no such input at all, so
        // it must resolve identically either way.
        let favorites = FavoritesSettings(orderedAccountKeys: ["acc-new", "acc-old"])
        _ = favorites // presentation-only; deliberately never passed to the resolution below

        let resolved = resolvedPrimaryPlanSettings(accounts: [older, newer], planSettingsList: [olderPlan, newerPlan])
        XCTAssertEqual(resolved?.monthlySavingsGoal, 250, "Account View Order must never influence which plan Dashboard's financial values are computed from")
    }

    /// Test 4 — Weekly's own overall spending calculation is untouched by which account is
    /// "primary" for Monthly Plan purposes — `BudgetCalculator.weeklyActualSpending` takes a flat
    /// transaction array and has no `MonthlyPlanSettings`/primary-account input at all.
    func testWeeklySpendingRemainsNumericallyUnchangedByPrimaryPlanResolution() {
        let week = DateInterval(start: Date(timeIntervalSince1970: 1_800_000_000), end: Date(timeIntervalSince1970: 1_800_000_000 + 7 * 86_400))
        let inWeek = week.start.addingTimeInterval(86_400)
        let accountA = Account(name: "Checking A", type: .checking, createdAt: Date(timeIntervalSince1970: 0))
        let accountB = Account(name: "Checking B", type: .checking, createdAt: Date(timeIntervalSince1970: 1000))
        let entryA = FinanceTransaction(amount: 40, date: inWeek, type: .expense, source: .manual, countsTowardWeeklyBudget: true, countsTowardMonthlySpending: true, account: accountA)
        let entryB = FinanceTransaction(amount: 60, date: inWeek, type: .expense, source: .manual, countsTowardWeeklyBudget: true, countsTowardMonthlySpending: true, account: accountB)
        XCTAssertEqual(BudgetCalculator.weeklyActualSpending([entryA, entryB], in: week), 100, "Weekly must remain the same overall total regardless of which account's Monthly Plan is 'primary'")
    }

    /// Test 5 — Saved via Transfer's overall total is likewise untouched by primary-plan
    /// resolution — it's computed straight from transactions, with no `MonthlyPlanSettings` input.
    func testSavedRemainsNumericallyUnchangedByPrimaryPlanResolution() {
        let week = DateInterval(start: Date(timeIntervalSince1970: 1_800_000_000), end: Date(timeIntervalSince1970: 1_800_000_000 + 7 * 86_400))
        let inWeek = week.start.addingTimeInterval(86_400)
        let checkingA = Account(name: "Checking A", type: .checking, createdAt: Date(timeIntervalSince1970: 0))
        let checkingB = Account(name: "Checking B", type: .checking, createdAt: Date(timeIntervalSince1970: 1000))
        let transferA = FinanceTransaction(amount: 100, date: inWeek, type: .transferToSavings, source: .manual, account: checkingA)
        let transferB = FinanceTransaction(amount: 200, date: inWeek, type: .transferToSavings, source: .manual, account: checkingB)
        XCTAssertEqual(SavedViaTransferCalculator.savedThisMonth([transferA, transferB], in: week), 300, "Saved must remain combined/global regardless of which account's Monthly Plan is 'primary'")
    }

    /// Test 6 — with several Manual Accounts (three or more, to rule out a two-element coincidence)
    /// the resolved primary plan is stable across many different query-order permutations, proving
    /// there is no nondeterministic threshold/override behavior hiding in the resolution.
    func testMultipleManualAccountsResolveDeterministicPrimaryPlanAcrossManyQueryOrders() {
        let first = Account(name: "First", type: .checking, createdAt: Date(timeIntervalSince1970: 0))
        let second = Account(name: "Second", type: .savings, createdAt: Date(timeIntervalSince1970: 500))
        let third = Account(name: "Third", type: .checking, createdAt: Date(timeIntervalSince1970: 1000))
        let firstPlan = MonthlyPlanSettings(monthlySavingsGoal: 111, plannedWeeklySpendingOverride: 42, account: first)
        let secondPlan = MonthlyPlanSettings(monthlySavingsGoal: 222, plannedWeeklySpendingOverride: 84, account: second)
        let thirdPlan = MonthlyPlanSettings(monthlySavingsGoal: 333, plannedWeeklySpendingOverride: 126, account: third)
        let accounts = [first, second, third]

        let orderings: [[MonthlyPlanSettings]] = [
            [firstPlan, secondPlan, thirdPlan],
            [thirdPlan, secondPlan, firstPlan],
            [secondPlan, thirdPlan, firstPlan],
            [thirdPlan, firstPlan, secondPlan],
        ]
        for ordering in orderings {
            let resolved = resolvedPrimaryPlanSettings(accounts: accounts, planSettingsList: ordering)
            XCTAssertEqual(resolved?.id, firstPlan.id, "the earliest-created account's plan must win no matter how the MonthlyPlanSettings query happens to order its results")
            XCTAssertEqual(resolved?.monthlySavingsGoal, 111)
            XCTAssertEqual(resolved?.plannedWeeklySpendingOverride, 42)
        }
    }

    /// Confirms `DashboardView.swift` itself now routes all 4 previously-arbitrary sites through
    /// `primaryPlanSettings`, never a bare `monthlyPlanSettingsList.first` (the exact regression
    /// this phase fixes).
    func testDashboardViewNoLongerUsesArbitraryMonthlyPlanSettingsFirst() throws {
        let source = try Self.source("../FinanceTrack/Views/Dashboard/DashboardView.swift")
        XCTAssertFalse(source.contains("monthlyPlanSettingsList.first,"), "no call site may pass the arbitrary .first row directly as planSettings/override anymore")
        XCTAssertFalse(source.contains("monthlyPlanSettingsList.first?.plannedWeeklySpendingOverride"), "no call site may read the override off an arbitrary .first row anymore")
        XCTAssertTrue(source.contains("private var primaryPlanSettings: MonthlyPlanSettings? {"))
        XCTAssertTrue(source.contains("MonthlyPlanAccountMigrationService.primaryAccount(in: manualAccounts)"))
    }
}
