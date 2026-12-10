import AppKit
import ApplicationServices

struct MenuBarItem {
    let element: AXUIElement
    let owner: pid_t
    let identifier: String?
    let title: String?
    let position: CGPoint?
    let action: String

    func activate() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        _ = AXUIElementSetMessagingTimeout(element, 0.5)
        let result = AXUIElementPerformAction(element, action as CFString)
        // Some status items keep this call open until their native menu closes.
        // A timeout must not cause a second press on the same item.
        return result == .success || result == .cannotComplete
    }
}

struct MenuBarCommand {
    let title: String?
    let enabled: Bool
    let checked: Bool
    let element: AXUIElement
    let children: [MenuBarCommand]

    func activate() -> Bool {
        guard enabled, title != nil, children.isEmpty, AXIsProcessTrusted() else { return false }
        _ = AXUIElementSetMessagingTimeout(element, 0.5)
        let result = AXUIElementPerformAction(element, kAXPressAction as CFString)
        return result == .success || result == .cannotComplete
    }
}

enum MenuBarItems {
    static let agentBundleID = "com.apple.MenuBarAgent"
    static let systemHosts: Set<String> = [
        agentBundleID, "com.apple.systemuiserver", "com.apple.controlcenter"
    ]

    static func commandsForHiddenItem(_ item: MenuBarItem, on screen: CGRect) -> [MenuBarCommand] {
        guard AXIsProcessTrusted(), !isOnMenuBar(item, on: screen) else { return [] }
        let menu = children(of: item.element).first { string($0, kAXRoleAttribute) == kAXMenuRole }
        guard let menu else { return [] }
        var remaining = 250
        return commands(in: menu, depth: 4, remaining: &remaining)
    }

    static func read(processes: [pid_t], agent: pid_t?, excluding ownPID: pid_t, screen: CGRect) -> [MenuBarItem] {
        guard AXIsProcessTrusted() else { return [] }
        let hosted = agent.map { hostedItems($0, screen: screen) } ?? [:]
        var found: [MenuBarItem] = []
        for pid in Set(processes).union(hosted.keys).sorted() where pid != ownPID {
            if Task.isCancelled { break }
            let application = AXUIElementCreateApplication(pid)
            _ = AXUIElementSetMessagingTimeout(application, 0.15)
            let extras = element(attribute(application, kAXExtrasMenuBarAttribute))
            let direct = extras.map { items(in: $0, depth: 3, owner: pid) } ?? []
            // An app's own extras include overflowed items, even when there is no
            // live button for the item in the menu bar host.
            found.append(contentsOf: direct.isEmpty ? hosted[pid, default: []] : direct)
        }
        return found.sorted {
            let left = $0.position?.x ?? -.infinity
            let right = $1.position?.x ?? -.infinity
            if left != right { return left < right }
            if $0.owner != $1.owner { return $0.owner < $1.owner }
            let a = $0.identifier ?? $0.title ?? ""
            let b = $1.identifier ?? $1.title ?? ""
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    private static func hostedItems(_ pid: pid_t, screen: CGRect) -> [pid_t: [MenuBarItem]] {
        let host = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(host, 0.15)
        let windows = (attribute(host, kAXWindowsAttribute) as? [AXUIElement] ?? []).compactMap { window -> (AXUIElement, Bool)? in
            guard string(window, kAXSubroleAttribute) == kAXDialogSubrole,
                  let origin = position(window),
                  let size = size(window), (14...70).contains(size.height), size.width > size.height * 5 else { return nil }
            return (window, abs(origin.x - screen.minX) < 2 && abs(origin.y - screen.minY) < 2)
        }
        var result: [pid_t: [MenuBarItem]] = [:]
        // Prefer the display where the panel was opened and use a single set per
        // process, since the host can expose copies on several displays.
        for (window, _) in windows.sorted(by: { $0.1 && !$1.1 }) {
            if Task.isCancelled { break }
            let groups = Dictionary(grouping: items(in: window, depth: 4), by: \.owner)
            for (owner, entries) in groups where entries.count > result[owner, default: []].count {
                result[owner] = entries
            }
        }
        return result
    }

    private static func items(in root: AXUIElement, depth: Int, owner: pid_t? = nil) -> [MenuBarItem] {
        var result: [MenuBarItem] = []
        func visit(_ node: AXUIElement, at depth: Int) {
            guard depth >= 0, !Task.isCancelled else { return }
            _ = AXUIElementSetMessagingTimeout(node, 0.15)
            switch string(node, kAXRoleAttribute) {
            case kAXMenuBarItemRole, kAXButtonRole:
                if let item = item(node, owner: owner), !result.contains(where: { CFEqual($0.element, item.element) }) {
                    result.append(item)
                }
            case kAXApplicationRole, kAXMenuRole, kAXMenuItemRole:
                break
            default:
                for child in children(of: node) {
                    visit(child, at: depth - 1)
                }
            }
        }
        visit(root, at: depth)
        return result
    }

    private static func isOnMenuBar(_ item: MenuBarItem, on screen: CGRect) -> Bool {
        guard let origin = position(item.element), let size = size(item.element),
              size.width > 0, size.height > 0 else { return false }
        let center = CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        guard screen.isNull || screen.contains(center) else { return false }
        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(center.x), Float(center.y), &hit) == .success else { return false }
        for _ in 0..<4 {
            guard let node = hit else { break }
            if CFEqual(node, item.element) { return true }
            var pid: pid_t = 0
            _ = AXUIElementGetPid(node, &pid)
            if pid == item.owner {
                if let identifier = item.identifier, string(node, kAXIdentifierAttribute) == identifier { return true }
                if let role = string(node, kAXRoleAttribute), [kAXButtonRole, kAXMenuBarItemRole].contains(role),
                   let p = position(node), let s = self.size(node),
                   abs(p.x - origin.x) < 2, abs(p.y - origin.y) < 2,
                   abs(s.width - size.width) < 2, abs(s.height - size.height) < 2 {
                    return true
                }
            }
            hit = element(attribute(node, kAXParentAttribute))
        }
        return false
    }

    private static func commands(in menu: AXUIElement, depth: Int, remaining: inout Int) -> [MenuBarCommand] {
        guard depth >= 0 else { return [] }
        var result: [MenuBarCommand] = []
        for child in children(of: menu) where remaining > 0 {
            _ = AXUIElementSetMessagingTimeout(child, 0.15)
            guard string(child, kAXRoleAttribute) == kAXMenuItemRole else { continue }
            let title = string(child, kAXTitleAttribute)
            let enabled = attribute(child, kAXEnabledAttribute) as? Bool != false
            remaining -= 1
            guard let title else {
                if !enabled {
                    result.append(MenuBarCommand(title: nil, enabled: false, checked: false, element: child, children: []))
                }
                continue
            }
            let submenu = children(of: child).first { string($0, kAXRoleAttribute) == kAXMenuRole }
            let contents = submenu.map { commands(in: $0, depth: depth - 1, remaining: &remaining) } ?? []
            let checked = string(child, kAXMenuItemMarkCharAttribute) != nil
            result.append(MenuBarCommand(title: title, enabled: enabled && (submenu == nil || !contents.isEmpty),
                                         checked: checked, element: child, children: contents))
        }
        return result
    }

    private static func item(_ element: AXUIElement, owner: pid_t?) -> MenuBarItem? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0, owner == nil || owner == pid,
              attribute(element, kAXEnabledAttribute) as? Bool != false else { return nil }
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let actions = names as? [String],
              let action = [kAXPressAction, kAXShowMenuAction].first(where: actions.contains) else { return nil }
        let title = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute]
            .lazy.compactMap { string(element, $0) }.first
        return MenuBarItem(element: element, owner: pid, identifier: string(element, kAXIdentifierAttribute),
                           title: title, position: position(element), action: action)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        guard let value = attribute(element, name) as? String else { return nil }
        let text = value.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : String(text.prefix(140))
    }

    private static func element(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func position(_ element: AXUIElement) -> CGPoint? {
        guard let value = attribute(element, kAXPositionAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(value as! AXValue, .cgPoint, &point), point.x.isFinite, point.y.isFinite else { return nil }
        return point
    }

    private static func size(_ element: AXUIElement) -> CGSize? {
        guard let value = attribute(element, kAXSizeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }
}
