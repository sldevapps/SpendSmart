import XCTest
@testable import FinanceTrack

/// ASK SPENDAI — the question field is blank after a send.
///
/// A `TextField` cannot be driven in a unit test, so this covers: the composer model that owns the
/// input text, the REAL conversation model (with a stubbed service), the REAL orchestrator for the
/// follow-up-context check, the voice service's transcript, and source assertions for the view's wiring.
@MainActor
final class SpendAIComposerTests: XCTestCase {

    // MARK: Stubs

    private struct Offline: Error {}

    private final class FakeService: AskSpendSmartServicing {
        var results: [Result<String, Error>]
        var delayNanoseconds: UInt64 = 0
        private(set) var received: [String] = []
        init(_ results: [Result<String, Error>] = [.success("Answer")]) { self.results = results }
        func send(_ userMessage: String) async throws -> String {
            received.append(userMessage)
            if delayNanoseconds > 0 { try? await Task.sleep(nanoseconds: delayNanoseconds) }
            return try results[min(received.count - 1, results.count - 1)].get()
        }
        func updateToolContext(_ context: AskSpendSmartToolContext) {}
    }

    private func model(_ service: FakeService) -> AskSpendSmartConversationModel {
        AskSpendSmartConversationModel(availability: .available, service: service)
    }

    private func source(_ relativePath: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(relativePath)
        return try String(contentsOf: url, encoding: .utf8)
    }

    private let question = "How many transactions do I have just for October"

    // MARK: 1–5. The composer

    func testNonEmptyQuestionCanBeSubmitted() {
        var composer = SpendAIComposerState()
        composer.draft = "  \(question)  \n"
        XCTAssertTrue(composer.hasContent)
        XCTAssertEqual(composer.takeSubmission(), question, "the trimmed text is what gets sent")
    }

    func testInputFieldIsEmptyAfterSubmission() {
        var composer = SpendAIComposerState()
        composer.draft = question
        _ = composer.takeSubmission()
        XCTAssertEqual(composer.draft, "")
        XCTAssertFalse(composer.hasContent, "so the placeholder is showing again")
    }

    func testSecondQuestionStartsFromAnEmptyField() {
        var composer = SpendAIComposerState()
        composer.draft = question
        _ = composer.takeSubmission()
        XCTAssertEqual(composer.draft, "")
        composer.draft = "What did they total?"
        XCTAssertEqual(composer.takeSubmission(), "What did they total?")
        XCTAssertEqual(composer.draft, "")
    }

    func testBlankAndWhitespaceOnlyQuestionsAreNotSubmitted() async {
        var composer = SpendAIComposerState()
        for blank in ["", "   ", "\n\t "] {
            composer.draft = blank
            XCTAssertNil(composer.takeSubmission(), "“\(blank)” must not be sent")
            XCTAssertFalse(composer.hasContent)
        }
        let service = FakeService()
        let conversation = model(service)
        await conversation.send("   ")
        XCTAssertTrue(conversation.messages.isEmpty)
        XCTAssertTrue(service.received.isEmpty)
    }

    // MARK: 2, 7, 10. Conversation history, failure, and duplicates

    func testSubmittedMessageIsPreservedInTheConversationAfterTheFieldClears() async throws {
        var composer = SpendAIComposerState()
        composer.draft = question
        let text = try XCTUnwrap(composer.takeSubmission())
        let service = FakeService([.success("You had 12 transactions in October.")])
        let conversation = model(service)
        await conversation.send(text)
        XCTAssertEqual(composer.draft, "")
        XCTAssertEqual(conversation.messages.map(\.text), [question, "You had 12 transactions in October."])
        XCTAssertEqual(service.received, [question])
    }

    func testAFailedAnswerNeitherRepopulatesTheFieldNorRemovesTheQuestion() async throws {
        var composer = SpendAIComposerState()
        composer.draft = question
        let text = try XCTUnwrap(composer.takeSubmission())
        let conversation = model(FakeService([.failure(Offline())]))
        await conversation.send(text)
        XCTAssertEqual(composer.draft, "", "a failure must not put the old question back in the field")
        XCTAssertEqual(conversation.messages.map(\.text), [question], "the asked question stays visible in the history")
        if case .failed = conversation.sendState {} else { XCTFail("expected a failed send state, got \(conversation.sendState)") }
    }

    func testClearingTheFieldCannotCauseASecondSend() async throws {
        var composer = SpendAIComposerState()
        composer.draft = question
        XCTAssertNotNil(composer.takeSubmission())
        XCTAssertNil(composer.takeSubmission(), "return key and send button firing together must not send twice")

        let service = FakeService()
        service.delayNanoseconds = 80_000_000
        let conversation = model(service)
        async let first: Void = conversation.send(question)
        async let second: Void = conversation.send(question)
        _ = await (first, second)
        XCTAssertEqual(conversation.messages.filter { $0.role == .user }.count, 1)
        XCTAssertEqual(service.received.count, 1)
    }

    // MARK: 6. Composer and follow-up context are independent

    func testClearingTheComposerDoesNotClearTheFollowUpContext() async throws {
        let calendar = Calendar.current
        func at(_ day: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: 12)) ?? .now }
        let now = at(28)
        let txs = [
            FinanceTransaction(amount: 30, date: at(22), type: .expense, source: .plaid, merchantName: "Kroger", plaidAccountId: "a"),
            FinanceTransaction(amount: 20, date: at(24), type: .expense, source: .plaid, merchantName: "Shell", plaidAccountId: "a"),
        ]
        let context = AskSpendSmartToolContext(transactions: txs, accounts: [], plaidConnections: [], incomeSources: [], recurringExpenses: [], budgetSettings: BudgetSettings(), monthlyPlanSettings: nil, now: now)
        struct Planner: SpendAIQueryPlanning { func makePlan(for question: String, now: Date, followUp: SpendAIFollowUpContext?) async throws -> SpendAIQueryPlan? { nil } }
        struct Wording: SpendAIWordingGenerating {
            func word(question: String, result: SpendAIQueryResult) async throws -> String { "" }
            func plainReply(to question: String) async throws -> String { "<<chat>>" }
        }

        var composer = SpendAIComposerState()
        composer.draft = "How many transactions did I have last week?"
        let first = try XCTUnwrap(composer.takeSubmission())
        let one = try await SpendAIQueryOrchestrator.handle(question: first, context: context, now: now, followUp: nil, planner: Planner(), wording: Wording())
        XCTAssertEqual(composer.draft, "", "the visible field is cleared…")
        XCTAssertNotNil(one.followUp, "…while the structured context is untouched")

        composer.draft = "What did they total?"
        let second = try XCTUnwrap(composer.takeSubmission())
        let two = try await SpendAIQueryOrchestrator.handle(question: second, context: context, now: now, followUp: one.followUp, planner: Planner(), wording: Wording())
        XCTAssertTrue(two.answer.contains("$50.00"), two.answer)
        XCTAssertTrue(two.answer.contains("Sep 20 through Sep 26"), two.answer)
    }

    func testTheComposerTypeHasNoLinkToFollowUpContextOrHistory() throws {
        let text = try source("FinanceTrack/Services/AskSpendSmart/SpendAIComposerState.swift")
        let code = text.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        for forbidden in ["SpendAIFollowUpContext", "AskSpendSmartConversationModel", "AskSpendSmartMessage", "SpendAIQueryOrchestrator"] {
            XCTAssertFalse(code.contains(forbidden), "the composer must not reference \(forbidden)")
        }
    }

    // MARK: Echo of the sent text (defensive: keyboard commit / dictation finalizing)

    func testASentQuestionWrittenBackWithinAMomentIsDiscarded() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var composer = SpendAIComposerState()
        composer.draft = question
        _ = composer.takeSubmission(now: t0)
        composer.draft = question                         // an input method re-inserts the sent text
        composer.discardEchoOfSubmission(now: t0.addingTimeInterval(0.2))
        XCTAssertEqual(composer.draft, "")
    }

    func testTypingSomethingDifferentIsNeverTreatedAsAnEcho() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var composer = SpendAIComposerState()
        composer.draft = question
        _ = composer.takeSubmission(now: t0)
        composer.draft = "W"
        composer.discardEchoOfSubmission(now: t0.addingTimeInterval(0.1))
        XCTAssertEqual(composer.draft, "W")
        // The echo window is now closed: asking the identical question again on purpose is kept.
        composer.draft = question
        composer.discardEchoOfSubmission(now: t0.addingTimeInterval(0.3))
        XCTAssertEqual(composer.draft, question)
    }

    func testAskingTheSameQuestionAgainLaterIsNotSwallowed() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var composer = SpendAIComposerState()
        composer.draft = question
        _ = composer.takeSubmission(now: t0)
        composer.draft = question                         // pasted a few seconds later, on purpose
        composer.discardEchoOfSubmission(now: t0.addingTimeInterval(5))
        XCTAssertEqual(composer.draft, question)
    }

    // MARK: 4, 8, 11. Voice, placeholder and New Conversation

    func testVoiceBarShowsItsPlaceholderAgainOnceTheQuestionIsSent() {
        let voice = SpendAIVoiceInputService()
        voice.debugSetTranscript(question)
        XCTAssertEqual(voice.transcript, question)
        voice.clearTranscript()
        XCTAssertTrue(voice.transcript.isEmpty, "empty transcript ⇒ the bar shows “Ask another question…”")
        voice.clearTranscript()                           // idempotent
        XCTAssertTrue(voice.transcript.isEmpty)
    }

    func testViewWiringSendsTypedAndVoiceQuestionsThroughOneClearingPath() throws {
        let view = try source("FinanceTrack/Views/AskSpendSmart/AskSpendSmartView.swift")
        // One source of truth for the field, no leftover raw string state.
        XCTAssertTrue(view.contains("@State private var composer = SpendAIComposerState()"))
        XCTAssertFalse(view.contains("inputText"))
        XCTAssertTrue(view.contains("TextField(\"Ask SpendAI a question\", text: $composer.draft, axis: .vertical)"))
        // Voice writes the same field, then uses the same send.
        XCTAssertTrue(view.contains("composer.draft = transcript\n            send(conversationModel)"))
        // The shared send: capture + clear in one step, then clear the voice transcript.
        guard let start = view.range(of: "private func send(_ conversationModel: AskSpendSmartConversationModel) {") else { return XCTFail("send not found") }
        let body = String(view[start.lowerBound...].prefix(1200))
        let take = try XCTUnwrap(body.range(of: "composer.takeSubmission()"))
        let clearVoice = try XCTUnwrap(body.range(of: "voiceInput.clearTranscript()"))
        let task = try XCTUnwrap(body.range(of: "Task {"))
        XCTAssertLessThan(take.lowerBound, clearVoice.lowerBound)
        XCTAssertLessThan(clearVoice.lowerBound, task.lowerBound, "cleared before the async answer flow starts")
        XCTAssertTrue(body.contains("conversationModel.send(text, context: freshContext)"), "the captured value is what is sent")
        // The return key and the button both use it.
        XCTAssertTrue(view.contains(".onSubmit { send(conversationModel) }"))
        XCTAssertTrue(view.contains("Button {\n                send(conversationModel)"))
    }

    func testNewConversationStartsWithABlankComposerAndNoLeftoverDictation() throws {
        let view = try source("FinanceTrack/Views/AskSpendSmart/AskSpendSmartView.swift")
        guard let start = view.range(of: "private func startNewConversation(restoring: Bool) {"),
              let end = view.range(of: "private func dismissKeyboard()") else { return XCTFail("functions not found") }
        let body = String(view[start.lowerBound..<end.lowerBound])
        XCTAssertTrue(body.contains("composer.reset()"))
        XCTAssertTrue(body.contains("voiceInput.clearTranscript()"))
        var composer = SpendAIComposerState()
        composer.draft = "an unsent draft"
        composer.reset()
        XCTAssertEqual(composer.draft, "")
    }

    func testStartingANewConversationClearsHistoryWithoutClearingTheOtherWayAround() async throws {
        // History is a separate object: resetting the composer leaves it intact.
        let conversation = model(FakeService())
        await conversation.send(question)
        var composer = SpendAIComposerState()
        composer.draft = "draft"
        composer.reset()
        XCTAssertEqual(conversation.messages.count, 2, "clearing the field must not erase history")
    }

    // MARK: Keyboard behavior is preserved as it was

    func testSendStillDismissesTheKeyboardExactlyAsBefore() throws {
        let view = try source("FinanceTrack/Views/AskSpendSmart/AskSpendSmartView.swift")
        guard let start = view.range(of: "private func send(_ conversationModel: AskSpendSmartConversationModel) {") else { return XCTFail("send not found") }
        XCTAssertTrue(String(view[start.lowerBound...].prefix(1200)).contains("dismissKeyboard()"), "the existing, intentional keyboard dismissal is unchanged")
    }
}
