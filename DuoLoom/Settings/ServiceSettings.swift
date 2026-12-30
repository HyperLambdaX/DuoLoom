import SwiftUI

/// The "Services" tab: the model of each window, the services with their tests, and what
/// happens to the text (SPEC §2.5, §5.2, §6).
struct ServiceSettings: View {
    let services: ServiceStore
    let tester: ConnectionTester
    @Bindable var list: ServiceList

    @Environment(\.postAnnouncement) private var postAnnouncement
    @State private var editor: EditorRequest?

    /// `nil` adds a service.
    private struct EditorRequest: Identifiable {
        let id = UUID()
        let profile: ServiceProfile?
    }

    var body: some View {
        Form {
            Section {
                modelPicker("Write in English", mode: .compose)
                modelPicker("Read in Chinese", mode: .reading)
            } header: {
                Text("Models")
            } footer: {
                if services.profiles.isEmpty {
                    Text("Add a service to start translating. Until then your drafts stay in their windows and nothing is sent.").quiet()
                }
            }

            Section {
                if services.hasDuplicateServices {
                    SettingsNotice(
                        text: "Some services share the same name and address. Give each one a different name."
                    )
                    .font(.callout)
                }
                ForEach(services.profiles) { profile in
                    ServiceRow(
                        profile: profile,
                        address: services.displayAddress(for: profile),
                        duplicateUsage: services.duplicateServiceLabel(for: profile),
                        tester: tester, list: list
                    ) {
                        editor = EditorRequest(profile: profile)
                    }
                }
                if services.profiles.isEmpty {
                    LabeledContent {
                        Button("Add Service…", action: addService).buttonStyle(.borderedProminent)
                    } label: {
                        Text("No services yet").quiet()
                    }
                }
            } header: {
                HStack {
                    Text("Services")
                    Spacer()
                    if !services.profiles.isEmpty {
                        Button("Add Service…", systemImage: "plus", action: addService)
                            .buttonStyle(.link)
                            .font(.body)
                    }
                }
            } footer: {
                if !services.profiles.isEmpty {
                    Text("A connection test sends one fixed sentence to the selected model. Your provider may charge for it.").quiet()
                }
            }

            Section {
                if list.showsDataNote {
                    Text("Your text and code go to the service you choose for each window. Its retention policy applies. API keys stay in your login keychain and go only to the configured address.").quiet()
                    Text("Auto-Copy English is on by default. Clipboard managers and other apps can read and keep copied text.").quiet()
                }
            } header: {
                Button { list.showsDataNote.toggle() } label: {
                    HStack {
                        Text("What Happens to Your Text")
                        Spacer()
                        DisclosureChevron(isOpen: list.showsDataNote)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(list.showsDataNote ? "Expanded" : "Collapsed")
            }
        }
        .formStyle(.grouped)
        // The last service was deleted.
        .onChange(of: services.profiles.isEmpty) { _, isEmpty in
            if isEmpty { list.showsDataNote = true }
        }
        .onReceive(tester.announcementBatches) { records in
            let messages = records.compactMap { record -> String? in
                guard let profile = services.profile(record.target.serviceID) else { return nil }
                return announcementText(for: record, profile: profile)
            }
            guard !messages.isEmpty else { return }
            postAnnouncement(messages.joined(separator: " "))
        }
        .sheet(item: $editor) { request in
            ServiceEditor(services: services, profile: request.profile)
        }
    }

    /// What VoiceOver says when a test begins or ends. Includes the service name only when
    /// multiple services share the same display address so distinct accounts stay distinguishable.
    private func announcementText(for record: ConnectionTester.Record, profile: ServiceProfile) -> String {
        let address = services.displayAddress(for: profile)
        let model = "\(record.target.modelID) at \(address)"
        let subject: String
        if let usage = services.duplicateServiceLabel(for: profile) {
            subject = "\(profile.name), \(usage), \(model)"
        } else if services.sharesDisplayAddress(with: profile) {
            subject = "\(profile.name), \(model)"
        } else {
            subject = model
        }
        return switch record.outcome {
        case .running: "Testing \(subject)…"
        case .passed: "\(subject) passed at \(record.time)."
        case .failed(let message): "\(subject) failed at \(record.time). \(message)"
        }
    }

    private func addService() {
        editor = EditorRequest(profile: nil)
    }

    /// The model of a window, grouped by service in the menu. The whole model ID and the host have the
    /// width of the row to themselves.
    private func modelPicker(_ title: String, mode: TranslationMode) -> some View {
        let current = services.model(for: mode)
        return VStack(alignment: .leading, spacing: 2) {
            Picker(selection: Binding(
                get: { current?.id },
                set: { if let reference = $0 { services.select(reference, for: mode) } }
            )) {
                if current == nil {
                    Text("Not Set").tag(ModelReference?.none)
                }
                ForEach(services.groups, id: \.profile.id) { group in
                    Section(group.title) {
                        ForEach(group.options) { option in
                            Text(option.menuTitle(among: group.options)).tag(Optional(option.id))
                        }
                    }
                }
            } label: {
                Text(title)
            } currentValueLabel: {
                if let current { ModelValue(option: current) } else { Text("Not Set") }
            }
            .disabled(services.profiles.isEmpty)
            if let current {
                let address = services.displayAddress(for: current)
                ViewThatFits(in: .horizontal) {
                    Text("\(current.modelID) · \(address)").quiet()
                    VStack(alignment: .leading, spacing: 1) {
                        Text(current.modelID).quiet().fixedSize(horizontal: false, vertical: true)
                        Text(address).quiet().fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(.callout)
                .textSelection(.enabled)
            } else {
                Text("No model is chosen for this window").quiet().font(.callout)
            }
        }
    }
}

/// "Service · model". Without enough room the name of the service is cut off first.
private struct ModelValue: View {
    let option: ModelOption

    var body: some View {
        HStack(spacing: 4) {
            Text(option.serviceName).quiet()
                .truncationMode(.tail)
            Text("·").quiet().fixedSize()
            Text(option.shortName)
                .truncationMode(.middle)
                .layoutPriority(1)
        }
        .lineLimit(1)
        .frame(maxWidth: 340, alignment: .trailing)
    }
}

private struct DisclosureChevron: View {
    let isOpen: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            .accessibilityHidden(true)
    }
}

extension ServiceProfile {
    static let testPrompt = "Choose a model to test"

    /// Size the test menu for this list, so changing models never moves Test Connection.
    @MainActor
    var testMenuWidth: CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]
        let labels = models.map(\.modelID) + (models.count > 1 ? [Self.testPrompt] : [])
        let longest = labels.map { ($0 as NSString).size(withAttributes: attributes).width }.max() ?? 0
        // The insets, label spacing and chevrons take about 42 pt.
        return min(301, max(163, ceil(longest) + 42))
    }
}

/// One service in one line. Open, it has its connection test and the way to change it.
private struct ServiceRow: View {
    let profile: ServiceProfile
    let address: String
    let duplicateUsage: String?
    let tester: ConnectionTester
    let list: ServiceList
    let edit: () -> Void

    private var isOpen: Bool { list.openID == profile.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { list.toggle(profile, tester: tester) } label: { summary }
                .buttonStyle(.plain)
                .accessibilityLabel("\(profile.name), \(details)")
                .accessibilityValue([spokenSummary, isOpen ? "Expanded" : "Collapsed"].compactMap(\.self).joined(separator: ", "))
            if isOpen { controls }
        }
        .padding(.vertical, 2)
    }

    private var details: String {
        let base = "\(address) · \(profile.models.count) model\(profile.models.count == 1 ? "" : "s")"
        return duplicateUsage.map { "\(base) · \($0)" } ?? base
    }

    // MARK: The line of the service

    private var summary: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name).fontWeight(.medium)
                    .fixedSize(horizontal: false, vertical: true)
                Text(details).quiet().font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            result
                .font(.callout)
                .lineLimit(1)
                .frame(maxWidth: 240, alignment: .trailing)
            DisclosureChevron(isOpen: isOpen)
        }
        .contentShape(Rectangle())
    }

    /// Open, the row lists the results itself.
    private var shownSummary: ConnectionTester.Summary? {
        isOpen ? tester.openSummary(of: profile, selected: modelID) : tester.summary(of: profile)
    }

    /// Without enough room the name of the model is cut off, not what happened to it.
    @ViewBuilder private var result: some View {
        switch shownSummary {
        case .testing(let models):
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                if !isOpen {
                    Text("Testing…").quiet()
                } else if models.count == 1 {
                    Text("Testing").quiet().fixedSize()
                    Text("\(models[0])…").quiet().truncationMode(.middle)
                } else {
                    Text("Testing \(models.count) models…").quiet()
                }
            }
        case .failed(let models):
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                if models.count == 1 {
                    Text(models[0]).quiet().truncationMode(.middle)
                    Text("failed").quiet().fixedSize()
                } else {
                    Text("\(models.count) models failed").quiet()
                }
            }
        case .passed(let model):
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint)
                Text(model).quiet().truncationMode(.middle)
            }
        case nil:
            EmptyView()
        }
    }

    private var spokenSummary: String? {
        switch shownSummary {
        case .testing(let models): isOpen ? "Testing \(models.joined(separator: ", "))" : "Testing"
        case .failed(let models): models.count == 1 ? "\(models[0]) failed" : "\(models.count) models failed"
        case .passed(let model): "\(model) passed"
        case nil: nil
        }
    }

    // MARK: Open

    private var modelID: String? { list.modelID(of: profile) }

    /// The result of the selected model.
    private var record: ConnectionTester.Record? {
        modelID.flatMap { tester.record(for: ModelReference(serviceID: profile.id, modelID: $0)) }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 10) {
            // A form takes the button away from every picker and menu, so this one draws its own.
            Menu {
                Picker("Model to test", selection: Binding(get: { modelID }, set: { list.choose($0, of: profile) })) {
                    ForEach(profile.models) { Text($0.modelID).tag(Optional($0.modelID)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 10) {
                    Text(modelID ?? ServiceProfile.testPrompt).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
                }
                .padding(.horizontal, 10)
                .frame(width: profile.testMenuWidth, height: 24)
                .background(.primary.opacity(0.08), in: .rect(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel("Model to test")
            .accessibilityValue(modelID ?? "None")
            Button("Test Connection") { list.test(profile, tester: tester) }
                .fixedSize()
                .disabled(modelID == nil || record?.outcome == .running)
            Spacer(minLength: 0)
            Button("Edit…", action: edit)
                .fixedSize()
                .accessibilityLabel("Edit \(profile.name)")
        }
        ForEach(tester.results(of: profile, selected: modelID), id: \.target.modelID) { TestResult(record: $0) }
    }
}

/// One result: the whole model ID and what came of the test, and the reason of a failure below.
private struct TestResult: View {
    let record: ConnectionTester.Record

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            symbol
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) { heading }
                    VStack(alignment: .leading, spacing: 1) { heading }
                }
                if case .failed(let message) = record.outcome {
                    Text(message).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var heading: some View {
        Text(record.target.modelID).fontWeight(.medium)
            .fixedSize(horizontal: false, vertical: true)
        Text(state).quiet()
    }

    private var state: String {
        switch record.outcome {
        case .running: "Testing…"
        case .passed: "Passed at \(record.time)"
        case .failed: "Failed at \(record.time)"
        }
    }

    @ViewBuilder private var symbol: some View {
        switch record.outcome {
        case .running: ProgressView().controlSize(.mini)
        case .passed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.mint)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

private extension ConnectionTester.Record {
    var time: String { date.formatted(date: .omitted, time: .shortened) }
}

extension ModelOption {
    /// The short name. Models of one service that share it are told apart by their ID (SPEC §2.5).
    func menuTitle(among options: [ModelOption]) -> String {
        let isShared = options.contains { $0.id != id && $0.shortName == shortName }
        return isShared && shortName != modelID ? "\(shortName) (\(modelID))" : shortName
    }
}
