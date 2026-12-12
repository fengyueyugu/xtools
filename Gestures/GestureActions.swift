import AppKit
import ApplicationServices
import Carbon.HIToolbox

// The recognizer sends two singles when a second tap is too far away.
// Each delayed single keeps its own ticket. Only the latest is eligible
// to be consumed by a matching double. Access is serialized by the caller.
struct PendingGestureTaps<Key: Hashable, Value> {
    final class Ticket {
        let value: Value
        var consumed = false
        init(_ value: Value) { self.value = value }
    }
    private var latest: [Key: Ticket] = [:]
    mutating func arm(_ value: Value, for key: Key) -> Ticket {
        let ticket = Ticket(value)
        latest[key] = ticket
        return ticket
    }
    mutating func single(_ ticket: Ticket, for key: Key) -> Value? {
        guard !ticket.consumed else { return nil }
        if latest[key] === ticket { latest[key] = nil }
        ticket.consumed = true
        return ticket.value
    }
    mutating func double(for key: Key) -> Value? {
        guard let ticket = latest.removeValue(forKey: key) else { return nil }
        ticket.consumed = true
        return ticket.value
    }
    mutating func removeAll() { latest.removeAll() }
}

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
    private struct PairKey: Hashable {
        let device: Int
        let gesture: TrackpadGesture
    }
    private var armed = PendingGestureTaps<PairKey, Target>()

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

    static func resolve(_ gesture: TrackpadGesture, bundle: String, store: GestureBindingStore)
        -> (pair: TrackpadGesture?, trigger: TrackpadGesture) {
        // An explicit exclusion is still a double-tap rule. Falling back
        // to two singles would execute the action the user tried to suppress.
        func hasRule(_ kind: TrackpadGesture) -> Bool {
            store.rule(for: kind, bundle: bundle) != nil
        }
        // The helper knows all configured patterns but only the host knows the
        // active app's scope. Never delay a single when its double isn't bound.
        let pair = gesture.doubleTap.flatMap { hasRule($0) ? $0 : nil }
        let trigger: TrackpadGesture
        if gesture == .firstFourTap { trigger = .fourDoubleTap }
        else if let single = gesture.singleTap, !hasRule(gesture) { trigger = single }
        else { trigger = gesture }
        return (pair, trigger)
    }

    func submit(_ gesture: TrackpadGesture, device: Int, timestamp: Double, interval: Double) {
        guard gesture != .none else { return }
        guard !IsSecureEventInputEnabled() else { invalidate(); return }
        let front = NSWorkspace.shared.frontmostApplication
        let bundle = front?.bundleIdentifier ?? ""
        let destination = front?.localizedName ?? bundle
        let store = GestureBindingStore.shared
        let (pair, trigger) = Self.resolve(gesture, bundle: bundle, store: store)
        let first = gesture == .firstFourTap || pair != nil
        let binding = store.rule(for: trigger, bundle: bundle)
        guard pair != nil || binding != nil else { return }
        guard AXIsProcessTrusted() else { invalidate(); report("需要辅助功能授权"); return }
        guard let front, front.processIdentifier != getpid() else { invalidate(); return }
        let pid = front.processIdentifier
        let key = PairKey(device: device, gesture: pair ?? trigger)
        guard let token = reserve() else { report("动作队列繁忙，本次已取消"); return }
        queue.async { [self] in
            defer { self.lock.withLock { self.outstanding -= 1 } }
            if let issue = self.currentIssue(pid: pid, stamp: timestamp, token: token) {
                self.report(issue)
                return
            }
            if first {
                let target = Target(pid: pid, window: Self.focusedWindow(pid), time: timestamp)
                let ticket = self.lock.withLock {
                    self.generation == token ? self.armed.arm(target, for: key) : nil
                }
                guard let ticket, pair != nil, let binding, binding.action != .ignore else { return }
                let delay = max(0, timestamp + interval - ProcessInfo.processInfo.systemUptime) + 0.025
                self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self else { return }
                    let pending = self.lock.withLock { () -> Target? in
                        guard self.generation == token else { return nil }
                        return self.armed.single(ticket, for: key)
                    }
                    guard let pending, self.sameWindow(pending, pid: pid) else { return }
                    self.perform(binding, bundle: bundle, destination: destination, pid: pid,
                                 stamp: timestamp + interval, token: token)
                }
                return
            }
            guard let binding else { return }
            if trigger == .fourDoubleTap || trigger.singleTap != nil {
                let target = self.lock.withLock { self.armed.double(for: key) }
                guard let target, timestamp >= target.time, timestamp - target.time <= interval + 0.40,
                      self.sameWindow(target, pid: pid) else { return }
            }
            self.perform(binding, bundle: bundle, destination: destination, pid: pid, stamp: timestamp, token: token)
        }
    }

    private func sameWindow(_ target: Target, pid: pid_t) -> Bool {
        guard target.pid == pid else { return false }
        switch (target.window, Self.focusedWindow(pid)) {
        case let (.success(a), .success(b)) where CFEqual(a, b): return true
        case (.failure(let error), _), (_, .failure(let error)): report(Self.windowIssue(error))
        default: report("两次轻点之间窗口已变化，本次已取消")
        }
        return false
    }

    private func perform(_ binding: GestureBinding, bundle: String, destination: String,
                         pid: pid_t, stamp: Double, token: Int) {
        if let issue = currentIssue(pid: pid, stamp: stamp, token: token) { report(issue); return }
        if binding.action == .ignore { report("\(destination) · 已忽略\(binding.trigger.label)"); return }
        if case .toolCommand(let command) = binding.action {
            DispatchQueue.main.async {
                if let issue = self.currentIssue(pid: pid, stamp: stamp, token: token) { self.report(issue); return }
                self.onToolCommand?(command, "\(destination) · \(binding.scope.label)规则 · 触发 \(command.label)")
            }
            return
        }
        guard let shortcut = binding.action.shortcut(for: bundle) else { return }
        guard CGPreflightPostEventAccess() else { report("系统未授权发送快捷键"); return }
        guard let events = shortcut.makeKeyEvents() else { report("创建快捷键事件失败"); return }
        if let issue = currentIssue(pid: pid, stamp: stamp, token: token) { report(issue); return }
        events.down.postToPid(pid)
        events.up.postToPid(pid)
        let scopeLabel = binding.scope.label
        DispatchQueue.main.async { [weak self] in
            self?.onOutcome?("\(destination) · \(scopeLabel)规则 · 已发送 \(shortcut.displayName)")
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
        guard !IsSecureEventInputEnabled() else { invalidate(); return "安全输入期间已暂停手势动作" }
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
