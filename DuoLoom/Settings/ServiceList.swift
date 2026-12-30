import Foundation
import Observation

/// What the list of services shows besides the services: the open row, the model each row would
/// test, and the note about the text (SPEC §2.5, §5.2).
@Observable
final class ServiceList {
    private(set) var openID: UUID?
    var showsDataNote = false

    /// Models the user picked, or tested, in this session.
    private var chosen: [UUID: String] = [:]
    /// Settled once when a row opens, so that no result moves the selection afterwards.
    private var preselected: String?

    /// The settings window opens. The note is open only while there is nothing set up.
    func windowWillOpen(hasServices: Bool) {
        openID = nil
        showsDataNote = !hasServices
    }

    /// Opens a row and closes the other one, or closes it again. Neither sends a request.
    func toggle(_ profile: ServiceProfile, tester: ConnectionTester) {
        openID = openID == profile.id ? nil : profile.id
        preselected = tester.failedModelIDs(of: profile).first
    }

    /// The model picked by the user, then the first one that failed when the row was opened, then
    /// the only one.
    func modelID(of profile: ServiceProfile) -> String? {
        let candidates = [chosen[profile.id], openID == profile.id ? preselected : nil]
        return candidates.compactMap(\.self).first { id in profile.models.contains { $0.modelID == id } }
            ?? (profile.models.count == 1 ? profile.models[0].modelID : nil)
    }

    func choose(_ modelID: String?, of profile: ServiceProfile) {
        chosen[profile.id] = modelID
    }

    func test(_ profile: ServiceProfile, tester: ConnectionTester) {
        guard let modelID = modelID(of: profile) else { return }
        choose(modelID, of: profile)
        tester.start(ModelReference(serviceID: profile.id, modelID: modelID))
    }
}

extension ConnectionTester {
    /// What the line of a service says about the results that are still valid.
    enum Summary: Equatable {
        case testing([String])
        case failed([String])
        case passed(String)
    }

    /// Tests that are running come first, then failures, then the model that passed last.
    func summary(of profile: ServiceProfile) -> Summary? {
        let records = records(of: profile)
        let running = records.filter { $0.outcome == .running }
        if !running.isEmpty { return .testing(running.map(\.target.modelID)) }
        let failed = failedModelIDs(of: profile)
        if !failed.isEmpty { return .failed(failed) }
        return records.max { $0.date < $1.date }.map { .passed($0.target.modelID) }
    }

    /// The same for an open row, without what it lists below: only what goes on with other models
    /// than the selected one.
    func openSummary(of profile: ServiceProfile, selected: String?) -> Summary? {
        switch summary(of: profile) {
        case .testing(let running):
            let others = running.filter { $0 != selected }
            return others.isEmpty ? nil : .testing(others)
        case .passed(let model) where model != selected: return .passed(model)
        case .failed, .passed, nil: return nil
        }
    }

    /// The results an open row lists: every failure, and that of the selected model.
    func results(of profile: ServiceProfile, selected: String?) -> [Record] {
        records(of: profile).filter { $0.outcome.isFailure || $0.target.modelID == selected }
    }

    func failedModelIDs(of profile: ServiceProfile) -> [String] {
        records(of: profile).filter(\.outcome.isFailure).map(\.target.modelID)
    }

    private func records(of profile: ServiceProfile) -> [Record] {
        profile.models.compactMap { record(for: ModelReference(serviceID: profile.id, modelID: $0.modelID)) }
    }
}
