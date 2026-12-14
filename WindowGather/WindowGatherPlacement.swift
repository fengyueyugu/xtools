import AppKit
import ApplicationServices

@MainActor enum WindowGatherPlacement {
    struct Request: Sendable {
        let pid: pid_t
        let name: String
        let preferred: GatheredAppItem?
    }

    // AX references are handed from the discovery worker to the controller without concurrent access.
    struct Window: @unchecked Sendable {
        let item: GatheredAppItem
        let element: AXUIElement
    }

    struct Prepared {
        let accessible: [Window]
        let offSpace: [GatheredAppItem]

        var count: Int { accessible.count + offSpace.count }
        var isEmpty: Bool { count == 0 }
    }

    struct Result {
        var placed: [GatheredAppItem] = []
        var frames: [pid_t: CGRect] = [:]
        var constrained: [String] = []
        var reversible: [WorkspaceWindowMove] = []
        var issues: [pid_t: String] = [:]
    }

    typealias ShakenMove = SingleWindowMove

    /// Build the destination without transferring ownership until placement is verified.
    struct SingleWindowMove {
        let item: GatheredAppItem
        let original: WindowGatherGroup
        let target: WindowGatherGroup

        init?(returning item: GatheredAppItem, into group: WindowGatherGroup) {
            guard item.pid > 0, let id = item.windowID, id != kCGNullWindowID,
                  let next = group.returning(item) else { return nil }
            self.item = item
            original = group
            target = next
        }

        static func resolveReturn(pid: pid_t, name: String, identity: WindowAppIdentity, launch: Date,
                                  into group: WindowGatherGroup) async -> (move: Self, window: Window)? {
            let id: CGWindowID
            let alreadyOnDesktop: Bool
            if let target = WorkspaceWindowTarget.resolve([pid])[pid], target.launch == launch {
                id = target.id
                alreadyOnDesktop = false
            } else {
                // macOS can reopen a window on its original inactive Space.
                // Accept only a unique window already on that exact desktop.
                guard let space = group.location.spaceID,
                      let candidates = WindowGatherAX.serverWindows(for: [pid])[pid],
                      candidates.count == 1, let only = candidates.first, !only.onScreen,
                      await WindowGatherSpaceManager.spaces(for: only.id) == [space] else { return nil }
                id = only.id
                alreadyOnDesktop = true
            }
            let item = GatheredAppItem(pid: pid, name: name, preferredTitle: "", windowID: id, identity: identity)
            guard let move = Self(returning: item, into: group),
                  let window = move.exactWindow(requireOnScreen: !alreadyOnDesktop) else { return nil }
            return (move, window)
        }

        init?(item: GatheredAppItem, into group: WindowGatherGroup) {
            guard item.pid > 0, let id = item.windowID, id != kCGNullWindowID else { return nil }
            self.item = item
            original = group
            var next = group
            var apps = group.apps
            if let index = apps.firstIndex(where: { $0.pid == item.pid }) { apps[index] = item }
            else { apps.append(item) }
            next.replaceApps(with: apps)
            if next.mode == .tiled { next.layout.assign(item.pid, to: 0) }
            next.bringToFront(item.pid)
            target = next
        }

        func confirms(_ placed: [GatheredAppItem], live: WindowGatherGroup?) -> Bool {
            live == original && placed.count == 1 && placed[0].pid == item.pid && placed[0].windowID == item.windowID
        }

        func accepts(_ actual: CGRect, on display: MenuBarDisplay, stage: WindowGatherStage) -> Bool {
            guard !actual.isEmpty, stage.usable.contains(actual) else { return false }
            let slot = target.frame(for: item.pid, in: stage.frame(for: target, display: display))
            // A size constraint may move the origin inward. Secondary displays
            // sometimes include the menu bar in visibleFrame while AX avoids it.
            let anchored = stage.contained(CGRect(origin: slot.origin, size: actual.size))
            let top = max(anchored.minY, display.bounds.minY + display.barHeight)
            return abs(actual.minX - anchored.minX) <= 4 && actual.minY >= anchored.minY - 4 && actual.minY <= top + 4
        }

        // Never substitute the focused window, a matching title or a geometry guess.
        func exactWindow(requireOnScreen: Bool = true) -> Window? {
            guard AXIsProcessTrusted(), let id = item.windowID,
                  WindowGatherAX.serverWindows(for: [item.pid])[item.pid]?.contains(where: {
                      $0.id == id && (!requireOnScreen || $0.onScreen)
                  }) == true else { return nil }
            let matches = WindowGatherAX.windows(for: item.pid).filter { WindowGatherAX.windowID(of: $0) == id }
            var movable = DarwinBoolean(false)
            var pid: pid_t = 0
            guard matches.count == 1, let element = matches.first,
                  AXUIElementGetPid(element, &pid) == .success, pid == item.pid,
                  !WindowGatherAX.isMinimized(element), !WindowGatherAX.isFullscreen(element),
                  WindowGatherAX.frame(of: element)?.isEmpty == false,
                  AXUIElementIsAttributeSettable(element, kAXPositionAttribute as CFString, &movable) == .success,
                  movable.boolValue else { return nil }
            return Window(item: item, element: element)
        }
    }

    nonisolated static func window(for pid: pid_t, name: String, preferred: GatheredAppItem?,
                                   candidates: [WindowGatherAX.ServerWindow] = [], sourceBounds: CGRect? = nil) -> Window? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              let window = WindowGatherAX.primaryWindow(for: pid, preferredTitle: preferred?.preferredTitle,
                                                         preferredID: preferred?.windowID,
                                                         candidates: candidates, sourceBounds: sourceBounds) else { return nil }
        let item = GatheredAppItem(pid: pid, name: name, preferredTitle: WindowGatherAX.title(of: window),
                                   windowID: WindowGatherAX.windowID(of: window, candidates: candidates),
                                   identity: WindowAppIdentity(app))
        return Window(item: item, element: window)
    }

    static func prepare(_ requests: [Request], sourceBounds: CGRect?) async -> Prepared {
        let hidden = requests.compactMap { NSRunningApplication(processIdentifier: $0.pid) }.filter(\.isHidden)
        for app in hidden { app.unhide() }
        if !hidden.isEmpty { try? await Task.sleep(for: .milliseconds(160)) }

        var windows = await resolve(requests, sourceBounds: sourceBounds)
        let changing = windows.filter {
            WindowGatherAX.isMinimized($0.element) || WindowGatherAX.isFullscreen($0.element)
        }
        for window in changing {
            WindowGatherAX.prepare(window.element)
        }
        if !changing.isEmpty {
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(80))
                if changing.allSatisfy({ !WindowGatherAX.isFullscreen($0.element) && !WindowGatherAX.isMinimized($0.element) }) {
                    break
                }
            }
            let known = Dictionary(uniqueKeysWithValues: windows.map { ($0.item.pid, $0) })
            let refreshed = await resolve(requests.map { request in
                Request(pid: request.pid, name: request.name, preferred: known[request.pid]?.item ?? request.preferred)
            }, sourceBounds: sourceBounds)
            let latest = Dictionary(uniqueKeysWithValues: refreshed.map { ($0.item.pid, $0) })
            windows = requests.compactMap { latest[$0.pid] ?? known[$0.pid] }
        }
        let resolved = Set(windows.map(\.item.pid))
        let deferred = requests.filter { !resolved.contains($0.pid) }
        return Prepared(accessible: windows, offSpace: offSpaceItems(for: deferred))
    }

    private static func resolve(_ requests: [Request], sourceBounds: CGRect?) async -> [Window] {
        await Task.detached(priority: .userInitiated) {
            let server = WindowGatherAX.serverWindows(for: Set(requests.map(\.pid)))
            return requests.compactMap { request in
                window(for: request.pid, name: request.name, preferred: request.preferred,
                       candidates: server[request.pid, default: []], sourceBounds: sourceBounds)
            }
        }.value
    }

    private static func offSpaceItems(for requests: [Request]) -> [GatheredAppItem] {
        guard !requests.isEmpty else { return [] }
        let desktops = NSScreen.screens.compactMap(MenuBarDisplay.init(screen:)).flatMap {
            WindowGatherSpaceManager.listSpaces(for: $0.id)
        }
        let inactive = Set(desktops.filter { !$0.isCurrent }.map(\.spaceID))
            .subtracting(desktops.filter(\.isCurrent).map(\.spaceID))
        let server = WindowGatherAX.serverWindows(for: Set(requests.map(\.pid)))
        return requests.compactMap { request in
            let inOtherDesktops = server[request.pid, default: []].filter { window in
                guard !window.onScreen, let spaces = WindowGatherSpaceManager.spaces(for: window.id),
                      spaces.count == 1 else { return false }
                return spaces.isSubset(of: inactive)
            }
            if let selected = request.preferred, inOtherDesktops.contains(where: { $0.id == selected.windowID }) {
                return selected
            }
            guard inOtherDesktops.count == 1, let only = inOtherDesktops.first else { return nil }
            return GatheredAppItem(pid: request.pid, name: request.name, preferredTitle: "", windowID: only.id,
                                   identity: NSRunningApplication(processIdentifier: request.pid).flatMap(WindowAppIdentity.init))
        }
    }

    enum PlacementPolicy: Equatable {
        case allowSpaceMigration
        case currentDesktopOnly
        case confirmedWindow
    }

    static func place(
        _ prepared: Prepared,
        in group: WindowGatherGroup,
        frame: CGRect,
        on display: MenuBarDisplay,
        policy: PlacementPolicy = .allowSpaceMigration
    ) async -> Result {
        var result = Result()
        let eligible = prepared.accessible.filter { !WindowGatherAX.isFullscreen($0.element) }
        for window in prepared.accessible where WindowGatherAX.isFullscreen(window.element) {
            result.issues[window.item.pid] = "窗口仍处于系统全屏"
        }
        let offSpace = (policy == .currentDesktopOnly || group.location.spaceID == nil) ? [] : prepared.offSpace
        let items = eligible.map(\.item) + offSpace
        let displays = NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
        let bounds = displays.map(\.bounds)
        let targetIndex = displays.firstIndex { $0.id == display.id }
        var proxies = Dictionary(uniqueKeysWithValues: eligible.map { ($0.item.pid, $0) })
        if policy != .currentDesktopOnly, let space = group.location.spaceID {
            let moving = items.filter { !belongs($0, to: space, on: display) }
            let ids = moving.compactMap(\.windowID)
            if WindowGatherSpaceManager.requestMove(ids, to: space) {
                await waitForMoves(moving, to: space, on: display)
                let missing = moving.filter { !belongs($0, to: space, on: display) }
                for item in missing {
                    if let id = item.windowID { _ = WindowGatherSpaceManager.requestMove([id], to: space) }
                }
                await waitForMoves(missing, to: space, on: display)
            }
            for window in eligible where !belongs(window.item, to: space, on: display) {
                let slot = group.frame(for: window.item.pid, in: frame)
                await moveViaDisplays(window, to: slot, on: display, space: space, prepare: policy == .allowSpaceMigration)
            }
            let refresh = Set((moving + offSpace).map(\.pid))
            let reached = items.filter { refresh.contains($0.pid) && belongs($0, to: space, on: display) }
            let refreshed = await refreshProxies(for: reached, on: display)
            for window in refreshed { proxies[window.item.pid] = window }
        }

        for item in items {
            let pid = item.pid
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
                result.issues[pid] = "应用已退出"
                continue
            }
            // Moving a window or switching Spaces can change which display
            // hosts the Dock. Refresh the bounds after all asynchronous moves.
            guard let stage = WindowGatherStage.current(on: display.id), stage.screen == display.bounds else {
                result.issues[pid] = "显示器布局已变化，请重试"
                continue
            }
            let slot = group.frame(for: pid, in: stage.frame(for: group, display: display))
            if let space = group.location.spaceID, !belongs(item, to: space, on: display) {
                result.issues[pid] = "窗口未到达目标桌面"
                continue
            }
            let proxy = proxies[pid]?.element
            var before: CGRect?
            if policy != .allowSpaceMigration {
                var owner: pid_t = 0
                guard !Task.isCancelled, AXIsProcessTrusted(), let proxy, let id = item.windowID,
                      AXUIElementGetPid(proxy, &owner) == .success, owner == pid,
                      WindowGatherAX.windowID(of: proxy) == id,
                      !WindowGatherAX.isMinimized(proxy), !WindowGatherAX.isFullscreen(proxy),
                      let original = WindowGatherAX.frame(of: proxy) else {
                    result.issues[pid] = "窗口或权限已变化，未调整"
                    continue
                }
                if policy == .currentDesktopOnly { before = original }
            }
            let didWrite: Bool
            if let proxy {
                didWrite = await stage.place(slot, on: proxy, prepare: policy == .allowSpaceMigration)
            } else { didWrite = false }
            let actual = proxy.flatMap(WindowGatherAX.frame(of:)) ?? serverWindow(for: item)?.frame
            guard let actual else {
                result.issues[pid] = "系统暂未返回窗口位置"
                continue
            }
            if policy != .allowSpaceMigration && !didWrite && !WindowGatherAX.matches(actual, intended: slot) {
                result.issues[pid] = "应用拒绝调整窗口位置"
                continue
            }
            guard let targetIndex, !actual.intersection(display.bounds).isEmpty,
                  WindowGatherGeometry.matchingDisplayIndex(forAXRect: actual, displayAXBounds: bounds) == targetIndex else {
                result.issues[pid] = "窗口未到达目标显示器"
                continue
            }
            if let space = group.location.spaceID, !belongs(item, to: space, on: display) {
                result.issues[pid] = "窗口未停留在目标桌面"
                continue
            }
            result.placed.append(proxies[pid]?.item ?? item)
            result.frames[pid] = actual
            if let before, let bundle = app.bundleIdentifier, let launch = WorkspaceWindowMove.launchIdentity(app), let wid = item.windowID {
                result.reversible.append(WorkspaceWindowMove(pid: pid, bundleID: bundle, launch: launch, windowID: wid,
                                                             original: before, applied: actual))
            }
            if !stage.usable.contains(actual) || !WindowGatherAX.matches(actual, intended: slot) { result.constrained.append(item.name) }
        }
        return result
    }

    static func belongs(_ item: GatheredAppItem, to space: Int, on display: MenuBarDisplay? = nil) -> Bool {
        guard let windowID = item.windowID else { return false }
        if let spaces = WindowGatherSpaceManager.spaces(for: windowID), !spaces.isEmpty { return spaces.contains(space) }
        guard let display, WindowGatherSpaceManager.currentSpaceID(for: display.id) == space,
              let window = serverWindow(for: item), window.onScreen else { return false }
        return display.bounds.contains(CGPoint(x: window.frame.midX, y: window.frame.midY))
    }

    private static func serverWindow(for item: GatheredAppItem) -> WindowGatherAX.ServerWindow? {
        WindowGatherAX.serverWindows(for: [item.pid])[item.pid]?.first { $0.id == item.windowID }
    }

    private static func refreshProxies(for items: [GatheredAppItem], on display: MenuBarDisplay) async -> [Window] {
        var pending = items
        var refreshed: [Window] = []
        for _ in 0..<4 {
            guard !pending.isEmpty else { break }
            let expected = Dictionary(uniqueKeysWithValues: pending.map { ($0.pid, $0.windowID) })
            let candidates = await resolve(pending.map {
                Request(pid: $0.pid, name: $0.name, preferred: $0)
            }, sourceBounds: display.bounds)
            let exact = candidates.filter { expected[$0.item.pid] == .some($0.item.windowID) }
            refreshed += exact
            let found = Set(exact.map(\.item.pid))
            pending.removeAll { found.contains($0.pid) }
            if !pending.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        }
        return refreshed
    }

    private static func waitForMoves(_ items: [GatheredAppItem], to space: Int, on display: MenuBarDisplay) async {
        for _ in 0..<8 {
            if items.allSatisfy({ belongs($0, to: space, on: display) }) { return }
            try? await Task.sleep(for: .milliseconds(85))
        }
    }

    /// Moving to a different physical display places the window on its current Space.
    private static func moveViaDisplays(_ window: Window, to slot: CGRect, on display: MenuBarDisplay, space: Int,
                                        prepare: Bool) async {
        guard WindowGatherSpaceManager.currentSpaceID(for: display.id) == space,
              let original = WindowGatherAX.frame(of: window.element) else { return }
        let displays = NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
        guard let source = WindowGatherGeometry.matchingDisplayIndex(forAXRect: original, displayAXBounds: displays.map(\.bounds))
        else { return }
        if displays[source].id == display.id {
            guard let transit = displays.first(where: { $0.id != display.id }),
                  let transitSpace = WindowGatherSpaceManager.currentSpaceID(for: transit.id) else { return }
            let bounds = transit.bounds.insetBy(dx: 40, dy: 40)
            let parked = CGRect(x: bounds.minX, y: bounds.minY, width: min(original.width, bounds.width),
                                height: min(original.height, bounds.height))
            await WindowGatherAX.placeFrame(parked, on: window.element, prepareWindow: prepare)
            guard await waitForSpace(transitSpace, window: window) else {
                await WindowGatherAX.placeFrame(original, on: window.element, prepareWindow: prepare)
                return
            }
        }
        await WindowGatherAX.placeFrame(slot, on: window.element, prepareWindow: prepare)
        if !(await waitForSpace(space, window: window, on: display)) {
            await WindowGatherAX.placeFrame(original, on: window.element, prepareWindow: prepare)
        }
    }

    private static func waitForSpace(_ space: Int, window: Window, on display: MenuBarDisplay? = nil) async -> Bool {
        for _ in 0..<5 {
            if belongs(window.item, to: space, on: display) { return true }
            try? await Task.sleep(for: .milliseconds(60))
        }
        return belongs(window.item, to: space, on: display)
    }
}
