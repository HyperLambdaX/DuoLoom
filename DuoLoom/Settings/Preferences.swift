import AppKit

/// Non-sensitive settings backed by UserDefaults (SPEC §6).
///
/// Only shortcuts, window geometry, "Keep on Top", "Auto-Copy English", the compose style ID
/// and the services without their keys are stored here. Draft text, translations and
/// credentials must never be written to this store.
final class Preferences {
    enum Key {
        static let composeStyleID = "composeStyleID"
        static let autoCopiesEnglish = "compose.autoCopy"
        static let serviceProfiles = "services.profiles"
        static let modelSelection = "services.models"
        static let readingWindowFrame = "reading.windowFrame"
        static let readingSplitRatio = "reading.splitRatio"
        static let composePositions = "compose.positions"

        static func hotKey(_ action: HotKeyAction) -> String {
            "hotKey.\(action.rawValue)"
        }

        static func isPinned(_ mode: TranslationMode) -> String {
            "\(mode.rawValue).isPinned"
        }
    }

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    // MARK: Compose style

    /// Missing, empty or unknown IDs fall back to `natural` (SPEC §5.2).
    var composeStyle: ComposeStyle {
        get { ComposeStyle.resolve(savedID: defaults.string(forKey: Key.composeStyleID)) }
        set { defaults.set(newValue.rawValue, forKey: Key.composeStyleID) }
    }

    // MARK: Auto-Copy English

    /// On until the user turns it off (SPEC §1).
    var autoCopiesEnglish: Bool {
        get { defaults.object(forKey: Key.autoCopiesEnglish) == nil || defaults.bool(forKey: Key.autoCopiesEnglish) }
        set { defaults.set(newValue, forKey: Key.autoCopiesEnglish) }
    }

    // MARK: Services

    /// API keys are not part of a profile.
    var serviceProfiles: [ServiceProfile] {
        get { (decoded(Key.serviceProfiles) as [Lenient<ServiceProfile>]?)?.compactMap(\.value) ?? [] }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Key.serviceProfiles) }
    }

    var modelSelection: [TranslationMode: ModelReference] {
        get {
            let stored: [String: ModelReference] = decoded(Key.modelSelection) ?? [:]
            return Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in
                TranslationMode(rawValue: key).map { ($0, value) }
            })
        }
        set {
            let stored = Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) })
            defaults.set(try? JSONEncoder().encode(stored), forKey: Key.modelSelection)
        }
    }

    /// One entry that cannot be read does not take the others with it.
    private struct Lenient<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    private func decoded<Value: Decodable>(_ key: String) -> Value? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    // MARK: Keep on Top

    /// Off until the user turns it on. Each window has its own value (SPEC §2.4).
    func isPinned(_ mode: TranslationMode) -> Bool {
        defaults.bool(forKey: Key.isPinned(mode))
    }

    func setPinned(_ isPinned: Bool, for mode: TranslationMode) {
        defaults.set(isPinned, forKey: Key.isPinned(mode))
    }

    // MARK: Hot keys

    /// `nil` means the user has not customised the shortcut and the default applies.
    func hotKeyBinding(for action: HotKeyAction) -> HotKeyBinding? {
        guard let data = defaults.data(forKey: Key.hotKey(action)) else { return nil }
        return try? JSONDecoder().decode(HotKeyBinding.self, from: data)
    }

    func setHotKeyBinding(_ binding: HotKeyBinding?, for action: HotKeyAction) {
        guard let binding, let data = try? JSONEncoder().encode(binding) else {
            defaults.removeObject(forKey: Key.hotKey(action))
            return
        }
        defaults.set(data, forKey: Key.hotKey(action))
    }

    // MARK: Window geometry

    /// Where the user dragged the compose panel on a display: the distance of its top left corner
    /// from that of the visible area, down and to the right (SPEC §7).
    func composePosition(onDisplay id: String) -> CGPoint? {
        (defaults.dictionary(forKey: Key.composePositions)?[id] as? String).map(NSPointFromString)
    }

    func setComposePosition(_ position: CGPoint, onDisplay id: String) {
        var positions = defaults.dictionary(forKey: Key.composePositions) ?? [:]
        positions[id] = NSStringFromPoint(position)
        defaults.set(positions, forKey: Key.composePositions)
    }

    var readingWindowFrame: CGRect? {
        get {
            guard let text = defaults.string(forKey: Key.readingWindowFrame) else { return nil }
            let rect = NSRectFromString(text)
            return rect.isEmpty ? nil : rect
        }
        set {
            if let newValue {
                defaults.set(NSStringFromRect(newValue), forKey: Key.readingWindowFrame)
            } else {
                defaults.removeObject(forKey: Key.readingWindowFrame)
            }
        }
    }

    var readingSplitRatio: Double? {
        get {
            guard defaults.object(forKey: Key.readingSplitRatio) != nil else { return nil }
            let value = defaults.double(forKey: Key.readingSplitRatio)
            return value > 0 && value < 1 ? value : nil
        }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Key.readingSplitRatio)
            } else {
                defaults.removeObject(forKey: Key.readingSplitRatio)
            }
        }
    }
}
