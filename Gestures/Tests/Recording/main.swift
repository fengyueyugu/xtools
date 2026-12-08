import AppKit
import Carbon

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        FileHandle.standardError.write(Data(("FAIL: " + message + "\n").utf8))
        exit(1)
    }
}

_ = NSApplication.shared

let ctrlCmdA = ShortcutChord(keyCode: 0, modifiers: [.control,.command])
let other = ShortcutChord(keyCode: 11, modifiers: .command)
let bareA = ShortcutChord(keyCode: 0, modifiers: [])
let modifierKey = ShortcutChord(keyCode: 55, modifiers: .command)
let session = ShortcutCaptureSession(now: 10)
expect(session.route(ctrlCmdA, isDown: true, repeating: true, now: 10.1) == .pass, "pre-existing key repeats pass")
expect(session.route(modifierKey, isDown: true, now: 10.2) == .pass, "modifier presses pass")
expect(session.route(ctrlCmdA, isDown: true, now: 10.3) == .consume, "control-command-A press")
expect(session.route(ctrlCmdA, isDown: true, repeating: true, now: 10.4) == .consume, "held key repeat")
expect(session.route(other, isDown: true, now: 10.5) == .pass, "unrelated press passes")
expect(session.route(other, isDown: false, now: 10.6) == .pass, "unrelated up passes")
expect(session.route(bareA, isDown: false, now: 10.7) == .recorded(ctrlCmdA), "record modifiers from press even if modifiers lifted first")
expect(session.route(bareA, isDown: false, now: 10.8) == .pass, "extra release passes")
let escaped = ShortcutCaptureSession(now: 0)
let escape = ShortcutChord(keyCode: 53, modifiers: [])
expect(escaped.route(escape, isDown: true, now: 1).consumes, "escape down paired")
expect(escaped.route(escape, isDown: false, now: 2) == .cancelled, "escape up cancels")
for reason in ["失焦", "安全输入", "系统停用"] {
    let capture = ShortcutCaptureSession(now: 0)
    expect(capture.route(ctrlCmdA, isDown: true, now: 1) == .consume, "capture before interruption")
    expect(capture.interrupt(reason) == .interrupted(reason), "interruption")
    expect(capture.route(ctrlCmdA, isDown: false, now: 2) == .pass, "interruption fails open")
}
let expired = ShortcutCaptureSession(now: 0)
expect(!expired.route(ctrlCmdA, isDown: true, now: 15).consumes, "expired capture passes press")
expect(!expired.route(ctrlCmdA, isDown: false, now: 16).consumes, "expired capture passes release")

for input in ["Ctrl+Cmd+A", "Control + Command + a", "⌃⌘A"] {
    expect(ShortcutChord.parse(input) == ctrlCmdA, "text entry " + input)
}
expect(ShortcutChord.parse("command+tab")?.keyCode == 48, "manual reserved chord")
expect(ShortcutChord.parse("Unknown+Shift+A") == nil, "reject unknown modifiers")
expect(ShortcutChord.parse("ctrl+ctrl+A") == nil, "reject duplicate modifiers")

// Register an actual, otherwise unused screenshot hotkey in this isolated process.
// Deliver Carbon events directly to its application target. No global key events,
// screen capture API, user preferences, or desktop window are involved.
private func deliver(_ kind: Int) {
    var event: EventRef?
    expect(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind), GetCurrentEventTime(), 0, &event) == noErr, "create Carbon event")
    guard let event else { exit(2) }
    defer { ReleaseEvent(event) }
    var id = EventHotKeyID(signature: 0x58545343, id: 1)
    expect(SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                             MemoryLayout<EventHotKeyID>.size, &id) == noErr, "attach registered hotkey ID")
    expect(SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr, "route Carbon event to real handler")
}
var foregroundCapture: ShortcutCaptureSession? = ShortcutCaptureSession()
var captured: [ShortcutChord] = []
var screenshots = 0
let hook = CaptureHotKey { chord, down, timestamp in
    guard let foregroundCapture else { return false }
    let result = foregroundCapture.route(chord, isDown: down, inputTime: timestamp)
    if case .recorded(let value) = result { captured.append(value) }
    return result.consumes
}
hook.pressed = { screenshots += 1 }
let candidates = [UInt16(80), 79, 106, 113, 107].map { ShortcutChord(keyCode: $0, modifiers: [.control,.command,.option,.shift]) }
guard let registered = candidates.first(where: { (try? hook.replace(with: $0)) != nil }) else {
    fatalError("Test process could not register any isolated high-function-key shortcut")
}
deliver(kEventHotKeyPressed); deliver(kEventHotKeyReleased)
expect(screenshots == 0 && captured == [registered], "registered screenshot hotkey must be recorded without firing screenshot")
foregroundCapture = nil
deliver(kEventHotKeyPressed); deliver(kEventHotKeyReleased)
expect(screenshots == 1, "normal screenshot handler must resume after recording")
// Feed real Quartz event objects through the tap's real decision function.
// Only pass-through events reach the registered Carbon handler. This models
// an independent shortcut owner which never cooperates with the recorder.
let tapSession = ShortcutCaptureSession()
let pair = registered.makeKeyEvents()!
let eventOwner = ProcessInfo.processInfo.processIdentifier
for (event, kind) in [(pair.down, kEventHotKeyPressed), (pair.up, kEventHotKeyReleased)] {
    event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(eventOwner))
    let result = tapSession.routeQuartz(event.type, event: event, ownerPID: eventOwner) { true }
    if !result.consumes { deliver(kind) }
    if kind == kEventHotKeyReleased { expect(result == .recorded(registered), "Quartz resolved reserved combination on release") }
}
expect(screenshots == 1, "earlier Quartz filter prevented a registered lower-priority screenshot action")
let exactPair = ctrlCmdA.makeKeyEvents()!
let exactSession = ShortcutCaptureSession()
expect(exactSession.routeQuartz(.keyDown, event: exactPair.down, ownerPID: eventOwner) { true } == .consume, "Quartz converts ⌃⌘A flags")
expect(exactSession.routeQuartz(.keyUp, event: exactPair.up, ownerPID: eventOwner) { true } == .recorded(ctrlCmdA), "Quartz records ⌃⌘A")
let privacy = ShortcutCaptureSession()
expect(!privacy.routeQuartz(.keyDown, event: pair.down, ownerPID: eventOwner) { false }.consumes, "background/secure scope passes a held key")
expect(!privacy.routeQuartz(.keyUp, event: pair.up, ownerPID: eventOwner) { true }.consumes, "privacy boundary cancels session")
let otherTarget = ShortcutCaptureSession()
pair.down.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(eventOwner)+1)
expect(!otherTarget.routeQuartz(.keyDown, event: pair.down, ownerPID: eventOwner) { true }.consumes, "specifically targeted background event passes")
// A true OS disable releases the Quartz filter, including a partially captured chord.
// The user can continue in the same local recorder without accepting an unmatched key-up.
for reason in [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput] {
    let disable = ShortcutCaptureSession()
    expect(disable.route(ctrlCmdA, isDown: true) == .consume, "button armed before tap loss")
    let loss = disable.routeQuartz(reason, event: pair.down, ownerPID: eventOwner) { fatalError("no key read on disable") }
    expect(!loss.ended && !loss.consumes, "system disable must end only the priority filter")
    expect(disable.route(bareA, isDown: false) == .pass, "forget pending press when filter is dropped")
    expect(disable.route(other, isDown: true) == .consume, "AppKit fallback accepts a fresh press")
    expect(disable.route(other, isDown: false) == .recorded(other), "AppKit fallback completes normally")
}
let flagSession = ShortcutCaptureSession()
expect(flagSession.routeQuartz(.flagsChanged, event: pair.down, ownerPID: eventOwner) { fatalError() } == .pass, "modifier events never intercepted")
if !AXIsProcessTrusted() {
    let noPermission = ShortcutCaptureTap(session: ShortcutCaptureSession()) { _ in }
    expect(!noPermission.start(), "missing AX permission fails without installing an active tap")
}
try hook.replace(with: nil)
print("Short-lived recorder, ⌃⌘A press/repeat/release, typed input and registered Carbon screenshot routing passed")


// A late press/release from the previous S query must not resolve a fresh A query.
let ctrlCmdS = ShortcutChord(keyCode: 1, modifiers: [.control, .command])
let firstQuery = ShortcutCaptureSession(now: 10)
expect(firstQuery.route(ctrlCmdS, isDown: true, inputTime: 10.1, now: 10.1) == .consume, "first shortcut S")
expect(firstQuery.route(ctrlCmdS, isDown: false, inputTime: 10.2, now: 10.2) == .recorded(ctrlCmdS), "commit S")
let secondQuery = ShortcutCaptureSession(now: 11)
for down in [true, false] {
    expect(secondQuery.route(ctrlCmdS, isDown: down, inputTime: 10.3, now: 11.01) == .pass, "discard queued previous S")
}
expect(secondQuery.route(ctrlCmdA, isDown: true, inputTime: 11.1, now: 11.1) == .consume, "second shortcut A")
expect(secondQuery.route(ctrlCmdA, isDown: false, inputTime: 11.2, now: 11.2) == .recorded(ctrlCmdA), "commit A only")
print("Sequential Ctrl+Cmd+S then Ctrl+Cmd+A with delayed prior events passed")


// An enabled port may filter events only after the foreground caller accepts its
// worker's verified readiness. Expired/cancelled handoffs cannot revive the tap.
let started = ShortcutTapStartup()
expect(started.isPreparing && !started.isActive, "tap starts fail-open")
expect(started.publishReady() && !started.isActive, "worker readiness alone does not capture")
expect(started.accept(until: .now() + .milliseconds(10)) && started.isActive, "acknowledged readiness enables capture")
expect(started.close() && !started.isActive, "stop immediately disarms filtering")
let late = ShortcutTapStartup()
expect(!late.accept(until: .now()) && !late.publishReady() && !late.isActive, "late worker cannot steal a local fallback key")
let failed = ShortcutTapStartup()
failed.close()
expect(!failed.accept(until: .now()) && !failed.publishReady(), "failed worker unblocks the caller")
let abandoned = ShortcutTapStartup()
expect(abandoned.publishReady(), "worker was ready")
abandoned.close()
expect(!abandoned.accept(until: .now()) && !abandoned.isActive, "cancel between publication and acceptance")
print("Bounded tap readiness handoff, startup fallback and late worker isolation passed")
