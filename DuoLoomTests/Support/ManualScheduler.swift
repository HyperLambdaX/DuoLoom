import Foundation
@testable import DuoLoom

/// Controlled clock: scheduled work runs only when the test advances time.
final class ManualScheduler: DelayScheduler {
    private final class Entry: ScheduledWork {
        let deadline: Duration
        let work: @MainActor () -> Void
        var isCancelled = false

        init(deadline: Duration, work: @escaping @MainActor () -> Void) {
            self.deadline = deadline
            self.work = work
        }

        func cancel() {
            isCancelled = true
        }
    }

    private(set) var now: Duration = .zero
    private var entries: [Entry] = []

    var pendingCount: Int {
        entries.filter { !$0.isCancelled }.count
    }

    func schedule(after delay: Duration, _ work: @escaping @MainActor () -> Void) -> ScheduledWork {
        let entry = Entry(deadline: now + delay, work: work)
        entries.append(entry)
        return entry
    }

    func advance(by duration: Duration) {
        let target = now + duration
        while let next = entries.filter({ !$0.isCancelled && $0.deadline <= target })
            .min(by: { $0.deadline < $1.deadline }) {
            now = next.deadline
            next.isCancelled = true
            next.work()
        }
        entries.removeAll { $0.isCancelled }
        now = target
    }
}
