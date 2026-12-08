import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// One physical non-modifier key, from its initial press through its release.
/// The Quartz callback and the in-process Carbon/AppKit handlers share this session.
final class ShortcutCaptureSession: @unchecked Sendable {
    enum Result: Equatable {
        case pass, consume, recorded(ShortcutChord), cancelled, interrupted(String)
        case priorityUnavailable(String)

        var consumes: Bool {
            switch self {
            case .consume, .recorded, .cancelled: true
            case .pass, .interrupted, .priorityUnavailable: false
            }
        }
        var ended: Bool {
            switch self {
            case .consume, .pass, .priorityUnavailable: false
            case .recorded, .cancelled, .interrupted: true
            }
        }
    }

    static let duration: TimeInterval = 12
    let began: TimeInterval
    let deadline: TimeInterval
    private let lock = NSLock()
    private var closed = false
    private var held: ShortcutChord?

    init(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        began = now
        deadline = now + Self.duration
    }

    func stop() { lock.withLock { closed = true; held = nil } }

    func interrupt(_ reason: String) -> Result {
        lock.withLock {
            guard !closed else { return .pass }
            held = nil
            closed = true
            return .interrupted(reason)
        }
    }

    func losePriority(_ reason: String) -> Result {
        lock.withLock {
            guard !closed else { return .pass }
            held = nil
            return .priorityUnavailable(reason)
        }
    }

    func routeQuartz(_ type: CGEventType, event: CGEvent, ownerPID: pid_t,
                     eligible: () -> Bool) -> Result {
        if type == .tapDisabledByTimeout {
            return losePriority("优先录入响应超时。可继续录入本地按键，或手动选择组合键。")
        }
        if type == .tapDisabledByUserInput {
            return losePriority("系统已停用优先录入。可继续录入本地按键，或手动选择组合键。")
        }
        guard type == .keyDown || type == .keyUp else { return .pass }
        // Check privacy and the actual foreground application before looking at key data.
        guard eligible() else { return interrupt("已离开录入窗口或进入安全输入。") }
        let target = event.getIntegerValueField(.eventTargetUnixProcessID)
        guard target <= 0 || target == Int64(ownerPID) else {
            return interrupt("按键目标已变化，录入已结束。")
        }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        guard let code = UInt16(exactly: key) else { return .pass }
        let chord = ShortcutChord(keyCode: code, modifiers: NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue)))
        return route(chord, isDown: type == .keyDown, repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                     inputTime: Double(event.timestamp) * 1e-9)
    }

    func route(_ chord: ShortcutChord, isDown: Bool, repeating: Bool = false,
               inputTime: TimeInterval? = nil, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Result {
        lock.withLock {
            guard !closed else { return .pass }
            if now >= deadline {
                closed = true
                held = nil
                return .interrupted("录入已超时，可重新录入或手动组合。")
            }
            // Queued input from the previous recording must never select its key in this one.
            // Event timestamps and the start measurement may differ by a fraction of a millisecond.
            if let inputTime, inputTime > 0, inputTime + 0.001 < began { return .pass }
            guard chord.isUsable else { return .pass }
            if isDown {
                if let held { return held.keyCode == chord.keyCode ? .consume : .pass }
                // A repeat for a key held before recording must continue to its original target.
                guard !repeating else { return .pass }
                held = chord
                return .consume
            }
            guard let original = held, original.keyCode == chord.keyCode else { return .pass }
            held = nil
            closed = true
            if original.keyCode == 53 && original.modifiers.isEmpty { return .cancelled }
            return .recorded(original)
        }
    }
}

/// One worker publishes readiness from its running loop. Only the caller may accept
/// the handoff. Until then Quartz events pass through, even if the port is enabled.
final class ShortcutTapStartup: @unchecked Sendable {
    private enum Stage { case preparing, prepared, active, closed }
    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private var stage = Stage.preparing

    var isPreparing: Bool { lock.withLock { stage == .preparing } }
    var isActive: Bool { lock.withLock { stage == .active } }

    func publishReady() -> Bool {
        lock.withLock {
            guard stage == .preparing else { return false }
            stage = .prepared
            ready.signal()
            return true
        }
    }

    func accept(until deadline: DispatchTime) -> Bool {
        let signalled = ready.wait(timeout: deadline) == .success
        return lock.withLock {
            guard signalled, stage == .prepared else { stage = .closed; return false }
            stage = .active
            return true
        }
    }

    @discardableResult func close() -> Bool {
        lock.withLock {
            let previous = stage
            stage = .closed
            if previous == .preparing { ready.signal() }
            return previous == .active
        }
    }
}

/// An active tap exists only for the visible recorder's fixed-duration session.
/// Its run loop is separate from the UI so a modal panel or slow layout cannot stall input.
final class ShortcutCaptureTap: @unchecked Sendable {
    private let session: ShortcutCaptureSession
    private let ownerPID = ProcessInfo.processInfo.processIdentifier
    private let finish: (ShortcutCaptureSession.Result) -> Void
    private let lock = NSLock()
    private var loop: CFRunLoop?
    private let startup = ShortcutTapStartup()

    init(session: ShortcutCaptureSession, finish: @escaping (ShortcutCaptureSession.Result) -> Void) {
        self.session = session
        self.finish = finish
    }

    func start() -> Bool {
        let timeout = DispatchTime.now() + .milliseconds(120)
        Thread.detachNewThread { [self] in installAndRun() }
        guard startup.accept(until: timeout) else { stop(); return false }
        return true
    }

    func stop() {
        startup.close()
        if let target = lock.withLock({ loop }) {
            CFRunLoopPerformBlock(target, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
            CFRunLoopWakeUp(target)
        }
    }

    private func installAndRun() {
        Thread.current.name = "XTools shortcut recorder"
        defer {
            // A failed/timed-out setup leaves the AppKit and Carbon fallback session intact.
            if startup.close() {
                let expired = ProcessInfo.processInfo.systemUptime >= session.deadline
                complete(expired ? session.interrupt("录入已超时，可重新录入或手动组合。") :
                    session.losePriority("优先录入已结束，可继续录入本地按键。"))
            }
        }
        guard startup.isPreparing, !IsSecureEventInputEnabled(), AXIsProcessTrusted() else { return }
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue) | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<ShortcutCaptureTap>.fromOpaque(info).takeUnretainedValue()
            return tap.receive(type, event) ? nil : Unmanaged.passUnretained(event)
        }
        for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
            guard startup.isPreparing else { return }
            if let port = CGEvent.tapCreate(tap: location, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) {
                run(port)
                return
            }
        }
    }

    // A freshly created Quartz tap is already enabled. Explicitly disabling it queues a
    // tapDisabledByUserInput event that can arrive after the readiness handoff.
    static func attachNewPort(_ port: CFMachPort, to worker: CFRunLoop) -> CFRunLoopSource? {
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return nil }
        CFRunLoopAddSource(worker, source, .defaultMode)
        return source
    }

    private func run(_ port: CFMachPort) {
        defer {
            CFMachPortInvalidate(port)
            lock.withLock { loop = nil }
        }
        let worker = CFRunLoopGetCurrent()!
        guard startup.isPreparing, let source = Self.attachNewPort(port, to: worker) else { return }
        defer { CFRunLoopRemoveSource(worker, source, .defaultMode) }
        lock.withLock { loop = worker }
        CFRunLoopPerformBlock(worker, CFRunLoopMode.defaultMode.rawValue) { [self] in
            guard startup.isPreparing, CFRunLoopContainsSource(CFRunLoopGetCurrent(), source, .defaultMode),
                  !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.processIdentifier == ownerPID else {
                CFRunLoopStop(CFRunLoopGetCurrent()); return
            }
            if !CGEvent.tapIsEnabled(tap: port) || !startup.publishReady() {
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
        }
        let remaining = max(0, session.deadline - ProcessInfo.processInfo.systemUptime)
        CFRunLoopRunInMode(.defaultMode, remaining, false)
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard startup.isActive else {
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { stop() }
            return false
        }
        let decision = session.routeQuartz(type, event: event, ownerPID: ownerPID) {
            !IsSecureEventInputEnabled() && NSWorkspace.shared.frontmostApplication?.processIdentifier == ownerPID
        }
        complete(decision)
        return decision.consumes
    }

    private func complete(_ decision: ShortcutCaptureSession.Result) {
        switch decision {
        case .priorityUnavailable: break
        default: guard decision.ended else { return }
        }
        stop()
        DispatchQueue.main.async { [finish] in finish(decision) }
    }
}
