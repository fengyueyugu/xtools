import AppKit
import Carbon

/// The Carbon registration reserves just the chosen chord. It is removed when cleared.
final class CaptureHotKey {
    private let signature: OSType = 0x58545343  // XTSC
    private var sequence: UInt32 = 0
    private var registration: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var pressed: (() -> Void)?

    func replace(with chord: ShortcutChord?) throws {
        guard let chord else {
            if let registration { UnregisterEventHotKey(registration) }
            registration = nil
            return
        }
        guard chord.isUsable, !chord.modifiers.intersection([.control, .option, .command]).isEmpty else {
            throw NSError(domain: "XTools.Capture", code: 1, userInfo: [NSLocalizedDescriptionKey: "全局截图键需要包含 Control、Option 或 Command。"])
        }
        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                let listener = Unmanaged<CaptureHotKey>.fromOpaque(context).takeUnretainedValue()
                var id = EventHotKeyID()
                let error = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard error == noErr, listener.registration != nil, id.signature == listener.signature,
                      id.id == listener.sequence else { return OSStatus(eventNotHandledErr) }
                listener.pressed?()
                return noErr
            }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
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
        sequence = next
        registration = key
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
