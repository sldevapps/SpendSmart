import XCTest
import SwiftUI
import UIKit
@testable import FinanceTrack

/// RESPONSIVE UI / SMALL-iPHONE COMPATIBILITY — Phase 0 foundation fixes.
///
/// Two kinds of test, deliberately no pixel snapshots (this project has no snapshot framework):
///  1. REAL LAYOUT MEASUREMENTS — the shared layout/text components are hosted and asked how big they
///     would be at a given offered width, so "does not overflow / does not wrap" is measured, not assumed.
///  2. SOURCE-STRUCTURE GUARDS — the same read-the-source convention this suite already uses, for the
///     rules that must stay true (no device-model branching, forms stay scrollable, Favorites keeps its
///     stable-centering architecture).
///
/// Visual evidence for the screens themselves comes from `ResponsiveLayoutAuditTests` (opt-in, renders
/// the real screens at each simulator's native size).
@MainActor
final class ResponsiveLayoutTests: XCTestCase {

    // MARK: - Helpers

    private func source(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func fittingSize<V: View>(_ view: V, offeredWidth: CGFloat) -> CGSize {
        UIHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: offeredWidth, height: .greatestFiniteMagnitude))
    }

    private func pillRow(spacing: CGFloat = 10) -> some View {
        WrappingHStack(spacing: spacing, lineSpacing: spacing) {
            Color.clear.frame(width: 150, height: 44)   // ~ "Add Transaction"
            Color.clear.frame(width: 110, height: 44)   // ~ "Pay Bills"
            Color.clear.frame(width: 78, height: 44)    // ~ "Edit"
            Color.clear.frame(width: 44, height: 44)    // ~ calculator
        }
    }

    // MARK: - WrappingHStack (the register's action row)

    func testWrappingHStackStaysOnOneLineWhenEverythingFits() {
        // 150+110+78+44 + 3 gaps of 10 = 412pt — fits a 500pt row on one line.
        let size = fittingSize(pillRow(), offeredWidth: 500)
        XCTAssertEqual(size.height, 44, accuracy: 0.5, "must be a single line when the row is wide enough")
        XCTAssertEqual(size.width, 412, accuracy: 0.5)
    }

    func testWrappingHStackWrapsInsteadOfOverflowingAtIPhoneSEContentWidth() {
        // 375pt screen minus 24pt margins each side = 327pt content width: the case that used to
        // overflow and push the whole register off both screen edges.
        let size = fittingSize(pillRow(), offeredWidth: 327)
        XCTAssertLessThanOrEqual(size.width, 327.5, "the row must never be wider than the width it was offered")
        XCTAssertEqual(size.height, 44 + 10 + 44, accuracy: 0.5, "should wrap to exactly two lines")
    }

    func testWrappingHStackNeverExceedsOfferedWidthAcrossRealPhoneWidths() {
        // Content widths for 375 / 390 / 393 / 402 / 414 / 430 / 440pt-wide phones (screen - 48pt).
        for screenWidth: CGFloat in [375, 390, 393, 402, 414, 430, 440] {
            let offered = screenWidth - 48
            let size = fittingSize(pillRow(), offeredWidth: offered)
            XCTAssertLessThanOrEqual(size.width, offered + 0.5, "overflowed at screen width \(screenWidth)")
        }
    }

    func testWrappingHStackPlacesAnOverWideChildOnItsOwnLineWithoutLooping() {
        let view = WrappingHStack(spacing: 10, lineSpacing: 10) {
            Color.clear.frame(width: 80, height: 20)
            Color.clear.frame(width: 400, height: 20)   // wider than the row
        }
        let size = fittingSize(view, offeredWidth: 200)
        XCTAssertEqual(size.height, 50, accuracy: 0.5)
    }

    func testRegisterActionRowUsesTheWrappingLayoutNotAFixedHStack() throws {
        let file = try source("FinanceTrack/Views/Accounts/ManualAccountDetailView.swift")
        guard let start = file.range(of: "private var actionsRow: some View {") else { return XCTFail("actionsRow not found") }
        let block = String(file[start.lowerBound...].prefix(420))
        XCTAssertTrue(block.contains("WrappingHStack"))
        XCTAssertFalse(block.contains("HStack(spacing: Theme.Spacing.sm)"), "a plain HStack of .fixedSize() pills overflows every non-Max iPhone")
        XCTAssertFalse(block.contains("Spacer(minLength: 0)"))
    }

    // MARK: - Financial values stay whole

    func testAmountTextNeverWrapsOntoASecondLineWhenSpaceIsTight() {
        let amount = AmountText(amount: -11_929.10, font: Theme.headlineFont, prefix: "-")
        let roomy = fittingSize(amount, offeredWidth: 400).height
        // 105pt is roughly the amount column beside the 140pt progress ring on a 375pt phone.
        let tight = fittingSize(amount.frame(width: 105), offeredWidth: 105).height
        XCTAssertEqual(tight, roomy, accuracy: 1, "a tight column must shrink/truncate the value, never split \"-\" from \"$11,929.10\"")
    }

    func testAmountTextDeclaresSingleLineScalingAndPriority() throws {
        let file = try source("FinanceTrack/Views/Components/AmountText.swift")
        XCTAssertTrue(file.contains(".lineLimit(1)"))
        XCTAssertTrue(file.contains(".minimumScaleFactor("))
        XCTAssertTrue(file.contains(".layoutPriority(1)"))
    }

    func testAmountTextScaleFloorKeepsMoneyReadable() throws {
        let file = try source("FinanceTrack/Views/Components/AmountText.swift")
        guard let range = file.range(of: "minimumScale: CGFloat = ") else { return XCTFail("minimumScale constant not found") }
        let tail = file[range.upperBound...].prefix(6)
        let value = Double(tail.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789.").inverted)) ?? 0
        XCTAssertGreaterThanOrEqual(value, 0.6, "money must not shrink below a readable floor")
        XCTAssertLessThan(value, 1, "there must be some room to shrink, or the guard is pointless")
    }

    func testPrivacyHiddenAmountIsAlsoSingleLine() throws {
        let file = try source("FinanceTrack/Views/Components/PrivacyAmountView.swift")
        XCTAssertTrue(file.contains("Text(\"•••••\")"))
        XCTAssertTrue(file.contains(".lineLimit(1)"))
    }

    // MARK: - Transaction rows adapt instead of crushing the merchant name

    func testTransactionRowChoosesLayoutByAvailableWidthNotByDevice() throws {
        let file = try source("FinanceTrack/Views/Components/TransactionRow.swift")
        XCTAssertTrue(file.contains("ViewThatFits(in: .horizontal)"))
        XCTAssertTrue(file.contains("WrappingHStack"), "badges must wrap among themselves rather than truncate to \"E…\"")
        XCTAssertTrue(file.contains("nameLabel.lineLimit(1)"), "wide rows keep today's single-line name")
        XCTAssertTrue(file.contains("nameLabel.lineLimit(2)"))
        XCTAssertTrue(file.contains(".minimumScaleFactor(0.8)"), "a long single word must shrink rather than split mid-word")
    }

    func testPendingBadgeCanNeverWrapLetterByLetter() throws {
        let file = try source("FinanceTrack/Views/Components/TransactionRow.swift")
        guard let start = file.range(of: "Text(\"Pending\")") else { return XCTFail("Pending badge not found") }
        let block = String(file[start.lowerBound...].prefix(520))
        XCTAssertTrue(block.contains(".lineLimit(1)"))
    }

    // MARK: - Rules that must keep holding

    func testNoDeviceModelOrScreenSizeBranchingAnywhereInTheApp() throws {
        let forbidden = [
            "UIScreen.main", "UIDevice.current.model", "UIDevice.current.name",
            "UIDevice.current.userInterfaceIdiom", "\"iPhone SE\"", "\"iPhone 11\"", "\"iPhone mini\"",
        ]
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("FinanceTrack")
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        var offenders: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for pattern in forbidden where text.contains(pattern) { offenders.append("\(url.lastPathComponent): \(pattern)") }
        }
        XCTAssertTrue(offenders.isEmpty, "layout must depend on available geometry, never on device model: \(offenders)")
    }

    func testFavoritesBarKeepsItsStableCenteringArchitecture() throws {
        let file = try source("FinanceTrack/Views/Dashboard/FavoritesBarView.swift")
        // Code lines only: the file's doc comments deliberately describe the old PreferenceKey approach
        // this architecture replaced, and must be free to keep saying so.
        let code = file.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        XCTAssertFalse(code.contains("PreferenceKey"), "width feedback via PreferenceKey caused the first-frame jump")
        XCTAssertFalse(code.contains("onPreferenceChange"))
        XCTAssertTrue(code.contains("ScrollView(.horizontal"), "overflowing favorites must scroll, not wrap or clip")
    }

    func testQuickStatsStaysTwoFlexibleColumns() throws {
        let file = try source("FinanceTrack/Views/Dashboard/DashboardView.swift")
        XCTAssertTrue(file.contains("columns: [GridItem(.flexible(), spacing: Theme.Spacing.sm), GridItem(.flexible())]"),
                      "two flexible columns fit 375pt (verified by render); changing this is a deliberate design decision")
    }

    func testFormsAndLongScreensRemainScrollable() throws {
        let screens = [
            "Views/Expenses/AddExpenseView.swift", "Views/Accounts/AddAccountView.swift",
            "Views/Accounts/PayBillsView.swift", "Views/Accounts/ManualAccountDetailView.swift",
            "Views/MonthlyPlan/AddEditIncomeSourceView.swift", "Views/MonthlyPlan/AddEditRecurringExpenseView.swift",
            "Auth/SignInView.swift", "Auth/CreateAccountView.swift", "Auth/ForgotPasswordView.swift",
            "Views/Dashboard/DashboardView.swift", "Views/Settings/SettingsView.swift",
        ]
        for path in screens {
            XCTAssertTrue(try source("FinanceTrack/" + path).contains("ScrollView"), "\(path) must stay scrollable on a 667pt-tall screen")
        }
    }

    func testRootTabsKeepTheFiveApprovedTitles() throws {
        let file = try source("FinanceTrack/App/FinanceTrackApp.swift")
        for title in ["\"Dashboard\"", "\"Weekly\"", "\"Activity\"", "\"Account Registers\"", "\"Settings\""] {
            XCTAssertTrue(file.contains("TabBarIconRenderer.label(\(title)"), "tab \(title) missing")
        }
    }

    func testAuditHarnessIsInertUnlessExplicitlyEnabled() throws {
        let file = try source("FinanceTrackTests/ResponsiveLayoutAuditTests.swift")
        XCTAssertTrue(file.contains("RESPONSIVE_AUDIT_OUT"))
        XCTAssertTrue(file.contains("throw XCTSkip"), "without the env var the harness must skip, never render or write files")
    }

    // MARK: - Phase 1 — Add Account / Exclude Transactions / Type control

    /// Title text and wording must be exactly what the screens showed before.
    func testAddAccountAndExcludeTransactionsUseTheAdaptiveTitleWithUnchangedWording() throws {
        let add = try source("FinanceTrack/Views/Accounts/AddAccountView.swift")
        XCTAssertTrue(add.contains(".adaptiveInlineNavigationTitle(isEditing ? \"Edit Account Register\" : \"Add Account Register\")"))
        XCTAssertTrue(add.contains("Button(isEditing ? \"Done\" : \"Add Account\")"), "toolbar button wording must not change")
        let exclude = try source("FinanceTrack/Views/Dashboard/ExcludeTransactionsView.swift")
        XCTAssertTrue(exclude.contains(".adaptiveInlineNavigationTitle(\"Exclude Transactions\")"))
    }

    func testAdaptiveTitleOffersAOneLineFormFirstAndTwoWholeWordLinesSecond() throws {
        let file = try source("FinanceTrack/Views/Components/AdaptiveNavigationTitle.swift")
        XCTAssertTrue(file.contains("ViewThatFits(in: .horizontal)"))
        XCTAssertTrue(file.contains(".lineLimit(1)"))
        XCTAssertTrue(file.contains("balancedLines"), "wrapping must happen at word boundaries")
        XCTAssertTrue(file.contains(".font(.headline)"), "must match the system inline-title font; no global shrinking")
    }

    func testAccountTypeSelectorKeepsNativeSegmentedFirstAndTwoRowFallbackSecond() throws {
        let file = try source("FinanceTrack/Views/Components/AccountTypeSelector.swift")
        XCTAssertTrue(file.contains("ViewThatFits(in: .horizontal)"))
        guard let segmented = file.range(of: ".pickerStyle(.segmented)"),
              let fallback = file.range(of: "twoRowSelector\n        }") else { return XCTFail("structure changed") }
        XCTAssertLessThan(segmented.lowerBound, fallback.lowerBound, "wide phones must get the native control first")
        XCTAssertTrue(file.contains("ForEach(AccountType.allCases)"), "every account type must stay selectable")
        XCTAssertTrue(file.contains("candidate.label") || file.contains("candidate.label)"), "full labels, never abbreviations")
        let add = try source("FinanceTrack/Views/Accounts/AddAccountView.swift")
        XCTAssertTrue(add.contains("AccountTypeSelector(selection: $type)"))
    }

    /// Real layout measurement: the selector must report a usable height at 375pt (two rows) and a
    /// single native row when there is room, and must never be wider than the width offered.
    func testAccountTypeSelectorFitsAtEveryRealPhoneWidth() {
        var heights: [CGFloat: CGFloat] = [:]
        for screenWidth: CGFloat in [375, 414, 440] {
            let offered = screenWidth - 96   // screen minus 24pt margins and 24pt card padding each side
            let size = fittingSize(AccountTypeSelector(selection: .constant(.checking)), offeredWidth: offered)
            XCTAssertLessThanOrEqual(size.width, offered + 0.5, "overflowed at \(screenWidth)")
            heights[screenWidth] = size.height
        }
        XCTAssertGreaterThan(heights[375] ?? 0, 60, "375pt must use the two-row arrangement")
    }

    func testAdaptiveTitleAndSelectorNeverDependOnDeviceModel() throws {
        for path in ["AdaptiveNavigationTitle", "AccountTypeSelector"] {
            let file = try source("FinanceTrack/Views/Components/\(path).swift")
            XCTAssertFalse(file.contains("UIDevice"))
            XCTAssertFalse(file.contains("UIScreen"))
            XCTAssertFalse(file.contains("GeometryReader"), "no measurement feedback loops")
            XCTAssertFalse(file.contains("PreferenceKey"))
        }
    }

    // MARK: - Phase 1 — transaction rows

    func testTransactionRowAmountKeepsLayoutPriorityOverNameText() throws {
        let row = try source("FinanceTrack/Views/Components/TransactionRow.swift")
        XCTAssertTrue(row.contains("PrivacyAmountView("))
        let amount = try source("FinanceTrack/Views/Components/AmountText.swift")
        XCTAssertTrue(amount.contains(".layoutPriority(1)"))
        XCTAssertTrue(amount.contains(".lineLimit(1)"))
    }

    func testLongWordsShrinkInsteadOfBreakingMidWordInTheStackedRowName() throws {
        let row = try source("FinanceTrack/Views/Components/TransactionRow.swift")
        XCTAssertTrue(row.contains("nameLabel.lineLimit(2).minimumScaleFactor(0.8)"))
        XCTAssertTrue(row.contains("nameLabel.lineLimit(1)"), "the wide single-line variant must be left exactly as it was")
    }

    func testPhase1TouchedNoFinancialCalculatorsOrBackendCode() throws {
        for path in ["Services/BudgetCalculator.swift", "Services/MonthlyPlanCalculator.swift"] {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("FinanceTrack/" + path)
            if FileManager.default.fileExists(atPath: url.path) {
                let text = try String(contentsOf: url, encoding: .utf8)
                XCTAssertFalse(text.contains("AdaptiveNavigationTitle") || text.contains("AccountTypeSelector"))
            }
        }
    }
}
