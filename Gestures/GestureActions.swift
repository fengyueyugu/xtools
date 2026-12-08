import AppKit
import ApplicationServices

enum TrackpadGesture: Int {
    case none, leftTap, rightTap, fourDoubleTap, firstFourTap

    var label: String {
        switch self {
        case .none: return "等待手势"
        case .leftTap: return "双指 · 左侧轻点"
        case .rightTap: return "双指 · 右侧轻点"
        case .fourDoubleTap: return "四指轻点双击"
        case .firstFourTap: return "四指轻点 · 第一下"
        }
    }

    var action: String {
        switch self {
        case .none: return ""
        case .leftTap: return "上一个浏览器标签页"
        case .rightTap: return "下一个浏览器标签页"
        case .fourDoubleTap: return "关闭前台窗口"
        case .firstFourTap: return "快速再轻点一次"
        }
    }
}

// The controller owns onOutcome on the main thread. AX work stays on a bounded serial queue.
final class GestureActions {
    var onOutcome: ((String) -> Void)?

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

    private static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "org.chromium.Chromium", "com.microsoft.edgemac", "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition", "com.brave.Browser", "com.vivaldi.Vivaldi",
        "company.thebrowser.Browser"
    ]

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
        guard AXIsProcessTrusted() else {
            invalidate()
            if gesture != .firstFourTap { report("需要辅助功能授权") }
            return
        }
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            invalidate()
            if gesture != .firstFourTap { report("前台没有可操作的目标") }
            return
        }
        let pid = front.processIdentifier
        let bundle = front.bundleIdentifier ?? ""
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

            switch gesture {
            case .fourDoubleTap:
                guard let target else { self.report("无法确认首击窗口，已取消关闭"); return }
                guard target.pid == pid else { self.report("前台窗口已变化，已取消关闭"); return }
                guard timestamp >= target.time, timestamp - target.time <= interval + 0.40 else {
                    self.report("两次轻点间隔已超时")
                    return
                }
                let window: AXUIElement
                switch target.window {
                case .success(let value): window = value
                case .failure(let error):
                    self.report(Self.windowIssue(error))
                    return
                }
                let button: AXUIElement
                switch Self.element(window, kAXCloseButtonAttribute as CFString) {
                case .success(let value): button = value
                case .failure(.apiDisabled): self.report("需要辅助功能授权"); return
                case .failure(.invalidUIElement): self.report("前台窗口已变化，已取消关闭"); return
                case .failure(.attributeUnsupported), .failure(.noValue), .failure(.notImplemented):
                    self.report("当前窗口没有关闭按钮")
                    return
                case .failure(let error):
                    self.report("读取关闭按钮失败（AX \(error.rawValue)）")
                    return
                }
                switch Self.focusedWindow(pid) {
                case .success(let focused) where CFEqual(window, focused): break
                case .success: self.report("前台窗口已变化，已取消关闭"); return
                case .failure(let error): self.report(Self.windowIssue(error)); return
                }
                if let issue = self.currentIssue(pid: pid, stamp: timestamp, token: token) {
                    self.report(issue)
                    return
                }
                let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
                switch result {
                case .success: self.report("已请求关闭前台窗口")
                case .apiDisabled: self.report("辅助功能拒绝关闭请求（AXPress \(result.rawValue)）")
                case .cannotComplete: self.report("关闭结果未获确认（AXPress \(result.rawValue)）")
                default: self.report("关闭请求失败（AXPress \(result.rawValue)）")
                }
            case .leftTap, .rightTap:
                guard Self.browsers.contains(bundle) else { self.report("当前应用不支持切换标签页"); return }
                guard CGPreflightPostEventAccess() else { self.report("系统未授权发送切换快捷键"); return }
                let next = gesture == .rightTap
                // Safari uses Control-Tab. The arrow shortcuts choose adjacent tabs in
                // Chromium and Firefox even if Firefox uses MRU ordering for Control-Tab.
                let safari = bundle.hasPrefix("com.apple.Safari")
                let key: CGKeyCode = safari ? 48 : (next ? 124 : 123)
                let flags: CGEventFlags = safari
                    ? (next ? .maskControl : [.maskControl, .maskShift])
                    : [.maskCommand, .maskAlternate]
                let source = CGEventSource(stateID: .privateState)
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else {
                    self.report("创建切换快捷键失败")
                    return
                }
                if let issue = self.currentIssue(pid: pid, stamp: timestamp, token: token) {
                    self.report(issue)
                    return
                }
                down.flags = flags
                up.flags = flags
                down.postToPid(pid)
                up.postToPid(pid)
                self.report(next ? "已请求切换到下一个标签页" : "已请求切换到上一个标签页")
            case .none, .firstFourTap: break
            }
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
        case .noValue, .attributeUnsupported: return "前台没有可关闭的窗口"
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
