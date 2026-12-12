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

    private var dlHandle: UnsafeMutableRawPointer?
    private var getBrightness: GetBrightnessFn?
    private var setBrightness: SetBrightnessFn?
    private var savedBrightness: [CGDirectDisplayID: Float] = [:]
    private var keepDarkTimer: Timer?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var recentEscapeTimes: [TimeInterval] = []

    init() {
        loadDisplayServices()
        refreshDisplayTopology()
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

        if !isBlackedOut {
            savedBrightness.removeAll()
            for id in builtins {
                var current: Float = 0.5
                if getBrightness(id, &current) == 0 {
                    savedBrightness[id] = max(0.15, current)
                } else {
                    savedBrightness[id] = 0.5
                }
            }
        }

        for id in builtins {
            _ = setBrightness(id, 0.0)
        }

        isBlackedOut = true
        recentEscapeTimes.removeAll()
        lastNotice = hasExternalDisplay
            ? "内建屏已进入物理黑屏（外接显示器请手动关屏）。"
            : "内建屏已进入物理黑屏，远程连接可正常操作。"

        installLocalKeyMonitor()
        keepDarkTimer?.invalidate()
        keepDarkTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.enforceZeroBrightness() }
        }
        return true
    }

    func restore(triggeredByLocalKey: Bool = false) {
        keepDarkTimer?.invalidate()
        keepDarkTimer = nil
        removeLocalKeyMonitor()
        recentEscapeTimes.removeAll()

        if let setBrightness {
            for (id, level) in savedBrightness {
                _ = setBrightness(id, level)
            }
        }
        savedBrightness.removeAll()
        let wasBlackedOut = isBlackedOut
        isBlackedOut = false

        if triggeredByLocalKey && wasBlackedOut {
            lastNotice = "检测到本地物理键盘唤醒，内建屏已恢复亮屏。"
            onRestoredByLocalKey?()
        }
    }

    private func enforceZeroBrightness() {
        guard isBlackedOut, let getBrightness, let setBrightness else { return }
        for id in builtinDisplayIDs() {
            var current: Float = 0
            if getBrightness(id, &current) == 0, current > 0.005 {
                _ = setBrightness(id, 0.0)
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
            guard keyCode == 53 else { return false }
            recentEscapeTimes.append(timestamp)
            recentEscapeTimes = recentEscapeTimes.filter { timestamp - $0 <= 1.5 }
            if recentEscapeTimes.count >= 3 {
                restore(triggeredByLocalKey: true)
                return true
            }
            return false
        }
    }

    private func installLocalKeyMonitor() {
        removeLocalKeyMonitor()
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard type == .keyDown, let userInfo else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<DisplayBlackoutController>.fromOpaque(userInfo).takeUnretainedValue()
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                let sourcePID = event.getIntegerValueField(.eventSourceUnixProcessID)
                let now = ProcessInfo.processInfo.systemUptime
                Task { @MainActor in
                    _ = controller.handleKeyEvent(keyCode: keyCode, sourcePID: sourcePID, timestamp: now)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            lastNotice = "未获辅助功能权限，本地键盘监听受限；可通过菜单或亮度键恢复。"
            return
        }
        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func removeLocalKeyMonitor() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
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
