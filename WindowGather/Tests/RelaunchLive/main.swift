import AppKit

@main @MainActor struct RelaunchLive {
    struct Failure: Error { let message: String }

    static func main() async {
        do { try await exercise() }
        catch { print("FAIL:", error); exit(1) }
    }

    static func wait(_ message: String, until ready: () -> Bool) async throws {
        for _ in 0..<80 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure(message: message)
    }

    static func exercise() async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let domain = ProcessInfo.processInfo.processName
        guard AXIsProcessTrusted(), let id = Bundle(url: url)?.bundleIdentifier,
              id.hasPrefix("local.xtools.fixture."), domain == id + "-check", Bundle.main.bundleIdentifier == nil,
              !UserDefaults.standard.dictionaryRepresentation().keys.contains(where: { $0.hasPrefix("windowGather.") }),
              let screen = NSScreen.screens.first, let display = MenuBarDisplay(screen: screen) else {
            throw Failure(message: "Requires accessibility, an isolated fixture and an active display")
        }
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let templates = WorkspaceTemplateStore(directory: url.deletingLastPathComponent().appendingPathComponent("workspace"))
        var controller = WindowGatherController(workspaceStore: templates)
        controller.startGroupProfiles()
        defer { controller.stop() }

        var launches = Set<pid_t>()
        let center = NSWorkspace.shared.notificationCenter
        let observation = center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                                             object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == id else { return }
            MainActor.assumeIsolated { _ = launches.insert(app.processIdentifier) }
        }
        defer { center.removeObserver(observation) }
        func openFixture(_ url: URL, bundle: String) async throws -> NSRunningApplication {
            guard Bundle(url: url)?.bundleIdentifier == bundle else { throw Failure(message: "Unexpected fixture") }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.addsToRecentItems = false
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            guard app.bundleIdentifier == bundle, app.bundleURL?.standardizedFileURL == url.standardizedFileURL else {
                throw Failure(message: "Unexpected application")
            }
            return app
        }
        var child: NSRunningApplication?
        defer { if let child, !child.isTerminated { child.terminate() } }
        func launch() async throws -> pid_t {
            let app = try await openFixture(url, bundle: id)
            child = app
            let pid = app.processIdentifier
            try await wait("No real launch notification") { launches.contains(pid) }
            try await wait("Missing delayed fixture window") { WindowGatherAX.windows(for: pid).count == 1 }
            return pid
        }
        func quit(_ pid: pid_t) async throws {
            guard child?.terminate() == true else { throw Failure(message: "Fixture did not quit") }
            try await wait("Old PID still present") { child?.isTerminated == true && controller.owner(of: pid) == nil }
        }
        let original = try await launch()
        let template = WorkspaceTemplate(name: "测试", apps: [.init(bundleID: id, displayName: "测试窗口", regionIndex: 1)],
            layout: .init(mode: .tiled, preset: .columns, columns: [0.42], row: 0.5), preferredDisplayID: display.id)
        try controller.replaceWorkspaceTemplates([template])
        guard controller.showWorkspacePreview(id: template.id), let plan = controller.activeWorkspacePreview,
              plan.items.count == 1, plan.items.first?.selectedPID == original else {
            throw Failure(message: "Fixture was not the sole preview target")
        }
        let receipt = await controller.restoreWorkspace(plan)
        guard let group = controller.owner(of: original), let window = WindowGatherAX.windows(for: original).first,
              let expected = WindowGatherAX.frame(of: window), group.layout.region(for: original) == 1 else {
            throw Failure(message: "Initial placement failed — " + receipt.summary)
        }
        try await quit(original)
        let reopened = try await launch()
        guard reopened != original else { throw Failure(message: "PID did not change") }
        try await wait("Relaunched app did not return to its original group, tile and frame") {
            guard let returned = controller.owner(of: reopened), returned.id == group.id,
                  returned.location == group.location, returned.layout.region(for: reopened) == 1,
                  returned.apps.map(\.pid) == [reopened], let window = WindowGatherAX.windows(for: reopened).first,
                  returned.apps.first?.windowID == WindowGatherAX.windowID(of: window),
                  let actual = WindowGatherAX.frame(of: window) else { return false }
            return WindowGatherAX.matches(actual, intended: expected)
        }
        try await quit(reopened)
        let snapshot = try controller.portableGroups()
        guard snapshot.count == 1, let saved = snapshot.first, saved.apps.count == 1,
              saved.apps.first?.bundleID == id, saved.apps.first?.regionIndex == 1, saved.activeIndex == nil,
              saved.apps.first?.windowFrame == nil else { throw Failure(message: "Missing saved place after quit") }
        controller.stop()
        controller = WindowGatherController(workspaceStore: templates)
        controller.startGroupProfiles()
        guard let loaded = controller.groups.first, loaded.number == group.number,
              loaded.location == group.location, loaded.apps.isEmpty else { throw Failure(message: "Profile lost on restart") }
        let restarted = try await launch()
        try await wait("Return after controller restart failed") {
            guard let owner = controller.owner(of: restarted), owner.id == loaded.id,
                  let window = WindowGatherAX.windows(for: restarted).first,
                  let actual = WindowGatherAX.frame(of: window) else { return false }
            return WindowGatherAX.matches(actual, intended: expected)
        }
        try await quit(restarted)
        controller.dissolve(loaded.id)
        let ungrouped = try await launch()
        try await Task.sleep(for: .seconds(2))
        guard controller.groups.isEmpty, let window = WindowGatherAX.windows(for: ungrouped).first,
              let actual = WindowGatherAX.frame(of: window), !WindowGatherAX.matches(actual, intended: expected)
        else { throw Failure(message: "Dissolved group restored") }
        try await quit(ungrouped)
        print("PASS: NSWorkspace relaunch, delayed window, original group and right tile, profile reload, dissolution")

        func loadProfile(_ snapshot: PortableWindowGroup, _ additional: [PortableWindowGroup] = []) {
            controller.stop()
            WindowGroupProfiles().save([snapshot] + additional, displays: NSScreen.screens.compactMap(MenuBarDisplay.init(screen:)))
            controller = WindowGatherController(workspaceStore: templates)
            controller.startGroupProfiles()
        }

        let peer = try await openFixture(url.deletingLastPathComponent().appendingPathComponent("Peer.app"), bundle: id + ".peer")
        defer { if !peer.isTerminated { peer.terminate() } }
        let sibling = peer.processIdentifier
        try await wait("Peer window unavailable") { WindowGatherAX.windows(for: sibling).count == 1 }
        let peerEntry = PortableWindowGroup.App(bundleID: id + ".peer", executableName: nil, name: "Peer", regionIndex: 0)
        let peerCopy = PortableWindowGroup(number: saved.number + 1, displayName: saved.displayName,
            desktopIndex: saved.desktopIndex, layout: saved.layout, apps: [peerEntry], activeIndex: nil)
        let otherCopy = PortableWindowGroup(number: saved.number + 2, displayName: saved.displayName,
            desktopIndex: saved.desktopIndex, layout: saved.layout, apps: [peerEntry], activeIndex: nil)
        loadProfile(saved, [peerCopy, otherCopy])
        guard controller.groups.count == 3, controller.owner(of: sibling) == nil,
              controller.groups.allSatisfy({ $0.waitingApps.count == 1 }) else {
            throw Failure(message: "Two records for one process blocked the unrelated group")
        }
        print("PASS: duplicate PID claims do not block unrelated groups or guess ownership")
        loadProfile(.init(number: saved.number, displayName: saved.displayName, desktopIndex: saved.desktopIndex,
                          layout: saved.layout, apps: saved.apps + [peerEntry], activeIndex: 1))
        guard let pair = controller.owner(of: sibling), pair.apps.map(\.pid) == [sibling],
              let peerWindow = WindowGatherAX.windows(for: sibling).first, let before = WindowGatherAX.frame(of: peerWindow),
              try controller.portableGroups().first?.activeIndex == 1 else { throw Failure(message: "Lost live peer") }
        for _ in 0..<2 {
            let pid = try await launch()
            try await wait("Returning app displaced a live peer or changed order") {
                guard let current = controller.group(id: pair.id), current.apps.map(\.pid) == [pid, sibling],
                      current.activePID == sibling, current.layout.region(for: pid) == 1,
                      let frame = WindowGatherAX.frame(of: peerWindow) else { return false }
                return frame == before
            }
            try await quit(pid)
            guard controller.owner(of: sibling)?.apps.map(\.pid) == [sibling] else {
                throw Failure(message: "Peer detached on quit")
            }
        }
        controller.dissolve(pair.id)
        peer.terminate()
        print("PASS: partial group profile, stable order, peer frame and foreground across two relaunches")

        if CommandLine.arguments.contains("--other-space") {
            // Use an existing inactive desktop. Never switch desktops or create one.
            guard let other = WindowGatherSpaceManager.listSpaces(for: display.id).first(where: { !$0.isCurrent }),
                  let current = WindowGatherSpaceManager.currentSpaceID(for: display.id) else {
                throw Failure(message: "Requires two desktops on the main display")
            }
            let background = PortableWindowGroup(number: saved.number, displayName: saved.displayName,
                desktopIndex: other.index, layout: saved.layout, apps: saved.apps, activeIndex: nil)
            loadProfile(background)
            let moved = try await launch()
            try await wait("Return to inactive desktop failed") {
                guard let owner = controller.owner(of: moved), owner.location.spaceID == other.spaceID,
                      let item = owner.apps.first, let wid = item.windowID,
                      let frame = WindowGatherAX.serverWindows(for: [moved])[moved]?.first(where: { $0.id == wid })?.frame
                else { return false }
                return WindowGatherSpaceManager.spaces(for: wid) == [other.spaceID] &&
                    WindowGatherAX.matches(frame, intended: expected) &&
                    WindowGatherSpaceManager.currentSpaceID(for: display.id) == current
            }
            print("PASS: fixture returned to its inactive desktop without a desktop switch")

            guard let wid = controller.owner(of: moved)?.apps.first?.windowID,
                  WindowGroupMigration.resolve([saved], displays: NSScreen.screens.compactMap(MenuBarDisplay.init(screen:)))
                    .deferred == [saved] else { throw Failure(message: "Import accepted a window on the wrong desktop") }
            loadProfile(saved)
            controller.reconnectWaitingGroups()
            guard controller.groups.first?.waitingApps.count == 1, controller.owner(of: moved) == nil,
                  WindowGatherSpaceManager.spaces(for: wid) == [other.spaceID] else {
                throw Failure(message: "An unmatched member blocked or moved a local group")
            }
            guard WindowGatherSpaceManager.requestMove([wid], to: current) else {
                throw Failure(message: "Could not return fixture to its original desktop")
            }
            try await wait("Fixture did not reach original desktop") { WindowGatherSpaceManager.spaces(for: wid) == [current] }
            controller.reconnectWaitingGroups()
            guard controller.owner(of: moved)?.layout.region(for: moved) == 1 else {
                throw Failure(message: "Could not passively reconnect the original window")
            }
            try await quit(moved)
            print("PASS: original desktop only for passive profile matching and strict imports")

            let active = try await launch()
            try await wait("Fixture not ready for duplicate test") { controller.owner(of: active) != nil }
            let duplicate = PortableWindowGroup(number: saved.number + 1, displayName: saved.displayName,
                desktopIndex: other.index, layout: saved.layout, apps: saved.apps, activeIndex: nil)
            loadProfile(duplicate, [saved])
            guard controller.owner(of: active)?.number == saved.number,
                  controller.groups.first(where: { $0.number == duplicate.number })?.waitingApps.count == 1
            else { throw Failure(message: "Missing active and unmatched copies") }
            try await quit(active)
            let again = try await launch()
            try await wait("Unmatched profile entry blocked the actual previous group") {
                controller.owner(of: again)?.number == saved.number &&
                    controller.groups.first(where: { $0.number == duplicate.number })?.waitingApps.count == 1
            }
            try await quit(again)
            print("PASS: a confirmed quit overrides an unmatched copy without deleting it")
        }
    }
}
