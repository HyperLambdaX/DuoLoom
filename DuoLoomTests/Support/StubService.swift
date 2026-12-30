import Foundation
@testable import DuoLoom

/// A cloud service without a network. The real provider talks to it through `URLSession`;
/// only the loading of the request is replaced. Every stub has a host of its own.
nonisolated final class StubService: @unchecked Sendable {
    enum Step: Sendable {
        case bytes([UInt8])
        /// Gives the bytes before it time to be read.
        case pause
        case fail(URLError.Code)
        case end
        /// Leaves the connection open.
        case hold
    }

    struct Request: Sendable {
        let url: URL
        let method: String
        let headers: [String: String]
        let body: Data

        var json: [String: Any] {
            (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        }
    }

    let host = "stub-\(UUID().uuidString.lowercased()).example"
    private let lock = NSLock()
    private var recorded: [Request] = []
    private var cancelled = 0
    private var response: (status: Int, headers: [String: String], steps: [Step])

    init(status: Int = 200, headers: [String: String] = ["Content-Type": "text/event-stream"], _ steps: [Step] = []) {
        response = (status, headers, steps)
        StubProtocol.register(self)
    }

    convenience init(status: Int, headers: [String: String] = [:], json: String) {
        self.init(
            status: status, headers: headers.merging(["Content-Type": "application/json"]) { $1 },
            [.bytes(Array(json.utf8)), .end]
        )
    }

    var requests: [Request] { lock.withLock { recorded } }
    var cancelledCount: Int { lock.withLock { cancelled } }

    func answer(with steps: [Step]) {
        lock.withLock { response.steps = steps }
    }

    fileprivate func receive(_ request: Request) -> (status: Int, headers: [String: String], steps: [Step]) {
        lock.withLock {
            recorded.append(request)
            return response
        }
    }

    fileprivate func wasCancelled() {
        lock.withLock { cancelled += 1 }
    }

    static func makeProvider(credentials: CredentialStore) -> ChatCompletionsProvider {
        let configuration = ChatCompletionsProvider.makeConfiguration()
        configuration.protocolClasses = [StubProtocol.self]
        return ChatCompletionsProvider(credentials: credentials, session: URLSession(configuration: configuration))
    }

    /// A custom service at this stub, with a stored key.
    func makeProfile(
        in credentials: MemoryCredentialStore, endPolicy: EndPolicy = .strict,
        models: [ModelConfiguration] = [ModelConfiguration(modelID: "fast")]
    ) async throws -> ServiceProfile {
        let profile = ServiceProfile(
            id: UUID(), name: "Stub", type: .custom, endpoint: try ServiceEndpoint(baseURL: "https://\(host)/v1"),
            endPolicy: endPolicy, models: models
        )
        try await credentials.save(
            Self.key, for: CredentialBinding(serviceID: profile.id, type: .custom, endpoint: profile.endpoint)
        )
        return profile
    }

    static let key = "sk-test-0123456789"
}

nonisolated final class StubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var services: [String: StubService] = [:]

    static func register(_ service: StubService) {
        lock.withLock { services[service.host] = service }
    }

    private static func service(for request: URLRequest) -> StubService? {
        lock.withLock { request.url?.host().flatMap { services[$0] } }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var isComplete = false

    override func startLoading() {
        guard let service = Self.service(for: request), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let answer = service.receive(StubService.Request(
            url: url, method: request.httpMethod ?? "", headers: request.allHTTPHeaderFields ?? [:], body: bodyData()
        ))
        let response = HTTPURLResponse(
            url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for step in answer.steps {
            switch step {
            case .bytes(let bytes):
                client?.urlProtocol(self, didLoad: Data(bytes))
            case .pause:
                Thread.sleep(forTimeInterval: 0.1)
            case .fail(let code):
                isComplete = true
                client?.urlProtocol(self, didFailWithError: URLError(code))
                return
            case .end:
                isComplete = true
                client?.urlProtocolDidFinishLoading(self)
                return
            case .hold:
                return
            }
        }
    }

    override func stopLoading() {
        if !isComplete { Self.service(for: request)?.wasCancelled() }
    }

    /// `URLSession` hands the body over as a stream.
    private func bodyData() -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(contentsOf: buffer[..<count])
        }
        return data
    }
}

/// Bytes of Chat Completions events.
nonisolated enum Wire {
    static func event(_ json: String) -> [UInt8] { Array("data: \(json)\n\n".utf8) }

    static func content(_ text: String, index: Int = 0) -> [UInt8] {
        let quoted = String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
        return event(#"{"choices":[{"index":\#(index),"delta":{"content":\#(quoted)},"finish_reason":null}]}"#)
    }

    static func reasoning(_ text: String) -> [UInt8] {
        event(#"{"choices":[{"index":0,"delta":{"reasoning_content":"\#(text)"}}]}"#)
    }

    static func finish(_ reason: String) -> [UInt8] {
        event(#"{"choices":[{"index":0,"delta":{},"finish_reason":"\#(reason)"}]}"#)
    }

    static let stop = finish("stop")
    static let done = event("[DONE]")
    static let usage = event(#"{"choices":[],"usage":{"total_tokens":12}}"#)
    static let refusal = event(#"{"choices":[{"index":0,"delta":{"refusal":"I cannot help."}}]}"#)
    static let toolCall = event(#"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"a","type":"function","function":{"name":"f","arguments":""}}]}}]}"#)
    static let keepAlive = Array(": keep-alive\n\n".utf8)
}
