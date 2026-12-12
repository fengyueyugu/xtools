import AppKit
import ApplicationServices

// The controller owns onOutcome on the main thread. AX work stays on a bounded serial queue.
final class GestureActions {
    var onOutcome: ((String) -> Void)?
    var onToolCommand: ((XToolsCommand, String) -> Void)?

    private let queue = DispatchQueue(label: "xtools.gestures.actions")
    private let lock = NSLock()
    private var generation = 0
    private var outstanding = 0
    private enum ElementResult {
        case success(AXUIElement)
        case failure(AXError)
    }
    private struct Target {
        let pid: pid_t
        let window: ElementResult
        let time: Double
    }
    private var armed: [Int: Target] = [:]

    func invalidate() {
        lock.withLock {
            generation &+= 1
            armed.removeAll()
        }
    }

    private func report(_ message: String) {
        if Thread.isMainThread { onOutcome?(message) }
        else { DispatchQueue.main.async { [weak self] in self?.onOutcome?(message) } }
    }

    func submit(_ gesture: TrackpadGesture, device: Int, timestamp: Double, interval: Double) {
        guard gesture != .none else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let bundle = front?.bundleIdentifier ?? ""
        let trigger = gesture == .firstFourTap ? TrackpadGesture.fourDoubleTap : gesture
        guard let binding = GestureBindingStore.shared.rule(for: trigger, bundle: bundle) else { return }
        let destination = front?.localizedName ?? bundle
        if binding.action == .ignore {
            if gesture != .firstFourTap { report("\(destination) · 命中应用排除，已忽略\(trigger.label)") }
            return
        }
        if case .toolCommand(let command) = binding.action {
            guard AXIsProcessTrusted() else {
                invalidate()
                if gesture != .firstFourTap { report("需要辅助功能授权") }
                return
            }
            guard let front,
                  front.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                invalidate()
                if gesture != .firstFourTap { report("前台没有可操作的目标") }
                return
            }
            let pid = front.processIdentifier
            guard let token = reserve() else { report("动作队列繁忙，本次已取消"); return }
            let scopeLabel = binding.scope.label
            queue.async {
                defer { self.lock.withLock { self.outstanding -= 1 } }
                if gesture == .firstFourTap {
                    self.lock.withLock {
                        if self.generation == token { self.armed[device] = nil }
                    }
                    guard self.currentIssue(pid: pid, stamp: timestamp, token: token) == nil else { return }
                    let target = Target(pid: pid, window: Self.focusedWindow(pid), time: timestamp)
                    self.lock.withLock {
                        if self.generation == token { self.armed[device] = target }
                    }
                    return
                }
                let target: Target? = self.lock.withLock {
                    guard self.generation == token, gesture == .fourDoubleTap else { return nil }
                    return self.armed.removeValue(forKey: device)
                }
                if let issue = self.currentIssue(pid: pid, stamp: timestamp, token: token) {
                    self.report(issue)
                    return
                }
                if gesture == .fourDoubleTap {
                    guard let target, target.pid == pid,
                          timestamp >= target.time, timestamp - target.time <= interval + 0.40 else {
                        self.report("双击目标或时间已变化，本次已取消")
                        return
                    }
                    switch (target.window, Self.focusedWindow(pid)) {
                    case let (.success(first), .success(current)) where CFEqual(first, current): break
                    case (.failure(let error), _), (_, .failure(let error)):
                        self.report(Self.windowIssue(error))
                        return
                    default:
                        self.report("两次轻点之间窗口已变化，本次已取消")
                        return
                    }
                }
                DispatchQueue.main.async {
                    if let issue = self.currentIssue(pid: pid, stamp: timestamp, token: token) {
                        self.report(issue)
                        return
                    }
                    self.onToolCommand?(command, "\(destination) · \(scopeLabel)规则 · 触发 \(command.label)")
                }
            }
            return
        }
        guard let shortcut = binding.action.shortcut(for: bundle) else { return }
        guard AXIsProcessTrusted() else {
            invalidate()
            if gesture != .firstFourTap { report("需要辅助功能授权") }
            return
        }
        guard let front,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            invalidate()
            if gesture != .firstFourTap { report("前台没有可操作的目标") }
            return
        }
        let receipt = "\(destination) · \(binding.scope.label)规则 · 已发送 \(shortcut.displayName)"
        let pid = front.processIdentifier
        guard let token = reserve() else { report("动作队列繁忙，本次已取消"); return }

        queue.async {
            defer { self.lock.withLock { self.outstanding -= 1 } }
            if gesture == .firstFourTap {
                self.lock.withLock {
                    if self.generation == token { self.armed[device] = nil }
                }
                guard self.currentIssue(pid: pid, stamp: timestamp, token: token) == nil else { return }
                let target = Target(pid: pid, window: Self.focusedWindow(pid), time: timestamp)
                self.lock.withLock {
                    if self.generation == token { self.armed[device] = target }
                }
                return
            }

            let target: Target? = self.lock.withLock {
                guard self.generation == token, gesture == .fourDoubleTap else { return nil }
                return self.armed.removeValue(forKey: device)
            }
            if let issue = self.currentIssue(pid: pid, stamp: timestamp, token: token) {
                self.report(issue)
                return
            }

            if gesture == .fourDoubleTap {
                guard let target, target.pid == pid,
                      timestamp >= target.time, timestamp - target.time <= interval + 0.40 else {
                    self.report("双击目标或时间已变化，本次已取消")
                    return
                }
                switch (target.window, Self.focusedWindow(pid)) {
                case let (.success(first), .success(current)) where CFEqual(first, current): break
                case (.failure(let error), _), (_, .failure(let error)):
                    self.report(Self.windowIssue(error))
                    return
                default:
                    self.report("两次轻点之间窗口已变化，本次已取消")
                    return
                }
            }
            guard CGPreflightPostEventAccess() else { self.report("系统未授权发送快捷键"); return }
            guard let events = shortcut.makeKeyEvents() else {
                self.report("创建快捷键事件失败")
                return
            }
            if let issue = self.currentIssue(pid: pid, stamp: timestamp, token: token) {
                self.report(issue)
                return
            }
            events.down.postToPid(pid)
            events.up.postToPid(pid)
            self.report(receipt)

        }
    }

    private func reserve() -> Int? {
        lock.withLock {
            guard outstanding < 4 else {
                // A dropped first/second strike must not pair with an older target.
                generation &+= 1
                armed.removeAll()
                return nil
            }
            outstanding += 1
            return generation
        }
    }

    private func currentIssue(pid: pid_t, stamp: Double, token: Int) -> String? {
        guard AXIsProcessTrusted() else { return "需要辅助功能授权" }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return "前台窗口已变化" }
        guard lock.withLock({ generation == token }) else { return "目标已变化，本次已取消" }
        let age = ProcessInfo.processInfo.systemUptime - stamp
        return age >= -0.02 && age < 0.45 ? nil : "手势动作已过期"
    }

    private static func windowIssue(_ error: AXError) -> String {
        switch error {
        case .apiDisabled: return "需要辅助功能授权"
        case .noValue, .attributeUnsupported: return "前台没有可验证的窗口"
        case .invalidUIElement: return "前台窗口已变化，已取消关闭"
        default: return "读取前台窗口失败（AX \(error.rawValue)）"
        }
    }

    private static func focusedWindow(_ pid: pid_t) -> ElementResult {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        return element(app, kAXFocusedWindowAttribute as CFString)
    }

    private static func element(_ parent: AXUIElement, _ attribute: CFString) -> ElementResult {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(parent, attribute, &value)
        guard result == .success else { return .failure(result) }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return .failure(.noValue) }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.12)
        return .success(element)
    }
}
