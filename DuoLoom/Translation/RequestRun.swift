import Foundation

/// One request from start to end, for translations and connection tests alike. It passes
/// the provider's chunks on, enforces the time limits of SPEC §5.4 and reports the end
/// exactly once. After `cancel()` it reports nothing.
final class RequestRun {
    enum End {
        case finished
        /// The stream ended without the provider confirming that the reply is complete.
        case cutOff
        case failed(any Error)
    }

    private let timeouts: TimeoutPolicy
    private let scheduler: DelayScheduler
    private let onChunk: (TranslationChunk) -> Void
    private let onEnd: (End) -> Void
    private var task: Task<Void, Never>?
    /// The limit for the first output, later the one for the pause between two outputs.
    private var progressLimit: ScheduledWork?
    private var totalLimit: ScheduledWork?
    private var hasProgress = false
    private var isOver = false

    init(
        _ request: TranslationRequest, provider: TranslationProvider, scheduler: DelayScheduler,
        onChunk: @escaping (TranslationChunk) -> Void, onEnd: @escaping (End) -> Void
    ) {
        timeouts = request.target.timeouts
        self.scheduler = scheduler
        self.onChunk = onChunk
        self.onEnd = onEnd
        let stream = provider.translate(request)
        task = Task { [weak self] in
            do {
                for try await chunk in stream {
                    guard let self, !self.isOver else { return }
                    self.receive(chunk)
                }
                self?.end(.cutOff)
            } catch {
                self?.end(.failed(error))
            }
        }
    }

    func cancel() {
        isOver = true
        progressLimit?.cancel()
        totalLimit?.cancel()
        task?.cancel()
    }

    private func receive(_ chunk: TranslationChunk) {
        switch chunk {
        case .sent:
            progressLimit = limit(timeouts.firstProgress, "No answer within \(timeouts.firstProgress.components.seconds) s. Try again.")
            totalLimit = limit(TimeoutPolicy.total, "Not finished after \(TimeoutPolicy.total.components.seconds / 60) minutes. Shorten the text or choose another model.")
        case .reasoning, .content:
            hasProgress = true
            restartActivityLimit()
        case .stop:
            if hasProgress { restartActivityLimit() }
        case .finished:
            end(.finished)
            return
        }
        onChunk(chunk)
    }

    private func restartActivityLimit() {
        progressLimit?.cancel()
        progressLimit = limit(TimeoutPolicy.activity, "The reply stalled for \(TimeoutPolicy.activity.components.seconds) s. Try again.")
    }

    private func limit(_ duration: Duration, _ message: String) -> ScheduledWork {
        scheduler.schedule(after: duration) { [weak self] in
            self?.end(.failed(TranslationFailure.message(message)))
        }
    }

    private func end(_ end: End) {
        guard !isOver else { return }
        cancel()
        onEnd(end)
    }
}
