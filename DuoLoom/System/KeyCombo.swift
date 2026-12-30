import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A global shortcut: a virtual key code plus Carbon modifier flags.
nonisolated struct KeyCombo: Hashable, Codable, Sendable {
    struct Modifiers: OptionSet, Hashable, Codable, Sendable {
        let rawValue: UInt32

        static let command = Modifiers(rawValue: UInt32(cmdKey))
        static let shift = Modifiers(rawValue: UInt32(shiftKey))
        static let option = Modifiers(rawValue: UInt32(optionKey))
        static let control = Modifiers(rawValue: UInt32(controlKey))

        init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        init(_ flags: NSEvent.ModifierFlags) {
            var value: Modifiers = []
            if flags.contains(.command) { value.insert(.command) }
            if flags.contains(.shift) { value.insert(.shift) }
            if flags.contains(.option) { value.insert(.option) }
            if flags.contains(.control) { value.insert(.control) }
            self = value
        }

        var symbols: String {
            var text = ""
            if contains(.control) { text += "⌃" }
            if contains(.option) { text += "⌥" }
            if contains(.shift) { text += "⇧" }
            if contains(.command) { text += "⌘" }
            return text
        }

        var eventModifiers: SwiftUI.EventModifiers {
            var value: SwiftUI.EventModifiers = []
            if contains(.command) { value.insert(.command) }
            if contains(.shift) { value.insert(.shift) }
            if contains(.option) { value.insert(.option) }
            if contains(.control) { value.insert(.control) }
            return value
        }
    }

    var keyCode: UInt32
    var modifiers: Modifiers

    init(keyCode: UInt32, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(keyCode: Int, modifiers: Modifiers) {
        self.init(keyCode: UInt32(keyCode), modifiers: modifiers)
    }
}

// MARK: - Display

extension KeyCombo {
    private nonisolated static let fixedKeyNames: [Int: String] = [
        kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌅", kVK_Tab: "⇥", kVK_Space: "Space",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
        kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    /// Fallback names for the ANSI layout when the current keyboard layout cannot be read.
    private nonisolated static let ansiKeyNames: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
        kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
        kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
        kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
        kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
        kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[",
        kVK_ANSI_RightBracket: "]", kVK_ANSI_Backslash: "\\", kVK_ANSI_Semicolon: ";",
        kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/",
        kVK_ANSI_Grave: "`",
    ]

    private nonisolated static let functionKeyScalars: [Int: Int] = [
        kVK_F1: NSF1FunctionKey, kVK_F2: NSF2FunctionKey, kVK_F3: NSF3FunctionKey,
        kVK_F4: NSF4FunctionKey, kVK_F5: NSF5FunctionKey, kVK_F6: NSF6FunctionKey,
        kVK_F7: NSF7FunctionKey, kVK_F8: NSF8FunctionKey, kVK_F9: NSF9FunctionKey,
        kVK_F10: NSF10FunctionKey, kVK_F11: NSF11FunctionKey, kVK_F12: NSF12FunctionKey,
        kVK_F13: NSF13FunctionKey, kVK_F14: NSF14FunctionKey, kVK_F15: NSF15FunctionKey,
        kVK_F16: NSF16FunctionKey, kVK_F17: NSF17FunctionKey, kVK_F18: NSF18FunctionKey,
        kVK_F19: NSF19FunctionKey, kVK_F20: NSF20FunctionKey,
    ]

    /// The key's label without modifiers, e.g. "A" or "↩".
    @MainActor var keyName: String {
        let code = Int(keyCode)
        if let fixed = Self.fixedKeyNames[code] { return fixed }
        if let translated = Self.layoutCharacter(for: keyCode) { return translated.uppercased() }
        return Self.ansiKeyNames[code] ?? "#\(code)"
    }

    /// Menu-style label such as "⌃⌥A".
    @MainActor var displayString: String {
        modifiers.symbols + keyName
    }

    /// The SwiftUI equivalent used only to show the registered shortcut in menus.
    @MainActor var keyEquivalent: KeyEquivalent? {
        let code = Int(keyCode)
        switch code {
        case kVK_Return: return .return
        case kVK_Tab: return .tab
        case kVK_Space: return .space
        case kVK_Delete: return .delete
        case kVK_ForwardDelete: return .deleteForward
        case kVK_Escape: return .escape
        case kVK_LeftArrow: return .leftArrow
        case kVK_RightArrow: return .rightArrow
        case kVK_UpArrow: return .upArrow
        case kVK_DownArrow: return .downArrow
        case kVK_Home: return .home
        case kVK_End: return .end
        case kVK_PageUp: return .pageUp
        case kVK_PageDown: return .pageDown
        default: break
        }
        if let scalarValue = Self.functionKeyScalars[code], let scalar = Unicode.Scalar(scalarValue) {
            return KeyEquivalent(Character(scalar))
        }
        let name = Self.layoutCharacter(for: keyCode) ?? Self.ansiKeyNames[code]?.lowercased()
        guard let character = name?.lowercased().first, name?.count == 1 else { return nil }
        return KeyEquivalent(character)
    }

    @MainActor private static func layoutCharacter(for keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var characters = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = layoutData.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return OSStatus(paramErr)
            }
            return UCKeyTranslate(
                layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, characters.count, &length,
                &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Validation

nonisolated enum KeyComboIssue: Error, Equatable {
    /// At least one of ⌘, ⌃ or ⌥ is required.
    case missingModifier
    /// Collides with a standard editing or system shortcut.
    case reserved
    /// Already bound to the other window.
    case duplicate(HotKeyAction)
    /// The system refused the registration (for example another app holds it exclusively).
    case registrationFailed(OSStatus)

    var message: String {
        switch self {
        case .missingModifier:
            "The shortcut needs ⌘, ⌃ or ⌥."
        case .reserved:
            "This is a common system or editing shortcut. Choose another one."
        case .duplicate(let action):
            "Already used for “\(action.title)”. The two windows need different shortcuts."
        case .registrationFailed(let status):
            "The system refused this shortcut (error \(status)). Another app may be using it. Choose another one."
        }
    }
}

extension KeyCombo {
    /// Shortcuts that would break standard editing or system behaviour when captured globally.
    private nonisolated static let reservedCombos: Set<KeyCombo> = {
        let commandKeys = [
            kVK_ANSI_A, kVK_ANSI_C, kVK_ANSI_V, kVK_ANSI_X, kVK_ANSI_Z, kVK_ANSI_Q, kVK_ANSI_W,
            kVK_ANSI_H, kVK_ANSI_M, kVK_ANSI_Comma, kVK_ANSI_S, kVK_ANSI_F, kVK_ANSI_N,
            kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_T, kVK_Tab, kVK_Space, kVK_Return, kVK_Delete,
            kVK_ANSI_Grave,
        ]
        var combos = Set(commandKeys.map { KeyCombo(keyCode: $0, modifiers: .command) })
        combos.insert(KeyCombo(keyCode: kVK_ANSI_Z, modifiers: [.command, .shift]))
        combos.insert(KeyCombo(keyCode: kVK_ANSI_C, modifiers: [.command, .shift]))
        combos.insert(KeyCombo(keyCode: kVK_Space, modifiers: .control))
        combos.insert(KeyCombo(keyCode: kVK_Space, modifiers: [.command, .control]))
        combos.insert(KeyCombo(keyCode: kVK_Space, modifiers: [.command, .option]))
        combos.insert(KeyCombo(keyCode: kVK_Escape, modifiers: [.command, .option]))
        combos.insert(KeyCombo(keyCode: kVK_Tab, modifiers: [.command, .shift]))
        return combos
    }()

    /// Static checks that do not depend on the system registration result.
    func staticIssue() -> KeyComboIssue? {
        if modifiers.isDisjoint(with: [.command, .control, .option]) { return .missingModifier }
        if Self.reservedCombos.contains(self) { return .reserved }
        return nil
    }
}
