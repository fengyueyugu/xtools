import AppKit
import CoreGraphics
import Darwin
import Foundation

/// Controls physical built-in display blackout (backlight = 0%) so remote desktop
/// tools (ToDesk / OPPO Connect / VNC) keep rendering normally while the physical
/// MacBook screen stays completely dark until awakened by the local physical keyboard.
@MainActor
final class DisplayBlackoutController: ObservableObject {
    typealias GetBrightnessFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias SetBrightnessFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    @Published private(set) var isBlackedOut = false
    @Published private(set) var isSupported = false
    @Published private(set) var hasExternalDisplay = false
    @Published private(set) var lastNotice: String?

    var wakeMode: PowerWakeMode = .tripleEscape
    var onRestoredByLocalKey: (() -> Void)?
    var onFailure: ((String) -> Void)?
    var needsRestore: Bool { !savedBrightness.isEmpty }
    private var session = 0

    private var dlHandle: UnsafeMutableRawPointer?
    private var getBrightness: ((CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32)?
    private var setBrightness: ((CGDirectDisplayID, Float) -> Int32)?
    private var displayIDs: (() -> [CGDirectDisplayID])?
    private var startMonitor: (() -> Bool)?
    private var savedBrightness: [CGDirectDisplayID: Float] = [:]
    private var keepDarkTimer: Timer?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var recentEscapeTimes: [TimeInterval] = []

    init() {
        loadDisplayServices()
        refreshDisplayTopology()
    }

    init(displays: @escaping () -> [CGDirectDisplayID],
         read: @escaping (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32,
         write: @escaping (CGDirectDisplayID, Float) -> Int32,
         monitor: @escaping () -> Bool) {
        displayIDs = displays
        getBrightness = read
        setBrightness = write
        startMonitor = monitor
        isSupported = true
    }

    private func loadDisplayServices() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let handle = dlopen(path, RTLD_LAZY) else {
            isSupported = false
            return
        }
        dlHandle = handle
        if let getSym = dlsym(handle, "DisplayServicesGetBrightness"),
           let setSym = dlsym(handle, "DisplayServicesSetBrightness") {
            getBrightness = unsafeBitCast(getSym, to: GetBrightnessFn.self)
            setBrightness = unsafeBitCast(setSym, to: SetBrightnessFn.self)
            isSupported = true
        } else {
            isSupported = false
        }
    }

    func refreshDisplayTopology() {
        var displayCount: UInt32 = 0
        var active = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &active, &displayCount) == .success else {
            hasExternalDisplay = false
            return
        }
        let ids = Array(active.prefix(Int(displayCount)))
        hasExternalDisplay = ids.contains { CGDisplayIsBuiltin($0) == 0 }
    }

    private func builtinDisplayIDs() -> [CGDirectDisplayID] {
        if let displayIDs { return displayIDs() }
        var displayCount: UInt32 = 0
        var active = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &active, &displayCount) == .success else { return [] }
        return active.prefix(Int(displayCount)).filter { CGDisplayIsBuiltin($0) != 0 }
    }

    @discardableResult
    func activate() -> Bool {
        refreshDisplayTopology()
        guard isSupported, let getBrightness, let setBrightness else {
            lastNotice = "当前设备不支持内建屏物理背光归零。"
            return false
        }
        let builtins = builtinDisplayIDs()
        guard !builtins.isEmpty else {
            lastNotice = "未检测到内建笔记本屏幕，无法执行物理背光黑屏。"
            return false
        }

        if isBlackedOut { return true }
        guard !needsRestore else {
            lastNotice = "上次的屏幕亮度尚未恢复，请先重试恢复亮屏。"
            return false
        }
        var original: [CGDirectDisplayID: Float] = [:]
        for id in builtins {
            var current: Float = 0
            guard getBrightness(id, &current) == 0, current.isFinite, current > 0, current <= 1 else {
                lastNotice = "无法确认内建屏原亮度，未启用黑屏。"
                return false
            }
            original[id] = current
        }
        guard installLocalKeyMonitor() else {
            lastNotice = "键盘唤醒监听不可用，未启用黑屏。请检查输入监控和辅助功能权限。"
            return false
        }
        savedBrightness = original
        for id in builtins {
            var readback: Float = 1
            guard setBrightness(id, 0) == 0, getBrightness(id, &readback) == 0, abs(readback) <= 0.005 else {
                if restore() { lastNotice = "无法确认背光已关闭，已取消黑屏。" }
                return false
            }
        }

        isBlackedOut = true
        recentEscapeTimes.removeAll()
        lastNotice = hasExternalDisplay
            ? "内建屏已进入物理黑屏（外接显示器请手动关屏）。"
            : "内建屏已进入物理黑屏，远程连接可正常操作。"

        keepDarkTimer?.invalidate()
        keepDarkTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.enforceZeroBrightness() }
        }
        return true
    }

    @discardableResult
    func restore(triggeredByLocalKey: Bool = false) -> Bool {
        session &+= 1
        keepDarkTimer?.invalidate()
        keepDarkTimer = nil
        removeLocalKeyMonitor()
        recentEscapeTimes.removeAll()

        let wasBlackedOut = isBlackedOut
        isBlackedOut = false
        if let setBrightness, let getBrightness {
            for (id, level) in savedBrightness {
                var current: Float = 0
                if setBrightness(id, level) == 0, getBrightness(id, &current) == 0,
                   current > 0, abs(current - level) < 0.02 {
                    savedBrightness.removeValue(forKey: id)
                }
            }
        }
        guard !needsRestore else {
            let message = "未能恢复内建屏原亮度，请用亮度键调亮，或点击「恢复亮屏」重试。"
            lastNotice = message
            onFailure?(message)
            return false
        }
        if triggeredByLocalKey && wasBlackedOut {
            lastNotice = "检测到本地按键，内建屏已恢复亮屏。"
            onRestoredByLocalKey?()
        }
        return true
    }

    private func stopOnFailure() {
        guard isBlackedOut, restore() else { return }
        let message = "无法继续维持黑屏或键盘唤醒监听，已恢复原亮度。"
        lastNotice = message
        onFailure?(message)
    }

    private func enforceZeroBrightness() {
        guard isBlackedOut, let getBrightness, let setBrightness else { return }
        if let eventTap, !CGEvent.tapIsEnabled(tap: eventTap) { stopOnFailure(); return }
        for id in builtinDisplayIDs() {
            var current: Float = 0
            guard savedBrightness[id] != nil, getBrightness(id, &current) == 0 else { stopOnFailure(); return }
            if current > 0.005 {
                guard setBrightness(id, 0) == 0, getBrightness(id, &current) == 0, abs(current) <= 0.005
                    else { stopOnFailure(); return }
            }
        }
    }

    /// Evaluates whether a keyboard event is from the local physical keyboard and matches the wake rule.
    func handleKeyEvent(keyCode: Int64, sourcePID: Int64, timestamp: TimeInterval) -> Bool {
        guard isBlackedOut else { return false }
        // Remote desktop tools (ToDesk / OPPO Connect / VNC) typically inject events with a non-zero source PID.
        guard sourcePID == 0 else { return false }

        switch wakeMode {
        case .anyLocalKey:
            restore(triggeredByLocalKey: true)
            return true
        case .tripleEscape:
            guard keyCode == 53 else { recentEscapeTimes.removeAll(); return false }
            recentEscapeTimes.append(timestamp)
            recentEscapeTimes = recentEscapeTimes.filter { timestamp - $0 <= 1.5 }
            if recentEscapeTimes.count >= 3 {
                restore(triggeredByLocalKey: true)
                return true
            }
            return false
        }
    }

    private func installLocalKeyMonitor() -> Bool {
        if let startMonitor { return startMonitor() }
        removeLocalKeyMonitor()
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<DisplayBlackoutController>.fromOpaque(userInfo).takeUnretainedValue()
                // The tap runs on the main run loop. Capture its session before deferring teardown.
                let ticket = MainActor.assumeIsolated { controller.session }
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    Task { @MainActor in
                        if controller.session == ticket { controller.stopOnFailure() }
                    }
                    return Unmanaged.passUnretained(event)
                }
                guard type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else {
                    return Unmanaged.passUnretained(event)
                }
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
                let now = ProcessInfo.processInfo.systemUptime
                Task { @MainActor in
                    guard controller.session == ticket else { return }
                    _ = controller.handleKeyEvent(keyCode: keyCode, sourcePID: sourcePID, timestamp: now)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return false }
        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else { removeLocalKeyMonitor(); return false }
        return true
    }

    private func removeLocalKeyMonitor() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        runLoopSource = nil
        eventTap = nil
    }

    deinit {
        if let dlHandle {
            dlclose(dlHandle)
        }
    }
}
