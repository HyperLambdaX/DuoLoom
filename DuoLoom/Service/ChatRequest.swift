import Foundation

/// The body of a Chat Completions request: one fixed instruction, one unchanged `user`
/// message and as few parameters as possible (SPEC §5.3).
nonisolated struct ChatRequest: Encodable, Equatable, Sendable {
    struct Message: Encodable, Equatable, Sendable {
        let role: String
        let content: String
    }

    let model: String
    let messages: [Message]
    let stream = true
    /// Left out unless the model's settings ask for it.
    let reasoningEffort: String?

    enum CodingKeys: String, CodingKey {
        case model, messages, stream
        case reasoningEffort = "reasoning_effort"
    }

    init(_ request: TranslationRequest) {
        model = request.target.modelID
        messages = [
            Message(role: request.target.role.rawValue, content: request.instruction.text),
            Message(role: "user", content: request.sourceText),
        ]
        reasoningEffort = request.target.reasoning.parameter
    }

    /// The HTTP request. The key appears only in the `Authorization` header.
    func urlRequest(to endpoint: ServiceEndpoint, key: String) throws -> URLRequest {
        var request = URLRequest(url: endpoint.url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        // Otherwise the languages of this Mac are sent. Errors are shown in English anyway.
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.httpBody = try JSONEncoder().encode(self)
        return request
    }
}
