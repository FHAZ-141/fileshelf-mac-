import AppKit
import Carbon.HIToolbox
import Foundation

enum HotKeyAction: UInt32, CaseIterable, Sendable {
    case toggleShelf = 1
    case screenshot = 2
    case importClipboard = 3

    var title: String {
        switch self {
        case .toggleShelf: return "显示 / 隐藏暂存架"
        case .screenshot: return "快捷截屏入架"
        case .importClipboard: return "从剪贴板入架"
        }
    }
}

struct HotKeyBinding: Codable, Equatable, Sendable {
    let keyCode: UInt32
    let carbonModifiers: UInt32

    static let defaultToggleShelf = HotKeyBinding(
        keyCode: UInt32(kVK_Space),
        carbonModifiers: UInt32(optionKey | shiftKey)
    )

    static let defaultScreenshot = HotKeyBinding(
        keyCode: UInt32(kVK_ANSI_S),
        carbonModifiers: UInt32(cmdKey | shiftKey)
    )

    static let defaultImportClipboard = HotKeyBinding(
        keyCode: UInt32(kVK_ANSI_A),
        carbonModifiers: UInt32(optionKey | shiftKey)
    )

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        return result
    }

    var displayString: String {
        var parts = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { parts += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { parts += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { parts += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { parts += "⌘" }
        parts += Self.keyLabel(for: keyCode)
        return parts
    }

    private static func keyLabel(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_Escape: return "⎋"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return "Key(\(keyCode))"
        }
    }
}

enum HotKeyRegistrationResult: Sendable {
    case registered
    case conflict
    case failed(OSStatus)

    var shortStatus: String {
        switch self {
        case .registered: return "已就绪"
        case .conflict: return "按键冲突"
        case .failed(let code): return "失败(\(code))"
        }
    }
}

@MainActor
final class HotKeyManager {
    private static let signature: OSType = 0x4653_4C46 // 'FSLF'
    private static let escapeHotKeyID: UInt32 = 99

    private var eventHandlerRef: EventHandlerRef?
    private var registeredRefs: [HotKeyAction: EventHotKeyRef] = [:]
    private var escapeHotKeyRef: EventHotKeyRef?
    private var onTrigger: (@MainActor (HotKeyAction) -> Void)?
    private var onEscapeTrigger: (@MainActor () -> Void)?

    private nonisolated(unsafe) static weak var sharedInstance: HotKeyManager?

    func register(
        bindings: [HotKeyAction: HotKeyBinding],
        handler: @escaping @MainActor (HotKeyAction) -> Void
    ) -> [HotKeyAction: HotKeyRegistrationResult] {
        let wasEscapeEnabled = (escapeHotKeyRef != nil)
        let savedEscapeHandler = onEscapeTrigger

        unregisterAll()
        self.onTrigger = handler
        HotKeyManager.sharedInstance = self

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, _ -> OSStatus in
                guard let eventRef else {
                    return OSStatus(eventNotHandledErr)
                }

                var incomingID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &incomingID
                )

                guard status == noErr,
                      incomingID.signature == HotKeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }

                if incomingID.id == HotKeyManager.escapeHotKeyID {
                    DispatchQueue.main.async {
                        HotKeyManager.sharedInstance?.handleEscapeTriggered()
                    }
                    return noErr
                }

                guard let action = HotKeyAction(rawValue: incomingID.id) else {
                    return OSStatus(eventNotHandledErr)
                }

                DispatchQueue.main.async {
                    HotKeyManager.sharedInstance?.handleTriggered(action)
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )

        guard installStatus == noErr else {
            return Dictionary(uniqueKeysWithValues: bindings.keys.map { ($0, .failed(installStatus)) })
        }

        var results: [HotKeyAction: HotKeyRegistrationResult] = [:]
        for (action, binding) in bindings {
            let hotKeyID = EventHotKeyID(signature: HotKeyManager.signature, id: action.rawValue)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                binding.keyCode,
                binding.carbonModifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )

            if status == noErr, let ref {
                registeredRefs[action] = ref
                results[action] = .registered
            } else if status == OSStatus(eventHotKeyExistsErr) {
                results[action] = .conflict
            } else {
                results[action] = .failed(status)
            }
        }

        if wasEscapeEnabled, let savedEscapeHandler {
            setTemporaryEscapeEnabled(true, handler: savedEscapeHandler)
        }

        return results
    }

    func setTemporaryEscapeEnabled(_ enabled: Bool, handler: (@MainActor () -> Void)? = nil) {
        if enabled {
            if let handler {
                onEscapeTrigger = handler
            }
            guard escapeHotKeyRef == nil else { return }
            let hotKeyID = EventHotKeyID(signature: HotKeyManager.signature, id: HotKeyManager.escapeHotKeyID)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(kVK_Escape),
                0,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr {
                escapeHotKeyRef = ref
            }
        } else {
            if let ref = escapeHotKeyRef {
                UnregisterEventHotKey(ref)
                escapeHotKeyRef = nil
            }
        }
    }

    func unregisterAll() {
        setTemporaryEscapeEnabled(false)
        for (_, ref) in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()

        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        onTrigger = nil
        onEscapeTrigger = nil
    }

    private func handleTriggered(_ action: HotKeyAction) {
        onTrigger?(action)
    }

    private func handleEscapeTriggered() {
        onEscapeTrigger?()
    }
}
