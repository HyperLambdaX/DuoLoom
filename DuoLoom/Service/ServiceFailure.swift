import Foundation

/// The error object of a Chat Completions service. Compatible services vary, so every part
/// is optional and a plain string is accepted too.
nonisolated struct ServiceErrorBody: Decodable, Equatable, Sendable {
    var message: String?
    var type: String?
    var code: String?

    private enum CodingKeys: String, CodingKey {
        case message, type, code
    }

    init(message: String? = nil, type: String? = nil, code: String? = nil) {
        self.message = message
        self.type = type
        self.code = code
    }

    init(from decoder: Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            self.init(message: text)
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let number = try? container.decodeIfPresent(Int.self, forKey: .code)
        self.init(
            message: try? container.decodeIfPresent(String.self, forKey: .message),
            type: try? container.decodeIfPresent(String.self, forKey: .type),
            code: (try? container.decodeIfPresent(String.self, forKey: .code)) ?? number.map { String($0) }
        )
    }

    /// Reads the body of a failed response, wrapped in `error` or not.
    static func parse(_ data: Data) -> ServiceErrorBody? {
        struct Wrapper: Decodable { let error: ServiceErrorBody }
        let decoder = JSONDecoder()
        if let wrapped = try? decoder.decode(Wrapper.self, from: data) { return wrapped.error }
        let bare = try? decoder.decode(ServiceErrorBody.self, from: data)
        return bare == ServiceErrorBody() ? nil : bare
    }
}

/// Explains failures in the words of SPEC §5.4: what happened and what helps. Every failure
/// keeps the draft, nothing is retried and no other service is tried.
nonisolated struct ServiceFailureReport: Sendable {
    let serviceName: String?
    let target: ServiceTarget
    /// Never shown, also when a service quotes it.
    var key: String?

    private var subject: String { serviceName ?? "The service" }
    private var model: String { target.modelID }

    // MARK: HTTP

    func failure(status: Int, body: ServiceErrorBody?, retryAfter: String?) -> TranslationFailure {
        switch status {
        case 300..<400:
            return .settings("\(subject) redirected the request to another address. Check the base URL.")
        case 401:
            return .settings("\(subject) did not accept the API key. Check the key.")
        case 402:
            return .settings("The \(serviceName ?? "account") balance is used up. Check the account.")
        case 413:
            return tooLong
        case 408, 504:
            return .message("\(subject) took too long to answer (\(status)). Try again.")
        case 500...:
            return .message("\(subject) has a problem right now (\(status)). Try again later.")
        default:
            break
        }
        if let known = body.flatMap({ knownFailure($0, retryAfter: retryAfter) }) { return known }
        switch status {
        case 403:
            return .settings("\(subject) denied access to \(model). Check the key and its permissions.")
        case 404:
            return .settings("\(subject) does not know \(model) or this address. Check both.")
        case 429:
            return rateLimited(retryAfter: retryAfter)
        default:
            return .settings("\(subject) rejected the request for \(model) (\(status))\(quote(body)). Check the model settings.")
        }
    }

    /// Errors that say more than the status code does. Also used inside a stream.
    private func knownFailure(_ body: ServiceErrorBody, retryAfter: String? = nil) -> TranslationFailure? {
        let codes = [body.code, body.type].compactMap { $0?.lowercased() }
        func matches(_ candidates: String...) -> Bool { !codes.filter(candidates.contains).isEmpty }

        if matches("context_length_exceeded", "string_above_max_length", "request_too_large") { return tooLong }
        if matches("insufficient_quota", "credit_balance_exhausted", "insufficient_balance") { return quotaUsedUp }
        if matches("rate_limit_exceeded", "rate_limit_error", "slow_down") { return rateLimited(retryAfter: retryAfter) }
        // The spend and usage limits of a key, a project or an organization.
        if codes.contains(where: { $0.hasSuffix("_limit_exceeded") }) { return quotaUsedUp }
        if matches("invalid_api_key", "authentication_error") {
            return .settings("\(subject) did not accept the API key. Check the key.")
        }
        if matches("model_not_found") {
            return .settings("\(subject) has no model \(model) for this key. Check the model ID.")
        }
        if matches("unsupported_country_region_territory") {
            return .message("\(subject) is not available in this region.")
        }
        if matches("content_filter", "content_policy_violation") { return filtered }
        return nil
    }

    private func rateLimited(retryAfter: String?) -> TranslationFailure {
        let wait = retryAfter.flatMap(Self.seconds).map { "in \($0) s" } ?? "in a moment"
        return .message("Too many requests to \(serviceName ?? "this service"). Try again \(wait).")
    }

    /// `Retry-After` in whole seconds, given as a number or as a date.
    static func seconds(retryAfter: String) -> Int? {
        if let seconds = Double(retryAfter.trimmingCharacters(in: .whitespaces)) {
            return seconds.isFinite && (0...86_400).contains(seconds) ? max(1, Int(seconds.rounded(.up))) : nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let interval = formatter.date(from: retryAfter)?.timeIntervalSinceNow, interval > 0, interval <= 86_400 else {
            return nil
        }
        return Int(interval.rounded(.up))
    }

    private var quotaUsedUp: TranslationFailure {
        .settings("The \(serviceName ?? "account") quota is used up. Check the plan and billing.")
    }

    private var tooLong: TranslationFailure {
        .message("The text is too long for \(model). Shorten it or choose another model.")
    }

    private var filtered: TranslationFailure {
        .message("\(subject) blocked this text with its content filter.")
    }

    /// The service's own explanation, on one line.
    private func quote(_ body: ServiceErrorBody?) -> String {
        guard var text = body?.message else { return "" }
        if let key, !key.isEmpty { text = text.replacingOccurrences(of: key, with: "•••") }
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while text.last == "." { text.removeLast() }
        guard !text.isEmpty else { return "" }
        return ": " + (text.count > 160 ? text.prefix(160) + "…" : text)
    }

    // MARK: Stream

    func failure(_ failure: ChatStreamDecoder.Failure) -> TranslationFailure {
        switch failure {
        case .malformed:
            .settings("\(subject) sent something that is not a Chat Completions stream. Check the base URL.")
        case .incomplete:
            .message("The reply ended early. Try again.")
        case .refused:
            .message("\(model) declined to translate this text.")
        case .toolCall:
            .message("\(model) tried to call a tool instead of translating. Try again.")
        case .stoppedEarly("length"):
            .message("The reply reached the length limit. Shorten the text or choose another model.")
        case .stoppedEarly("content_filter"):
            filtered
        case .stoppedEarly("tool_calls"), .stoppedEarly("function_call"):
            self.failure(.toolCall)
        case .stoppedEarly:
            .message("\(subject) stopped before the translation was complete. Try again.")
        case .service(let body):
            knownFailure(body) ?? .message("\(subject) reported an error\(quote(body)). Try again.")
        }
    }

    var notAStream: TranslationFailure {
        failure(.malformed)
    }

    // MARK: Network

    func failure(_ error: URLError) -> TranslationFailure {
        let host = target.endpoint.host
        switch error.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff:
            return .message("This Mac is offline. Check the connection and try again.")
        case .cannotFindHost, .dnsLookupFailed:
            return .settings("Cannot find \(host). Check the connection and the base URL.")
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired,
             .secureConnectionFailed, .appTransportSecurityRequiresSecureConnection:
            return .settings("No secure connection to \(host). Check its certificate and the base URL.")
        case .timedOut:
            return .message("\(host) did not answer in time. Try again.")
        case .networkConnectionLost:
            return .message("The connection was lost. Try again.")
        default:
            return .message("Cannot connect to \(host) (\(error.code.rawValue)). Check the network or proxy and try again.")
        }
    }

    // MARK: Keychain

    func failure(_ issue: CredentialIssue) -> TranslationFailure {
        switch issue {
        case .missing:
            .settings("There is no API key for \(serviceName ?? "this service"). Enter it in the settings.")
        case .boundElsewhere:
            .settings("The saved key belongs to another address. Enter the key for \(target.endpoint.host) again.")
        case .denied:
            .settings("macOS did not allow reading the key. Allow it, or enter the key again.")
        case .unreadable:
            .settings("The saved key for \(serviceName ?? "this service") cannot be read. Enter it again.")
        case .keychain(let status):
            .settings("The Keychain reported an error (\(status)). Try again or enter the key again.")
        }
    }
}

extension ServiceFailureReport {
    /// Test results survive renames. The settings row and its announcement supply the current name.
    nonisolated init(request: TranslationRequest) {
        self.init(serviceName: request.instruction == .connectionTest ? nil : request.serviceName, target: request.target)
    }
}
