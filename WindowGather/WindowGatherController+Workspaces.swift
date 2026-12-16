import AppKit
import ApplicationServices
import Foundation

extension WindowGatherController {
    func reloadWorkspaceTemplates() {
        do {
            workspaceTemplates = try workspaceStore.load()
            workspaceError = nil
        } catch {
            workspaceError = error.localizedDescription
        }
    }

    func replaceWorkspaceTemplates(_ templates: [WorkspaceTemplate]) throws {
        try workspaceStore.replaceAll(templates)
        workspaceTemplates = templates
        workspaceError = nil
    }

    func previewSaveGroupAsWorkspace(_ groupID: UUID) -> WorkspaceCaptureResult? {
        guard let group = group(id: groupID),
              let disp = availableDisplays.first(where: { $0.id == group.location.displayID })
                ?? NSScreen.screens.compactMap(MenuBarDisplay.init(screen:)).first(where: { $0.id == group.location.displayID }) else {
            return nil
        }
        return WorkspaceLayoutMapping.capture(group: group, display: disp)
    }

    @discardableResult
    func saveGroupAsWorkspace(_ groupID: UUID, name: String) throws -> WorkspaceCaptureResult {
        guard let captured = previewSaveGroupAsWorkspace(groupID) else {
            throw WorkspaceTemplateError.storageFailed("找不到对应的汇聚分组或显示器。")
        }
        let template = captured.makeTemplate(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        var next = workspaceTemplates
        next.append(template)
        try replaceWorkspaceTemplates(next)
        return captured
    }

    func deleteWorkspaceTemplate(_ id: UUID) throws {
        let next = workspaceTemplates.filter { $0.id != id }
        try replaceWorkspaceTemplates(next)
        if activeWorkspacePreview?.template.id == id {
            activeWorkspacePreview = nil
        }
    }

    @discardableResult
    func showWorkspacePreview(id: UUID, invocationDisplayID: String? = nil) -> Bool {
        guard !isBusy else { return false }
        reloadWorkspaceTemplates()
        guard let template = workspaceTemplates.first(where: { $0.id == id }) else {
            workspaceError = "未找到对应的工作区模板，请在窗口汇聚页重新绑定。"
            return false
        }
        refreshDiscovery()
        let plan = workspacePlanner.preview(
            template,
            invocationDisplayID: invocationDisplayID ?? workbenchDisplayID ?? availableDisplays.first?.id
        )
        activeWorkspacePreview = plan
        lastWorkspaceReceipt = nil
        workspaceError = nil
        onOpenWorkbench?(plan.targetDisplay)
        return true
    }

    func updateWorkspacePreviewDisplay(_ displayID: String) {
        guard !isBusy, let current = activeWorkspacePreview else { return }
        activeWorkspacePreview = workspacePlanner.replan(
            current,
            invocationDisplayID: workbenchDisplayID,
            preferredDisplayOverrideID: displayID
        )
    }

    func cancelWorkspacePreview() {
        guard !isBusy else { return }
        activeWorkspacePreview = nil
    }

    private func rememberWorkspaceMove(group: WindowGatherGroup, moves: [WorkspaceWindowMove], before: [WindowGatherGroup]) {
        undoExpiry?.cancel()
        undoBatch = nil
        guard !moves.isEmpty else { return }
        let displays = NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
        let spaces = currentWorkspaceSpaces(displays)
        let batch = WorkspaceUndoBatch(group: group, moves: moves, previous: before, resulting: groups,
            displays: displays, spaces: spaces, deadline: ProcessInfo.processInfo.systemUptime + 30)
        undoBatch = batch
        undoExpiry = Task { [weak self, id = batch.id] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            if self?.undoBatch?.id == id { self?.undoBatch = nil }
        }
    }

    private func currentWorkspaceSpaces(_ displays: [MenuBarDisplay]) -> [String: Int] {
        var spaces: [String: Int] = [:]
        for display in displays { spaces[display.id] = WindowGatherSpaceManager.currentSpaceID(for: display.id) }
        return spaces
    }

    func undoWorkspaceMove() async {
        guard !isBusy, let batch = undoBatch else { return }
        undoExpiry?.cancel()
        undoBatch = nil
        let screens = NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
        guard ProcessInfo.processInfo.systemUptime < batch.deadline, screens == batch.displays,
              currentWorkspaceSpaces(screens) == batch.spaces, batch.unchanged(groupStore.group(id: batch.group.id)),
              AXIsProcessTrusted() else {
            statusNotice = "布局、桌面或权限已变化，未移动窗口。"
            return
        }
        isBusy = true
        var moved = Set<pid_t>()
        for movement in batch.moves {
            guard !Task.isCancelled, AXIsProcessTrusted(), screens == NSScreen.screens.compactMap(MenuBarDisplay.init(screen:)),
                  currentWorkspaceSpaces(screens) == batch.spaces, groupStore.owner(of: movement.pid)?.id == batch.group.id,
                  ProcessInfo.processInfo.systemUptime < batch.deadline else { continue }
            let ok = await Task.detached(priority: .userInitiated) {
                let windows = WindowGatherAX.serverWindows(for: [movement.pid])
                guard windows[movement.pid]?.contains(where: { $0.id == movement.windowID && $0.onScreen }) == true else { return false }
                return await movement.undo()
            }.value
            if ok { moved.insert(movement.pid) }
        }
        batch.reconcile(&groupStore, moved: moved)
        isBusy = false
        groupsChanged()
        lastWorkspaceReceipt = nil
        statusNotice = "已撤销 \(moved.count) 个窗口的位置调整，跳过 \(batch.moves.count - moved.count) 个已变化或不可用的窗口。已启动的应用保持打开。"
    }

    func restoreWorkspace(_ confirmed: WorkspaceRestorePlan) async -> WorkspaceRestoreReceipt {
        let taskID = UUID()
        guard activeRestoreTaskID == nil, !isBusy else {
            return WorkspaceRestoreReceipt(
                planID: confirmed.id,
                templateID: confirmed.template.id,
                templateName: confirmed.template.name,
                displayName: confirmed.targetDisplay?.name,
                compressed: false,
                results: [],
                summary: "已有窗口汇聚或工作区恢复操作正在进行。"
            )
        }
        activeRestoreTaskID = taskID
        isBusy = true
        defer {
            if activeRestoreTaskID == taskID { activeRestoreTaskID = nil }
            isBusy = false
            refreshDiscovery()
            layoutSwitcherWindow()
        }

        guard AXIsProcessTrusted() else {
            let receipt = WorkspaceRestoreReceipt(
                planID: confirmed.id,
                templateID: confirmed.template.id,
                templateName: confirmed.template.name,
                displayName: confirmed.targetDisplay?.name,
                compressed: false,
                results: confirmed.items.map {
                    WorkspaceRestoreAppResult(
                        bundleID: $0.entry.bundleID,
                        displayName: $0.entry.displayName,
                        pid: $0.selectedPID,
                        status: .noPermission,
                        detail: "缺少辅助功能权限"
                    )
                },
                summary: "恢复工作区需要辅助功能权限。"
            )
            lastWorkspaceReceipt = receipt
            statusNotice = receipt.summary
            return receipt
        }

        let liveDisplays = NSScreen.screens.compactMap(MenuBarDisplay.init(screen:))
        guard let targetDisplay = confirmed.targetDisplay.flatMap({ target in
            liveDisplays.first(where: { $0.id == target.id })
        }) else {
            let receipt = WorkspaceRestoreReceipt(
                planID: confirmed.id,
                templateID: confirmed.template.id,
                templateName: confirmed.template.name,
                displayName: confirmed.targetDisplay?.name,
                compressed: false,
                results: confirmed.items.map {
                    WorkspaceRestoreAppResult(
                        bundleID: $0.entry.bundleID,
                        displayName: $0.entry.displayName,
                        pid: $0.selectedPID,
                        status: .failed("目标显示器已断开"),
                        detail: "目标显示器已断开"
                    )
                },
                summary: "目标显示器已断开，请重新预览选择显示器。"
            )
            lastWorkspaceReceipt = receipt
            statusNotice = receipt.summary
            return receipt
        }

        if resolvingTargets { await targetTask?.value }
        let expectedWindows = previewTargets
        let intendedSpace = previewSpace
        func validTarget() -> Bool {
            !Task.isCancelled && !resolvingTargets && activeWorkspacePreview == confirmed && AXIsProcessTrusted() &&
                confirmed.targetDisplay == targetDisplay && self.display(for: targetDisplay.id) == targetDisplay &&
                WindowGatherSpaceManager.currentSpaceID(for: targetDisplay.id) == intendedSpace
        }
        func expired() -> WorkspaceRestoreReceipt {
            let reason = "显示器、桌面、权限或选择已变化，请重新预览。"
            let receipt = WorkspaceRestoreReceipt(planID: confirmed.id, templateID: confirmed.template.id,
                templateName: confirmed.template.name, displayName: targetDisplay.name, compressed: false,
                results: [], summary: reason)
            if activeWorkspacePreview?.id == confirmed.id {
                activeWorkspacePreview = workspacePlanner.replan(confirmed, invocationDisplayID: workbenchDisplayID,
                    preferredDisplayOverrideID: targetDisplay.id, notice: reason)
            }
            lastWorkspaceReceipt = receipt
            statusNotice = reason
            return receipt
        }
        guard validTarget() else { return expired() }
        let launchOutcomes = await workspacePlanner.launchConfirmedApps(in: confirmed, timeoutSeconds: 5.0)
        guard validTarget() else { return expired() }
        var resolvedPIDs: [String: pid_t] = [:]
        var skippedReasons: [String: String] = [:]

        for item in confirmed.items {
            switch item.state {
            case .running(let pid):
                if NSRunningApplication(processIdentifier: pid)?.isTerminated == false {
                    resolvedPIDs[item.entry.bundleID] = pid
                } else {
                    skippedReasons[item.entry.bundleID] = "应用已退出"
                }
            case .ambiguous:
                if let picked = item.selectedPID, NSRunningApplication(processIdentifier: picked)?.isTerminated == false {
                    resolvedPIDs[item.entry.bundleID] = picked
                } else {
                    skippedReasons[item.entry.bundleID] = "存在多个同标识进程，未选择目标实例"
                }
            case .launchable:
                if !item.shouldLaunch {
                    skippedReasons[item.entry.bundleID] = "已取消启动"
                } else if let outcome = launchOutcomes[item.entry.bundleID], let pid = outcome.pid {
                    resolvedPIDs[item.entry.bundleID] = pid
                } else {
                    skippedReasons[item.entry.bundleID] = launchOutcomes[item.entry.bundleID]?.error ?? "应用启动失败"
                }
            case .notInstalled:
                skippedReasons[item.entry.bundleID] = "本机未安装该应用"
            }
        }

        for (bundle, pid) in Array(resolvedPIDs) {
            guard let process = NSRunningApplication(processIdentifier: pid), !process.isTerminated,
                  process.bundleIdentifier == bundle else {
                resolvedPIDs.removeValue(forKey: bundle)
                skippedReasons[bundle] = "进程已变化，请重新确认"
                continue
            }
        }
        let resolvedLayout = WorkspaceLayoutMapping.resolve(
            confirmed.template,
            pidsByBundleID: resolvedPIDs,
            display: targetDisplay
        )

        let currentSpace = WindowGatherSpaceManager.currentSpaceID(for: targetDisplay.id)
        let onScreenInfo = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        var onScreenIDsByPID: [pid_t: Set<CGWindowID>] = [:]
        for entry in onScreenInfo {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let pidVal = entry[kCGWindowOwnerPID as String] as? Int32,
                  let winNum = entry[kCGWindowNumber as String] as? UInt32 else { continue }
            onScreenIDsByPID[pidVal, default: []].insert(CGWindowID(winNum))
        }

        var accessibleWindows: [WindowGatherPlacement.Window] = []
        var preIssues: [String: WorkspaceRestoreAppResult] = [:]

        for item in confirmed.items {
            guard let pid = resolvedPIDs[item.entry.bundleID] else {
                preIssues[item.entry.bundleID] = WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: nil,
                    status: .skipped(skippedReasons[item.entry.bundleID] ?? "已跳过"),
                    detail: skippedReasons[item.entry.bundleID]
                )
                continue
            }
            let candidates = WindowGatherAX.windows(for: pid)
            let onScreenSet = onScreenIDsByPID[pid] ?? []
            let matched = candidates.filter { elem in
                guard let wid = WindowGatherAX.windowID(of: elem) else { return false }
                return onScreenSet.contains(wid)
            }
            let nonFullscreen = matched.filter { !WindowGatherAX.isFullscreen($0) && !WindowGatherAX.isMinimized($0) }
            if matched.isEmpty {
                preIssues[item.entry.bundleID] = WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: pid,
                    status: .windowChanged,
                    detail: "当前桌面未找到可验证的普通窗口"
                )
                continue
            }
            if nonFullscreen.isEmpty {
                preIssues[item.entry.bundleID] = WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: pid,
                    status: .fullscreen,
                    detail: "窗口仍处于系统全屏"
                )
                continue
            }
            let chosen: AXUIElement
            if nonFullscreen.count == 1 {
                chosen = nonFullscreen[0]
            } else if let focused = WindowGatherAX.focusedOrMainWindow(for: pid),
                      let focusedID = WindowGatherAX.windowID(of: focused),
                      let exact = nonFullscreen.first(where: { WindowGatherAX.windowID(of: $0) == focusedID }) {
                chosen = exact
            } else {
                preIssues[item.entry.bundleID] = WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: pid,
                    status: .windowChanged,
                    detail: "检测到多个普通窗口，请先聚焦目标窗口后重试"
                )
                continue
            }

            let wid = WindowGatherAX.windowID(of: chosen)
            if item.selectedPID != nil {
                guard let target = expectedWindows[pid], target.id == wid,
                      let app = NSRunningApplication(processIdentifier: pid),
                      WorkspaceWindowMove.launchIdentity(app) == target.launch else {
                    preIssues[item.entry.bundleID] = WorkspaceRestoreAppResult(
                        bundleID: item.entry.bundleID, displayName: item.entry.displayName, pid: pid,
                        status: .windowChanged, detail: "目标窗口与预览不一致，请重新聚焦后重试")
                    continue
                }
            }
            let title = WindowGatherAX.title(of: chosen)
            let appItem = GatheredAppItem(pid: pid, name: item.entry.displayName, preferredTitle: title, windowID: wid,
                                          identity: .bundle(item.entry.bundleID))
            accessibleWindows.append(WindowGatherPlacement.Window(item: appItem, element: chosen))
        }

        guard validTarget() else { return expired() }
        let location = WindowGatherLocation(displayID: targetDisplay.id, spaceID: currentSpace)
        var group = groupStore.create(
            at: location,
            customFrame: resolvedLayout.customAppKitFrame,
            mode: resolvedLayout.mode,
            layout: resolvedLayout.layout
        )
        let stageAX = stageAXFrame(for: group, on: targetDisplay)
        let previousGroups = groupStore.groups
        let prepared = WindowGatherPlacement.Prepared(accessible: accessibleWindows, offSpace: [])
        let placeResult = await WindowGatherPlacement.place(
            prepared,
            in: group,
            frame: stageAX,
            on: targetDisplay,
            policy: .currentDesktopOnly
        )

        let placedByPID: [pid_t: GatheredAppItem] = Dictionary(uniqueKeysWithValues: placeResult.placed.map { ($0.pid, $0) })
        let constrainedNames = Set(placeResult.constrained)

        if !placeResult.placed.isEmpty {
            group.replaceApps(with: placeResult.placed)
            groupStore.submit(group)
            step = .active
            restoreRegionFronts(group)
            rememberWorkspaceMove(group: group, moves: placeResult.reversible, before: previousGroups)
        }

        var finalResults: [WorkspaceRestoreAppResult] = []
        for item in confirmed.items {
            if let pre = preIssues[item.entry.bundleID] {
                finalResults.append(pre)
                continue
            }
            guard let pid = resolvedPIDs[item.entry.bundleID] else { continue }
            if placedByPID[pid] != nil {
                let isConstrained = constrainedNames.contains(item.entry.displayName)
                finalResults.append(WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: pid,
                    status: isConstrained ? .constrained : .placed,
                    detail: isConstrained ? "受应用窗口最小/最大尺寸限制" : nil
                ))
            } else {
                let reason = placeResult.issues[pid] ?? "窗口未能完成摆放"
                finalResults.append(WorkspaceRestoreAppResult(
                    bundleID: item.entry.bundleID,
                    displayName: item.entry.displayName,
                    pid: pid,
                    status: .failed(reason),
                    detail: reason
                ))
            }
        }

        let ok = finalResults.filter(\.succeeded).count
        let receipt = WorkspaceRestoreReceipt(
            planID: confirmed.id,
            templateID: confirmed.template.id,
            templateName: confirmed.template.name,
            displayName: targetDisplay.name,
            compressed: resolvedLayout.compressed,
            results: finalResults,
            summary: "工作区「\(confirmed.template.name)」已恢复 \(ok)/\(finalResults.count) 个应用。"
        )
        lastWorkspaceReceipt = receipt
        statusNotice = receipt.summary
        activeWorkspacePreview = nil
        return receipt
    }
}
