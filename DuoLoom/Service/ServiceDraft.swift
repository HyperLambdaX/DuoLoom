import Foundation

/// The values of the service editor before they are saved.
nonisolated struct ServiceDraft: Equatable, Sendable {
    enum Issue: Error, Equatable {
        case missingName
        case address(ServiceEndpoint.Issue)
        case missingKey
        case invalidKey
        /// The key on file, or the one typed before, belongs to the previous address.
        case keyNeededForNewAddress(host: String)
        case missingModel
        case duplicateModel(String)
        case duplicateService(String)

        var message: String {
            switch self {
            case .missingName: "Enter a name."
            case .address(let issue): issue.message
            case .missingKey: "Enter the API key."
            case .invalidKey: "The API key contains spaces or other characters a key cannot have."
            case .keyNeededForNewAddress(let host): "The address changed. Enter the API key for \(host)."
            case .missingModel: "Add at least one model."
            case .duplicateModel(let id): "“\(id)” is listed twice."
            case .duplicateService(let name):
                "Another service with this address is already named “\(name)”. Use a distinct name, such as “\(name) Personal” or “\(name) Work”."
            }
        }
    }

    let id: UUID
    let original: ServiceProfile?
    var name: String
    private(set) var type: ServiceType
    private(set) var address: String
    var allowsCleanEOF: Bool
    var models: [ModelConfiguration]
    /// Empty keeps the stored key.
    var key = "" {
        didSet { if key != oldValue { keyEndpoint = try? endpoint.get() } }
    }
    /// Where requests went when the key was typed, if that was known. The key is only saved
    /// for this address.
    private var keyEndpoint: ServiceEndpoint?

    /// A new service with the suggestions for its type.
    init(type: ServiceType) {
        id = UUID()
        original = nil
        name = type == .custom ? "" : type.title
        self.type = type
        address = type.officialBaseURL ?? ""
        allowsCleanEOF = false
        models = type.suggestedModels
    }

    init(editing profile: ServiceProfile) {
        id = profile.id
        original = profile
        name = profile.name
        type = profile.type
        address = profile.type.officialBaseURL ?? profile.endpoint.url.absoluteString
        allowsCleanEOF = profile.endPolicy == .allowsCleanEOF
        models = profile.models
    }

    var endpoint: Result<ServiceEndpoint, ServiceEndpoint.Issue> {
        do throws(ServiceEndpoint.Issue) {
            return .success(try ServiceEndpoint(baseURL: address))
        } catch {
            return .failure(error)
        }
    }

    /// Whether saving sends the key somewhere it was not entered for.
    var changesTarget: Bool {
        guard let original else { return true }
        return type != original.type || (try? endpoint.get()) != original.endpoint
    }

    /// The end policy goes back to strict (SPEC §5.2) and a typed key is dropped. The models,
    /// and a name the user did not choose, belong to a type too. Choosing the saved type again
    /// brings its address and models back.
    mutating func setType(_ newType: ServiceType) {
        guard newType != type else { return }
        let saved = original?.type == newType ? original : nil
        if name.isBlank || name == type.title { name = newType == .custom ? saved?.name ?? "" : newType.title }
        type = newType
        address = newType.officialBaseURL ?? saved?.endpoint.url.absoluteString ?? ""
        models = saved?.models ?? newType.suggestedModels
        allowsCleanEOF = false
        key = ""
    }

    mutating func setAddress(_ newAddress: String) {
        let previous = try? endpoint.get()
        address = newAddress
        if (try? endpoint.get()) != previous { allowsCleanEOF = false }
    }

    /// The profile to store. `ServiceStore` gives it its revision.
    func validated() throws(Issue) -> ServiceProfile {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw .missingName }
        let endpoint: ServiceEndpoint
        switch self.endpoint {
        case .success(let value): endpoint = value
        case .failure(let issue): throw .address(issue)
        }
        if trimmedKey.isEmpty, changesTarget {
            throw original == nil ? .missingKey : .keyNeededForNewAddress(host: endpoint.host)
        }
        if !trimmedKey.isEmpty, let keyEndpoint, keyEndpoint != endpoint {
            throw .keyNeededForNewAddress(host: endpoint.host)
        }
        guard trimmedKey.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { throw .invalidKey }

        var models: [ModelConfiguration] = []
        for var model in self.models {
            model.modelID = model.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
            model.name = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.modelID.isEmpty else { continue }
            guard !models.contains(where: { $0.modelID == model.modelID }) else { throw .duplicateModel(model.modelID) }
            models.append(model)
        }
        guard !models.isEmpty else { throw .missingModel }

        return ServiceProfile(
            id: id, name: name, type: type, endpoint: endpoint,
            endPolicy: allowsCleanEOF && type == .custom ? .allowsCleanEOF : .strict, models: models
        )
    }

    var trimmedKey: String {
        key.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
