import Foundation

/// The final HTTPS address requests go to, derived from what the user typed (SPEC §5.3).
/// Two addresses that lead to the same place are equal.
nonisolated struct ServiceEndpoint: Hashable, Sendable {
    enum Issue: Error, Equatable {
        case notAnAddress
        case notHTTPS
        case hasCredentials
        case hasQueryOrFragment

        var message: String {
            switch self {
            case .notAnAddress: "Enter a complete address, such as https://example.com/v1."
            case .notHTTPS: "The address must start with https://."
            case .hasCredentials: "Remove the user name and password from the address."
            case .hasQueryOrFragment: "Remove everything after “?” or “#” from the address."
            }
        }
    }

    let url: URL

    private static let suffix = ["chat", "completions"]

    /// Keeps the path prefix, drops trailing slashes and appends `/chat/completions` unless
    /// the path already ends with these two segments. Nothing else is guessed.
    init(baseURL text: String) throws(Issue) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: text, encodingInvalidCharacters: false),
              let scheme = components.scheme?.lowercased()
        else { throw .notAnAddress }
        guard scheme == "https" else { throw .notHTTPS }
        guard components.user == nil, components.password == nil else { throw .hasCredentials }
        guard components.query == nil, components.fragment == nil else { throw .hasQueryOrFragment }
        guard let host = components.encodedHost?.lowercased(), !host.isEmpty else { throw .notAnAddress }

        components.scheme = scheme
        components.encodedHost = host
        if components.port == 443 { components.port = nil }

        var segments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        while segments.last?.isEmpty == true { segments.removeLast() }
        guard !segments.contains("."), !segments.contains("..") else { throw .notAnAddress }
        if segments.suffix(2) != Self.suffix[...] { segments += Self.suffix }
        if segments.first?.isEmpty != true { segments.insert("", at: 0) }
        components.percentEncodedPath = segments.joined(separator: "/")

        guard let url = components.url else { throw .notAnAddress }
        self.url = url
    }

    /// Host for display, with the port unless it is the default one.
    var host: String {
        let host = url.host(percentEncoded: true) ?? ""
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// The common Chat Completions suffix adds no information to a service menu.
    var hostAndBasePath: String {
        let suffix = "/" + Self.suffix.joined(separator: "/")
        return host + url.path(percentEncoded: true).dropLast(suffix.count)
    }
}

extension ServiceEndpoint: Codable {
    init(from decoder: Decoder) throws {
        try self.init(baseURL: decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(url.absoluteString)
    }
}
