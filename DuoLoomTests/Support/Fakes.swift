import Foundation
@testable import DuoLoom

final class FakePasteboard: PasteboardClient {
    private(set) var changeCount = 100
    private(set) var contentReadCount = 0
    private(set) var writes: [String] = []
    private(set) var ownChangeCount: Int?
    var content: String?
    var failsWrites = false

    func readString() -> String? {
        contentReadCount += 1
        return content
    }

    /// Like the system, a write first takes the pasteboard over, so a failed one has
    /// already cleared it and changed the count.
    func writeString(_ string: String) -> Int? {
        changeCount += 1
        ownChangeCount = changeCount
        content = nil
        guard !failsWrites else { return nil }
        content = string
        writes.append(string)
        return changeCount
    }

    func recordOwnWrite() {
        ownChangeCount = changeCount
    }

    /// Another app or a selection copy wrote to the clipboard.
    func simulateExternalWrite(_ string: String = "external") {
        changeCount += 1
        content = string
    }
}

final class FakeSourceApp: SourceApplication {
    var isTerminated = false
    private(set) var activationCount = 0

    func activateOnce() {
        activationCount += 1
    }
}
