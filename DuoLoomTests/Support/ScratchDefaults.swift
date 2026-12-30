import Foundation

/// A UserDefaults that keeps its values in memory and exists only for one test.
///
/// The typed accessors of `UserDefaults` go through the three methods overridden here,
/// so nothing reaches the preferences daemon and no file is left in the sandbox
/// container. The suite name is never written to.
nonisolated final class ScratchDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    init() {
        super.init(suiteName: "duoloom.unit.scratch")!
    }

    override func object(forKey defaultName: String) -> Any? {
        lock.withLock { values[defaultName] }
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        lock.withLock { values[defaultName] = value }
    }

    override func removeObject(forKey defaultName: String) {
        lock.withLock { values[defaultName] = nil }
    }
}

func makeDefaults() -> UserDefaults {
    ScratchDefaults()
}
