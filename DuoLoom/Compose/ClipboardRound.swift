import Foundation

/// Proof that the current complete translation is what the system clipboard holds:
/// the result it belongs to and the clipboard change count right after the write.
nonisolated struct CopyReceipt: Equatable, Sendable {
    let resultID: Int
    let changeCount: Int
}

/// What the compose window remembers about the clipboard from one summon to the next close
/// (SPEC §4.2).
///
/// A user who submits a draft asks for a copy of its translation. So the clipboard is compared
/// with what it held at that moment, and nothing that happened before the submission counts:
/// neither a copy in another app nor a visit there. Only something copied after it is kept.
/// `ComposeModel` decides which event happened; this type only knows the rules.
nonisolated struct ClipboardRound: Equatable, Sendable {
    private(set) var id = 0
    /// From the summon until the panel is closed. Hiding or covering the panel ends nothing.
    private(set) var isOpen = false
    /// Change count the clipboard must still have for an automatic write.
    private(set) var baselineCount: Int?
    /// The translation of the draft as it is was copied, so the user has what the draft was for.
    private(set) var isTranslationTaken = false
    /// The user has gone elsewhere with that copy, so this text is done. It stays so when the
    /// keyboard comes back by itself, because another window of DuoLoom closed.
    private(set) var isFinished = false

    /// Starts a new round: first open, reopen after a close, or the next text.
    mutating func open() {
        id += 1
        isOpen = true
        baselineCount = nil
        translationWasWithdrawn()
    }

    mutating func close() {
        isOpen = false
        baselineCount = nil
        translationWasWithdrawn()
    }

    /// The draft changed or is translated again. What was copied belongs to an earlier version.
    mutating func translationWasWithdrawn() {
        isTranslationTaken = false
        isFinished = false
    }

    /// The keyboard went to another window or app.
    mutating func leave() {
        if isTranslationTaken { isFinished = true }
    }

    /// The user came back to go on with this text.
    mutating func resume() {
        isFinished = false
    }

    /// The user submitted the draft.
    mutating func submit(changeCount: Int) {
        baselineCount = changeCount
    }

    /// A full-translation write by this window succeeded (automatic or manual).
    mutating func recordWrite(changeCount: Int) {
        guard isOpen else { return }
        baselineCount = changeCount
        isTranslationTaken = true
    }

    /// Final check before an automatic write for a request that started in round `roundID`.
    func permitsAutoCopy(roundID: Int, changeCount: Int) -> Bool {
        isOpen && roundID == id && changeCount == baselineCount
    }
}
