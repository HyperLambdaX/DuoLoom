import SwiftUI

/// Sheet for adding or changing a service. Nothing is stored until "Save" (SPEC §5.2).
struct ServiceEditor: View {
    private enum Field {
        case name
        case addModel
    }

    @Environment(\.dismiss) private var dismiss
    @State private var editing: ServiceEditing
    @State private var asksToDelete = false
    @FocusState private var focusedField: Field?

    init(services: ServiceStore, profile: ServiceProfile?) {
        self.init(editing: ServiceEditing(services: services, profile: profile))
    }

    init(editing: ServiceEditing) {
        _editing = State(initialValue: editing)
    }

    private var draft: ServiceDraft { editing.draft }
    private var isBusy: Bool { editing.activity != nil }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                connection
                models
                if draft.original == nil { usage }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .disabled(isBusy)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if let problem = editing.problem { SettingsNotice(text: problem) }
                HStack(spacing: 10) {
                    if let profile = draft.original {
                        Button(role: .destructive) { asksToDelete = true } label: {
                            Text("Delete Service…").foregroundStyle(Color(nsColor: .destructiveText)).opacity(isBusy ? 0.4 : 1)
                        }
                            .confirmationDialog("Delete “\(profile.name)”?", isPresented: $asksToDelete) {
                                Button("Delete", role: .destructive, action: delete)
                            } message: {
                                Text("Its API key is removed from the keychain. Windows that use this service will need another model.")
                            }
                    }
                    Spacer(minLength: 8)
                    if let activity = editing.activity {
                        ProgressView().controlSize(.small)
                        Text(activity.title).quiet()
                    }
                    Button("Cancel", role: .cancel) {
                        if !isBusy { dismiss() }
                    }
                    .keyboardShortcut(isBusy ? nil : .cancelAction)
                    Button("Save", action: save)
                        .keyboardShortcut(isBusy ? nil : .defaultAction)
                }
                .disabled(isBusy)
            }
            .padding(16)
        }
        .frame(width: 540, height: 598)
        .background(Color(nsColor: .settingsBackground))
        .interactiveDismissDisabled(isBusy)
        .announces(editing.activity?.title ?? editing.problem)
        .onDisappear { editing.draft.key = "" }
    }

    // MARK: Connection

    private var connection: some View {
        Section {
            Picker("Type", selection: Binding(get: { draft.type }, set: { editing.draft.setType($0) })) {
                ForEach(ServiceType.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            TextField("Name", text: $editing.draft.name, prompt: Text("Shown in the menus"))
                .focused($focusedField, equals: .name)
            if draft.type == .custom {
                TextField(
                    "Base URL", text: Binding(get: { draft.address }, set: { editing.draft.setAddress($0) }),
                    prompt: Text("https://example.com/v1")
                )
            }
            LabeledContent("Requests go to") {
                switch draft.endpoint {
                case .success(let endpoint):
                    Text(endpoint.url.absoluteString).quiet().textSelection(.enabled)
                case .failure(let issue):
                    Text(draft.address.isBlank ? "Enter the base URL" : issue.message)
                }
            }
            SecureField("API Key", text: $editing.draft.key, prompt: Text(keyPrompt))
            if draft.type == .custom {
                Toggle(isOn: $editing.draft.allowsCleanEOF) {
                    Text("Accept Replies Without [DONE]")
                    Text("Only for services that end a complete reply by closing the connection.").quiet()
                }
            }
        } header: {
            Text(draft.original == nil ? "New Service" : "Service")
        } footer: {
            Text(draft.type == .custom
                ? "Any HTTPS service that is compatible with Chat Completions. The key is stored in your login keychain and only sent to this address."
                : "The key is stored in your login keychain and only sent to this address.").quiet()
        }
    }

    private var keyPrompt: String {
        draft.changesTarget ? "Required" : "Saved. Type to replace it."
    }

    // MARK: Models

    private var models: some View {
        Section {
            ForEach($editing.draft.models) { $model in
                let id = model.id
                ModelRow(model: $model) { editing.removeModel(id: id) }
            }
            HStack {
                TextField("Add Model", text: $editing.newModelID, prompt: Text("Model ID"))
                    .focused($focusedField, equals: .addModel)
                    .onSubmit(addModel)
                Button("Add", action: addModel)
                    .disabled(editing.newModelID.isBlank)
            }
        } header: {
            Text("Models")
        } footer: {
            Text("Change the settings of a model only as its documentation says. The role is the one for DuoLoom’s translation instructions.").quiet()
        }
    }

    /// The field keeps the focus, also to correct an ID that is already in the list.
    private func addModel() {
        editing.addModel()
        focusedField = .addModel
    }

    private var usage: some View {
        Section("Use the First Model For") {
            Toggle("Write in English", isOn: use(for: .compose))
            Toggle("Read in Chinese", isOn: use(for: .reading))
        }
    }

    private func use(for mode: TranslationMode) -> Binding<Bool> {
        Binding(
            get: { editing.useFor.contains(mode) },
            set: { if $0 { editing.useFor.insert(mode) } else { editing.useFor.remove(mode) } }
        )
    }

    // MARK: Saving

    private func save() {
        guard !isBusy else { return }
        // A model that was typed but not added yet is meant to be saved too.
        guard editing.addModel() != .duplicate else {
            focusedField = .addModel
            return
        }
        Task {
            if await editing.save() {
                dismiss()
            } else if case .duplicateService = editing.lastIssue {
                focusedField = .name
            } else if case .missingName = editing.lastIssue {
                focusedField = .name
            }
        }
    }

    private func delete() {
        Task { if await editing.delete() { dismiss() } }
    }
}

/// One model with its request settings.
private struct ModelRow: View {
    @Binding var model: ModelConfiguration
    let remove: () -> Void

    var body: some View {
        DisclosureGroup {
            TextField("Short Name", text: $model.name, prompt: Text(model.modelID))
            Picker("Instruction Role", selection: $model.role) {
                ForEach(InstructionRole.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Reasoning", selection: $model.reasoning) {
                ForEach(ReasoningSetting.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("Wait for the First Output", selection: $model.timeouts) {
                ForEach(TimeoutPolicy.allCases, id: \.self) { policy in
                    Text("Up to \(policy.firstProgress.components.seconds) s").tag(policy)
                }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.modelID)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.shortName != model.modelID {
                        Text(model.shortName).quiet().font(.callout)
                    }
                }
                Spacer()
                Button(role: .destructive, action: remove) {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove \(model.modelID)")
            }
        }
    }
}
