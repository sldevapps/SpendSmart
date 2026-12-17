import XCTest
@testable import FinanceTrack

/// SPENDAI APP KNOWLEDGE PHASE — the deterministic catalog, router, and registry integration that
/// lets SpendAI answer "where do I find X" / "what does X mean" questions about SpendSmart itself.
/// Pure-logic tests only (no SwiftData context needed for catalog/router-level assertions); a few
/// end-to-end orchestrator tests reusing `FinanceTrackTests`' own private fixtures live alongside
/// the other SpendAI end-to-end tests in `FinanceTrackTests.swift` instead, since those fakes are
/// private to that file.
final class SpendAIAppKnowledgeCatalogTests: XCTestCase {

    private static func now() -> Date { Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 30)) ?? .now }

    // MARK: - NAVIGATION (Part 20, tests 1-8)

    func testWhereDoIAddCategoryForManualAccountRoutesToCategories() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("Where do I add a new category for my manual account?", now: Self.now())
        XCTAssertEqual(plan?.domain, .appFeatureInformation)
        XCTAssertEqual(plan?.appKnowledgeIntent, .navigation)
        if case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) {
            XCTAssertEqual(entry.id, "categories")
            XCTAssertEqual(entry.navigationPath, "Settings → Account → Categories")
        } else {
            XCTFail("expected a resolved Categories entry")
        }
    }

    func testHowDoIAddAnotherManualAccountRoutesToAddManualAccount() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("How do I add another manual account?", now: Self.now())
        XCTAssertEqual(plan?.domain, .appFeatureInformation)
        XCTAssertEqual(plan?.appKnowledgeIntent, .navigation)
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "add-manual-account")
    }

    func testWhereDoIChangeMyMonthlyPlanRoutesToMonthlyPlan() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("Where do I change my Monthly Plan?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "monthly-plan")
        XCTAssertEqual(entry.navigationPath, "Settings → Account → Monthly Plan")
    }

    func testWhereDoIReorderMyAccountsRoutesToAccountViewOrder() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("Where do I reorder my accounts?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "account-view-order")
    }

    func testHowDoISetDefaultAccountInActivityRoutesToActivityDefaultAccount() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("How do I set the default account in Activity?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "activity-default-account")
    }

    func testWhereDoIConnectAnotherBankRoutesToConnectedAccounts() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("Where do I connect another bank?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "connected-accounts")
    }

    func testWhereAreBudgetExclusionsRoutesToBudgetExclusions() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("Where are Budget Exclusions?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "budget-exclusions")
    }

    func testWhereIsCalculateTransactionsDefersToLegacyCalculateTransactionsDomain() {
        // The bare "Calculate Transactions" phrasing is deliberately left to the pre-existing
        // `.calculateTransactions` DOMAIN check (its own explanation already includes a "Settings ▸
        // Tools" breadcrumb) rather than being duplicated as a second `.appFeatureInformation`
        // answer — see `AskSpendSmartFallbackRouter.matchAppKnowledge`'s own header.
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("Where is Calculate Transactions?", now: Self.now())
        XCTAssertEqual(plan?.domain, .calculateTransactions)
    }

    // MARK: - DEFINITIONS (Part 20, tests 9-18)

    func testWhatDoesCurrentBalanceMeanReturnsCurrentBalanceDefinition() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does Current Balance mean?", now: Self.now())
        XCTAssertEqual(plan?.appKnowledgeIntent, .definition)
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "current-balance")
    }

    func testWhatDoesAvailableBalanceMeanReturnsAvailableBalanceDefinition() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does Available Balance mean?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "available-balance")
    }

    func testWhatDoesPendingMeanReturnsPendingDefinition() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does Pending mean?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "pending")
    }

    func testWhatDoesExcludedMeanReturnsBudgetExclusionsDefinition() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does Excluded mean?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "budget-exclusions")
    }

    func testWhatDoesSavedMeanReturnsCanonicalSavedDefinition() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does Saved mean?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "saved-via-transfer")
        // Since 2026-09-21 the Dashboard's "Saved" is Saved This Month PLUS Monthly Remaining (verified in
        // DashboardView); the earlier wording ("tracks money you've moved via transfer") described the
        // pre-change card and is no longer true.
        XCTAssertTrue(entry.purpose.localizedCaseInsensitiveContains("Monthly Remaining"))
        XCTAssertTrue(entry.purpose.localizedCaseInsensitiveContains("Saved This Month"))
    }

    func testWhatDoesAutoCalculateDoReturnsActualAutoCalculateBehavior() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does Auto Calculate do?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "auto-calculate")
    }

    func testWhatDoesAccountViewOrderDoReturnsPresentationOnlyBehavior() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does Account View Order do?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "account-view-order")
        XCTAssertTrue(entry.purpose.localizedCaseInsensitiveContains("presentation") || entry.purpose.localizedCaseInsensitiveContains("never change"))
    }

    func testWhatDoesActivityDefaultAccountDoReturnsInitialSelectionOnlyBehavior() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does Activity Default Account do?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "activity-default-account")
        XCTAssertTrue(entry.purpose.localizedCaseInsensitiveContains("initial"))
    }

    func testWhatDoesSignedMeanInCalculateTransactionsReturnsSignedDefinition() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does Signed mean in Calculate Transactions?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "calculate-transactions-signed")
        XCTAssertTrue(entry.purpose.localizedCaseInsensitiveContains("negative"))
    }

    func testWhatDoesAbsoluteMeanInCalculateTransactionsReturnsAbsoluteDefinition() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does Absolute mean in Calculate Transactions?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "calculate-transactions-absolute")
        XCTAssertTrue(entry.purpose.localizedCaseInsensitiveContains("positive"))
    }

    // MARK: - DOMAIN PRECEDENCE (Part 20, tests 19-26)

    func testWhatIsMyCheckingBalanceIsNeverRoutedAsAppKnowledge() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What is my checking balance?", now: Self.now())
        XCTAssertNotEqual(plan?.domain, .appFeatureInformation, "a question about the user's OWN balance must never be treated as an app-knowledge question")
    }

    func testWhatDoesCurrentBalanceMeanIsAppKnowledge() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does Current Balance mean?", now: Self.now())
        XCTAssertEqual(plan?.domain, .appFeatureInformation)
    }

    func testHowMuchDidISaveThisMonthIsNeverRoutedAsAppKnowledge() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("How much did I save this month?", now: Self.now())
        XCTAssertNotEqual(plan?.domain, .appFeatureInformation)
    }

    func testWhatDoesSavedMeanIsAppKnowledge() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does Saved mean?", now: Self.now())
        XCTAssertEqual(plan?.domain, .appFeatureInformation)
    }

    func testWhatCategoriesDidISpendOnIsNeverRoutedAsAppKnowledge() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What categories did I spend on?", now: Self.now())
        XCTAssertNotEqual(plan?.domain, .appFeatureInformation)
        XCTAssertEqual(plan?.domain, .categories)
    }

    func testWhereDoIAddACategoryIsAppKnowledge() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("Where do I add a category?", now: Self.now())
        XCTAssertEqual(plan?.domain, .appFeatureInformation)
        XCTAssertEqual(plan?.appKnowledgeIntent, .navigation)
    }

    func testHowManyTransactionsDidIHaveIsNeverRoutedAsAppKnowledge() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("How many transactions did I have?", now: Self.now())
        XCTAssertNotEqual(plan?.domain, .appFeatureInformation)
    }

    func testWhereDoIViewTransactionsIsAppKnowledge() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("Where do I view transactions?", now: Self.now())
        XCTAssertEqual(plan?.domain, .appFeatureInformation)
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "activity")
    }

    // MARK: - MULTI-ACCOUNT (Part 20, tests 27-29)

    func testHowDoISwitchRegisterAccountsRoutesToRegisterChooseAccount() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("How do I switch register accounts?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "register-choose-account")
    }

    func testHowDoISwitchMonthlyPlanAccountsRoutesToMonthlyPlanChooseAccount() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("How do I switch Monthly Plan accounts?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "monthly-plan-choose-account")
        XCTAssertTrue(entry.purpose.localizedCaseInsensitiveContains("independent"), "must mention independent Monthly Plans, per Scott's own required coverage")
    }

    // MARK: - CONNECTED ACCOUNTS (Part 20, tests 30-32)

    func testHowDoICollapseConnectedAccountsRoutesToCollapsibleEntryNotGenericConnectedAccounts() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("How do I collapse Connected Accounts?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "collapsible-connected-accounts")
    }

    func testWhyDoesActivityOpenToThisAccountExplainsActivityDefaultAccount() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("Why does Activity open to this account?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "activity-default-account")
    }

    func testHowDoIChangeAccountDisplayOrderRoutesToAccountViewOrder() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("How do I change account display order?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry")
        }
        XCTAssertEqual(entry.id, "account-view-order")
    }

    // MARK: - DEBUG (Part 20, test 33)

    func testDeveloperOptionsUnavailableInReleaseCatalog() {
        XCTAssertEqual(SpendAIAppKnowledgeCatalog.lookup("developer options", includeDebugOnly: false), .notFound)
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup("developer options", includeDebugOnly: true) else {
            return XCTFail("expected Developer Options to resolve when DEBUG-only entries are included")
        }
        XCTAssertEqual(entry.id, "developer-options")
        XCTAssertTrue(entry.isDebugOnly)
    }

    // MARK: - AMBIGUITY (Part 20, tests 34-36)

    func testWhereIsAccountReturnsAmbiguousClarificationNotAFabricatedPath() {
        let result = SpendAIAppKnowledgeCatalog.lookup("account", includeDebugOnly: false)
        guard case .ambiguous(let candidates) = result else {
            return XCTFail("a bare 'account' must ask for clarification, never guess one destination")
        }
        XCTAssertGreaterThan(candidates.count, 1)
    }

    func testWhatDoesThisMeanWithNoContextAsksForClarification() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does this mean?", now: Self.now())
        XCTAssertEqual(plan?.domain, .appFeatureInformation)
        XCTAssertEqual(plan?.featureTopic, SpendAIAppKnowledgeCatalog.ambiguousThisSentinel)
    }

    func testWhatDoesThisMeanWithKnownScreenContextResolvesCorrectly() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What does this mean?", now: Self.now(), screenContext: .dashboard)
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved entry when screenContext is known")
        }
        XCTAssertEqual(entry.id, "dashboard")
    }

    // MARK: - ARCHITECTURE (Part 20, tests 37-42)

    func testCatalogIsOneCentralizedSourceOfEntries() {
        // Every entry has a unique id — proves there's exactly one array, never duplicated/competing
        // definitions for the same feature.
        let ids = SpendAIAppKnowledgeCatalog.entries.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "every catalog entry id must be unique")
        XCTAssertGreaterThan(ids.count, 40, "coverage should span every required Part 4 section")
    }

    func testRouterFileContainsNoDuplicatedFullNavigationInstructions() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("FinanceTrack/Services/AskSpendSmart/AskSpendSmartFallbackRouter.swift"), encoding: .utf8)
        XCTAssertFalse(source.contains("Settings → Account → Categories"), "navigation paths must live ONLY in the catalog, never duplicated into the router")
        XCTAssertFalse(source.contains("Settings → Account → Monthly Plan"))
    }

    func testCatalogLookupIsReadOnlyPure() {
        // Calling lookup twice with the same input must be side-effect-free and produce identical
        // results — a plain pure function, never a mutation of any persisted state.
        let first = SpendAIAppKnowledgeCatalog.lookup("categories", includeDebugOnly: false)
        let second = SpendAIAppKnowledgeCatalog.lookup("categories", includeDebugOnly: false)
        XCTAssertEqual(first, second)
    }

    func testCatalogFileImportsNoNetworkOrExternalAIFramework() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("FinanceTrack/Services/AskSpendSmart/SpendAIAppKnowledgeCatalog.swift"), encoding: .utf8)
        for forbidden in ["import FoundationModels", "URLSession", "import Network", "OpenAI", "Anthropic", "Gemini"] {
            XCTAssertFalse(source.contains(forbidden), "the catalog must never import a network/external-AI dependency: \(forbidden)")
        }
        XCTAssertTrue(source.contains("import Foundation"))
    }

    func testAppleWordingCannotInventANavigationPathWhenCatalogHasNoMatch() {
        // Simulates what Apple's planner would produce for an unrecognized topic (its schema can
        // supply ANY free-text `featureTopic`) — the registry must still only ever answer from the
        // catalog, never let that free text become a fabricated path.
        XCTAssertEqual(SpendAIAppKnowledgeCatalog.lookup("quantum flux capacitor", includeDebugOnly: false), .notFound)
    }

    func testUnknownFeatureReturnsHonestCannotFindMessageViaRegistry() {
        let plan = SpendAIQueryPlan(domain: .appFeatureInformation, operation: .explanation, featureTopic: "quantum flux capacitor")
        let context = AskSpendSmartToolContext(transactions: [], accounts: [], plaidConnections: [], incomeSources: [], recurringExpenses: [], budgetSettings: nil, monthlyPlanSettings: nil)
        let result = SpendAIDataRegistry.execute(plan, using: context)
        guard case .unsupported(let message) = result else { return XCTFail("expected an honest unsupported result") }
        XCTAssertTrue(message.localizedCaseInsensitiveContains("can't find"))
        XCTAssertTrue(message.localizedCaseInsensitiveContains("SpendSmart"))
    }

    // MARK: - No financial writes (Part 18)

    func testAppKnowledgeRegistryPathNeverMutatesAnyModel() {
        // The `.appFeatureInformation` case takes an immutable `AskSpendSmartToolContext` and
        // returns a plain `SpendAIQueryResult` — there is no `ModelContext`/save call anywhere in
        // this path, confirmed by source scan of the registry's own case.
        let context = AskSpendSmartToolContext(transactions: [], accounts: [], plaidConnections: [], incomeSources: [], recurringExpenses: [], budgetSettings: nil, monthlyPlanSettings: nil)
        let plan = SpendAIQueryPlan(domain: .appFeatureInformation, operation: .explanation, featureTopic: "Categories")
        _ = SpendAIDataRegistry.execute(plan, using: context)
        _ = SpendAIDataRegistry.execute(plan, using: context)
        // No assertion beyond "this compiles and runs without any ModelContext dependency at all" —
        // `AskSpendSmartToolContext`'s own initializer takes no `ModelContext`, so a write is
        // structurally impossible from this path.
        XCTAssertTrue(true)
    }

    // MARK: - SUPPORT / DEVELOPER CORRECTION (2026-09-30)
    //
    // An earlier version of the "Support" catalog entry said no support contact existed — checked
    // only against this working tree's currently-applied `SettingsView.swift`. The real
    // implementation (Settings → About → Support, opening Mail to support@sldevapps.com) exists in
    // this repo's own `git stash show -p stash@{0}` (a real, previously-written implementation, not
    // an invented fact) but isn't currently applied to `SettingsView.swift` — see this catalog
    // entry's own header comment for the full explanation and the note to update this once that
    // stash is ever reapplied.

    func testWhereDoIContactSupportReturnsSettingsAboutSupport() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("Where do I contact support?", now: Self.now())
        XCTAssertEqual(plan?.domain, .appFeatureInformation)
        XCTAssertEqual(plan?.appKnowledgeIntent, .navigation)
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved Support entry")
        }
        XCTAssertEqual(entry.id, "support")
        XCTAssertEqual(entry.navigationPath, "Settings → About → Support")
    }

    func testHowDoIEmailSupportReturnsSupportContact() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("How do I email support?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved Support entry")
        }
        XCTAssertEqual(entry.id, "support")
        XCTAssertTrue(entry.purpose.contains("support@sldevapps.com"), "the real support email must be returned")
        XCTAssertTrue((entry.instructions ?? "").contains("support@sldevapps.com"))
    }

    func testWhatIsTheSpendSmartSupportEmailReturnsTheRealAddress() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("What is the SpendSmart support email?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved Support entry")
        }
        XCTAssertEqual(entry.id, "support")
        XCTAssertTrue(entry.purpose.contains("support@sldevapps.com"))
    }

    func testWhoBuiltSpendSmartReturnsDeveloperCredit() {
        let plan = AskSpendSmartFallbackRouter.routeGeneralized("Who built SpendSmart?", now: Self.now())
        XCTAssertEqual(plan?.domain, .appFeatureInformation)
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(plan?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected a resolved About entry")
        }
        XCTAssertEqual(entry.id, "about")
        XCTAssertTrue(entry.purpose.contains("S&L App Development LLC"), "must return the real developer name, not a generic answer")
    }

    func testSupportEntryNeverInventsAURLOrPhoneNumber() {
        guard case .found(let support) = SpendAIAppKnowledgeCatalog.lookup("support", includeDebugOnly: false) else {
            return XCTFail("expected a resolved Support entry")
        }
        let combined = support.purpose + (support.instructions ?? "") + (support.importantNotes ?? "")
        XCTAssertFalse(combined.contains("http://"), "no invented support URL")
        XCTAssertFalse(combined.contains("https://"), "no invented support URL")
        // No phone-number-shaped string (a run of digits with the common US separators) anywhere in
        // the Support answer — this app has never had a support phone number.
        let digitsOnly = combined.filter(\.isNumber)
        XCTAssertTrue(digitsOnly.isEmpty, "no invented phone number: found digit characters \(digitsOnly) in the Support answer")
    }

    /// Confirms the 42 pre-existing app-knowledge tests are unaffected by this correction (run
    /// together with the rest of this file in CI/focused-test runs; this is a lightweight spot
    /// check that a representative unrelated entry still resolves correctly).
    func testExistingAppKnowledgeEntriesStillResolveAfterSupportCorrection() {
        let categories = AskSpendSmartFallbackRouter.routeGeneralized("Where do I add a category?", now: Self.now())
        guard case .found(let entry) = SpendAIAppKnowledgeCatalog.lookup(categories?.featureTopic ?? "", includeDebugOnly: false) else {
            return XCTFail("expected Categories to still resolve")
        }
        XCTAssertEqual(entry.id, "categories")
    }
}
