import Foundation

/// Turns the events of one Chat Completions stream into translation chunks and decides
/// whether the reply is complete (SPEC §5.3).
///
/// Whatever rules out success is thrown at once, so a later `stop` cannot bring it back.
/// Reasoning is reported as progress only and its text is dropped here.
nonisolated struct ChatStreamDecoder: Sendable {
    /// The stream broke the protocol or ended before the reply was complete.
    enum Failure: Error, Equatable, Sendable {
        case malformed
        case incomplete
        case refused
        case toolCall
        /// A `finish_reason` other than `stop`.
        case stoppedEarly(String)
        /// An error object inside the stream.
        case service(ServiceErrorBody)
    }

    let endPolicy: EndPolicy
    private var hasContent = false
    private var hasStopped = false
    private(set) var isFinished = false

    init(endPolicy: EndPolicy) {
        self.endPolicy = endPolicy
    }

    /// One complete event.
    mutating func receive(_ event: ServerSentEvent) throws(Failure) -> [TranslationChunk] {
        guard !isFinished else { return [] }
        let payload = event.data, data = Data(payload.utf8)
        if event.name == "error" { throw .service(ServiceErrorBody.parse(data) ?? ServiceErrorBody(message: payload)) }
        if payload.trimmingCharacters(in: .whitespaces) == "[DONE]" {
            guard hasStopped, hasContent else { throw .incomplete }
            isFinished = true
            return [.finished]
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw .malformed }
        if let error = reply.error { throw .service(error) }
        guard let choices = reply.choices else {
            // Some services send the error object without a wrapper.
            if let error = ServiceErrorBody.parse(data), error.message != nil || error.code != nil { throw .service(error) }
            return []
        }

        // One candidate was requested. Usage events have none. Should an event name the
        // candidate twice, all of it counts.
        var chunks: [TranslationChunk] = []
        for choice in choices where choice.index ?? 0 == 0 { chunks += try receive(choice) }
        return chunks
    }

    private mutating func receive(_ choice: Choice) throws(Failure) -> [TranslationChunk] {
        var chunks: [TranslationChunk] = []
        if let delta = choice.delta {
            if delta.refusal?.isEmpty == false { throw .refused }
            if delta.callsTool { throw .toolCall }
            if delta.reasoningContent?.isEmpty == false { chunks.append(.reasoning) }
            if let text = delta.content, !text.isEmpty, !hasStopped {
                hasContent = true
                chunks.append(.content(text))
            }
        }
        if let reason = choice.finishReason, !reason.isEmpty {
            guard reason == "stop" else { throw .stoppedEarly(reason) }
            if !hasStopped {
                hasStopped = true
                chunks.append(.stop)
            }
        }
        return chunks
    }

    /// The connection ended without an error.
    mutating func end(hasUnfinishedEvent: Bool) throws(Failure) -> [TranslationChunk] {
        guard !isFinished else { return [] }
        guard endPolicy == .allowsCleanEOF, hasStopped, hasContent, !hasUnfinishedEvent else { throw .incomplete }
        isFinished = true
        return [.finished]
    }

    // MARK: Wire format

    private struct Reply: Decodable {
        let choices: [Choice]?
        let error: ServiceErrorBody?
    }

    private struct Choice: Decodable {
        let index: Int?
        let delta: Delta?
        let finishReason: String?

        enum CodingKeys: String, CodingKey {
            case index, delta
            case finishReason = "finish_reason"
        }
    }

    private struct Delta: Decodable {
        let content: String?
        let reasoningContent: String?
        let refusal: String?
        let callsTool: Bool

        enum CodingKeys: String, CodingKey {
            case content, refusal
            case reasoningContent = "reasoning_content"
            case toolCalls = "tool_calls"
            case functionCall = "function_call"
        }

        private struct Anything: Decodable {}

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            content = try container.decodeIfPresent(String.self, forKey: .content)
            reasoningContent = try container.decodeIfPresent(String.self, forKey: .reasoningContent)
            refusal = try container.decodeIfPresent(String.self, forKey: .refusal)
            let toolCalls = try container.decodeIfPresent([Anything].self, forKey: .toolCalls) ?? []
            let functionCall = try container.decodeIfPresent(Anything.self, forKey: .functionCall)
            callsTool = !toolCalls.isEmpty || functionCall != nil
        }
    }
}
