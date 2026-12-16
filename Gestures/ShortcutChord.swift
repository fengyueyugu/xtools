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

    /// Parses common written and symbolic combinations in the current key layout.
    static func parse(_ input: String) -> ShortcutChord? {
        var words = input.trimmingCharacters(in: .whitespacesAndNewlines)
        for (symbol, token) in [("⌃","control"),("⌥","option"),("⇧","shift"),("⌘","command")] {
            words = words.replacingOccurrences(of: symbol, with: " " + token + " ")
        }
        let parts = words.lowercased().split { $0 == "+" || $0.isWhitespace }.map(String.init)
        guard let last = parts.last else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for word in parts.dropLast() {
            let flag: NSEvent.ModifierFlags
            switch word {
            case "cmd", "command": flag = .command
            case "ctrl", "control": flag = .control
            case "opt", "option", "alt": flag = .option
            case "shift": flag = .shift
            default: return nil
            }
            guard !flags.contains(flag) else { return nil }
            flags.insert(flag)
        }
        let special: [String: UInt16] = ["return":36,"enter":36,"tab":48,"space":49,"spacebar":49,
            "delete":51,"backspace":51,"esc":53,"escape":53,"forwarddelete":117,
            "pageup":116,"pagedown":121,"left":123,"right":124,"down":125,"up":126]
        if let code = special[last] { return ShortcutChord(keyCode: code, modifiers: flags) }
        for code in UInt16(0)...126 {
            let candidate = ShortcutChord(keyCode: code, modifiers: flags)
            if candidate.isUsable && candidate.keyName.lowercased() == last { return candidate }
        }
        return nil
    }

    private static let layoutCacheLock = NSLock()
    private static var cachedLayoutData: Data?
    private static var cachedKeyboardType: UInt32 = 0
    private static let ansiFallbackNames: [UInt16: String] = [
        0:"A", 1:"S", 2:"D", 3:"F", 4:"H", 5:"G", 6:"Z", 7:"X", 8:"C", 9:"V",
        11:"B", 12:"Q", 13:"W", 14:"E", 15:"R", 16:"Y", 17:"T", 18:"1", 19:"2",
        20:"3", 21:"4", 22:"6", 23:"5", 24:"=", 25:"9", 26:"7", 27:"-", 28:"8",
        29:"0", 30:"]", 31:"O", 32:"U", 33:"[", 34:"I", 35:"P", 37:"L", 38:"J",
        39:"'", 40:"K", 41:";", 42:"\\", 43:",", 44:"/", 45:"N", 46:"M", 47:".", 50:"`"
    ]

    private static func currentKeyboardLayout() -> (data: Data, kbdType: UInt32)? {
        if Thread.isMainThread {
            if let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
               let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
                let cfData = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
                let data = cfData as Data
                let kbdType = UInt32(LMGetKbdType())
                layoutCacheLock.withLock {
                    cachedLayoutData = data
                    cachedKeyboardType = kbdType
                }
                return (data, kbdType)
            }
            return nil
        }
        let cached = layoutCacheLock.withLock { () -> (Data, UInt32)? in
            guard let data = cachedLayoutData else { return nil }
            return (data, cachedKeyboardType)
        }
        if cached == nil {
            DispatchQueue.main.async { _ = currentKeyboardLayout() }
        }
        return cached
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
        guard let (data, kbdType) = Self.currentKeyboardLayout() else {
            return Self.ansiFallbackNames[keyCode] ?? "键 \(keyCode)"
        }
        return data.withUnsafeBytes { rawBuffer -> String in
            guard let base = rawBuffer.baseAddress else {
                return Self.ansiFallbackNames[keyCode] ?? "键 \(keyCode)"
            }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            var deadKey: UInt32 = 0, length = 0
            var chars = [UniChar](repeating: 0, count: 8)
            let rc = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, kbdType,
                                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKey, chars.count, &length, &chars)
            guard rc == noErr, length > 0 else {
                return Self.ansiFallbackNames[keyCode] ?? "键 \(keyCode)"
            }
            return String(utf16CodeUnits: chars, count: length).uppercased()
        }
    }
}

struct ShortcutRecorder: View {
    @Binding var chord: ShortcutChord?
    var onRecordingChange: (Bool) -> Void = { _ in }
    @State private var manualSeed: ShortcutChord?
    @State private var composing = false
    @State private var recordingHint: String?

    static var isRecording: Bool { ChordRecorderButton.activeRecorder != nil }

    /// The Carbon handler runs on the application event target's main thread.
    nonisolated static func handleRegisteredHotKey(_ chord: ShortcutChord, isDown: Bool, timestamp: TimeInterval) -> Bool {
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated {
            ChordRecorderButton.activeRecorder?.handleRegistered(chord, isDown: isDown, timestamp: timestamp) ?? false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                ShortcutInput(chord: $chord, hint: $recordingHint, onRecordingChange: onRecordingChange).frame(minWidth: 100, idealWidth: 145, maxHeight: 28)
                Button {
                    recordingHint = nil
                    if !composing { manualSeed = chord; onRecordingChange(true) }
                    composing.toggle()
                } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("手动选择组合键")
                    .help("手动选择组合键，包括由系统保留的快捷键")
                    .popover(isPresented: $composing) {
                        ChordComposer(initial: manualSeed) { value in
                            chord = value
                            composing = false
                        }
                    }
                    .xtoolsOnChange(of: composing) { _, open in if !open { onRecordingChange(false) } }
            }
            if let recordingHint { Text(recordingHint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

private struct ChordComposer: View {
    @State private var key: UInt16
    @State private var modifiers: NSEvent.ModifierFlags
    @State private var text = ""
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
            TextField("例如 Ctrl+Cmd+A", text: $text).textFieldStyle(.roundedBorder)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let parsed = ShortcutChord.parse(text)
                Button(parsed.map { "使用 " + $0.displayName } ?? "请输入一个有效组合键") {
                    if let parsed { save(parsed) }
                }.disabled(parsed == nil).keyboardShortcut(.defaultAction)
            } else {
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
            }
        }.padding(16).frame(width: 235)
    }
}

/// A local monitor is present only while this control is actively recording in its key window.
private struct ShortcutInput: NSViewRepresentable {
    @Binding var chord: ShortcutChord?
    @Binding var hint: String?
    let onRecordingChange: (Bool) -> Void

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
        button.onRecordingChange = onRecordingChange
        button.onHint = { hint = $0 }
        button.updateTitle()
    }

    static func dismantleNSView(_ button: ChordRecorderButton, coordinator: Void) {
        button.onHint = nil
        button.onRecordingChange = nil
        button.endRecording()
    }
}

final class ChordRecorderButton: NSButton {
    fileprivate static weak var activeRecorder: ChordRecorderButton?
    var value: ShortcutChord?
    var onRecordingChange: ((Bool) -> Void)?
    var onRecord: ((ShortcutChord) -> Void)?
    var onHint: ((String?) -> Void)?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var timeout: DispatchWorkItem?
    private var session: ShortcutCaptureSession?
    private var priorityActive = false
    private var tap: ShortcutCaptureTap?
    private var activationTask: Task<Void, Never>?
    private var activationMonitor: Any?
    private var symbolicMode: UnsafeMutableRawPointer?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resignFirstResponder() -> Bool {
        if session != nil { endRecording() }
        return super.resignFirstResponder()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { endRecording() }
        super.viewWillMove(toWindow: newWindow)
    }

    private var windowIsForeground: Bool {
        NSApp.isActive && window?.isKeyWindow == true &&
        NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }

    private var hasFocus: Bool { windowIsForeground && window?.firstResponder === self }

    @objc func startRecording() {
        if session != nil || activationTask != nil { endRecording(); return }
        guard let window else { return }
        if windowIsForeground { begin(in: window); return }

        // The action of an activating mouse click can precede AppKit and Workspace
        // agreeing on the foreground window. No keyboard tap is installed while waiting.
        onRecordingChange?(true)
        onHint?("正在等待录入窗口激活…")
        activationMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            self?.endRecording()
            return event
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.4
        activationTask = Task { @MainActor [weak self, weak window] in
            guard let self, let window else { return }
            while !Task.isCancelled && self.window === window && window.isVisible {
                if self.windowIsForeground {
                    self.clearActivationWait()
                    self.begin(in: window, announced: true)
                    return
                }
                if ProcessInfo.processInfo.systemUptime >= deadline { break }
                do { try await Task.sleep(nanoseconds: 20_000_000) } catch { return }
            }
            guard !Task.isCancelled else { return }
            self.endRecording()
            self.onHint?("请先激活此窗口，再点击录入组合键。")
        }
        updateTitle()
    }

    private func clearActivationWait() {
        activationTask?.cancel()
        activationTask = nil
        if let activationMonitor { NSEvent.removeMonitor(activationMonitor) }
        activationMonitor = nil
    }

    private func begin(in window: NSWindow, announced: Bool = false) {
        guard windowIsForeground, window.makeFirstResponder(self), hasFocus else {
            if !announced { onRecordingChange?(true) }
            onRecordingChange?(false)
            updateTitle()
            onHint?("请先激活此窗口，再点击录入组合键。")
            return
        }
        guard !IsSecureEventInputEnabled() else {
            if !announced { onRecordingChange?(true) }
            onRecordingChange?(false)
            updateTitle()
            onHint?("安全输入已启用，可手动选择组合键。"); return
        }

        Self.activeRecorder?.endRecording()
        Self.activeRecorder = self
        let capture = ShortcutCaptureSession()
        session = capture
        if !announced { onRecordingChange?(true) }
        let priority = ShortcutCaptureTap(session: capture) { [weak self, weak capture] decision in
            guard let capture else { return }
            self?.apply(decision, from: capture)
        }
        tap = priority
        priorityActive = priority.start()
        if priorityActive && AXIsProcessTrusted() && hasFocus && !IsSecureEventInputEnabled() {
            // This stack affects system symbolic shortcuts only, while our app is frontmost.
            // A token alone does not establish that the system granted the request.
            symbolicMode = PushSymbolicHotKeyMode(OptionBits(kHIHotKeyModeAllDisabledExceptUniversalAccess))
        }
        let center = NotificationCenter.default
        for (notification, sender) in [
            (NSWindow.didResignKeyNotification, window as AnyObject),
            (NSWindow.willCloseNotification, window as AnyObject),
            (NSApplication.didResignActiveNotification, NSApp as AnyObject)
        ] {
            observers.append(center.addObserver(forName: notification, object: sender, queue: .main) { [weak self] _ in self?.endRecording() })
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if event.window !== self.window || !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    self.endRecording()
                }
                return event
            }
            return self.capture(event) ? nil : event
        }
        let expiration = DispatchWorkItem { [weak self, weak capture] in
            guard let self, let capture, self.session === capture else { return }
            self.endRecording()
            self.onHint?("录入已超时，可重新录入或手动组合。")
        }
        timeout = expiration
        DispatchQueue.main.asyncAfter(deadline: .now() + ShortcutCaptureSession.duration, execute: expiration)
        updateTitle()
        onHint?(priorityActive ? "按下并松开组合键。系统优先处理的按键可手动输入。" :
            "优先录入未获授权或不可用。其他应用的全局热键可能执行，请用右侧手动输入。")
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        capture(event) || super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        if !capture(event) { super.keyDown(with: event) }
    }
    override func keyUp(with event: NSEvent) {
        if !capture(event) { super.keyUp(with: event) }
    }

    fileprivate func handleRegistered(_ chord: ShortcutChord, isDown: Bool, timestamp: TimeInterval) -> Bool {
        guard let session, eligible() else { return false }
        let decision = session.route(chord, isDown: isDown, inputTime: timestamp)
        apply(decision, from: session)
        return decision.consumes
    }

    private func eligible() -> Bool {
        guard hasFocus, !IsSecureEventInputEnabled() else { endRecording(); return false }
        return true
    }

    private func capture(_ event: NSEvent) -> Bool {
        guard let session, event.type == .keyDown || event.type == .keyUp, eligible() else { return false }
        let chord = ShortcutChord(keyCode: event.keyCode, modifiers: event.modifierFlags)
        let down = event.type == .keyDown
        let decision = session.route(chord, isDown: down, repeating: down && event.isARepeat, inputTime: event.timestamp)
        apply(decision, from: session)
        return decision.consumes
    }

    private func apply(_ decision: ShortcutCaptureSession.Result, from capture: ShortcutCaptureSession) {
        guard session === capture else { return }
        if case .priorityUnavailable(let message) = decision {
            guard hasFocus, !IsSecureEventInputEnabled() else { endRecording(); return }
            releasePriority()
            updateTitle()
            onHint?(message)
            return
        }
        guard decision.ended else { return }
        if case .recorded(let chord) = decision, hasFocus && !IsSecureEventInputEnabled() {
            value = chord
            onRecord?(chord)
        }
        endRecording()
        if case .interrupted(let message) = decision { onHint?(message) }
    }

    private func releasePriority() {
        if let symbolicMode { PopSymbolicHotKeyMode(symbolicMode) }
        symbolicMode = nil
        tap?.stop()
        tap = nil
        priorityActive = false
    }

    func endRecording() {
        if activationTask != nil {
            clearActivationWait()
            updateTitle()
            onHint?(nil)
            onRecordingChange?(false)
        }
        guard let session else { return }
        session.stop()
        self.session = nil
        releasePriority()
        if Self.activeRecorder === self { Self.activeRecorder = nil }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        timeout?.cancel()
        timeout = nil
        updateTitle()
        onHint?(nil)
        onRecordingChange?(false)
    }

    func updateTitle() {
        let label: String
        if activationTask != nil { label = "正在激活…" }
        else if session != nil { label = priorityActive ? "优先录入中…" : "本地录入中…" }
        else { label = value?.displayName ?? "录入组合键" }
        if title != label { title = label }
        bezelColor = session == nil ? nil : .controlAccentColor
        setAccessibilityValue(label)
        toolTip = session == nil ? "点击后按下并松开快捷键" : "按 Esc 取消，12 秒后自动结束"
    }
}

private struct ShortcutDestinationKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var highlightedShortcut: String? {
        get { self[ShortcutDestinationKey.self] }
        set { self[ShortcutDestinationKey.self] = newValue }
    }
}

private struct ShortcutDestination: ViewModifier {
    @Environment(\.highlightedShortcut) private var highlighted
    let key: String
    func body(content: Content) -> some View {
        content.background {
            if highlighted == key {
                RoundedRectangle(cornerRadius: 8).fill(.tint.opacity(0.10))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.tint, lineWidth: 1.5) }
                    .allowsHitTesting(false)
            }
        }.id(key)
    }
}

extension View {
    func shortcutDestination(_ key: String) -> some View {
        modifier(ShortcutDestination(key: key))
    }
}
