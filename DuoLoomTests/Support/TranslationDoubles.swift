import Foundation
@testable import DuoLoom

/// Provider whose streams are driven step by step from the test.
nonisolated final class ScriptedProvider: TranslationProvider, @unchecked Sendable {
    private typealias Continuation = AsyncThrowingStream<TranslationChunk, any Error>.Continuation

    private let lock = NSLock()
    private var recorded: [TranslationRequest] = []
    private var continuations: [Continuation] = []

    var requests: [TranslationRequest] {
        lock.withLock { recorded }
    }

    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<TranslationChunk, any Error> {
        AsyncThrowingStream { continuation in
            lock.withLock {
                recorded.append(request)
                continuations.append(continuation)
            }
        }
    }

    private func continuation(_ index: Int?) -> Continuation? {
        lock.withLock {
            let resolved = index ?? continuations.count - 1
            return continuations.indices.contains(resolved) ? continuations[resolved] : nil
        }
    }

    /// Sends content to request `index`, or to the latest request.
    func send(_ text: String, to index: Int? = nil) {
        continuation(index)?.yield(.content(text))
    }

    func sendReasoning(to index: Int? = nil) {
        send(chunk: .reasoning, to: index)
    }

    func send(chunk: TranslationChunk, to index: Int? = nil) {
        continuation(index)?.yield(chunk)
    }

    /// Confirms that request `index` is complete and ends its stream.
    func finish(_ index: Int? = nil) {
        signalEnd(index)
        cutOff(index)
    }

    /// Confirms completion but keeps the stream open.
    func signalEnd(_ index: Int? = nil) {
        continuation(index)?.yield(.finished)
    }

    /// Ends the stream without having confirmed that the translation is complete.
    func cutOff(_ index: Int? = nil) {
        continuation(index)?.finish()
    }

    func fail(_ message: String, _ index: Int? = nil) {
        fail(TranslationFailure.message(message), index)
    }

    func fail(_ failure: TranslationFailure, _ index: Int? = nil) {
        continuation(index)?.finish(throwing: failure)
    }
}

/// Stands in for the technical comparison. It answers with `review`, at once or, while
/// `waits` is set, only when the test calls `answer()`.
nonisolated final class ScriptedVerifier: TranslationVerifier, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var storedReview: TranslationReview?
    private var storedWaits = false

    var review: TranslationReview? {
        get { lock.withLock { storedReview } }
        set { lock.withLock { storedReview = newValue } }
    }

    var waits: Bool {
        get { lock.withLock { storedWaits } }
        set { lock.withLock { storedWaits = newValue } }
    }

    func verify(source: String, translation: String) async -> TranslationReview? {
        if waits {
            await withCheckedContinuation { continuation in
                lock.withLock { waiting.append(continuation) }
            }
        }
        return review
    }

    func answer() {
        let continuations = lock.withLock {
            defer { waiting = [] }
            return waiting
        }
        continuations.forEach { $0.resume() }
    }
}

/// Lets main-actor tasks run until `condition` holds or the timeout expires.
@discardableResult
func eventually(timeout: Duration = .seconds(2), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        if clock.now >= deadline { return false }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return true
}

/// Gives already-queued main-actor work a chance to run.
func settle() async {
    for _ in 0..<5 {
        try? await Task.sleep(for: .milliseconds(2))
    }
}
