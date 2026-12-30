import Foundation
import Testing

/// The frozen `fixtures.json` (SPEC 1.1.18), bundled into the test target unchanged.
nonisolated struct Fixtures: Decodable, Sendable {
    struct ComposeGateCase: Decodable, Sendable, CustomTestStringConvertible {
        let caseID: String
        let source: String
        let trigger: Bool

        var testDescription: String { "\(caseID) \(source.debugDescription)" }
    }

    struct StyleResolutionCase: Decodable, Sendable, CustomTestStringConvertible {
        let caseID: String
        let context: String
        let savedID: String?
        let expectedStyleID: String?
        let expectedLabel: String?

        var testDescription: String { "\(caseID) \(context) saved=\(savedID ?? "nil")" }
    }

    /// Clipboard and round events in order, with what the user must see at the end. The
    /// meaning of each event is documented in `eventNotes` of the same file.
    struct ClipboardRoundCase: Decodable, Sendable, CustomTestStringConvertible {
        let caseID: String
        let events: [String]
        let expectedAutoWrites: Int
        let expectedManualWrites: Int
        let expectedReturns: Int
        let expectedSourceActivations: Int
        let expectedCopied: Bool

        var testDescription: String { "\(caseID) \(events.joined(separator: " → "))" }
    }

    /// Abstract stream events in order, and whether they make a complete reply.
    struct StreamCompletionCase: Decodable, Sendable, CustomTestStringConvertible {
        let caseID: String
        let events: [String]
        let strict: Bool
        let allowCleanEOF: Bool

        var testDescription: String { "\(caseID) \(events.joined(separator: " → "))" }
    }

    struct RequestConfigCase: Decodable, Sendable, CustomTestStringConvertible {
        let caseID: String
        let providerID: String
        let providerType: String
        let allowCleanEOFRequested: Bool
        let modelID: String
        let verifiedRole: String?
        let expectedRoles: [String]
        let expectedCleanEOFSuccess: Bool

        var testDescription: String { "\(caseID) \(providerType) \(modelID)" }
    }

    /// A complete translation, whether it has to wait for the user, and for some cases what
    /// has to be recognised in each text before the two are compared.
    struct VerificationCase: Decodable, Sendable, CustomTestStringConvertible {
        struct Content: Decodable, Sendable {
            let options: [String]?
            let pairs: [[String]]?
            let singles: [String]?
        }

        let caseID: String
        let source: String
        let translation: String
        let hold: Bool
        let expectedSource: Content?
        let expectedTranslation: Content?

        var testDescription: String { "\(caseID) \(source.debugDescription) → \(translation.debugDescription)" }
    }

    let specVersion: String
    let composeGate: [ComposeGateCase]
    let verification: [VerificationCase]
    let clipboardRounds: [ClipboardRoundCase]
    let styleResolution: [StyleResolutionCase]
    let streamCompletion: [StreamCompletionCase]
    let requestConfig: [RequestConfigCase]

    static let shared: Fixtures = {
        let bundle = Bundle(for: BundleToken.self)
        guard let url = bundle.url(forResource: "fixtures", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let fixtures = try? JSONDecoder().decode(Fixtures.self, from: data)
        else { fatalError("fixtures.json is missing from the test bundle") }
        return fixtures
    }()
}

private nonisolated final class BundleToken {}
