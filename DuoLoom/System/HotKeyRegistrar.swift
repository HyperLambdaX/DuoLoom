import Carbon.HIToolbox
import Foundation

/// Registers system-wide shortcuts. Abstracted so the centre can be tested without Carbon.
protocol HotKeyRegistering: AnyObject {
    var onHotKey: ((UInt32) -> Void)? { get set }
    func register(_ combo: KeyCombo, id: UInt32) -> OSStatus
    func unregister(id: UInt32)
}

/// `RegisterEventHotKey` needs no Accessibility, Input Monitoring or Screen Recording
/// permission and works inside the App Sandbox.
///
/// Registration is exclusive: it fails with `eventHotKeyExistsErr` when another process
/// already owns the combination exclusively, which lets the app report the conflict
/// instead of silently never receiving the key.
final class CarbonHotKeyRegistrar: HotKeyRegistering {
    fileprivate static let signature: OSType = 0x444C_4F4D // "DLOM"

    var onHotKey: ((UInt32) -> Void)?

    private var references: [UInt32: EventHotKeyRef] = [:]
    private var eventHandler: EventHandlerRef?

    func register(_ combo: KeyCombo, id: UInt32) -> OSStatus {
        unregister(id: id)
        let handlerStatus = installHandlerIfNeeded()
        guard handlerStatus == noErr else { return handlerStatus }

        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode, combo.modifiers.rawValue,
            EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference
        )
        if status == noErr, let reference {
            references[id] = reference
        }
        return status
    }

    func unregister(id: UInt32) {
        guard let reference = references.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(reference)
    }

    fileprivate func dispatch(_ id: UInt32) {
        onHotKey?(id)
    }

    private func installHandlerIfNeeded() -> OSStatus {
        guard eventHandler == nil else { return noErr }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)
        )
        return InstallEventHandler(
            GetApplicationEventTarget(), hotKeyEventHandler, 1, &eventType,
            Unmanaged.passUnretained(self).toOpaque(), &eventHandler
        )
    }
}

/// Carbon delivers hot key events on the main thread through the application event target.
private nonisolated func hotKeyEventHandler(
    _ handler: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
    )
    guard status == noErr else { return status }
    let signature = hotKeyID.signature
    let id = hotKeyID.id
    let registrarAddress = UInt(bitPattern: userData)
    return MainActor.assumeIsolated {
        guard signature == CarbonHotKeyRegistrar.signature,
              let pointer = UnsafeRawPointer(bitPattern: registrarAddress)
        else { return OSStatus(eventNotHandledErr) }
        Unmanaged<CarbonHotKeyRegistrar>.fromOpaque(pointer).takeUnretainedValue().dispatch(id)
        return noErr
    }
}
