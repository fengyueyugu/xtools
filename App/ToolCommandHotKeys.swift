import AppKit
import Carbon
import Foundation

struct ToolCommandHotKeyBinding: Codable, Equatable, Hashable, Sendable {
    let command: XToolsCommand
    let chord: ShortcutChord
}

enum ToolCommandHotKeyError: LocalizedError, Equatable {
    case invalidCommand
    case invalidChord
    case duplicateChordInBatch(ShortcutChord)
    case conflictsWithCaptureHotKey(ShortcutChord)
    case registrationFailed(chord: ShortcutChord, status: OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidCommand:
            return "内置动作配置无效。"
        case .invalidChord:
            return "全局热键需要包含 Control、Option 或 Command 修饰键。"
        case .duplicateChordInBatch(let chord):
            return "组合键 \(chord.displayName) 在多个动作中重复。"
        case .conflictsWithCaptureHotKey(let chord):
            return "组合键 \(chord.displayName) 与截图快捷键冲突。"
        case .registrationFailed(let chord, let status):
            if status == eventHotKeyExistsErr {
                return "组合键 \(chord.displayName) 已被其他应用占用。"
            }
            return "注册组合键 \(chord.displayName) 失败（\(status)）。"
        }
    }
}

protocol HotKeySlotRegistrar {
    func register(chord: ShortcutChord, id: UInt32) -> OSStatus
    func unregister(id: UInt32)
}

final class CarbonToolCommandRegistrar: HotKeySlotRegistrar {
    static let signature: OSType = 0x58544B59 // XTKY
    private var handler: EventHandlerRef?
    private var refs: [UInt32: EventHotKeyRef] = [:]
    var onEvent: ((UInt32, Bool, TimeInterval) -> Void)?

    private func ensureHandler() -> OSStatus {
        guard handler == nil else { return noErr }
        var types = [UInt32(kEventHotKeyPressed), UInt32(kEventHotKeyReleased)].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: $0)
        }
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            let registrar = Unmanaged<CarbonToolCommandRegistrar>.fromOpaque(context).takeUnretainedValue()
            var hkID = EventHotKeyID()
            let err = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            guard err == noErr, hkID.signature == CarbonToolCommandRegistrar.signature,
                  registrar.refs[hkID.id] != nil else {
                return OSStatus(eventNotHandledErr)
            }
            let isDown = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            registrar.onEvent?(hkID.id, isDown, GetEventTime(event))
            return noErr
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func register(chord: ShortcutChord, id: UInt32) -> OSStatus {
        let handlerStatus = ensureHandler()
        guard handlerStatus == noErr else { return handlerStatus }
        var flags: UInt32 = 0
        for (flag, value) in [
            (NSEvent.ModifierFlags.control, controlKey),
            (.option, optionKey),
            (.shift, shiftKey),
            (.command, cmdKey),
        ] where chord.modifiers.contains(flag) {
            flags |= UInt32(value)
        }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(chord.keyCode),
            flags,
            EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive),
            &ref
        )
        guard status == noErr, let ref else { return status }
        refs[id] = ref
        return noErr
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) {
            UnregisterEventHotKey(ref)
        }
    }

    deinit {
        for ref in refs.values {
            UnregisterEventHotKey(ref)
        }
        refs.removeAll()
        if let handler {
            RemoveEventHandler(handler)
        }
    }
}

@MainActor
final class ToolCommandHotKeys: ObservableObject {
    nonisolated static let preferenceKey = "toolCommands.hotkeys.v1"

    @Published private(set) var bindings: [ToolCommandHotKeyBinding] = []
    @Published private(set) var lastError: String?

    private let defaults: UserDefaults
    private let registrar: HotKeySlotRegistrar
    private let captureHotKeyProvider: () -> ShortcutChord?
    private let routeRecording: (ShortcutChord, Bool, TimeInterval) -> Bool
    private let secureInputProvider: () -> Bool

    private var nextID: UInt32 = 1
    private var idByChord: [ShortcutChord: UInt32] = [:]
    private var bindingByID: [UInt32: ToolCommandHotKeyBinding] = [:]
    private var heldIDs: Set<UInt32> = []

    var onTrigger: ((XToolsCommand) -> Void)?

    init(
        defaults: UserDefaults = .standard,
        registrar: HotKeySlotRegistrar? = nil,
        captureHotKeyProvider: @escaping () -> ShortcutChord? = { nil },
        routeRecording: @escaping (ShortcutChord, Bool, TimeInterval) -> Bool = {
            ShortcutRecorder.handleRegisteredHotKey($0, isDown: $1, timestamp: $2)
        },
        secureInputProvider: @escaping () -> Bool = { IsSecureEventInputEnabled() }
    ) {
        self.defaults = defaults
        let actualRegistrar = registrar ?? CarbonToolCommandRegistrar()
        self.registrar = actualRegistrar
        self.captureHotKeyProvider = captureHotKeyProvider
        self.routeRecording = routeRecording
        self.secureInputProvider = secureInputProvider

        if let carbon = actualRegistrar as? CarbonToolCommandRegistrar {
            carbon.onEvent = { [weak self] id, isDown, timestamp in
                MainActor.assumeIsolated {
                    self?.handleSlotEvent(id: id, isDown: isDown, timestamp: timestamp)
                }
            }
        }
    }

    func loadPersisted() {
        guard let data = defaults.data(forKey: Self.preferenceKey),
              let saved = try? JSONDecoder().decode([ToolCommandHotKeyBinding].self, from: data) else {
            return
        }
        do {
            try replace(saved, persist: false)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func replace(_ next: [ToolCommandHotKeyBinding], persist: Bool = true) throws {
        // 1. Validate batch
        var seenChords = Set<ShortcutChord>()
        let captureChord = captureHotKeyProvider()
        for item in next {
            guard item.command.isValid else { throw ToolCommandHotKeyError.invalidCommand }
            guard item.chord.isUsable,
                  !item.chord.modifiers.intersection([.control, .option, .command]).isEmpty else {
                throw ToolCommandHotKeyError.invalidChord
            }
            guard seenChords.insert(item.chord).inserted else {
                throw ToolCommandHotKeyError.duplicateChordInBatch(item.chord)
            }
            if let captureChord, captureChord == item.chord {
                throw ToolCommandHotKeyError.conflictsWithCaptureHotKey(item.chord)
            }
        }

        // 2. Differential registration: preserve existing slots for unchanged chords, acquire new ones first
        var newlyAcquired: [(chord: ShortcutChord, id: UInt32)] = []
        var nextIDByChord: [ShortcutChord: UInt32] = [:]
        var nextBindingByID: [UInt32: ToolCommandHotKeyBinding] = [:]

        for item in next {
            if let existingID = idByChord[item.chord] {
                nextIDByChord[item.chord] = existingID
                nextBindingByID[existingID] = item
            } else {
                let assigned = nextID
                nextID &+= 1
                let status = registrar.register(chord: item.chord, id: assigned)
                if status != noErr {
                    // Rollback all newly acquired slots, leaving old registrations untouched
                    for acquired in newlyAcquired {
                        registrar.unregister(id: acquired.id)
                    }
                    let err = ToolCommandHotKeyError.registrationFailed(chord: item.chord, status: status)
                    lastError = err.localizedDescription
                    throw err
                }
                newlyAcquired.append((item.chord, assigned))
                nextIDByChord[item.chord] = assigned
                nextBindingByID[assigned] = item
            }
        }

        // 3. Commit new mapping, then unregister obsolete slots
        let obsoleteIDs = Set(bindingByID.keys).subtracting(nextBindingByID.keys)
        idByChord = nextIDByChord
        bindingByID = nextBindingByID
        heldIDs.subtract(obsoleteIDs)
        for oldID in obsoleteIDs {
            registrar.unregister(id: oldID)
        }

        bindings = next
        lastError = nil
        if persist {
            if next.isEmpty {
                defaults.removeObject(forKey: Self.preferenceKey)
            } else if let data = try? JSONEncoder().encode(next) {
                defaults.set(data, forKey: Self.preferenceKey)
            }
        }
    }

    func handleSlotEvent(id: UInt32, isDown: Bool, timestamp: TimeInterval) {
        guard let binding = bindingByID[id] else { return }
        let consumed = routeRecording(binding.chord, isDown, timestamp)
        if !isDown {
            heldIDs.remove(id)
            return
        }
        // A key held across the end of recording or secure input must never replay.
        guard heldIDs.insert(id).inserted, !consumed, !secureInputProvider() else { return }
        onTrigger?(binding.command)
    }

    func shutdown() {
        for id in bindingByID.keys {
            registrar.unregister(id: id)
        }
        idByChord.removeAll()
        bindingByID.removeAll()
        heldIDs.removeAll()
    }
}
