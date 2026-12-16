import AppKit
import Carbon
import Foundation

/// Presets for the global screenshot trigger shortcut (zero-permission Carbon RegisterEventHotKey).
enum CaptureHotKeyPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case optionA = "option_a"
    case controlShiftA = "ctrl_shift_a"
    case commandShift1 = "cmd_shift_1"
    case commandOptionA = "cmd_option_a"
    case optionS = "option_s"

    var id: String { rawValue }

    var displayLabel: String {
        switch self {
        case .optionA: return "⌥A"
        case .controlShiftA: return "⌃⇧A"
        case .commandShift1: return "⇧⌘1"
        case .commandOptionA: return "⌥⌘A"
        case .optionS: return "⌥S"
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .optionA, .controlShiftA, .commandOptionA: return UInt32(kVK_ANSI_A)
        case .commandShift1: return UInt32(kVK_ANSI_1)
        case .optionS: return UInt32(kVK_ANSI_S)
        }
    }

    var carbonModifiers: UInt32 {
        switch self {
        case .optionA: return UInt32(optionKey)
        case .controlShiftA: return UInt32(controlKey | shiftKey)
        case .commandShift1: return UInt32(cmdKey | shiftKey)
        case .commandOptionA: return UInt32(cmdKey | optionKey)
        case .optionS: return UInt32(optionKey)
        }
    }
}

/// Zero-permission system-wide global hotkey manager powered by Carbon `RegisterEventHotKey`.
@MainActor
final class HotKeyManager: ObservableObject {
    @Published private(set) var currentPreset: CaptureHotKeyPreset = .optionA
    @Published private(set) var registrationSucceeded: Bool = false

    var onTriggerCapture: (() -> Void)?

    private let signature: OSType = 0x534E504C // 'SNPL'
    private let captureHotKeyID: UInt32 = 1
    nonisolated(unsafe) private var eventHandlerRef: EventHandlerRef?
    nonisolated(unsafe) private var hotKeyRef: EventHotKeyRef?

    deinit {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
        }
    }

    func start(preset: CaptureHotKeyPreset) {
        installEventHandlerIfNeeded()
        updatePreset(preset)
    }

    func updatePreset(_ preset: CaptureHotKeyPreset) {
        currentPreset = preset
        unregister()

        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: captureHotKeyID)
        let status = RegisterEventHotKey(
            preset.keyCode,
            preset.carbonModifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr, let ref {
            hotKeyRef = ref
            registrationSucceeded = true
        } else {
            registrationSucceeded = false
        }
    }

    func stop() {
        unregister()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func unregister() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let userData = Unmanaged.passUnretained(self).toOpaque()
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr, hotKeyID.id == 1 else {
                return OSStatus(eventNotHandledErr)
            }
            let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            Task { @MainActor in
                manager.onTriggerCapture?()
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            userData,
            &eventHandlerRef
        )
    }
}
