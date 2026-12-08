import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// For user-initiated selections in canvases that expose a window but no AXSelectedText.
/// The source application implements Copy; XTools never needs the conversation or web text.
struct NativeSelectionCopy {
    enum Outcome { case copied, sourceChanged, unavailable, noText }

    let pid: pid_t
    private let bundleID: String
    private let windowNumber: CGWindowID
    private let point: CGPoint
    private let source: Source
    private let copyMenu: AXUIElement?

    private struct Source {
        let window: AXUIElement?
        let focus: AXUIElement?
        let hit: AXUIElement?

        func matches(_ next: Self) -> Bool {
            func equal(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool {
                switch (a,b) {
                case (nil,nil): return true
                case let (a?,b?): return CFEqual(a,b)
                default: return false
                }
            }
            return equal(window,next.window) && equal(focus,next.focus) && equal(hit,next.hit)
        }
    }

    static func supports(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        switch bundleID {
        case "com.tencent.xinWeChat", "com.apple.Safari", "com.apple.SafariTechnologyPreview",
             "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium",
             "com.microsoft.edgemac", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
             "com.brave.Browser", "com.vivaldi.Vivaldi", "company.thebrowser.Browser": return true
        default: return false
        }
    }

    static func candidate(pid: pid_t, point: CGPoint) -> Self? {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == pid,
              let bundleID = front.bundleIdentifier, supports(bundleID: bundleID), allowed,
              let number = frontWindow(at: point, pid: pid) else { return nil }
        let reader = Reader(pid: pid, within: 0.55)
        guard let source = reader.source(at: point) else { return nil }
        let menu = Reader(pid: pid, within: 0.18).copyMenu()
        guard Self.allowed,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        return Self(pid: pid, bundleID: bundleID, windowNumber: number, point: point, source: source, copyMenu: menu)
    }

    private static var allowed: Bool { AXIsProcessTrusted() && !IsSecureEventInputEnabled() }

    /// Use only the owner, bounds and ID of regular onscreen windows. A background document
    /// partly exposed behind another document cannot receive the foreground Copy command.
    private static func frontWindow(at point: CGPoint, pid: pid_t) -> CGWindowID? {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        return frontWindow(at: point, pid: pid, rows: rows)
    }

    static func frontWindow(at point: CGPoint, pid: pid_t, rows: [[String: Any]]) -> CGWindowID? {
        var firstSourceWindow: CGWindowID?
        for row in rows where row[kCGWindowLayer as String] as? Int == 0 {
            guard let owner = row[kCGWindowOwnerPID as String] as? pid_t,
                  let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  !rect.isEmpty else { continue }
            if owner == pid, firstSourceWindow == nil { firstSourceWindow = id }
            if rect.contains(point) { return owner == pid && firstSourceWindow == id ? id : nil }
        }
        return nil
    }

    private func sameForeground() -> Bool {
        let front = NSWorkspace.shared.frontmostApplication
        return Self.allowed && front?.processIdentifier == pid && front?.bundleIdentifier == bundleID &&
               Self.frontWindow(at: point, pid: pid) == windowNumber
    }

    /// Call from the main thread in the click handler. The lease and pasteboard generation
    /// are checked again on the main thread immediately before issuing a native command.
    func perform(isCurrent: @escaping () -> Bool = { true }, completion: @escaping (Outcome) -> Void) {
        precondition(Thread.isMainThread)
        let generationAtClick = NSPasteboard.general.changeCount
        DispatchQueue.global(qos: .userInitiated).async {
            let result = self.performCopy(generation: generationAtClick, isCurrent: isCurrent)
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func performCopy(generation: Int, isCurrent: @escaping () -> Bool) -> Outcome {
        guard sameForeground() else { return .sourceChanged }
        let reader = Reader(pid: pid, within: 0.55)
        guard let current = reader.source(at: point), source.matches(current) else { return .sourceChanged }
        let board = NSPasteboard.general
        if let item = copyMenu, reader.attribute(item,kAXEnabledAttribute) as? Bool == false { return .noText }
        return Self.copyAndVerify(board: board, timeout: 0.85) {
            DispatchQueue.main.sync {
                guard isCurrent(), board.changeCount == generation, reader.withinBudget, sameForeground() else { return .sourceChanged }
                if let item = copyMenu {
                    switch AXUIElementPerformAction(item, kAXPressAction as CFString) {
                    case .success: return nil
                    case .actionUnsupported, .notImplemented, .invalidUIElement: break
                    default: return .unavailable
                    }
                }
                guard isCurrent(), board.changeCount == generation, sameForeground(), let stream = CGEventSource(stateID: .privateState),
                      let down = CGEvent(keyboardEventSource: stream, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
                      let up = CGEvent(keyboardEventSource: stream, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false)
                else { return .sourceChanged }
                down.flags = .maskCommand
                up.flags = .maskCommand
                down.postToPid(pid)
                up.postToPid(pid)
                return nil
            }
        }
    }

    /// A pre-existing string cannot acknowledge a command; wait for a new text generation.
    /// Inspect pasteboard types only. Native rich-text/HTML representations remain available.
    static func copyAndVerify(board: NSPasteboard, timeout: TimeInterval, issue: () -> Outcome?) -> Outcome {
        let before = board.changeCount
        if let rejected = issue() { return rejected }
        let until = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            let after = board.changeCount
            if after != before, board.availableType(from: [.string]) != nil, board.changeCount == after { return .copied }
            Thread.sleep(forTimeInterval: 0.015)
        } while ProcessInfo.processInfo.systemUptime < until
        return .noText
    }

    static func permitsRole(_ role: String, subrole: (AXError, CFTypeRef?), protected: (AXError, CFTypeRef?)) -> Bool {
        func absent(_ status: AXError) -> Bool { [.attributeUnsupported, .noValue, .notImplemented].contains(status) }
        let (s,name) = subrole, (p,flag) = protected
        return role != kAXSecureTextFieldSubrole &&
            (absent(s) || (s == .success && name as? String != nil && name as? String != kAXSecureTextFieldSubrole)) &&
            (absent(p) || (p == .success && flag as? Bool == false))
    }

    static func permitsHit(_ role: String, subrole: String?) -> Bool {
        switch role {
        case kAXToolbarRole, kAXScrollBarRole, kAXSplitterRole, kAXSliderRole, kAXButtonRole,
             kAXImageRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole,
             kAXMenuBarRole, kAXMenuBarItemRole, kAXMenuItemRole, kAXDockItemRole,
             kAXIncrementorRole, kAXProgressIndicatorRole: return false
        default:
            return ![kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, kAXFullScreenButtonSubrole,
                     kAXToolbarButtonSubrole, kAXDocumentDockItemSubrole, kAXSortButtonSubrole].contains(subrole)
        }
    }

    private struct Reader {
        let app: AXUIElement
        let deadline: TimeInterval
        init(pid: pid_t, within seconds: TimeInterval) {
            app = AXUIElementCreateApplication(pid)
            deadline = ProcessInfo.processInfo.systemUptime + seconds
        }

        var withinBudget: Bool { ProcessInfo.processInfo.systemUptime < deadline }
        private func prepare(_ element: AXUIElement) -> Bool {
            let left = deadline - ProcessInfo.processInfo.systemUptime
            guard left > 0 else { return false }
            AXUIElementSetMessagingTimeout(element, Float(min(left, 0.08)))
            return true
        }

        private func read(_ element: AXUIElement, _ key: String) -> (AXError, CFTypeRef?) {
            guard prepare(element) else { return (.cannotComplete,nil) }
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, key as CFString, &value)
            return (status,value)
        }
        func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            let (status,value) = read(element,key)
            return status == .success ? value : nil
        }
        private func element(_ value: CFTypeRef?) -> AXUIElement? {
            guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        private func optional(_ status: AXError) -> Bool {
            [.attributeUnsupported, .noValue, .notImplemented].contains(status)
        }

        func source(at point: CGPoint) -> Source? {
            let (w,windowValue) = read(app,kAXFocusedWindowAttribute)
            let (f,focusValue) = read(app,kAXFocusedUIElementAttribute)
            guard (w == .success || optional(w)), (f == .success || optional(f)), prepare(app) else { return nil }
            var hit: AXUIElement?
            let h = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
            let window = element(windowValue), focus = element(focusValue)
            guard (h == .success && hit != nil) || optional(h),
                  w != .success || window != nil, f != .success || focus != nil,
                  window != nil || hit != nil || focus != nil else { return nil }
            var visited: [AXUIElement] = []
            // Focus and hit originate from the foreground app's AX object. WebKit may
            // vend a remote content element; require its path to resolve to the same window.
            // Validate the hit first so cached path suffixes can never skip toolbar/image rejection.
            if let hit, !safePath(from: hit, window: window, visited: &visited, filterHit: true) { return nil }
            for origin in [window,focus].compactMap({ $0 }) {
                guard safePath(from: origin, window: window, visited: &visited, filterHit: false) else { return nil }
            }
            return Source(window: window, focus: focus, hit: hit)
        }

        private func safePath(from origin: AXUIElement, window: AXUIElement?, visited: inout [AXUIElement], filterHit: Bool) -> Bool {
            var node = origin
            var branch: [AXUIElement] = []
            var sourcePID: pid_t = 0
            guard AXUIElementGetPid(app, &sourcePID) == .success else { return false }
            for _ in 0..<36 {
                if visited.contains(where: { CFEqual($0,node) }) { visited += branch; return true }
                guard !branch.contains(where: { CFEqual($0,node) }),
                      let role = attribute(node,kAXRoleAttribute) as? String
                else { return false }
                let subrole = read(node,kAXSubroleAttribute)
                guard NativeSelectionCopy.permitsRole(role, subrole: subrole,
                        protected: read(node,NSAccessibility.Attribute.containsProtectedContent.rawValue)),
                      !filterHit || NativeSelectionCopy.permitsHit(role,subrole: subrole.1 as? String) else { return false }
                branch.append(node)
                if role == kAXWindowRole || role == kAXApplicationRole {
                    var owner: pid_t = 0
                    guard AXUIElementGetPid(node, &owner) == .success, owner == sourcePID,
                          role != kAXWindowRole || window == nil || CFEqual(node,window) else { return false }
                    visited += branch
                    return true
                }
                guard let parent = element(attribute(node,kAXParentAttribute)) else { return false }
                node = parent
            }
            return false
        }

        func copyMenu() -> AXUIElement? {
            guard let bar = element(attribute(app,kAXMenuBarAttribute)),
                  let groups = attribute(bar,kAXChildrenAttribute) as? [AXUIElement] else { return nil }
            for entry in groups.prefix(24) {
                guard withinBudget else { return nil }
                let title = (attribute(entry,kAXTitleAttribute) as? String)?.lowercased() ?? ""
                guard ["edit","编辑","編輯"].contains(title),
                      let menus = attribute(entry,kAXChildrenAttribute) as? [AXUIElement] else { continue }
                for submenu in menus.prefix(2) {
                    let items = attribute(submenu,kAXChildrenAttribute) as? [AXUIElement] ?? []
                    for item in items.prefix(50) {
                        guard withinBudget else { return nil }
                        let name = (attribute(item,kAXTitleAttribute) as? String)?.lowercased() ?? ""
                        if ["copy","复制","拷贝","複製","拷貝"].contains(name) { return item }
                    }
                }
            }
            return nil
        }
    }
}
