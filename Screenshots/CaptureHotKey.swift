import AppKit
import Carbon

/// The Carbon registration reserves just the chosen chord. It is removed when cleared.
final class CaptureHotKey {
    enum Purpose: OSType { case capture = 0x58545343, recording = 0x58545256, actions = 0x58544143 }
    private let signature: OSType
    private var held = false
    private var sequence: UInt32 = 0
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var registeredChord: ShortcutChord?
    private let routeRecording: (ShortcutChord, Bool, TimeInterval) -> Bool
    var pressed: (() -> Void)?

    init(purpose: Purpose = .capture, routeRecording: @escaping (ShortcutChord, Bool, TimeInterval) -> Bool = { ShortcutRecorder.handleRegisteredHotKey($0, isDown: $1, timestamp: $2) }) {
        self.signature = purpose.rawValue
        self.routeRecording = routeRecording
    }

    func replace(with chord: ShortcutChord?) throws {
        if chord == registeredChord { return }
        guard let chord else {
            if let registration { UnregisterEventHotKey(registration) }
            registration = nil
            registeredChord = nil
            return
        }
        guard chord.isUsable, !chord.modifiers.intersection([.control, .option, .command]).isEmpty else {
            throw NSError(domain: "XTools.Capture", code: 1, userInfo: [NSLocalizedDescriptionKey: "全局截图键需要包含 Control、Option 或 Command。"])
        }
        if handler == nil {
            var types = [UInt32(kEventHotKeyPressed), UInt32(kEventHotKeyReleased)].map {
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: $0)
            }
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                let listener = Unmanaged<CaptureHotKey>.fromOpaque(context).takeUnretainedValue()
                var id = EventHotKeyID()
                let error = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard error == noErr, listener.registration != nil, id.signature == listener.signature,
                      id.id == listener.sequence else { return OSStatus(eventNotHandledErr) }
                guard let active = listener.registeredChord else { return OSStatus(eventNotHandledErr) }
                let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                let consumed = listener.routeRecording(active, down, GetEventTime(event))
                let fresh = down && !listener.held
                listener.held = down
                if fresh && !consumed && !IsSecureEventInputEnabled() { listener.pressed?() }
                return noErr
            }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { throw registrationError(status) }
        }
        var flags: UInt32 = 0
        for (flag, value) in [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)] where chord.modifiers.contains(flag) {
            flags |= UInt32(value)
        }
        let next = sequence &+ 1
        var key: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(chord.keyCode), flags, EventHotKeyID(signature: signature, id: next),
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &key)
        guard status == noErr, let key else { throw registrationError(status) }
        if let registration { UnregisterEventHotKey(registration) }
        held = false
        sequence = next
        registration = key
        registeredChord = chord
    }

    private func registrationError(_ status: OSStatus) -> NSError {
        NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey:
            status == eventHotKeyExistsErr ? "此快捷键已被占用，请选择其他组合键。" : "系统未能注册快捷键（\(status)）。"])
    }

    deinit {
        if let registration { UnregisterEventHotKey(registration) }
        if let handler { RemoveEventHandler(handler) }
    }
}
