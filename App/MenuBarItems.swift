import AppKit
import ApplicationServices

struct MenuBarItem {
    let element: AXUIElement
    let owner: pid_t
    let identifier: String?
    let title: String?
    let frame: CGRect?
    let action: String
    var alternate: AXUIElement? = nil
    var iconData: Data? = nil
    var location: MenuBarIconPosition { MenuBarIconPosition(owner: owner, identifier: identifier, frame: frame) }

    func activate() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        _ = AXUIElementSetMessagingTimeout(element, 0.5)
        let result = AXUIElementPerformAction(element, action as CFString)
        // Some status items keep this call open until their native menu closes.
        // A timeout must not cause a second press on the same item.
        if result == .success || result == .cannotComplete { return true }
        if let alternate, !CFEqual(element, alternate) {
            _ = AXUIElementSetMessagingTimeout(alternate, 0.5)
            let retry = AXUIElementPerformAction(alternate, action as CFString)
            if retry == .success || retry == .cannotComplete { return true }
        }
        guard result == .actionUnsupported && action != kAXShowMenuAction else { return false }
        let menu = AXUIElementPerformAction(element, kAXShowMenuAction as CFString)
        return menu == .success || menu == .cannotComplete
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

    struct Snapshot {
        let items: [MenuBarItem]
        let hidden: Set<Int>
    }

    private struct Hosted {
        var byOwner: [pid_t: [MenuBarItem]] = [:]
        var selectedBar: CGRect?
        var slots: [MenuBarIconPosition] = []
        var overflow: CGRect?
    }

    static func overflowHit(at point: CGPoint, on display: MenuBarDisplay, agent: pid_t) -> CGRect? {
        guard AXIsProcessTrusted(), display.statusArea.contains(point), let hit = elementAt(point),
              let button = overflowFrame(hit, agent: agent), button.contains(point),
              let parent = element(attribute(hit, kAXParentAttribute)),
              isBarWindow(parent), let rect = frame(parent),
              matchesDisplay(rect, display) else { return nil }
        return button
    }

    /// Read only the menu bar on the requested display. No AX actions or synthetic clicks.
    /// A button may exist in the tree while clipped, disabled or covered by another window.
    static func nativeEntry(on display: MenuBarDisplay, agent: pid_t?) -> NativeMenuBarEntry {
        guard AXIsProcessTrusted() else { return .unknown }
        guard let agent else { return .missing }
        let host = AXUIElementCreateApplication(agent)
        _ = AXUIElementSetMessagingTimeout(host, 0.12)
        guard let windows = attribute(host, kAXWindowsAttribute) as? [AXUIElement] else { return .unknown }
        var matched = false
        for window in windows {
            guard !Task.isCancelled else { return .unknown }
            guard isBarWindow(window), let bar = frame(window), matchesDisplay(bar, display),
                  let nodes = attribute(window, kAXChildrenAttribute) as? [AXUIElement] else { continue }
            matched = true
            for node in nodes where process(of: node) == agent {
                guard let rect = overflowFrame(node, agent: agent), rect.width > 1, rect.height > 1 else { continue }
                let center = CGPoint(x: rect.midX, y: rect.midY)
                if display.statusArea.contains(center), let hit = overflowHit(at: center, on: display, agent: agent),
                   hit.intersects(rect) { return .systemArrow }
            }
            // With room to spare MenuBarAgent can host the XTools item without
            // giving its local NSStatusBarButton a usable window.
            for node in nodes {
                guard !Task.isCancelled else { return .unknown }
                guard let box = frame(node), box.width > 1, box.height > 1,
                      display.statusArea.contains(CGPoint(x: box.midX, y: box.midY)),
                      let owner = statusElement(in: node, depth: 3), process(of: owner) == getpid() else { continue }
                return .appIcon
            }
        }
        return matched ? .missing : .unknown
    }

    static func commandsForHiddenItem(_ item: MenuBarItem, on screen: CGRect) -> [MenuBarCommand] {
        guard AXIsProcessTrusted(), !isOnMenuBar(item, on: screen) else { return [] }
        let menu = children(of: item.element).first { string($0, kAXRoleAttribute) == kAXMenuRole }
        guard let menu else { return [] }
        var remaining = 250
        return commands(in: menu, depth: 4, remaining: &remaining)
    }

    static func read(processes: [pid_t], agent: pid_t?, excluding ownPID: pid_t,
                     display: MenuBarDisplay, displays: [MenuBarDisplay]) -> Snapshot {
        guard AXIsProcessTrusted() else { return Snapshot(items: [], hidden: []) }
        let hosted = agent.map { hostedItems($0, display: display) } ?? Hosted()
        var found: [MenuBarItem] = []
        let owners = Set(processes).union(hosted.byOwner.keys).union(hosted.slots.map(\.owner))
        for pid in owners.sorted() where pid != ownPID {
            if Task.isCancelled { break }
            let application = AXUIElementCreateApplication(pid)
            _ = AXUIElementSetMessagingTimeout(application, 0.15)
            let extras = element(attribute(application, kAXExtrasMenuBarAttribute))
            let direct = extras.map { items(in: $0, depth: 3, owner: pid) } ?? []
            // The app and MenuBarAgent can each have a partial set. Match one
            // slot at a time; two items from the same process are not duplicates.
            let combined = merge(direct: direct, hosted: hosted.byOwner[pid, default: []])
            found.append(contentsOf: combined.filter {
                $0.owner != agent || SystemMenuBarOverflow.action(identifier: $0.identifier, label: $0.title) == nil
            })
        }
        let sorted = found.sorted {
            let left = $0.frame?.minX ?? -.infinity
            let right = $1.frame?.minX ?? -.infinity
            if left != right { return left < right }
            if $0.owner != $1.owner { return $0.owner < $1.owner }
            let a = $0.identifier ?? $0.title ?? ""
            let b = $1.identifier ?? $1.title ?? ""
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        let hidden: Set<Int>
        if let bar = hosted.selectedBar, !hosted.slots.isEmpty {
            hidden = MenuBarVisibility.assess(items: sorted.map(\.location), slots: hosted.slots,
                overflow: hosted.overflow, barFrame: bar, on: display, displays: displays).hidden
        } else {
            hidden = Set(sorted.indices.filter { index in
                guard !Task.isCancelled, let frame = sorted[index].frame else { return false }
                let center = CGPoint(x: frame.midX, y: frame.midY)
                // Older macOS can report only the coordinates of one copy
                // of an icon. Coordinates on another display are ambiguous.
                guard displays.count == 1 || display.bar.contains(center) else { return false }
                return !isOnMenuBar(sorted[index], on: display.statusArea)
            })
        }
        return Snapshot(items: sorted, hidden: hidden)
    }

    static func merge(direct: [MenuBarItem], hosted: [MenuBarItem]) -> [MenuBarItem] {
        var result = direct
        var available = Set(direct.indices)
        var pending = Set(hosted.indices)
        // Reserve stronger matches first. A weak hint is safe only if it is
        // unique in both directions, independent of MenuBarAgent's enumeration order.
        func pair(_ matches: (MenuBarItem, MenuBarItem) -> Bool) {
            var proposals: [Int: [Int]] = [:]
            var counts: [Int: Int] = [:]
            for j in pending {
                for i in available where direct[i].owner == hosted[j].owner && matches(direct[i], hosted[j]) {
                    proposals[j, default: []].append(i)
                    counts[i, default: 0] += 1
                }
            }
            for (j, candidates) in proposals where candidates.count == 1 {
                let i = candidates[0]
                guard counts[i] == 1 else { continue }
                let live = hosted[j], source = direct[i]
                result[i] = MenuBarItem(element: live.element, owner: live.owner,
                    identifier: live.identifier ?? source.identifier, title: live.title ?? source.title,
                    frame: live.frame ?? source.frame, action: live.action, alternate: source.element,
                    iconData: live.iconData ?? source.iconData)
                available.remove(i)
                pending.remove(j)
            }
        }
        pair { CFEqual($0.element, $1.element) }
        pair { $0.identifier != nil && $0.identifier == $1.identifier }
        pair { a, b in
            guard a.identifier == nil || b.identifier == nil || a.identifier == b.identifier else { return false }
            return a.title != nil && a.title == b.title
        }
        pair { a, b in
            guard a.identifier == nil || b.identifier == nil || a.identifier == b.identifier,
                  a.title == nil || b.title == nil || a.title == b.title,
                  let x = a.frame, let y = b.frame else { return false }
            return abs(x.midX - y.midX) < 2 && abs(x.midY - y.midY) < 3
        }
        result.append(contentsOf: pending.sorted().map { hosted[$0] })
        return result
    }

    // A status item can be replaced while the panel is open. Re-resolve the
    // actual control and refuse ambiguous matches instead of clicking a stale slot.
    static func resolve(_ item: MenuBarItem, on display: MenuBarDisplay, agent: pid_t?) -> MenuBarItem? {
        guard AXIsProcessTrusted(), !Task.isCancelled else { return nil }
        let app = AXUIElementCreateApplication(item.owner)
        _ = AXUIElementSetMessagingTimeout(app, 0.16)
        let current = element(attribute(app, kAXExtrasMenuBarAttribute)).map { items(in: $0, depth: 3, owner: item.owner) } ?? []
        let hosted = agent.map { hostedItems($0, display: display).byOwner[item.owner] ?? [] } ?? []
        let matches = merge(direct: current, hosted: hosted)
        if let exact = matches.first(where: { CFEqual($0.element, item.element) }) { return exact }
        if let key = item.identifier {
            let same = matches.filter { $0.identifier == key }
            if same.count == 1 { return same.first }
        }
        if let title = item.title {
            let same = matches.filter { $0.title == title && ($0.identifier == item.identifier || item.identifier == nil) }
            if same.count == 1 { return same.first }
        }
        return nil
    }

    static func revealHidden(_ item: MenuBarItem, on display: MenuBarDisplay, agent: pid_t?) async -> MenuBarItem? {
        guard let agent, !isOnMenuBar(item, on: display.statusArea) else { return nil }
        let host = AXUIElementCreateApplication(agent)
        _ = AXUIElementSetMessagingTimeout(host, 0.15)
        let windows = attribute(host, kAXWindowsAttribute) as? [AXUIElement] ?? []
        for window in windows {
            guard isBarWindow(window), let rect = frame(window), matchesDisplay(rect, display) else { continue }
            for button in children(of: window) {
                guard let box = overflowFrame(button, agent: agent),
                      SystemMenuBarOverflow.action(identifier: string(button, kAXIdentifierAttribute),
                                                   label: string(button, kAXDescriptionAttribute)) == .expand,
                      display.statusArea.contains(CGPoint(x: box.midX, y: box.midY)),
                      !Task.isCancelled else { continue }
                let status = AXUIElementPerformAction(button, kAXPressAction as CFString)
                guard status == .success || status == .cannotComplete else { return nil }
                for _ in 0..<4 {
                    do { try await Task.sleep(for: .milliseconds(70)) } catch { return nil }
                    if let refreshed = resolve(item, on: display, agent: agent),
                       isOnMenuBar(refreshed, on: display.statusArea) { return refreshed }
                }
                return nil
            }
        }
        return nil
    }

    private static func hostedItems(_ pid: pid_t, display: MenuBarDisplay) -> Hosted {
        let host = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(host, 0.15)
        let windows = (attribute(host, kAXWindowsAttribute) as? [AXUIElement] ?? []).compactMap { window -> (AXUIElement, CGRect, Bool)? in
            guard isBarWindow(window), let rect = frame(window) else { return nil }
            return (window, rect, matchesDisplay(rect, display))
        }
        var result = Hosted()
        // Prefer the display where the panel was opened and use a single set per
        // process, since the host can expose copies on several displays.
        for (window, rect, isSelected) in windows.sorted(by: { $0.2 && !$1.2 }) {
            if Task.isCancelled { break }
            let groups = Dictionary(grouping: items(in: window, depth: 4), by: \.owner)
            for (owner, entries) in groups where result.byOwner[owner] == nil {
                result.byOwner[owner] = entries
            }
            if isSelected {
                result.selectedBar = rect
                for node in children(of: window) {
                    if let button = overflowFrame(node, agent: pid) {
                        result.overflow = button
                    } else if let box = frame(node), let owner = statusElement(in: node, depth: 3) {
                        result.slots.append(MenuBarIconPosition(owner: process(of: owner),
                            identifier: string(owner, kAXIdentifierAttribute), frame: box))
                    }
                }
            }
        }
        return result
    }

    private static func isBarWindow(_ element: AXUIElement) -> Bool {
        guard string(element, kAXSubroleAttribute) == kAXDialogSubrole, let rect = frame(element) else { return false }
        return (14...70).contains(rect.height) && rect.width > rect.height * 5
    }

    private static func matchesDisplay(_ rect: CGRect, _ display: MenuBarDisplay) -> Bool {
        abs(rect.minX - display.bounds.minX) < 2 && abs(rect.minY - display.bounds.minY) < 2 &&
            abs(rect.width - display.bounds.width) < 3
    }

    private static func overflowFrame(_ element: AXUIElement, agent: pid_t) -> CGRect? {
        guard process(of: element) == agent, string(element, kAXRoleAttribute) == kAXButtonRole,
              attribute(element, kAXEnabledAttribute) as? Bool != false,
              SystemMenuBarOverflow.action(identifier: string(element, kAXIdentifierAttribute),
                                           label: string(element, kAXDescriptionAttribute)) != nil else { return nil }
        return frame(element)
    }

    private static func statusElement(in node: AXUIElement, depth: Int) -> AXUIElement? {
        _ = AXUIElementSetMessagingTimeout(node, 0.15)
        switch string(node, kAXRoleAttribute) {
        case kAXApplicationRole, kAXButtonRole, kAXMenuBarItemRole:
            return process(of: node) > 0 ? node : nil
        case kAXMenuItemRole, kAXMenuRole:
            return nil
        default:
            guard depth > 0 else { return nil }
            return children(of: node).lazy.compactMap { statusElement(in: $0, depth: depth - 1) }.first
        }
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
        guard let box = frame(item.element), box.width > 0, box.height > 0 else { return false }
        let center = CGPoint(x: box.midX, y: box.midY)
        guard screen.isNull || screen.contains(center) else { return false }
        var hit = elementAt(center)
        for _ in 0..<4 {
            guard let node = hit else { break }
            if CFEqual(node, item.element) { return true }
            var pid: pid_t = 0
            _ = AXUIElementGetPid(node, &pid)
            if pid == item.owner {
                if let identifier = item.identifier, string(node, kAXIdentifierAttribute) == identifier { return true }
                if let role = string(node, kAXRoleAttribute), [kAXButtonRole, kAXMenuBarItemRole].contains(role),
                   let current = frame(node),
                   abs(current.minX - box.minX) < 2, abs(current.minY - box.minY) < 2,
                   abs(current.width - box.width) < 2, abs(current.height - box.height) < 2 {
                    return true
                }
            }
            hit = element(attribute(node, kAXParentAttribute))
        }
        return false
    }

    private static func elementAt(_ point: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
        return result == .success ? hit : nil
    }

    private static func process(of element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : 0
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
        let icon = attribute(element, "AXIcon") as? Data
        return MenuBarItem(element: element, owner: pid, identifier: string(element, kAXIdentifierAttribute),
                           title: title, frame: frame(element), action: action,
                           iconData: icon.flatMap { $0.count <= 524_288 ? $0 : nil })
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

    private static func frame(_ element: AXUIElement) -> CGRect? {
        if let value = attribute(element, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID() {
            var rect = CGRect.zero
            if AXValueGetValue(value as! AXValue, .cgRect, &rect), !rect.isInfinite, !rect.isNull { return rect }
        }
        guard let origin = position(element), let size = size(element) else { return nil }
        return CGRect(origin: origin, size: size)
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
