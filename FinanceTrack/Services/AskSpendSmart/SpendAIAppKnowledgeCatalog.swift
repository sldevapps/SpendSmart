#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// SPENDAI APP KNOWLEDGE PHASE — the ONE deterministic, authoritative source for "where do I find
/// X" / "what does X mean" questions about SpendSmart itself (never about the user's own financial
/// data — that stays `AskSpendSmartToolContext`'s job). Every navigation path and definition below
/// was verified against the CURRENT app (not remembered/assumed) — see this phase's own final
/// report for the audit trail. Apple's on-device model is never allowed to invent this content: the
/// deterministic router/registry always resolve a topic to one of these entries (or an honest "I
/// can't find that" / "which do you mean?" — see `SpendAIAppKnowledgeCatalog.lookup`), and the
/// formatter renders ONLY the fields already here, verbatim.
///
/// Do NOT add a second copy of a navigation path/description anywhere else — every "where is X"/
/// "what does X do" answer must trace back to exactly one entry in `entries` below.
enum SpendAIAppKnowledgeIntent: String, Sendable, Equatable {
    /// "Where do I find X" / "how do I do X" — answer with `navigationPath` + `instructions`.
    case navigation
    /// "What does X mean/do" / "explain X" — answer with `purpose` (+ `importantNotes`).
    case definition
}

struct SpendAIAppKnowledgeEntry: Sendable, Equatable, Identifiable {
    let id: String
    let displayName: String
    /// Alternate phrasings a real question might use, ALREADY NORMALIZED-COMPATIBLE (lowercase;
    /// `SpendAIAppKnowledgeCatalog.normalize` handles casing/punctuation/filler-word stripping at
    /// match time, so aliases here can be written in plain natural phrasing).
    let aliases: [String]
    /// A short grouping label, purely descriptive (never used for matching) — Dashboard, Weekly,
    /// Activity, Manual Accounts, Monthly Plan, Settings, Connected Accounts, SpendAI, Terms, Debug.
    let category: String
    /// The "what does this mean/do" answer — SpendSmart-specific, never a generic finance-app
    /// definition where SpendSmart has its own particular behavior.
    let purpose: String
    /// The exact current breadcrumb, arrow-separated screen names a user would actually see —
    /// `nil` for a pure concept/term with no dedicated screen of its own (e.g. "Pending").
    let navigationPath: String?
    /// The short action once there ("Tap the add control...") — `nil` when `navigationPath` alone
    /// is the complete answer.
    let instructions: String?
    /// An optional important caveat/limitation worth stating alongside the main answer.
    let importantNotes: String?
    let relatedFeatureIDs: [String]
    /// `true` only for a feature compiled out of Release builds entirely (Developer Options) — the
    /// catalog must never tell a Release user to go somewhere that doesn't exist for them.
    let isDebugOnly: Bool

    init(
        id: String, displayName: String, aliases: [String] = [], category: String, purpose: String,
        navigationPath: String? = nil, instructions: String? = nil, importantNotes: String? = nil,
        relatedFeatureIDs: [String] = [], isDebugOnly: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.aliases = aliases
        self.category = category
        self.purpose = purpose
        self.navigationPath = navigationPath
        self.instructions = instructions
        self.importantNotes = importantNotes
        self.relatedFeatureIDs = relatedFeatureIDs
        self.isDebugOnly = isDebugOnly
    }
}

enum SpendAIAppKnowledgeCatalog {
    enum LookupResult: Sendable, Equatable {
        case found(SpendAIAppKnowledgeEntry)
        case ambiguous([SpendAIAppKnowledgeEntry])
        case notFound
    }

    /// A reserved topic string the router uses for "what does THIS mean" with no resolvable screen
    /// context — never a real alias any entry below matches, so it always reaches this exact
    /// clarification branch in `SpendAIDataRegistry`, never a false "not found."
    static let ambiguousThisSentinel = "__spendai_this_no_context__"

    /// A handful of bare terms that genuinely name more than one real destination in this app,
    /// asked with no further qualifying words. Per Part 8's "ask, don't guess" requirement, these
    /// always return `.ambiguous` — a CURATED id list, not alias matching, so this never risks
    /// making "account" a loose substring alias that would collide with unrelated longer phrases
    /// (e.g. "add another manual account") in the ordered lookup below.
    private static let deliberatelyAmbiguousBareTermCandidateIDs: [String: [String]] = [
        "account": ["settings-account", "manual-accounts", "connected-accounts", "activity-account-picker"],
        "accounts": ["settings-account", "manual-accounts", "connected-accounts", "activity-account-picker"],
    ]

    /// ORDER MATTERS: entries are matched top-to-bottom, first alias/name match wins (no fuzzy
    /// scoring — the same "ordered, high-precision keyword list" idiom `AskSpendSmartFallbackRouter`
    /// already uses elsewhere in this app). A narrower/more specific feature is always listed BEFORE
    /// the broader parent screen/category it lives under, so e.g. "reorder my accounts" resolves to
    /// Account View Order, never the generic Connected Accounts entry, even though both could
    /// otherwise match a loose "account" substring.
    static let entries: [SpendAIAppKnowledgeEntry] = [
        // MARK: Narrow/specific features (checked before their broader parent screens below)

        SpendAIAppKnowledgeEntry(
            id: "account-view-order",
            displayName: "Account View Order",
            aliases: [
                "account view order", "view order", "reorder accounts", "reorder my accounts",
                "reorder account", "account order", "display order", "change account order",
                "account display order",
            ],
            category: "Settings",
            purpose: "Account View Order is your own custom display order for accounts — it controls what order accounts appear in on Dashboard's Recent Activity and Weekly's Daily Breakdown selector. It's presentation only: it never changes any balance, total, or calculation, and it's a completely separate setting from Activity Default Account.",
            navigationPath: "Settings → Account → Account View Order",
            instructions: "Drag accounts into the order you want, then tap Done.",
            relatedFeatureIDs: ["activity-default-account", "dashboard-recent-activity", "weekly-daily-breakdown"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "activity-default-account",
            displayName: "Activity Default Account",
            aliases: [
                "activity default account", "default account", "default activity account",
                "activity opens to", "activity open", "why does activity open", "activity starts on",
                "set default account", "change activity default",
            ],
            category: "Activity",
            purpose: "Activity Default Account controls which account the Activity screen opens to at the start of a fresh visit. It only sets the INITIAL selection — if you manually switch to a different account while Activity is open, that stays put and is never snapped back, even if the screen refreshes. It's independent of Account View Order.",
            navigationPath: "Activity → gear icon beside the \"Account\" label → Activity Default Account",
            instructions: "Tap the gear icon next to \"Account\" at the top of Activity, then pick the account you want Activity to open to by default.",
            importantNotes: "If your chosen default account is ever removed, Activity falls back to the first account in your Account View Order, then to its own built-in default — it never crashes or silently guesses.",
            relatedFeatureIDs: ["account-view-order", "activity"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "collapsible-connected-accounts",
            displayName: "Collapsible Connected Accounts",
            aliases: [
                "collapse connected accounts", "expand connected accounts", "collapse", "expand",
                "hide connected accounts", "collapsible connected accounts", "connected accounts header",
            ],
            category: "Dashboard",
            purpose: "Dashboard's Connected Accounts section can be collapsed to just its header, or expanded to show every account card again. This is purely a display preference — collapsing it never deletes, hides, or changes any account data, balance, or calculation, and it never affects Recent Activity, Weekly, or Saved.",
            navigationPath: "Dashboard → Connected Accounts header",
            instructions: "Tap anywhere on the Connected Accounts header — the title, the empty space, or the chevron — to collapse or expand it. SpendSmart remembers whichever way you leave it.",
            relatedFeatureIDs: ["connected-accounts", "dashboard"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "calculate-transactions-signed",
            displayName: "Signed (Calculate Transactions)",
            aliases: ["signed", "signed vs absolute", "signed versus absolute", "signed mode"],
            category: "Settings",
            purpose: "In Calculate Transactions, Signed mode keeps each transaction's natural direction in the subtotal and total — an expense counts as negative, a deposit or refund counts as positive — so the running total reflects real net cash flow for the selected transactions.",
            navigationPath: "Settings → Tools → Calculate Transactions",
            relatedFeatureIDs: ["calculate-transactions-absolute", "calculate-transactions"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "calculate-transactions-absolute",
            displayName: "Absolute (Calculate Transactions)",
            aliases: ["absolute", "absolute value", "absolute mode"],
            category: "Settings",
            purpose: "In Calculate Transactions, Absolute mode sums every selected transaction as a plain positive magnitude, ignoring whether it was an expense or a deposit — useful when you just want to know how much money moved in total, not the net direction.",
            navigationPath: "Settings → Tools → Calculate Transactions",
            relatedFeatureIDs: ["calculate-transactions-signed", "calculate-transactions"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "categories",
            displayName: "Categories",
            aliases: [
                "categor", "new category", "add category", "create category", "manage categories",
                "rename category", "archive category",
            ],
            category: "Settings",
            purpose: "Categories are the labels you tag transactions with (Groceries, Gas, Dining, etc.), used to group spending on Weekly's and Activity's breakdown charts. Archiving a category hides it from future choices without touching any transaction that already used it.",
            navigationPath: "Settings → Account → Categories",
            instructions: "Tap Categories, then use the add control to create a new one, or tap an existing category to rename or archive it.",
            relatedFeatureIDs: ["manual-accounts"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "register-choose-account",
            displayName: "Choose Account (Account Register)",
            aliases: [
                "choose account register", "switch register account", "switch register accounts",
                "register choose account", "choose manual account", "switch accounts register",
            ],
            category: "Manual Accounts",
            purpose: "When you have more than one Manual Account, \"Choose Account\" lets you switch which one's register you're viewing. Each Manual Account has its own independent register, and its own independent Monthly Plan.",
            navigationPath: "Account Registers tab → open a Manual Account → Choose Account",
            instructions: "Tap Choose Account, then pick the account you want to view (or tap Add Account to create a new one).",
            relatedFeatureIDs: ["add-manual-account", "monthly-plan-choose-account"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "monthly-plan-choose-account",
            displayName: "Choose Account (Monthly Plan)",
            aliases: [
                "choose monthly plan account", "switch monthly plan account", "switch monthly plan accounts",
                "monthly plan choose account", "which monthly plan account",
            ],
            category: "Monthly Plan",
            purpose: "Each Manual Account has its own independent Monthly Plan — its own income sources, bills, savings goal, and settings. When you have more than one Manual Account, Monthly Plan's own Choose Account control lets you switch which account's plan you're viewing or editing.",
            navigationPath: "Settings → Account → Monthly Plan → Choose Account",
            instructions: "Tap Choose Account at the top of Monthly Plan to switch which account's independent plan you're viewing.",
            relatedFeatureIDs: ["monthly-plan", "register-choose-account"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "add-manual-account",
            displayName: "Add Manual Account",
            aliases: [
                "add manual account", "add another account", "new manual account", "create manual account",
                "add another manual account", "second manual account",
            ],
            category: "Manual Accounts",
            purpose: "Adding another Manual Account gives you a second (or third) independent register — and that new account automatically gets its own independent Monthly Plan too, separate from any other account's income, bills, and savings goal.",
            navigationPath: "Account Registers tab → \"+\" button (or: open an account → Choose Account → Add Account)",
            instructions: "Tap the \"+\" button on the Account Registers tab, or open Choose Account from inside an existing register and tap Add Account.",
            relatedFeatureIDs: ["register-choose-account", "monthly-plan-choose-account"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "check-number",
            displayName: "Check Number",
            aliases: ["check number", "add a check", "record a check", "write a check", "check payment"],
            category: "Manual Accounts",
            purpose: "Check Number is a field for recording the number on a paper check you wrote from a Manual Account, so your register shows exactly which check paid for what.",
            navigationPath: "Account Register → Add Entry → Type: Check",
            instructions: "From a Manual Account's register, add a new entry and choose \"Check\" as the type — a Check Number field appears for you to fill in.",
            relatedFeatureIDs: ["manual-accounts"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "transfers",
            displayName: "Transfers",
            aliases: ["transfer between accounts", "transfer to savings", "move money between accounts", "record a transfer"],
            category: "Manual Accounts",
            purpose: "A Transfer records money moving between your own accounts (e.g. Checking to Savings) rather than money leaving the household — it never counts as spending, and a Transfer to Savings is what Saved (Saved via Transfer) tracks.",
            navigationPath: "Account Register → Add Entry → Type: Transfer",
            instructions: "From a Manual Account's register, add a new entry and choose one of the Transfer types.",
            relatedFeatureIDs: ["saved-via-transfer", "balance-adjustment"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "balance-adjustment",
            displayName: "Balance Adjustment",
            aliases: ["balance adjustment", "adjust balance", "correct balance", "fix account balance"],
            category: "Manual Accounts",
            purpose: "Balance Adjustment lets you correct a Manual Account's balance directly (e.g. to match a paper statement) without needing to add an offsetting transaction by hand.",
            navigationPath: "Account Registers tab → account row's \"•••\" menu → Adjust Balance",
            relatedFeatureIDs: ["manual-accounts"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "pay-bills",
            displayName: "Pay Bills",
            aliases: ["pay bills", "pay a bill", "mark bill paid"],
            category: "Manual Accounts",
            purpose: "Pay Bills lets you mark a Monthly Plan bill as paid for the month from inside a specific Manual Account, recording the actual payment against that account's register.",
            navigationPath: "Account Registers tab → open a Manual Account → Pay Bills",
            relatedFeatureIDs: ["bills-recurring-expenses", "monthly-plan"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "scenario-mode",
            displayName: "Scenario Mode",
            aliases: ["scenario mode", "scenario", "what if scenario", "hypothetical planning"],
            category: "Monthly Plan",
            purpose: "Scenario lets you explore \"what if\" changes to your Monthly Plan — like a different income or savings goal — and see the effect on your flexible spending, without actually changing your real plan until you decide to apply it.",
            navigationPath: "Settings → Account → Monthly Plan → Scenario (toolbar button)",
            relatedFeatureIDs: ["monthly-plan", "planned-weekly-spending"]
        ),

        // MARK: Budget / Tools

        SpendAIAppKnowledgeEntry(
            id: "budget-exclusions",
            displayName: "Budget Exclusions",
            aliases: [
                "budget exclusion", "exclude transaction", "excluded transaction", "excluded",
                "what does excluded mean",
            ],
            category: "Dashboard",
            purpose: "Budget Exclusions lets you pick specific transactions that should NOT count toward your Weekly or Monthly spending totals — useful for a one-off big purchase you don't want skewing your normal budget. An excluded transaction still appears in Activity/history; it's only left out of the spending totals.",
            navigationPath: "Dashboard → Budget Exclusions section → turn on \"Exclude Transactions\" → Choose Transactions",
            instructions: "Turn on Exclude Transactions, then tap Choose Transactions to check off which ones to leave out.",
            relatedFeatureIDs: ["auto-calculate"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "auto-calculate",
            displayName: "Auto Calculate",
            aliases: ["auto calculate", "autocalculate"],
            category: "Settings",
            purpose: "Auto Calculate turns on per-connected-account automatic inclusion of that account's transactions in your Weekly/Monthly spending totals, so you don't have to add them by hand.",
            navigationPath: "Settings → Tools → Auto Calculate",
            instructions: "Turn on the toggle for each connected account you want automatically counted.",
            relatedFeatureIDs: ["budget-exclusions"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "quick-stats",
            displayName: "Quick Stats",
            aliases: ["quick stat", "quick stats picker", "configure quick stats"],
            category: "Dashboard",
            purpose: "Quick Stats is the row of small summary tiles on the Dashboard (things like Planned, Actual, Saved). You can choose which tiles show.",
            navigationPath: "Dashboard → Quick Stats header → \"+\" icon (or: Settings → Tools → Quick Stats)",
            instructions: "Tap the \"+\" next to Quick Stats on the Dashboard, or open it from Settings → Tools, then turn tiles on or off.",
            relatedFeatureIDs: ["dashboard"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "calculate-transactions",
            displayName: "Calculate Transactions",
            aliases: ["calculate transactions", "the calculator", "multi-account selection", "multi account selection"],
            category: "Settings",
            purpose: "Calculate Transactions lets you pick an account, check off individual transactions, and see a running subtotal for that account plus one combined grand total across every selected transaction from every account. An \"Excluded Transactions\" toggle can switch it to show only your Budget Excluded transactions across every account instead. It's read-only — it never changes a transaction, balance, or budget, and selections don't persist once you close the screen.",
            navigationPath: "Settings → Tools → Calculate Transactions",
            relatedFeatureIDs: ["calculate-transactions-signed", "calculate-transactions-absolute", "budget-exclusions"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "data-backup",
            displayName: "Data Backup",
            aliases: ["data backup", "backup my data", "back up my data", "back up my", "back up", "backup", "icloud backup", "restore from cloud", "export csv", "restore data", "reset all data"],
            category: "Settings",
            purpose: "Data Backup saves your SpendSmart data (accounts, transactions, settings) so you can restore it later, plus CSV export/import and a full reset if you ever need to start over.",
            navigationPath: "Settings → Tools → Backup Options",
            relatedFeatureIDs: []
        ),

        // MARK: About / legal

        SpendAIAppKnowledgeEntry(
            id: "users-guide",
            displayName: "User's Guide",
            aliases: ["user's guide", "users guide", "help guide", "how to use spendsmart"],
            category: "Settings",
            purpose: "The User's Guide is SpendSmart's in-app walkthrough of its own features.",
            navigationPath: "Settings → About → User's Guide",
            relatedFeatureIDs: []
        ),
        SpendAIAppKnowledgeEntry(
            id: "privacy-policy",
            displayName: "Privacy Policy",
            aliases: ["privacy policy", "privacy"],
            category: "Settings",
            purpose: "SpendSmart's Privacy Policy, opened in your browser.",
            navigationPath: "Settings → About → Privacy Policy",
            relatedFeatureIDs: []
        ),
        SpendAIAppKnowledgeEntry(
            id: "terms-of-service",
            displayName: "Terms of Service",
            aliases: ["terms of service", "terms and conditions", "terms"],
            category: "Settings",
            purpose: "SpendSmart's Terms of Service, opened in your browser.",
            navigationPath: "Settings → About → Terms of Service",
            relatedFeatureIDs: []
        ),
        // SPENDAI APP KNOWLEDGE CORRECTION (2026-09-30) — an earlier version of this entry said no
        // support contact existed; that was checked against this working tree's CURRENTLY APPLIED
        // source only. The real implementation (a "Support" row in Settings → About that opens Mail
        // to support@sldevapps.com via a `SpendSmartLegal.supportEmailAddress`/`supportEmailURL`
        // constant pair) exists in this repository's own git history — `git stash show -p
        // stash@{0}` (the pre-Sept-15-restore stash) — but is not currently applied to
        // `SettingsView.swift`. The facts below are sourced from that real, previously-written
        // implementation (verified directly, not merely asserted), not invented. If/when that stash
        // is ever reapplied, update `navigationPath`/`instructions` here to reference the live
        // `SpendSmartLegal` symbols instead of the literal strings below, and remove this note.
        SpendAIAppKnowledgeEntry(
            id: "support",
            displayName: "Support",
            aliases: [
                "contact support", "support", "get help", "report a problem", "customer service",
                "email support", "support email", "spendsmart support email", "support contact",
            ],
            category: "Settings",
            purpose: "SpendSmart's support contact is support@sldevapps.com. Tapping Support in Settings → About opens Mail with a message already addressed to that email.",
            navigationPath: "Settings → About → Support",
            instructions: "Tap Support — it opens Mail, addressed to support@sldevapps.com, so you can just type your message and send.",
            relatedFeatureIDs: ["users-guide", "about"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "app-version",
            displayName: "App Version",
            aliases: ["app version", "version and build", "build number", "version number", "which version", "app build"],
            category: "Settings",
            purpose: "SpendSmart does not currently show its version or build number on any screen.",
            relatedFeatureIDs: ["about"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "household-sharing",
            displayName: "Sharing (Primary and Secondary)",
            aliases: [
                "account related options", "sharing", "share with", "share my", "share data", "household",
                "spouse", "partner", "invite", "primary and secondary", "secondary user", "primary user",
            ],
            category: "Settings",
            purpose: "Sharing lets the account owner (the Primary) invite one other person (the Secondary) and choose what they can see — connected accounts, manual accounts, the Monthly Plan, monthly savings, and Saved — one item or category at a time. A Secondary sees only what the Primary chooses to share, and can also share their own accounts back.",
            navigationPath: "Settings → Account → Account Related Options",
            instructions: "Open Account Related Options to invite someone and turn on the items you want to share. If you were invited, accept the invitation when it appears.",
            relatedFeatureIDs: ["settings-account", "quick-stats"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "about",
            displayName: "About",
            aliases: ["about spendsmart", "app version", "version number"],
            category: "Settings",
            purpose: "SpendSmart is developed by S&L App Development LLC. The About section of Settings holds the User's Guide, Privacy Policy, and Terms of Service.",
            navigationPath: "Settings → About",
            relatedFeatureIDs: ["users-guide", "support", "privacy-policy", "terms-of-service"]
        ),

        // MARK: Connected Accounts

        SpendAIAppKnowledgeEntry(
            id: "connected-accounts",
            displayName: "Connected Accounts",
            aliases: [
                "connected account", "connect a bank", "connect another bank", "connect another institution",
                "link bank", "link account", "add connected account", "connect a financial institution",
            ],
            category: "Connected Accounts",
            purpose: "Connected Accounts are real bank or credit card accounts linked through Plaid — once connected, their transactions and balances sync automatically. This is entirely optional; SpendSmart works fully with only Manual Accounts.",
            navigationPath: "Settings → Account → Connected Accounts → Connect a Financial Institution",
            instructions: "Tap Connected Accounts, then Connect a Financial Institution (or Connect Another Institution if you already have one) and follow the secure Plaid sign-in.",
            relatedFeatureIDs: ["current-balance", "collapsible-connected-accounts"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "current-balance",
            displayName: "Current Balance",
            aliases: ["current balance", "what does current balance mean"],
            category: "Connected Accounts",
            purpose: "For a checking or savings connected account, Current Balance is the account's actual ledger balance as Plaid reports it — it does not yet account for pending transactions. A credit card shows \"Balance Owed\" instead, the amount you currently owe.",
            relatedFeatureIDs: ["available-balance", "connected-accounts"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "available-balance",
            displayName: "Available Balance",
            aliases: ["available balance", "what does available balance mean"],
            category: "Connected Accounts",
            purpose: "For a checking or savings connected account, Available Balance is the amount Plaid reports as usable after pending activity is taken into account, when the institution provides it. A credit card shows \"Available Credit\" instead — how much of your credit limit is still unused.",
            relatedFeatureIDs: ["current-balance", "pending"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "last-synced",
            displayName: "Last Synced",
            aliases: ["last synced", "last updated", "when was this refreshed"],
            category: "Connected Accounts",
            purpose: "Last Synced shows when a connected account's balance was last refreshed from Plaid — \"Never\" if it hasn't been refreshed yet.",
            relatedFeatureIDs: ["connected-accounts"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "pending",
            displayName: "Pending",
            aliases: ["pending transaction", "what does pending mean"],
            category: "Activity",
            purpose: "Pending means a transaction has been authorized but hasn't fully posted to the account yet — its amount or details can still change slightly once it posts.",
            relatedFeatureIDs: ["posted"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "posted",
            displayName: "Posted",
            aliases: ["posted transaction", "what does posted mean"],
            category: "Activity",
            purpose: "Posted means a transaction has fully cleared and its amount/details are final.",
            relatedFeatureIDs: ["pending"]
        ),

        // MARK: Terms / concepts

        SpendAIAppKnowledgeEntry(
            id: "counts-toward-weekly-budget",
            displayName: "Counts Toward Weekly Budget",
            aliases: ["counts toward weekly budget", "counts toward monthly spending", "what does counts toward weekly budget mean"],
            category: "Manual Accounts",
            purpose: "This toggle, on a Manual Account/register transaction, decides whether that specific entry counts in your Weekly and Monthly spending totals. New register entries default OFF; Dashboard-entered entries default ON. It never affects whether the entry appears in your register — only whether it's counted.",
            relatedFeatureIDs: ["budget-exclusions"]
        ),
        // Checked against DashboardView/SavedViaTransferCalculator (2026-10-04): "Saved This Month" is the
        // actual-savings figure; "Saved" is that figure plus Monthly Remaining. The comparison entry is
        // listed first so "difference between Saved and Saved This Month" never resolves to either one alone.
        SpendAIAppKnowledgeEntry(
            id: "saved-vs-saved-this-month",
            displayName: "Saved vs. Saved This Month",
            aliases: [
                "difference between saved and saved this month", "saved vs saved this month",
                "saved versus saved this month", "saved and saved this month", "saved or saved this month",
            ],
            category: "Dashboard",
            purpose: "Saved This Month is what you have actually put into savings this month — savings you add by hand, plus Transfers to Savings and deposits into a savings account, minus anything moved back out. Saved is that same figure PLUS your Monthly Remaining (the part of this month's spending budget you haven't used yet), so it shows what you would have saved if you spent nothing more. They are two separate Quick Stats and neither replaces the other.",
            relatedFeatureIDs: ["quick-stats", "saved-this-month", "saved-via-transfer"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "saved-this-month",
            displayName: "Saved This Month",
            aliases: ["saved this month", "what does saved this month mean"],
            category: "Dashboard",
            purpose: "Saved This Month is what you have actually put into savings this month: savings you add by hand, plus Transfers to Savings and deposits into a savings account from your registers, minus anything transferred back out (never below zero). The card also shows your total savings to date.",
            relatedFeatureIDs: ["saved-via-transfer", "quick-stats", "transfers"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "saved-via-transfer",
            displayName: "Saved",
            aliases: ["saved via transfer", "saved", "what does saved mean"],
            category: "Dashboard",
            purpose: "Saved is your Saved This Month figure plus your Monthly Remaining (the part of this month's spending budget you haven't used yet) — what you would have saved if you spent nothing more. It is a separate Quick Stat from Saved This Month, which is only the amount you have actually put into savings.",
            relatedFeatureIDs: ["saved-this-month", "transfers"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "planned-weekly-spending",
            displayName: "Planned",
            aliases: ["planned weekly spending", "what does planned mean"],
            category: "Monthly Plan",
            purpose: "Planned is the weekly spending amount Monthly Plan recommends (or you've manually overridden), based on your income minus bills, savings goal, and buffer, divided across the weeks of the month.",
            relatedFeatureIDs: ["monthly-plan", "scenario-mode"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "actual-spending",
            displayName: "Actual",
            aliases: ["actual spending", "what does actual mean"],
            category: "Weekly",
            purpose: "Actual is what you've really spent so far in the period, from your qualifying transactions — compared against Planned to show how you're tracking.",
            relatedFeatureIDs: ["planned-weekly-spending"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "difference",
            displayName: "Difference",
            aliases: ["what does difference mean"],
            category: "Weekly",
            purpose: "Difference is Planned minus Actual — positive means you're under your planned amount, negative means you're over it.",
            relatedFeatureIDs: ["planned-weekly-spending", "actual-spending"]
        ),

        // MARK: Screens (broad, listed after their more specific children above)

        SpendAIAppKnowledgeEntry(
            id: "weekly-daily-breakdown",
            displayName: "Daily Breakdown",
            aliases: ["daily breakdown", "weekly daily breakdown"],
            category: "Weekly",
            purpose: "Daily Breakdown, on the Weekly screen, shows your day-by-day spending for the current week, with an account selector for connected accounts.",
            navigationPath: "Weekly tab → Daily Breakdown",
            relatedFeatureIDs: ["account-view-order", "weekly"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "weekly",
            displayName: "Weekly",
            aliases: ["weekly budget", "weekly spending", "weekly screen"],
            category: "Weekly",
            purpose: "Weekly shows your overall weekly spending against your planned limit — it's always one combined view across every account that counts toward it, never split per account.",
            navigationPath: "Weekly tab",
            relatedFeatureIDs: ["weekly-daily-breakdown"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "dashboard-recent-activity",
            displayName: "Recent Activity",
            aliases: ["recent activity"],
            category: "Dashboard",
            purpose: "Recent Activity, on the Dashboard, shows your most recent transactions for a chosen account (Manual Transactions or a connected account), presented in your Account View Order.",
            navigationPath: "Dashboard → Recent Activity",
            relatedFeatureIDs: ["account-view-order", "dashboard"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "favorites",
            displayName: "Favorites",
            aliases: ["dashboard favorites", "favorites bar"],
            category: "Dashboard",
            purpose: "Favorites is a customizable row of quick shortcuts at the top of the Dashboard to the screens/actions you use most.",
            navigationPath: "Settings → Favorites",
            instructions: "Open Settings and tap Favorites to choose which shortcuts appear in the bar at the top of the Dashboard.",
            relatedFeatureIDs: ["dashboard"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "dashboard",
            displayName: "Dashboard",
            aliases: ["dashboard screen", "home screen"],
            category: "Dashboard",
            purpose: "Dashboard is SpendSmart's one overall home screen — Connected Accounts, Recent Activity, Quick Stats, Budget Exclusions, and Monthly Outlook all live here together. There is only ever one Dashboard; SpendSmart never shows a separate Dashboard per account.",
            navigationPath: "Dashboard tab",
            relatedFeatureIDs: ["connected-accounts", "dashboard-recent-activity", "quick-stats"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "activity-account-picker",
            displayName: "Activity Account Picker",
            aliases: ["activity account picker", "switch account in activity"],
            category: "Activity",
            purpose: "The Account picker at the top of Activity lets you switch which account's transaction history you're viewing — Manual Transactions, or one of your connected accounts.",
            navigationPath: "Activity tab → Account picker",
            relatedFeatureIDs: ["activity-default-account", "activity"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "activity",
            displayName: "Activity",
            aliases: ["view transactions", "see transactions", "transaction history", "activity screen"],
            category: "Activity",
            purpose: "Activity is your full transaction history — every expense, deposit, and refund, whether or not it counts toward Weekly/Monthly totals elsewhere. It's a record-keeping view, not a budgeting calculation.",
            navigationPath: "Activity tab",
            relatedFeatureIDs: ["activity-account-picker", "activity-default-account", "pending", "posted"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "manual-accounts",
            displayName: "Manual Accounts",
            aliases: ["manual account", "manual register", "account register", "account registers"],
            category: "Manual Accounts",
            purpose: "A Manual Account is a register you keep yourself (like a paper checkbook) — checking, savings, or credit card — with its own transactions and its own independent Monthly Plan.",
            navigationPath: "Account Registers tab",
            relatedFeatureIDs: ["add-manual-account", "register-choose-account"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "income-sources",
            displayName: "Income Sources",
            aliases: ["income source", "add income"],
            category: "Monthly Plan",
            purpose: "Income Sources are the paychecks/deposits Monthly Plan uses to estimate your monthly income for that account's plan.",
            navigationPath: "Settings → Account → Monthly Plan → Income Sources",
            relatedFeatureIDs: ["monthly-plan"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "bills-recurring-expenses",
            displayName: "Bills",
            aliases: ["recurring expense", "bills", "add a bill"],
            category: "Monthly Plan",
            purpose: "Bills (Recurring Expenses) are the regular fixed costs Monthly Plan subtracts from your income before figuring out your flexible weekly spending.",
            navigationPath: "Settings → Account → Monthly Plan → Bills",
            relatedFeatureIDs: ["pay-bills", "monthly-plan"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "savings-goal",
            displayName: "Savings Goal",
            aliases: ["monthly savings goal", "savings goal"],
            category: "Monthly Plan",
            purpose: "Savings Goal is the amount Monthly Plan tries to set aside for that account each month before calculating your remaining flexible spending.",
            navigationPath: "Settings → Account → Monthly Plan",
            relatedFeatureIDs: ["monthly-plan", "saved-via-transfer"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "monthly-plan",
            displayName: "Monthly Plan",
            aliases: ["monthly plan screen", "flexible spending"],
            category: "Monthly Plan",
            purpose: "Monthly Plan is where you set up income, bills, and your savings goal to figure out how much you can flexibly spend each week. Each Manual Account has its own completely independent Monthly Plan.",
            navigationPath: "Settings → Account → Monthly Plan",
            instructions: "Tap Monthly Plan, then Income Sources/Bills/Savings Goal to edit each part.",
            relatedFeatureIDs: ["monthly-plan-choose-account", "income-sources", "bills-recurring-expenses", "savings-goal", "scenario-mode"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "budget-settings",
            displayName: "Budget Settings",
            aliases: ["budget settings", "weekly spending limit", "warning threshold"],
            category: "Settings",
            purpose: "Budget Settings holds your Weekly Spending Limit and Monthly Savings Goal display, plus warning-threshold and pending-transaction preferences. Its values are still always derived from Monthly Plan — this screen is tap-to-edit, not directly typable.",
            navigationPath: "Settings → Account → Budget Settings",
            relatedFeatureIDs: ["monthly-plan"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "settings-account",
            displayName: "Account Settings",
            aliases: ["settings account", "account settings screen"],
            category: "Settings",
            purpose: "Settings → Account is the hub for Account Related Options, Budget Settings, Monthly Plan, Security & Privacy, Connected Accounts, Categories, and Account View Order.",
            navigationPath: "Settings → Account",
            relatedFeatureIDs: ["categories", "connected-accounts", "monthly-plan", "budget-settings", "account-view-order"]
        ),

        // MARK: SpendAI itself

        SpendAIAppKnowledgeEntry(
            id: "spendai",
            displayName: "SpendAI",
            aliases: ["spendai", "ask spendsmart", "spend ai"],
            category: "SpendAI",
            purpose: "SpendAI is SpendSmart's built-in assistant — ask it about your finances (transactions, balances, spending) or about the app itself (where a feature lives, what a term means).",
            relatedFeatureIDs: ["ask-another-question", "voice-behavior"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "ask-another-question",
            displayName: "Ask Another Question",
            aliases: ["ask another question", "follow up question"],
            category: "SpendAI",
            purpose: "You can ask SpendAI a follow-up like \"what was the total?\" right after an answer, and it will resolve it against the same topic/date range as your previous question, without you repeating yourself.",
            relatedFeatureIDs: ["spendai"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "voice-behavior",
            displayName: "Voice Input",
            aliases: ["voice input", "microphone", "talk to spendai"],
            category: "SpendAI",
            purpose: "SpendAI's microphone only starts when you tap it — it listens for one question per tap, and never restarts automatically after answering. Leaving the screen (or the app going to background) stops it.",
            relatedFeatureIDs: ["spendai"]
        ),
        SpendAIAppKnowledgeEntry(
            id: "transaction-question-scope",
            displayName: "SpendAI Transaction Scope",
            aliases: ["spendai transaction scope", "which accounts can spendai see"],
            category: "SpendAI",
            purpose: "When you ask SpendAI about transactions (counts, totals, searches), it only looks at your connected (Plaid) accounts' transactions — never your Manual Account register entries, which stay private to their own register.",
            relatedFeatureIDs: ["spendai", "manual-accounts"]
        ),

        // MARK: Debug-only

        SpendAIAppKnowledgeEntry(
            id: "developer-options",
            displayName: "Developer Options",
            aliases: ["developer options", "dev options", "debug options"],
            category: "Debug",
            purpose: "Developer Options is a set of internal diagnostic/testing tools. It's only ever present in a DEBUG build — a Release build of SpendSmart doesn't include this section at all.",
            navigationPath: "Settings → Developer Options (DEBUG builds only)",
            isDebugOnly: true
        ),
    ]

    /// The single deterministic lookup every router/registry call site uses — never re-implemented
    /// elsewhere. `includeDebugOnly` must be `false` for a Release build's questions, so a Release
    /// user is never told to go to a screen that doesn't exist for them (see `isDebugOnly`).
    static func lookup(_ rawTopic: String, includeDebugOnly: Bool) -> LookupResult {
        let normalized = normalize(rawTopic)
        guard !normalized.isEmpty else { return .notFound }

        if let ids = deliberatelyAmbiguousBareTermCandidateIDs[normalized] {
            let candidates = ids.compactMap(entry(id:)).filter { includeDebugOnly || !$0.isDebugOnly }
            if candidates.count > 1 { return .ambiguous(candidates) }
        }

        for entry in entries where includeDebugOnly || !entry.isDebugOnly {
            let candidateStrings = ([entry.displayName] + entry.aliases).map(normalize)
            if candidateStrings.contains(where: { !$0.isEmpty && (normalized == $0 || normalized.contains($0)) }) {
                return .found(entry)
            }
        }
        return .notFound
    }

    static func entry(id: String) -> SpendAIAppKnowledgeEntry? {
        entries.first { $0.id == id }
    }

    /// Lowercases, trims punctuation/whitespace, and drops a small set of filler words that would
    /// otherwise break a contiguous-substring alias match (e.g. "reorder MY accounts" vs. the alias
    /// "reorder accounts"). Deliberately NOT a stemmer/fuzzy matcher — see this type's own header
    /// on why loose matching is avoided.
    static func normalize(_ text: String) -> String {
        let lowered = text.lowercased()
        let stripped = lowered.trimmingCharacters(in: CharacterSet(charactersIn: "?.!"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fillerWords: Set<String> = ["a", "an", "the", "please"]
        let words = stripped.split(separator: " ").map(String.init).filter { !fillerWords.contains($0) }
        return words.joined(separator: " ")
    }
}
#endif
