import Foundation

/// Translates through a cloud service that speaks Chat Completions (SPEC §5.3, §6).
///
/// The key is read before anything is sent and goes only to the address it was saved for.
/// Redirects are refused. Nothing is cached, logged or tried again.
nonisolated final class ChatCompletionsProvider: TranslationProvider {
    private let credentials: CredentialStore
    private let session: URLSession

    init(
        credentials: CredentialStore,
        session: URLSession = URLSession(configuration: ChatCompletionsProvider.makeConfiguration())
    ) {
        self.credentials = credentials
        self.session = session
    }

    /// An ephemeral session without cache, cookies or stored credentials. Proxy and server
    /// trust stay with the system: there is no proxy setting here and no trust decision.
    static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        // `RequestRun` applies the limits of SPEC §5.4. These only have to be longer.
        let limit = TimeInterval(TimeoutPolicy.total.components.seconds) + 60
        configuration.timeoutIntervalForRequest = limit
        configuration.timeoutIntervalForResource = limit
        return configuration
    }

    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<TranslationChunk, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.run(request) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ request: TranslationRequest, yield: (TranslationChunk) -> Void) async throws {
        var report = ServiceFailureReport(request: request)
        do {
            let key = try await credentials.key(for: request.target.credentialBinding)
            report.key = key
            // The request may have been cancelled while a Keychain prompt was open.
            try Task.checkCancellation()
            let urlRequest = try ChatRequest(request).urlRequest(to: request.target.endpoint, key: key)
            yield(.sent)
            let (bytes, response) = try await session.bytes(for: urlRequest, delegate: RedirectBlocker())
            defer { bytes.task.cancel() }
            try await check(response, bytes: bytes, report: report)

            var parser = ServerSentEventParser()
            var decoder = ChatStreamDecoder(endPolicy: request.target.endPolicy)
            for try await byte in bytes {
                guard let event = try parser.receive(byte) else { continue }
                try decoder.receive(event).forEach(yield)
                if decoder.isFinished { return }
            }
            try decoder.end(hasUnfinishedEvent: parser.hasUnfinishedEvent).forEach(yield)
        } catch let issue as CredentialIssue {
            throw report.failure(issue)
        } catch let failure as ChatStreamDecoder.Failure {
            throw report.failure(failure)
        } catch is ServerSentEventParser.InvalidText {
            throw report.failure(.malformed)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw report.failure(error)
        }
    }

    private func check(_ response: URLResponse, bytes: URLSession.AsyncBytes, report: ServiceFailureReport) async throws {
        guard let response = response as? HTTPURLResponse else { throw report.notAStream }
        guard response.statusCode == 200 else {
            let body = await details(bytes)
            try Task.checkCancellation()
            throw report.failure(
                status: response.statusCode, body: ServiceErrorBody.parse(body),
                retryAfter: response.value(forHTTPHeaderField: "Retry-After")
            )
        }
        // A web page or a plain JSON reply will never turn into events.
        if let type = response.mimeType?.lowercased(), type == "text/html" || type == "application/json" {
            throw report.notAStream
        }
    }

    /// The explanation that comes with an error status. The status alone says that the
    /// request failed, so a body that stalls or breaks off must not hide it.
    private func details(_ bytes: URLSession.AsyncBytes) async -> Data {
        let limit = Task {
            try await Task.sleep(for: .seconds(3))
            bytes.task.cancel()
        }
        defer { limit.cancel() }
        var body = Data()
        do {
            for try await byte in bytes.prefix(64 * 1024) { body.append(byte) }
        } catch {}
        return body
    }
}

/// Hands every redirect back as the final response, so neither the key nor the text goes
/// to an address the user did not enter (SPEC §6).
private nonisolated final class RedirectBlocker: NSObject, URLSessionTaskDelegate {
    // The async form of this method crashes the Swift 6.4.4 compiler.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
