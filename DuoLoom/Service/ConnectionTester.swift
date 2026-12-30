import Combine
import Foundation
import Observation

/// Connection tests started from the settings (SPEC §5.2). A test sends one fixed sentence
/// through the same provider, limits and completion rule as a translation. It never reads
/// a draft, never writes the clipboard and leaves both windows alone.
///
/// A result belongs to exactly the settings it was made with. Once they change it is gone.
@Observable
final class ConnectionTester {
    enum Outcome: Equatable {
        case running
        case passed
        case failed(String)

        var isFailure: Bool {
            if case .failed = self { true } else { false }
        }
    }

    struct Record: Equatable {
        let testID: Int
        let target: ServiceTarget
        let date: Date
        var outcome: Outcome
    }

    private var records: [ModelReference: Record] = [:]

    /// Only live transitions go to the Services tab. Rebuilding a row or reopening the
    /// tab must never replay earlier results. SwiftUI may coalesce changes to records.
    @ObservationIgnored private let announcements = PassthroughSubject<[Record], Never>()
    @ObservationIgnored let announcementBatches: AnyPublisher<[Record], Never>
    @ObservationIgnored private var pendingResults: [(reference: ModelReference, testID: Int)] = []

    @ObservationIgnored private let services: ServiceStore
    @ObservationIgnored private let provider: TranslationProvider
    @ObservationIgnored private let scheduler: DelayScheduler
    @ObservationIgnored private var runs: [ModelReference: RequestRun] = [:]
    @ObservationIgnored private var nextTestID = 0

    init(services: ServiceStore, provider: TranslationProvider, scheduler: DelayScheduler) {
        self.services = services
        self.provider = provider
        self.scheduler = scheduler
        // Keep the same publisher when SwiftUI reevaluates the Services tab.
        self.announcementBatches = announcements.eraseToAnyPublisher()
    }

    /// The last test of this model, if its settings are still the same.
    func record(for reference: ModelReference) -> Record? {
        guard let record = records[reference], record.target == services.option(reference)?.target else { return nil }
        return record
    }

    /// Replaces a test of the same model that is still running.
    func start(_ reference: ModelReference) {
        guard let option = services.option(reference) else { return }
        runs[reference]?.cancel()
        nextTestID += 1
        let testID = nextTestID
        let record = Record(testID: testID, target: option.target, date: .now, outcome: .running)
        records[reference] = record

        let request = TranslationRequest(
            instruction: .connectionTest, sourceText: TranslationInstruction.connectionTestSample,
            target: option.target, serviceName: option.serviceName
        )
        var hasText = false
        runs[reference] = RequestRun(request, provider: provider, scheduler: scheduler) { chunk in
            if case .content(let text) = chunk, !text.isBlank { hasText = true }
        } onEnd: { [weak self] end in
            let outcome: Outcome = switch end {
            case .finished where hasText: .passed
            case .finished: .failed("The model answered with an empty text.")
            case .cutOff: .failed("The reply ended early.")
            case .failed(let error): .failed((error as? TranslationFailure)?.summary ?? "The test did not finish.")
            }
            self?.finish(reference, testID: testID, outcome)
        }
        announcements.send([record])
    }

    /// Ends tests and drops results whose settings changed or whose model is gone.
    func servicesDidChange() {
        for (reference, record) in records where record.target != services.option(reference)?.target {
            runs.removeValue(forKey: reference)?.cancel()
            records[reference] = nil
        }
    }

    private func finish(_ reference: ModelReference, testID: Int, _ outcome: Outcome) {
        guard let running = records[reference], running.testID == testID, running.outcome == .running else { return }
        runs[reference] = nil
        records[reference] = Record(testID: testID, target: running.target, date: .now, outcome: outcome)

        // Group simultaneous completions, including timeouts, in completion order.
        // A retry, removal or configuration change in this turn can invalidate a result.
        pendingResults.append((reference, testID))
        if pendingResults.count == 1 {
            Task { [weak self] in self?.announceResults() }
        }
    }

    private func announceResults() {
        let results = pendingResults.compactMap { pending -> Record? in
            guard let current = record(for: pending.reference), current.testID == pending.testID else { return nil }
            return current
        }
        pendingResults.removeAll()
        if !results.isEmpty { announcements.send(results) }
    }
}
