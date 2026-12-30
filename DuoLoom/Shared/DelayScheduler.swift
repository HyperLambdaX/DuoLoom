import Foundation

protocol ScheduledWork: AnyObject {
    func cancel()
}

/// Runs work on the main actor after a delay. Sessions depend on this protocol so tests
/// can drive debounce and timeouts with a controlled clock (SPEC §7).
protocol DelayScheduler {
    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> ScheduledWork
}

/// Production scheduler based on the monotonic continuous clock.
final class TaskDelayScheduler: DelayScheduler {
    private final class Token: ScheduledWork {
        let task: Task<Void, Never>

        init(task: Task<Void, Never>) {
            self.task = task
        }

        func cancel() {
            task.cancel()
        }
    }

    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> ScheduledWork {
        Token(task: Task { @MainActor in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            work()
        })
    }
}
