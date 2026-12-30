import Foundation
import Network
import Security
import Testing
@testable import DuoLoom

/// Set by `scripts/test-network.sh`: the directory with the certificates and ports.
private nonisolated let networkTestDirectory = ProcessInfo.processInfo.environment["DUOLOOM_NETWORK_TESTS"]
    .map { URL(fileURLWithPath: $0) }

/// The real provider, `URLSession` and TLS against HTTPS services on this Mac (R10).
@Suite("Connections to a real HTTPS service (R10)", .serialized, .enabled(if: networkTestDirectory != nil))
struct ServiceNetworkTests {
    /// Trusts the root made for this run and nothing else. The system still checks the
    /// chain, the dates and the host name. The app itself has no such delegate.
    private nonisolated final class TestRoot: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let root: SecCertificate
        private let lock = NSLock()
        private var stored: [Int] = []

        init(_ root: SecCertificate) { self.root = root }

        /// Why the system rejected certificates, as `OSStatus` codes, since the last call.
        func takeRejections() -> [Int] {
            lock.withLock {
                defer { stored = [] }
                return stored
            }
        }

        func urlSession(
            _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            answer(challenge, completionHandler)
        }

        /// Requests with a delegate of their own, such as those of the provider, ask here.
        func urlSession(
            _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            answer(challenge, completionHandler)
        }

        private func answer(
            _ challenge: URLAuthenticationChallenge,
            _ completionHandler: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            guard let trust = challenge.protectionSpace.serverTrust else { return completionHandler(.performDefaultHandling, nil) }
            SecTrustSetAnchorCertificates(trust, [root] as CFArray)
            var error: CFError?
            if SecTrustEvaluateWithError(trust, &error) { return completionHandler(.useCredential, URLCredential(trust: trust)) }
            lock.withLock { stored.append(error.map(CFErrorGetCode) ?? 0) }
            completionHandler(.performDefaultHandling, nil)
        }
    }

    private struct Entry: Decodable {
        let listener: String
        var path: String?
        var headers: [String: String]?
        var body: String?
        var handshake: String?
        var disconnected: Bool?
    }

    private let ports: [String: Int]
    private let trusting: URLSession
    private let testRoot: TestRoot
    private let credentials = MemoryCredentialStore()

    init() throws {
        let directory = try #require(networkTestDirectory)
        ports = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: directory.appending(path: "ports.json")))
        let root = try #require(SecCertificateCreateWithData(nil, Data(contentsOf: directory.appending(path: "root.der")) as CFData))
        testRoot = TestRoot(root)
        trusting = URLSession(
            configuration: ChatCompletionsProvider.makeConfiguration(), delegate: testRoot, delegateQueue: nil
        )
    }

    /// What the services received since the last call.
    private func log() async throws -> [Entry] {
        let url = try #require(URL(string: "https://localhost:\(ports["trusted"]!)/log"))
        return try JSONDecoder().decode([Entry].self, from: try await trusting.data(from: url).0)
    }

    private func target(_ listener: String, path: String = "v1") async throws -> ServiceTarget {
        let profile = ServiceProfile(
            id: UUID(), name: "Local", type: .custom,
            endpoint: try ServiceEndpoint(baseURL: "https://localhost:\(ports[listener]!)/\(path)"),
            models: [ModelConfiguration(modelID: "fast")]
        )
        let target = try #require(profile.target(modelID: "fast"))
        try await credentials.save("sk-local-test", for: target.credentialBinding)
        return target
    }

    private func run(_ target: ServiceTarget, _ session: URLSession, _ instruction: TranslationInstruction) async -> (text: String, isFinished: Bool, failure: TranslationFailure?) {
        var text = "", isFinished = false
        do {
            let provider = ChatCompletionsProvider(credentials: credentials, session: session)
            for try await chunk in provider.translate(.sample(instruction, "固定的测试文本", target: target)) {
                if case .content(let piece) = chunk { text += piece }
                if chunk == .finished { isFinished = true }
            }
            return (text, isFinished, nil)
        } catch {
            return (text, isFinished, error as? TranslationFailure)
        }
    }

    @Test("A trusted service receives one POST at the final path, with the key in one header and no cookie later on")
    func trusted() async throws {
        _ = try await log()
        for path in ["v1", "v1/", "v1/chat/completions/"] {
            let result = await run(try await target("trusted", path: path), trusting, .compose(.natural))
            #expect(result.text == "Hello, world.", "\(String(describing: result.failure))")
            #expect(result.isFinished)
        }
        let entries = try await log()
        #expect(entries.map(\.path) == Array(repeating: "/v1/chat/completions", count: 3), "\(entries)")
        for entry in entries {
            #expect(entry.headers?["authorization"] == "Bearer sk-local-test")
            #expect(entry.headers?["cookie"] == nil)
            #expect(entry.headers?["accept-language"] == "en")
            #expect(entry.body?.contains("固定的测试文本") == true)
            #expect(entry.body?.contains("sk-local-test") == false)
        }
    }

    @Test("Expired, misnamed and unknown certificates end the connection before anything is sent", arguments: [
        ("expired", errSecCertificateExpired), ("wrongHost", errSecHostNameMismatch), ("unknownIssuer", errSecCreateChainFailed),
    ], [TranslationInstruction.compose(.natural), .connectionTest])
    func badCertificates(_ certificate: (listener: String, reason: OSStatus), _ instruction: TranslationInstruction) async throws {
        let listener = certificate.listener
        _ = try await log()
        let result = await run(try await target(listener), trusting, instruction)
        #expect(result.failure?.summary.hasPrefix("No secure connection to localhost") == true, "\(String(describing: result.failure))")
        #expect(result.failure?.needsSettings == true)
        #expect(testRoot.takeRejections() == [Int(certificate.reason)])
        let entries = try await log().filter { $0.listener == listener }
        #expect(entries.allSatisfy { $0.handshake != nil && $0.headers == nil && $0.body == nil })
        #expect(entries.count == 1)
    }

    @Test("The session the app uses trusts none of the test certificates")
    func appSession() async throws {
        _ = try await log()
        let session = URLSession(configuration: ChatCompletionsProvider.makeConfiguration())
        for listener in ["trusted", "expired", "wrongHost", "unknownIssuer"] {
            let result = await run(try await target(listener), session, .compose(.natural))
            #expect(result.failure?.summary.hasPrefix("No secure connection") == true)
        }
        #expect(try await log().allSatisfy { $0.headers == nil })
    }

    @Test("Redirects to another host, port, path or to HTTP are not followed", arguments: [
        "host", "port", "path", "http",
    ], [302, 307, 308])
    func redirects(_ kind: String, _ status: Int) async throws {
        _ = try await log()
        for instruction in [TranslationInstruction.reading, .connectionTest] {
            let result = await run(try await target("trusted", path: "redirect/\(status)/\(kind)"), trusting, instruction)
            #expect(result.failure?.summary.contains("redirected the request") == true, "\(String(describing: result.failure))")
        }
        #expect(try await log().map(\.path) == Array(repeating: "/redirect/\(status)/\(kind)/chat/completions", count: 2))
    }

    @Test("Text is shown while it arrives, and stopping closes the connection")
    func streaming() async throws {
        _ = try await log()
        let provider = ChatCompletionsProvider(credentials: credentials, session: trusting)
        let start = ContinuousClock.now
        var arrivals: [Duration] = []
        let run = RequestRun(
            .sample(target: try await target("trusted", path: "slow")), provider: provider, scheduler: TaskDelayScheduler(),
            onChunk: { if case .content = $0 { arrivals.append(ContinuousClock.now - start) } }, onEnd: { _ in }
        )
        #expect(await eventually(timeout: .seconds(5)) { arrivals.count == 3 })
        #expect(arrivals.count == 3 && arrivals[2] - arrivals[0] > .milliseconds(300), "\(arrivals)")
        run.cancel()
        var entries: [Entry] = []
        for _ in 0..<40 where !entries.contains(where: { $0.disconnected == true }) {
            try await Task.sleep(for: .milliseconds(50))
            entries += try await log()
        }
        #expect(entries.contains { $0.disconnected == true })
    }

    @Test("A port nobody listens on is reported once")
    func refused() async throws {
        var profile = ServiceProfile(
            id: UUID(), name: "Local", type: .custom, endpoint: try ServiceEndpoint(baseURL: "https://localhost:9/v1"),
            models: [ModelConfiguration(modelID: "fast")]
        )
        profile.revision = 1
        let target = try #require(profile.target(modelID: "fast"))
        try await credentials.save("sk-local-test", for: target.credentialBinding)
        let result = await run(target, trusting, .reading)
        #expect(result.failure?.summary.hasPrefix("Cannot connect to localhost:9") == true)
    }

    @Test("The session has no proxy of its own, no cache, no cookies and no stored credentials")
    func configuration() {
        let configuration = ChatCompletionsProvider.makeConfiguration()
        #expect(configuration.connectionProxyDictionary?.isEmpty != false)
        #expect(configuration.proxyConfigurations.isEmpty)
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.timeoutIntervalForRequest > 300)
        #expect(configuration.timeoutIntervalForResource > 300)
    }
}

/// The real file-based login keychain, from inside the sandbox (P05).
@Suite("Keys in the login keychain (P05)", .serialized, .enabled(if: networkTestDirectory != nil))
struct KeychainTests {
    private let service = "io.github.hyperlambdax.duoloom.api-key.tests-\(UUID().uuidString)"
    private let binding = CredentialBinding(
        serviceID: UUID(), type: .custom, endpoint: try! ServiceEndpoint(baseURL: "https://example.com/v1")
    )

    private func items(_ service: String) -> [[String: Any]] {
        var result: CFTypeRef?
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service,
            kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true, kSecReturnRef: true,
        ]
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return [] }
        return result as? [[String: Any]] ?? []
    }

    @Test("Save, read, replace and delete keep exactly one item, readable after a relaunch and gone after deletion")
    func roundTrip() async throws {
        let store = KeychainCredentialStore(service: service)
        await #expect(throws: CredentialIssue.missing) { try await store.key(for: binding) }
        try await store.save("sk-one", for: binding)
        #expect(try await store.key(for: binding) == "sk-one")
        try await store.save("sk-two", for: binding)
        #expect(items(service).count == 1)

        // A second store has nothing in memory, like DuoLoom after a relaunch.
        let relaunched = KeychainCredentialStore(service: service)
        #expect(try await relaunched.key(for: binding) == "sk-two")
        let moved = CredentialBinding(
            serviceID: binding.serviceID, type: .custom, endpoint: try ServiceEndpoint(baseURL: "https://evil.example/v1")
        )
        await #expect(throws: CredentialIssue.boundElsewhere) { try await relaunched.key(for: moved) }

        try await store.delete(serviceID: binding.serviceID)
        #expect(items(service).isEmpty)
        await #expect(throws: CredentialIssue.missing) { try await store.key(for: binding) }
        await #expect(throws: CredentialIssue.missing) { try await KeychainCredentialStore(service: service).key(for: binding) }
        try await store.delete(serviceID: binding.serviceID)
    }

    @Test("Debug and Release names keep their own key for the same service ID")
    func separateServices() async throws {
        let first = KeychainCredentialStore(service: service + ".a"), second = KeychainCredentialStore(service: service + ".b")
        try await first.save("sk-a", for: binding)
        try await second.save("sk-b", for: binding)
        #expect(try await KeychainCredentialStore(service: service + ".a").key(for: binding) == "sk-a")
        try await first.delete(serviceID: binding.serviceID)
        #expect(try await KeychainCredentialStore(service: service + ".b").key(for: binding) == "sk-b")
        try await second.delete(serviceID: binding.serviceID)
        #expect(KeychainCredentialStore.defaultService.hasSuffix(".debug"))
    }

    @Test("The item is not synchronised and only DuoLoom may read it without asking")
    func accessControl() async throws {
        let store = KeychainCredentialStore(service: service)
        try await store.save("sk-one", for: binding)
        // The replacement is stored under another name first and then renamed.
        try await store.save("sk-two", for: binding)
        #expect(items(service).count == 1)
        let item = try #require(items(service).first)
        #expect(item[kSecAttrAccount as String] as? String == binding.serviceID.uuidString)
        #expect((item[kSecAttrSynchronizable as String] as? Bool ?? false) == false)
        #expect(!item.values.contains { ($0 as? String)?.contains("sk-") == true })

        let reference = item[kSecValueRef as String] as! SecKeychainItem
        var access: SecAccess?
        #expect(SecKeychainItemCopyAccess(reference, &access) == errSecSuccess)
        let lists = SecAccessCopyMatchingACLList(try #require(access), kSecACLAuthorizationDecrypt) as? [SecACL] ?? []
        #expect(!lists.isEmpty)
        for list in lists {
            var applications: CFArray?
            var description: CFString?
            var prompt = SecKeychainPromptSelector()
            #expect(SecACLCopyContents(list, &applications, &description, &prompt) == errSecSuccess)
            // `nil` would mean that every application may read the key.
            #expect((applications as? [SecTrustedApplication])?.count == 1)
        }
        try await store.delete(serviceID: binding.serviceID)
    }
}
