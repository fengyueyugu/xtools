import AppKit
import ApplicationServices

/// A short-lived undo record. Never persist AX elements, window titles or launch identities.
struct WorkspaceWindowMove: Sendable {
    let pid: pid_t
    let bundleID: String
    let launch: Date
    let windowID: CGWindowID
    let original: CGRect
    let applied: CGRect

    func accepts(pid: pid_t, bundle: String?, launched: Date?, id: CGWindowID?, frame: CGRect,
                 minimized: Bool, fullscreen: Bool) -> Bool {
        self.pid == pid && bundleID == bundle && launch == launched && windowID == id &&
            !minimized && !fullscreen && abs(frame.minX - applied.minX) <= 1 &&
            abs(frame.minY - applied.minY) <= 1 && abs(frame.width - applied.width) <= 1 &&
            abs(frame.height - applied.height) <= 1
    }

    static func launchIdentity(_ app: NSRunningApplication) -> Date? {
        // AppKit can omit launchDate for a standalone process. Verify the kernel start time.
        var info = proc_bsdinfo()
        let bytes = Int32(MemoryLayout<proc_bsdinfo>.stride)
        if proc_pidinfo(app.processIdentifier, PROC_PIDTBSDINFO, 0, &info, bytes) == bytes, info.pbi_start_tvsec > 0 {
            return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
        }
        return app.launchDate
    }

    func undo() async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              let window = WindowGatherAX.windows(for: pid).first(where: { WindowGatherAX.windowID(of: $0) == windowID }),
              let actual = WindowGatherAX.frame(of: window),
              accepts(pid: app.processIdentifier, bundle: app.bundleIdentifier, launched: Self.launchIdentity(app),
                      id: WindowGatherAX.windowID(of: window), frame: actual, minimized: WindowGatherAX.isMinimized(window),
                      fullscreen: WindowGatherAX.isFullscreen(window)) else { return false }
        guard actual != original else { return true }
        guard await WindowGatherAX.placeFrame(original, on: window, prepareWindow: false),
              let restored = WindowGatherAX.frame(of: window) else { return false }
        return WindowGatherAX.matches(restored, intended: original)
    }
}

struct WorkspaceUndoBatch: Identifiable {
    let id = UUID()
    let group: WindowGatherGroup
    let moves: [WorkspaceWindowMove]
    let previous: [WindowGatherGroup]
    let resulting: [WindowGatherGroup]
    let displays: [MenuBarDisplay]
    let spaces: [String: Int]
    let deadline: TimeInterval

    func unchanged(_ current: WindowGatherGroup?) -> Bool {
        guard let current else { return false }
        let remaining = Set(current.apps.map(\.pid))
        var expected = group
        expected.replaceApps(with: group.apps.filter { remaining.contains($0.pid) })
        return current.id == expected.id && current.apps == expected.apps && current.location == expected.location &&
            current.layout == expected.layout && current.mode == expected.mode && current.customFrame == expected.customFrame
    }

    // Only restore old group membership when the old group has not subsequently been edited.
    func reconcile(_ store: inout WindowGatherGroups, moved: Set<pid_t>) {
        for pid in moved where store.owner(of: pid)?.id == group.id { store.removeApp(pid) }
        for original in previous where original.apps.contains(where: { moved.contains($0.pid) }) {
            let remainder = resulting.first { $0.id == original.id }
            guard store.group(id: original.id) == remainder else { continue }
            let members = original.apps.filter { item in
                moved.contains(item.pid) || remainder?.apps.contains(item) == true
            }
            var restored = original
            restored.replaceApps(with: members)
            store.submit(restored)
        }
    }
}

struct WorkspaceWindowTarget: Equatable, Sendable {
    let id: CGWindowID
    let frame: CGRect
    let launch: Date

    static func resolve(_ pids: [pid_t]) -> [pid_t: Self] {
        let all = WindowGatherAX.serverWindows(for: Set(pids))
        var result: [pid_t: Self] = [:]
        for pid in pids {
            guard let app = NSRunningApplication(processIdentifier: pid),
                  let launch = WorkspaceWindowMove.launchIdentity(app) else { continue }
            let visible = all[pid, default: []].filter(\.onScreen)
            let selected: WindowGatherAX.ServerWindow?
            if visible.count == 1 { selected = visible.first }
            else if !visible.isEmpty, AXIsProcessTrusted(), let window = WindowGatherAX.focusedOrMainWindow(for: pid),
                    let id = WindowGatherAX.windowID(of: window, candidates: visible) {
                selected = visible.first { $0.id == id }
            } else { selected = nil }
            if let selected { result[pid] = Self(id: selected.id, frame: selected.frame, launch: launch) }
        }
        return result
    }
}
