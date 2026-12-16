import AppKit
import ApplicationServices
import Foundation

extension WindowGatherController {
    var connectedDisplays: [MenuBarDisplay] {
        NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
    }

    func startGroupProfiles() {
        guard profiles == nil else { return }
        profiles = WindowGroupProfiles()
        switchProfileIfNeeded()
        let center = NSWorkspace.shared.notificationCenter
        observations.append(center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.saveProfile()
                self?.cancelRelaunches()
                // Subsequent per-app termination events during logout are not user edits.
                self?.profiles = nil
            }
        })
        for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                      NSWorkspace.screensDidWakeNotification] {
            observations.append(center.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, self.profiles != nil else { return }
                    if note.name == NSWorkspace.didLaunchApplicationNotification,
                       let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                       self.relaunches[app.processIdentifier] == nil, let identity = WindowAppIdentity(app),
                       let group = self.groupStore.destination(for: identity) {
                        self.relaunches[app.processIdentifier] = (group.id, nil)
                        self.scheduleReturn(app.processIdentifier)
                    }
                    if !self.waitingGroups.isEmpty ||
                        (note.name != NSWorkspace.didLaunchApplicationNotification && self.waitingGroupCount > 0) {
                        self.scheduleProfileSwitch()
                    }
                }
            })
        }
    }

    func scheduleProfileSwitch() {
        guard profiles != nil else { return }
        switchTask?.cancel()
        switchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            guard let self else { return }
            if self.isBusy { self.scheduleProfileSwitch(); return }
            self.switchProfileIfNeeded()
        }
    }

    func switchProfileIfNeeded() {
        let displays = connectedDisplays
        guard let profiles, !displays.isEmpty else { return }
        let missingSpace = groups.contains { group in
            guard let id = group.location.spaceID else { return false }
            let spaces = WindowGatherSpaceManager.listSpaces(for: group.location.displayID)
            return !spaces.isEmpty && !spaces.contains { $0.spaceID == id }
        }
        if Set(displays.map(\.id)) == Set(profileDisplays.map(\.id)), !missingSpace {
            reconnectWaitingGroups()
            return
        }
        // Never serialize the remaining subset of an unplugged layout under
        // the new display set, even during a multi-step dock transition.
        saveTask?.cancel()
        cancelRelaunches()
        loadingProfile = true
        defer { loadingProfile = false }
        profileDisplays = displays
        groupStore = WindowGatherGroups()
        waitingGroups = profiles.load(displays: displays)
        pendingProfileNumbers = Set(waitingGroups.map(\.number))
        groupStore.reserve(pendingProfileNumbers)
        undoExpiry?.cancel()
        undoBatch = nil
        activeWorkspacePreview = nil
        lastWorkspaceReceipt = nil
        if editingGroupID != nil || step == .active { beginNewGroup() }
        closeStagePreview()
        reconnectWaitingGroups()
        layoutSwitcherWindow()
    }

    func reconnectWaitingGroups() {
        let displays = connectedDisplays
        guard !isBusy, Set(displays.map(\.id)) == Set(profileDisplays.map(\.id)) else { return }
        if !loadingProfile { reconnectWaitingMembers(on: displays) }
        guard !waitingGroups.isEmpty else { return }
        let result = WindowGroupMigration.resolve(waitingGroups, displays: displays,
                                                  localGroupNumbers: pendingProfileNumbers)
        guard !result.groups.isEmpty else { return }
        var next = groupStore
        do {
            try next.reconnect(result.groups)
            waitingGroups = result.deferred
            pendingProfileNumbers.formIntersection(waitingGroups.map(\.number))
            next.reserve(Set(waitingGroups.map(\.number)))
            groupStore = next
            if editingGroupID == nil && selectedPIDs.isEmpty { step = .active }
            layoutSwitcherWindow()
        } catch {
            statusNotice = error.localizedDescription
        }
    }

    // Retry only vacant slots, keeping the UUID, layout, and live windows of
    // each group. Launch-driven moves must finish their own verification.
    private func reconnectWaitingMembers(on displays: [MenuBarDisplay]) {
        let pending = groups.filter { !$0.waitingApps.isEmpty && $0.id != editingGroupID }
        guard !pending.isEmpty, AXIsProcessTrusted() else { return }
        let snapshots = pending.compactMap { try? WindowGroupMigration.snapshot([$0], displays: displays).first }
        let matches = WindowGroupMigration.resolve(snapshots, displays: displays,
                                                    localGroupNumbers: Set(snapshots.map(\.number)))
        var next = groupStore
        for match in matches.groups {
            guard let source = pending.first(where: { $0.number == match.number && $0.location == match.location }) else { continue }
            for (slot, resolved) in zip(source.members, match.members) {
                guard let waiting = slot.waitingApp, let item = resolved.app, item.windowID != nil,
                      relaunches[item.pid] == nil, next.owner(of: item.pid) == nil,
                      let group = next.destination(for: waiting.identity), group.id == source.id,
                      let restored = group.returning(item) else { continue }
                next.submit(restored)
            }
        }
        guard next.groups != groups else { return }
        groupStore = next
        groupsChanged()
    }

    func portableGroups() throws -> [PortableWindowGroup] {
        let active = try WindowGroupMigration.snapshot(groups, displays: connectedDisplays)
        let numbers = Set(active.map(\.number))
        return (active + waitingGroups.filter { !numbers.contains($0.number) }).sorted { $0.number < $1.number }
    }

    func scheduleProfileSave() {
        guard profiles != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            self?.saveProfile()
        }
    }

    func saveProfile() {
        guard let profiles, !profileDisplays.isEmpty,
              Set(connectedDisplays.map(\.id)) == Set(profileDisplays.map(\.id)) else { return }
        do {
            let snapshot = try portableGroups()
            profiles.save(snapshot, displays: profileDisplays)
        } catch {
            // During hot unplug or process termination, retain the last complete snapshot.
            return
        }
    }

    /// Validate the complete batch before committing any of the five preference modules.
    func prepareGroupImport(_ incoming: [PortableWindowGroup]) throws -> (apply: () -> Void, summary: String) {
        let displays = connectedDisplays
        guard !isBusy, Set(displays.map(\.id)) == Set(profileDisplays.map(\.id)) else {
            throw PortableConfigurationError.invalidWindowGroup("正在切换屏幕或调整窗口，请稍后重试。")
        }
        let result = WindowGroupMigration.resolve(incoming, displays: displays)
        var next = groupStore
        try next.reconnect(result.groups)
        let applied = Set(result.groups.map(\.number))
        var waiting = waitingGroups.filter { !applied.contains($0.number) }
        // A snapshot from another office must not occupy a slot on the
        // laptop-only profile. Keep only groups that belong to this setup.
        let names = Set(displays.map { WindowGroupMigration.displayName($0) })
        for pending in result.deferred where names.contains(pending.displayName) {
            if !waiting.contains(where: { $0.number == pending.number }),
               !next.groups.contains(where: { $0.number == pending.number }) { waiting.append(pending) }
        }
        next.reserve(Set(waiting.map(\.number)))
        return ({ [weak self] in
            guard let self else { return }
            self.waitingGroups = waiting
            self.pendingProfileNumbers.subtract(applied)
            self.groupStore = next
            if !result.groups.isEmpty {
                self.undoBatch = nil
                self.activeWorkspacePreview = nil
                self.lastWorkspaceReceipt = nil
                self.step = .active
            }
            self.layoutSwitcherWindow()
            self.saveProfile()
        }, result.summary)
    }
}

extension WindowGatherController {
    func cancelRelaunches() {
        for entry in relaunches.values { entry.task?.cancel() }
        relaunches.removeAll()
    }

    // Only observed launches are eligible. Activation can retry a slow or
    // initially windowless launch, but cannot pull in a pre-existing process.
    func scheduleReturn(_ pid: pid_t) {
        guard let entry = relaunches[pid], entry.task == nil,
              let app = NSRunningApplication(processIdentifier: pid), let identity = WindowAppIdentity(app),
              let launch = WorkspaceWindowMove.launchIdentity(app) else { return }
        let groupID = entry.group
        relaunches[pid]?.task = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.relaunches[pid]?.task = nil } }
            var attempts = 0
            for delay in [350, 450, 700, 1000, 1500, 2000, 3000, 4000, 5000] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self else { return }
                guard !app.isTerminated, self.owner(of: pid) == nil,
                      let group = self.groupStore.destination(for: identity), group.id == groupID else {
                    self.relaunches[pid] = nil
                    return
                }
                guard !self.isBusy, !self.isPreviewingStage, !app.isHidden, app.activationPolicy == .regular,
                      app.isFinishedLaunching, AXIsProcessTrusted() else { continue }
                let name = app.localizedName ?? group.waitingApps.first { $0.identity == identity }?.name ?? "应用"
                let resolved = await Task.detached(priority: .utility) {
                    await WindowGatherPlacement.SingleWindowMove.resolveReturn(
                        pid: pid, name: name, identity: identity, launch: launch, into: group)
                }.value
                guard !Task.isCancelled, !app.isTerminated, WorkspaceWindowMove.launchIdentity(app) == launch else { return }
                guard let (move, window) = resolved, !self.isBusy, !self.isPreviewingStage, !app.isHidden,
                      self.owner(of: pid) == nil, self.groupStore.destination(for: identity) == group,
                      let display = self.returnDisplay(for: group) else { continue }
                guard !NSWorkspace.shared.runningApplications.contains(where: {
                    !$0.isTerminated && $0.activationPolicy == .regular && $0.processIdentifier != pid &&
                        WindowAppIdentity($0) == identity
                }) else { return }

                if await self.returnWindow(window, using: move, app: app, launch: launch, on: display) {
                    self.relaunches[pid] = nil
                    return
                }
                // Allow an initializing window one more placement attempt.
                attempts += 1
                if attempts == 2 { return }
            }
        }
    }

    private func returnDisplay(for group: WindowGatherGroup) -> MenuBarDisplay? {
        let displays = connectedDisplays
        guard Set(displays.map(\.id)) == Set(profileDisplays.map(\.id)),
              let display = displays.first(where: { $0.id == group.location.displayID }) else { return nil }
        if let space = group.location.spaceID,
           !WindowGatherSpaceManager.listSpaces(for: display.id).contains(where: { $0.spaceID == space }) { return nil }
        return display
    }

    private func returnWindow(_ window: WindowGatherPlacement.Window, using move: WindowGatherPlacement.SingleWindowMove,
                              app: NSRunningApplication, launch: Date, on display: MenuBarDisplay) async -> Bool {
        isBusy = true
        defer { isBusy = false; groupsChanged() }
        let pid = move.item.pid
        let result = await WindowGatherPlacement.place(.init(accessible: [window], offSpace: []),
            in: move.target, frame: stageAXFrame(for: move.target, on: display), on: display, policy: .confirmedWindow)
        // Placement refreshes AX proxies when a window changes Spaces. Use the
        // frame from the verified destination proxy, not the old source proxy.
        guard !Task.isCancelled, !app.isTerminated, WorkspaceWindowMove.launchIdentity(app) == launch,
              move.confirms(result.placed, live: group(id: move.original.id)),
              returnDisplay(for: move.target)?.bounds == display.bounds,
              let stage = WindowGatherStage.current(on: display.id), let frame = result.frames[pid],
              move.accepts(frame, on: display, stage: stage) else { return false }
        var restored = move.target
        if app.isActive { restored.bringToFront(pid) }
        groupStore.submit(restored)
        if editingGroupID == restored.id {
            selectedPIDs.insert(pid)
            refreshDiscovery()
            draftLayout.assign(pid, to: restored.layout.region(for: pid))
        }
        return true
    }
}

extension WindowGatherController {
    /// Coalesce screen, Space and activation notifications while Dock settles.
    /// Only touch a group's original window, without activating it.
    func scheduleDockFit() {
        dockTask?.cancel()
        guard !groups.isEmpty else {
            previousStages.removeAll()
            return
        }
        dockTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return }
            guard let self, !self.isBusy, AXIsProcessTrusted() else { return }
            await self.fitVisibleGroups()
        }
    }

    private func fitVisibleGroups() async {
        let displays = connectedDisplays
        guard Set(displays.map(\.id)) == Set(profileDisplays.map(\.id)) else { return }
        let dock = WindowDockGeometry.dockFrame()
        let ids = Set(groups.map(\.id))
        previousStages = previousStages.filter { ids.contains($0.key) }
        for group in groups where isVisible(group) {
            guard let display = displays.first(where: { $0.id == group.location.displayID }) else { continue }
            let stage = WindowGatherStage(display: display, dock: dock)
            let prior = previousStages[group.id]
            guard prior != stage else { continue }
            let observed = WindowGatherAX.serverWindows(for: Set(group.apps.map(\.pid)))
            let target = stage.frame(for: group, display: display)
            for item in group.apps {
                guard !Task.isCancelled, !isBusy, self.group(id: group.id) == group, isVisible(group) else { return }
                let candidates = observed[item.pid, default: []]
                guard let id = item.windowID, let current = candidates.first(where: { $0.id == id && $0.onScreen }),
                      stage.screen.contains(CGPoint(x: current.frame.midX, y: current.frame.midY)),
                      group.location.spaceID.map({ WindowGatherPlacement.belongs(item, to: $0, on: display) }) ?? true else { continue }
                let slot = group.frame(for: item.pid, in: target)
                let wasTiled = prior.map {
                    WindowGatherAX.matches(current.frame, intended: group.frame(for: item.pid, in: $0.frame(for: group, display: display)))
                } ?? false
                let overlapsDock = dock.map { display.bounds.contains($0) && $0.intersects(current.frame) } ?? false
                guard wasTiled || overlapsDock,
                      !stage.usable.contains(current.frame) || !WindowGatherAX.matches(current.frame, intended: slot),
                      let element = WindowGatherAX.windows(for: item.pid).first(where: {
                          WindowGatherAX.windowID(of: $0, candidates: candidates) == id
                      }), !WindowGatherAX.isMinimized(element), !WindowGatherAX.isFullscreen(element),
                      let actual = WindowGatherAX.frame(of: element),
                      WindowGatherAX.matches(actual, intended: current.frame) else { continue }
                await stage.place(slot, on: element)
            }
            guard !Task.isCancelled else { return }
            previousStages[group.id] = stage
        }
    }
}

extension WindowGatherController {
    func moveShakenWindow(_ item: GatheredAppItem, to groupID: UUID) {
        guard !isBusy, !isPreviewingStage else { return reportShakenMove("正在调整窗口，请稍后重试。") }
        guard AXIsProcessTrusted() else { return reportShakenMove("请先授予 XTools 辅助功能权限。") }
        guard let destination = group(id: groupID) else { return reportShakenMove("目标分组已解散。") }
        guard let display = display(for: destination.location.displayID) else {
            return reportShakenMove("目标显示器已断开。")
        }
        guard item.pid != getpid(), let move = WindowGatherPlacement.ShakenMove(item: item, into: destination),
              let app = NSRunningApplication(processIdentifier: item.pid), !app.isTerminated, !app.isHidden,
              let launch = WorkspaceWindowMove.launchIdentity(app) else {
            return reportShakenMove("原窗口已不可用，请重新选择。")
        }
        isBusy = true
        dockTask?.cancel()
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isBusy = false
                self.groupsChanged()
            }
            @MainActor func stillValid() -> Bool {
                !Task.isCancelled && AXIsProcessTrusted() && !app.isTerminated && !app.isHidden &&
                    WorkspaceWindowMove.launchIdentity(app) == launch &&
                    self.group(id: groupID) == destination && self.display(for: display.id)?.bounds == display.bounds
            }
            // Resolve the exact window while its source desktop is still visible.
            guard let window = await Task.detached(priority: .userInitiated, operation: { move.exactWindow() }).value,
                  stillValid() else {
                return self.reportShakenMove("原窗口无法移动。请确认它仍在当前桌面且未最小化或全屏。")
            }
            if !self.isVisible(destination), !(await self.visit(destination.location, on: display)) {
                return self.reportShakenMove(self.statusNotice ?? "无法切换到目标桌面。")
            }
            guard stillValid(), self.isVisible(destination),
                  WindowGatherAX.serverWindows(for: [item.pid])[item.pid]?.contains(where: { $0.id == item.windowID }) == true else {
                return self.reportShakenMove("窗口、分组或目标桌面已变化，请重试。")
            }
            let stage = self.stageAXFrame(for: move.target, on: display)
            let result = await WindowGatherPlacement.place(.init(accessible: [window], offSpace: []),
                in: move.target, frame: stage, on: display, policy: .confirmedWindow)
            guard move.confirms(result.placed, live: self.group(id: groupID)) else {
                return self.reportShakenMove(result.issues[item.pid] ?? "未能移入目标分组，已保留原分组。")
            }
            // A proxy may change across Spaces. Raise only the verified destination window.
            guard let moved = await Task.detached(priority: .userInitiated, operation: { move.exactWindow() }).value,
                  stillValid(), self.isVisible(destination),
                  let live = WindowGatherStage.current(on: display.id),
                  let actual = WindowGatherAX.frame(of: moved.element), move.accepts(actual, on: display, stage: live),
                  destination.location.spaceID.map({ WindowGatherPlacement.belongs(item, to: $0, on: display) }) ?? true else {
                return self.reportShakenMove("无法确认窗口已移到目标桌面的可用区域，已保留原分组。")
            }
            self.groupStore.submit(move.target)
            WindowGatherAX.bringApplicationToFront(pid: item.pid)
            WindowGatherAX.raise(moved.element)
            app.activate()
            self.switchers[groupID]?.orderFrontRegardless()
            let message = "已将「\(item.name)」移入\(destination.name)。"
            self.statusNotice = message
            if !result.constrained.isEmpty { self.reportShakenMove(message + "窗口大小受应用限制。") }
        }
    }

    private func reportShakenMove(_ message: String) {
        statusNotice = message
        onShakenWindowFeedback?(message)
    }
}
