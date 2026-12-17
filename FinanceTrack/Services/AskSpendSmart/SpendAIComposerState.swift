#if DEBUG
// RELEASE-EXCLUDED: SpendAI is compiled only into Debug builds (see SpendAIFeature).
import Foundation

/// The text a person is composing in Ask SpendAI — and NOTHING else.
///
/// Deliberately separate from `SpendAIFollowUpContext` (the structured context that lets "what did
/// they total?" follow "how many transactions did I have last week?") and from the conversation
/// history. Clearing the composer after a send must never touch either of those, and nothing here
/// can: this type has no reference to them.
struct SpendAIComposerState: Equatable {
    /// The bound text of the input field.
    var draft: String = ""

    /// The last text that was submitted, and when. Used only by `discardEchoOfSubmission`.
    private(set) var lastSubmitted: String?
    private(set) var lastSubmittedAt: Date?

    /// How long after a send a write-back of the exact sent text is treated as an echo.
    static let echoWindow: TimeInterval = 1.0

    /// `true` when there is something worth sending.
    var hasContent: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Captures the trimmed text to send and clears the draft in the SAME step, so the field is blank
    /// the moment the message is accepted and the text can be sent from the returned value (never
    /// re-read from the field). Returns `nil` — leaving the draft untouched — for blank or
    /// whitespace-only input. A second call right after returns `nil`, which is what stops the same
    /// message being sent twice (e.g. return key and send button both firing).
    mutating func takeSubmission(now: Date = .now) -> String? {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lastSubmitted = trimmed
        lastSubmittedAt = now
        draft = ""
        return trimmed
    }

    /// An input method (keyboard commit on dismissal, dictation finalizing) can write the text that was
    /// just sent back into the field after it was cleared. If the field now holds EXACTLY the sent text
    /// within a moment of the send, that is an echo, not a new draft: discard it. Anything different —
    /// including the first character of a new question — is untouched and ends the echo window, so
    /// deliberately asking the same question again later is never swallowed.
    mutating func discardEchoOfSubmission(now: Date = .now) {
        guard let sent = lastSubmitted, let at = lastSubmittedAt else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == sent, now.timeIntervalSince(at) <= Self.echoWindow {
            draft = ""
        } else if !trimmed.isEmpty {
            lastSubmitted = nil
            lastSubmittedAt = nil
        }
    }

    /// Starts from a blank field (a new conversation, or the mic icon beginning a voice question).
    mutating func reset() {
        draft = ""
        lastSubmitted = nil
        lastSubmittedAt = nil
    }
}
#endif
