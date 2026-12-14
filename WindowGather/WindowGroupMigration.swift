import AppKit
import ApplicationServices

/// Reconnect switchers without launching applications, changing focus, or
/// moving windows between Spaces. Imports must match as a whole. A local
/// profile can also contain places reserved for apps that haven't launched.
@MainActor enum WindowGroupMigration {
    struct Result {
        var groups: [WindowGatherGroup] = []
        var deferred: [PortableWindowGroup] = []
        var reasons: [String] = []

        var summary: String {
            let count = groups.reduce(0) { $0 + $1.apps.count }
            let message = "已恢复 \(groups.count) 个分组、\(count) 个应用。"
            return message + reasons.joined(separator: " ")
        }
    }

    static func displayName(_ display: MenuBarDisplay) -> String {
        // The localized name of the built-in panel varies with the app language.
        for screen in NSScreen.screens where screen.frame == display.frame {
            if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
               CGDisplayIsBuiltin(id.uint32Value) != 0 { return "内建显示器" }
        }
        return display.name
    }

    static func snapshot(_ groups: [WindowGatherGroup], displays: [MenuBarDisplay]) throws -> [PortableWindowGroup] {
        guard !groups.isEmpty else { return [] }
        let server = WindowGatherAX.serverWindows(for: Set(groups.flatMap { $0.apps.map(\.pid) }))
        return try groups.map { group in
            guard let display = displays.first(where: { $0.id == group.location.displayID }) else {
                throw PortableConfigurationError.invalidWindowGroup("\(group.name) 所在的显示器已断开。")
            }
            let desktop = WindowGatherSpaceManager.listSpaces(for: display.id)
                .first(where: { $0.spaceID == group.location.spaceID })?.index
            guard group.location.spaceID == nil || desktop != nil else {
                throw PortableConfigurationError.invalidWindowGroup("\(group.name) 所在的桌面不可用。")
            }
            let apps = try group.members.map { slot -> PortableWindowGroup.App in
                switch slot {
                case .waiting(let saved):
                    let region = saved.region(in: group.layout)
                    let hint = saved.normalizedFrame.map(WorkspaceNormalizedRect.init)
                    switch saved.identity {
                    case .bundle(let id):
                        return .init(bundleID: id, executableName: nil, name: saved.name, regionIndex: region, windowFrame: hint)
                    case .executable(let name):
                        return .init(bundleID: nil, executableName: name, name: saved.name, regionIndex: region, windowFrame: hint)
                    }
                case .running(let member):
                    guard let app = NSRunningApplication(processIdentifier: member.pid), !app.isTerminated else {
                        throw PortableConfigurationError.invalidWindowGroup("\(member.name) 已退出，请刷新后再导出。")
                    }
                    let frame = server[member.pid]?.first { $0.id == member.windowID }?.frame
                    let bundle = app.bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 }
                    return .init(bundleID: bundle, executableName: bundle == nil ? app.executableURL?.lastPathComponent : nil,
                                 name: member.name, regionIndex: group.layout.region(for: member.pid),
                                 windowFrame: frame.flatMap { WorkspaceLayoutMapping.normalize($0, in: display.bounds) })
                }
            }
            let layout = WorkspaceLayoutMapping.capture(group: group, display: display).layout
            let active = group.activePID.flatMap { pid in
                group.members.firstIndex { $0.app?.pid == pid }
            }
            return PortableWindowGroup(number: group.number, displayName: displayName(display), desktopIndex: desktop,
                layout: layout, apps: apps, activeIndex: active)
        }
    }

    static func resolve(_ snapshots: [PortableWindowGroup], displays: [MenuBarDisplay],
                        localGroupNumbers: Set<Int> = []) -> Result {
        var result = Result()
        guard !snapshots.isEmpty else { return result }
        guard AXIsProcessTrusted() else {
            return Result(deferred: snapshots, reasons: ["授权辅助功能后可恢复窗口分组。"])
        }
        let processes = NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.activationPolicy == .regular && $0.processIdentifier != getpid()
        }
        let server = WindowGatherAX.serverWindows(for: Set(processes.map(\.processIdentifier)))
        for snapshot in snapshots {
            do {
                let matches = displays.filter { displayName($0) == snapshot.displayName }
                guard matches.count == 1, let display = matches.first else {
                    throw MatchIssue("等待匹配显示器「\(snapshot.displayName)」。")
                }
                let spaces = WindowGatherSpaceManager.listSpaces(for: display.id)
                let space = spaces.first { $0.index == snapshot.desktopIndex }
                if let index = snapshot.desktopIndex, space == nil {
                    throw MatchIssue("等待「\(display.name)」的桌面 \(index + 1)。")
                }
                let members = try snapshot.apps.map { entry -> WindowGatherGroup.Member in
                    let apps = processes.filter { app in
                        if let bundle = entry.bundleID { return app.bundleIdentifier == bundle }
                        guard let name = entry.executableName, app.bundleIdentifier?.isEmpty != false else { return false }
                        return app.executableURL?.lastPathComponent == name
                    }
                    // Multiple instances can share a bundle ID. Resolve the
                    // saved geometry against all their windows together.
                    var candidates: [(app: NSRunningApplication, window: WindowGatherAX.ServerWindow)] = []
                    for app in apps {
                        let pid = app.processIdentifier
                        let windows = server[pid, default: []].filter { window in
                            guard window.frame.width >= 40, window.frame.height >= 40,
                                  display.bounds.contains(CGPoint(x: window.frame.midX, y: window.frame.midY)) else { return false }
                            guard let space else { return window.onScreen }
                            if let ids = WindowGatherSpaceManager.spaces(for: window.id), !ids.isEmpty {
                                return ids.contains(space.spaceID)
                            }
                            return space.isCurrent && window.onScreen
                        }
                        candidates += windows.map { (app, $0) }
                    }
                    if let id = matchingWindow(candidates.map(\.window), hint: entry.windowFrame,
                                               bounds: display.bounds, displays: displays),
                       let app = candidates.first(where: { $0.window.id == id })?.app {
                        return .running(.init(pid: app.processIdentifier, name: app.localizedName ?? entry.name,
                                              preferredTitle: "", windowID: id, identity: WindowAppIdentity(app)))
                    }
                    // A running app can outlive its last window.
                    if candidates.isEmpty, apps.count == 1, let app = apps.first, entry.windowFrame == nil,
                       server[app.processIdentifier, default: []].allSatisfy({ window in
                           !window.onScreen && WindowGatherSpaceManager.spaces(for: window.id)?.isEmpty == true
                       }) {
                        return .running(.init(pid: app.processIdentifier, name: app.localizedName ?? entry.name,
                                              preferredTitle: "", windowID: nil, identity: WindowAppIdentity(app)))
                    }
                    // A missing or ambiguous window should not block other
                    // members of a known local group. Never guess its PID.
                    if localGroupNumbers.contains(snapshot.number),
                       let identity = WindowAppIdentity(bundleID: entry.bundleID, executableName: entry.executableName) {
                        return .waiting(.init(identity: identity, name: entry.name, region: entry.regionIndex,
                                              normalizedFrame: entry.windowFrame?.cgRect))
                    }
                    guard candidates.isEmpty else {
                        throw MatchIssue("「\(entry.name)」有多个候选窗口，请核对布局后重试。")
                    }
                    throw MatchIssue("等待「\(entry.name)」在原屏幕与桌面上打开。")
                }
                // Ordinals are local to this layout. They also cover applications
                // without bundle identifiers, which ordinary templates skip.
                let entries = snapshot.apps.enumerated().map { i, app in
                    WorkspaceTemplate.AppEntry(bundleID: String(i), displayName: app.name, regionIndex: app.regionIndex)
                }
                let template = WorkspaceTemplate(name: "分组 \(snapshot.number)", apps: entries, layout: snapshot.layout)
                var pids: [String: pid_t] = [:]
                for (i, member) in members.enumerated() {
                    if case .running(let app) = member { pids[String(i)] = app.pid }
                }
                guard Set(pids.values).count == pids.count else { throw MatchIssue("应用实例无法唯一区分。") }
                let layout = WorkspaceLayoutMapping.resolve(template, pidsByBundleID: pids, display: display)
                var group = WindowGatherGroup(id: UUID(), number: snapshot.number,
                    location: .init(displayID: display.id, spaceID: space?.spaceID),
                    customFrame: layout.customAppKitFrame, mode: layout.mode, layout: layout.layout)
                group.replaceMembers(members)
                if let active = snapshot.activeIndex, let pid = pids[String(active)] { group.bringToFront(pid) }
                result.groups.append(group)
            } catch {
                result.deferred.append(snapshot)
                result.reasons.append("分组 \(snapshot.number) · \(error.localizedDescription)")
            }
        }
        // A single process can have windows on multiple desktops. If several
        // local records resolve to that PID, keep only those slots waiting.
        // Imported groups still use the strict atomic conflict check.
        if !localGroupNumbers.isEmpty {
            let live = result.groups.flatMap(\.apps)
            let duplicates = Set(Dictionary(grouping: live, by: \.pid).filter { $0.value.count > 1 }.keys)
            for i in result.groups.indices where !duplicates.isEmpty {
                let group = result.groups[i]
                guard localGroupNumbers.contains(group.number),
                      let snapshot = snapshots.first(where: { $0.number == group.number }),
                      group.apps.contains(where: { duplicates.contains($0.pid) }) else { continue }
                let members = zip(group.members, snapshot.apps).map { member, saved -> WindowGatherGroup.Member in
                    guard let app = member.app, duplicates.contains(app.pid), let identity = app.identity else { return member }
                    return .waiting(.init(identity: identity, name: saved.name, region: saved.regionIndex,
                                          normalizedFrame: saved.windowFrame?.cgRect))
                }
                result.groups[i].replaceMembers(members)
            }
        }
        return result
    }

    private struct MatchIssue: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func matchingWindow(_ candidates: [WindowGatherAX.ServerWindow], hint: WorkspaceNormalizedRect?,
                               bounds: CGRect, displays: [MenuBarDisplay] = []) -> CGWindowID? {
        if candidates.count == 1 { return candidates[0].id }
        guard let hint else { return nil }
        let reference = WorkspaceLayoutMapping.denormalize(hint, in: bounds)
        func same(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool { abs(lhs - rhs) <= 2 }
        let matches = candidates.filter { candidate in
            let frame = candidate.frame
            guard same(frame.minX, reference.minX), same(frame.minY, reference.minY),
                  same(frame.width, reference.width) else { return false }
            if same(frame.height, reference.height) { return true }

            // Only the bottom edge of an originally bottom-aligned window may
            // shrink. Compare the system's AppKit inset with the AX edge gap.
            guard same(reference.maxY, bounds.maxY), bounds.contains(frame),
                  let screen = displays.first(where: { $0.bounds == bounds }) else { return false }
            let gap = bounds.maxY - frame.maxY
            let bottom = screen.visibleFrame.minY - screen.frame.minY
            guard gap > 2 else { return false }
            if bottom > 0 { return same(gap, bottom) }

            // After the Dock switches displays, macOS can leave windows at
            // its former edge. Require independent evidence of that boundary:
            // a second visible window with different width and the same top
            // and bottom, plus a bottom Dock reservation on another display.
            guard candidate.onScreen, same(reference.minX, bounds.minX), same(reference.maxX, bounds.maxX),
                  displays.contains(where: { other in
                      let reserve = other.visibleFrame.minY - other.frame.minY
                      return other.id != screen.id && reserve > 0 && gap <= reserve + 2 &&
                          gap >= reserve * min(1, bounds.width / other.bounds.width) - 2
                  }) else { return false }
            return candidates.contains { peer in
                peer.id != candidate.id && peer.onScreen && bounds.contains(peer.frame) &&
                    !same(peer.frame.width, frame.width) && same(peer.frame.minX, frame.minX) &&
                    same(peer.frame.minY, frame.minY) && same(peer.frame.maxY, frame.maxY)
            }
        }
        return matches.count == 1 ? matches[0].id : nil
    }
}
