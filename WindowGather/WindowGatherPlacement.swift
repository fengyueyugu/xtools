import AppKit
import ApplicationServices

@MainActor enum WindowGatherPlacement {
    struct Window {
        let item: GatheredAppItem
        let element: AXUIElement
    }

    struct Result {
        var placed: [GatheredAppItem] = []
        var constrained: [String] = []
    }

    static func window(for pid: pid_t, name: String, preferred: GatheredAppItem?) -> Window? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              let window = WindowGatherAX.primaryWindow(for: pid, preferredTitle: preferred?.preferredTitle,
                                                         preferredID: preferred?.windowID) else { return nil }
        let item = GatheredAppItem(pid: pid, name: name, preferredTitle: WindowGatherAX.title(of: window),
                                   windowID: WindowGatherAX.windowID(of: window))
        return Window(item: item, element: window)
    }

    static func place(_ windows: [Window], in group: WindowGatherGroup, frame: CGRect, on display: MenuBarDisplay) async -> Result {
        for window in windows {
            let app = NSRunningApplication(processIdentifier: window.item.pid)
            if app?.isHidden == true { app?.unhide() }
            WindowGatherAX.prepare(window.element)
        }
        if windows.contains(where: { WindowGatherAX.isFullscreen($0.element) }) {
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(100))
                if !windows.contains(where: { WindowGatherAX.isFullscreen($0.element) }) { break }
            }
        }
        let eligible = windows.filter { !WindowGatherAX.isFullscreen($0.element) }
        let frames = Dictionary(uniqueKeysWithValues: eligible.map { ($0.item.pid, group.frame(for: $0.item.pid, in: frame)) })
        if let space = group.location.spaceID {
            let moving = eligible.filter { !belongs($0.item, to: space) }
            let ids = moving.compactMap(\.item.windowID)
            if WindowGatherSpaceManager.requestMove(ids, to: space) {
                for _ in 0..<8 {
                    try? await Task.sleep(for: .milliseconds(85))
                    if moving.allSatisfy({ belongs($0.item, to: space) }) { break }
                }
            }
            for window in moving where !belongs(window.item, to: space) {
                if let slot = frames[window.item.pid] {
                    await moveViaDisplays(window, to: slot, on: display, space: space)
                }
            }
        }

        var result = Result()
        for window in eligible {
            guard let app = NSRunningApplication(processIdentifier: window.item.pid), !app.isTerminated,
                  let slot = frames[window.item.pid] else { continue }
            if let space = group.location.spaceID, !belongs(window.item, to: space) { continue }
            WindowGatherAX.setFrame(slot, on: window.element)
            guard let actual = WindowGatherAX.frame(of: window.element),
                  !actual.intersection(display.bounds).isEmpty else { continue }
            if let space = group.location.spaceID, !belongs(window.item, to: space) { continue }
            result.placed.append(window.item)
            if !WindowGatherAX.matches(actual, intended: slot) { result.constrained.append(window.item.name) }
        }
        return result
    }

    static func belongs(_ item: GatheredAppItem, to space: Int) -> Bool {
        guard let windowID = item.windowID else { return false }
        return WindowGatherSpaceManager.spaces(for: windowID)?.contains(space) == true
    }

    /// Moving to a different physical display places the window on its current Space.
    private static func moveViaDisplays(_ window: Window, to slot: CGRect, on display: MenuBarDisplay, space: Int) async {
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
            WindowGatherAX.setFrame(parked, on: window.element)
            guard await waitForSpace(transitSpace, window: window) else {
                WindowGatherAX.setFrame(original, on: window.element)
                return
            }
        }
        WindowGatherAX.setFrame(slot, on: window.element)
        if !(await waitForSpace(space, window: window)) { WindowGatherAX.setFrame(original, on: window.element) }
    }

    private static func waitForSpace(_ space: Int, window: Window) async -> Bool {
        for _ in 0..<5 {
            if belongs(window.item, to: space) { return true }
            try? await Task.sleep(for: .milliseconds(60))
        }
        return belongs(window.item, to: space)
    }
}
