import AppKit
import Carbon
import SwiftUI

/// Physical macOS virtual key plus the modifiers carried by a single key event.
struct ShortcutChord: Hashable, Codable {
    let keyCode: UInt16
    private let modifierBits: UInt
    static let supportedModifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifierBits = modifiers.intersection(Self.supportedModifiers).rawValue
    }

    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifierBits) }

    var isUsable: Bool { keyCode < 128 && !(54...63).contains(keyCode) && modifiers.subtracting(Self.supportedModifiers).isEmpty }

    var eventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        return flags
    }

    var displayName: String {
        let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + keyName
    }

    func makeKeyEvents() -> (down: CGEvent, up: CGEvent)? {
        guard isUsable else { return nil }
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return nil }
        down.flags = eventFlags
        up.flags = eventFlags
        return (down, up)
    }

    fileprivate var keyName: String {
        let named: [UInt16: String] = [
            36:"↩", 48:"⇥", 49:"空格", 51:"⌫", 53:"Esc", 64:"F17", 65:"数字键盘 .", 67:"数字键盘 *",
            69:"数字键盘 +", 71:"Clear", 75:"数字键盘 /", 76:"数字键盘 ↩", 78:"数字键盘 −",
            79:"F18", 80:"F19", 81:"数字键盘 =", 90:"F20", 96:"F5", 97:"F6", 98:"F7", 99:"F3",
            100:"F8", 101:"F9", 103:"F11", 105:"F13", 106:"F16", 107:"F14", 109:"F10",
            111:"F12", 113:"F15", 114:"Help", 115:"Home", 116:"Page Up", 117:"⌦", 118:"F4",
            119:"End", 120:"F2", 121:"Page Down", 122:"F1", 123:"←", 124:"→", 125:"↓", 126:"↑"
        ]
        if let name = named[keyCode] { return name }
        let keypad: [UInt16: Int] = [82:0, 83:1, 84:2, 85:3, 86:4, 87:5, 88:6, 89:7, 91:8, 92:9]
        if let digit = keypad[keyCode] { return "数字键盘 \(digit)" }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() else { return "键 \(keyCode)" }
        guard let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "键 \(keyCode)" }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return "键 \(keyCode)" }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKey: UInt32 = 0, length = 0
        var chars = [UniChar](repeating: 0, count: 8)
        let rc = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey, chars.count, &length, &chars)
        guard rc == noErr, length > 0 else { return "键 \(keyCode)" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }
}

struct ShortcutRecorder: View {
    @Binding var chord: ShortcutChord?
    @State private var composing = false

    var body: some View {
        HStack(spacing: 5) {
            ShortcutInput(chord: $chord).frame(minWidth: 100, idealWidth: 145, maxHeight: 28)
            Button { composing.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                .accessibilityLabel("手动选择组合键")
                .help("手动选择组合键，包括由系统保留的快捷键")
                .popover(isPresented: $composing) {
                    ChordComposer(initial: chord) { value in
                        chord = value
                        composing = false
                    }
                }
        }
    }
}

private struct ChordComposer: View {
    @State private var key: UInt16
    @State private var modifiers: NSEvent.ModifierFlags
    let save: (ShortcutChord) -> Void

    init(initial: ShortcutChord?, save: @escaping (ShortcutChord) -> Void) {
        _key = State(initialValue: initial?.keyCode ?? 0)
        _modifiers = State(initialValue: initial?.modifiers ?? [.command])
        self.save = save
    }

    // Standard alphabetic, number, punctuation, navigation, function and keypad keys.
    private static let choices = (UInt16(0)...126).filter {
        $0 != 52 && !(54...63).contains($0) &&
        ![66, 68, 70, 72, 73, 74, 77, 93, 94, 95, 102, 104, 108, 110, 112].contains($0)
    }
    private static let modifiersList: [(String, NSEvent.ModifierFlags)] = [
        ("Control", .control), ("Option", .option), ("Shift", .shift), ("Command", .command)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择组合键").font(.headline)
            ForEach(Self.modifiersList, id: \.0) { name, flag in
                Toggle(name, isOn: Binding(get: { modifiers.contains(flag) }, set: { enabled in
                    if enabled { modifiers.insert(flag) } else { modifiers.remove(flag) }
                }))
            }
            Picker("按键", selection: $key) {
                ForEach(Self.choices, id: \.self) { code in
                    Text(ShortcutChord(keyCode: code, modifiers: []).keyName).tag(code)
                }
            }
            Button("使用 " + ShortcutChord(keyCode: key, modifiers: modifiers).displayName) {
                save(ShortcutChord(keyCode: key, modifiers: modifiers))
            }
            .keyboardShortcut(.defaultAction)
        }.padding(16).frame(width: 210)
    }
}

/// A local monitor is present only while this control is actively recording in its key window.
private struct ShortcutInput: NSViewRepresentable {
    @Binding var chord: ShortcutChord?

    func makeNSView(context: Context) -> ChordRecorderButton {
        let button = ChordRecorderButton(frame: .zero)
        button.bezelStyle = .rounded
        button.setButtonType(.momentaryPushIn)
        button.setAccessibilityLabel("录入快捷键")
        button.target = button
        button.action = #selector(ChordRecorderButton.startRecording)
        return button
    }

    func updateNSView(_ button: ChordRecorderButton, context: Context) {
        button.value = chord
        button.onRecord = { chord = $0 }
        button.updateTitle()
    }

    static func dismantleNSView(_ button: ChordRecorderButton, coordinator: Void) { button.endRecording() }
}

final class ChordRecorderButton: NSButton {
    var value: ShortcutChord?
    var onRecord: ((ShortcutChord) -> Void)?
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?

    override var acceptsFirstResponder: Bool { true }
    override func resignFirstResponder() -> Bool { endRecording(); return super.resignFirstResponder() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { endRecording() }
        super.viewWillMove(toWindow: newWindow)
    }

    @objc func startRecording() {
        if monitor != nil { endRecording(); return }
        guard let window, window.makeFirstResponder(self) else { return }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
            object: window, queue: .main) { [weak self] _ in self?.endRecording() }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            guard let window = self.window, window.isKeyWindow, window.firstResponder === self else {
                self.endRecording(); return event
            }
            if event.type != .keyDown {
                if event.window !== window || !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    self.endRecording()
                }
                return event
            }
            return self.capture(event) ? nil : event
        }
        updateTitle()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        capture(event) || super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if !capture(event) { super.keyDown(with: event) }
    }

    private func capture(_ event: NSEvent) -> Bool {
        guard monitor != nil, event.type == .keyDown, let window, window.isKeyWindow,
              window.firstResponder === self else { return false }
        if event.isARepeat { return true }
        let input = ShortcutChord(keyCode: event.keyCode, modifiers: event.modifierFlags)
        if input.keyCode == 53 && input.modifiers.isEmpty { endRecording(); return true }
        if input.isUsable {
            endRecording()
            value = input
            updateTitle()
            onRecord?(input)
        }
        return true
    }

    func endRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        monitor = nil
        resignObserver = nil
        updateTitle()
    }

    func updateTitle() {
        title = monitor == nil ? (value?.displayName ?? "录入组合键") : "请按组合键…"
        toolTip = monitor == nil ? "点击后按下快捷键" : "按 Esc 取消录入"
    }
}
