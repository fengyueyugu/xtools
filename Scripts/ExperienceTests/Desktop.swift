import AppKit

extension ExperienceTests {
    static func workspaceDisplay(_ id: String, width: CGFloat) -> MenuBarDisplay {
        let rect = CGRect(x: 0, y: 0, width: width, height: 900)
        return MenuBarDisplay(id: id, name: id, frame: rect, visibleFrame: rect, bounds: rect, barHeight: 24, rightOfNotch: nil)
    }

    static func undoEligibility() {
        let stamp = Date()
        let original = CGRect(x: 10, y: 20, width: 600, height: 400)
        let applied = CGRect(x: 60, y: 90, width: 480, height: 480)
        let move = WorkspaceWindowMove(pid: 99, bundleID: "fixture", launch: stamp, windowID: 9,
                                       original: original, applied: applied)
        func eligible(_ id: CGWindowID = 9, delta: Double = 0, launch: Date? = nil, minimized: Bool = false, fullscreen: Bool = false) -> Bool {
            move.accepts(pid: 99, bundle: "fixture", launched: launch ?? stamp, id: id,
                         frame: applied.offsetBy(dx: delta, dy: 0), minimized: minimized, fullscreen: fullscreen)
        }
        check(eligible() && !eligible(10) && !eligible(delta: 2) && !eligible(launch: stamp.addingTimeInterval(2))
              && !eligible(minimized: true) && !eligible(fullscreen: true), "撤销仅作用于同进程、同实例且未手动移动的窗口")
        let location = WindowGatherLocation(displayID: "screen", spaceID: 1)
        var store = WindowGatherGroups()
        let first = GatheredAppItem(pid: 99, name: "Demo", preferredTitle: "", windowID: 9)
        let second = GatheredAppItem(pid: 100, name: "Other", preferredTitle: "", windowID: 10)
        var old = store.create(at: location, customFrame: nil, mode: .maximized, layout: WindowGatherLayout())
        old.replaceApps(with: [first, second])
        store.submit(old)
        var group = store.create(at: location, customFrame: nil, mode: .tiled, layout: WindowGatherLayout())
        group.replaceApps(with: [first])
        store.submit(group)
        let batch = WorkspaceUndoBatch(group: group, moves: [move], previous: [old], resulting: store.groups,
                                       displays: [], spaces: [:], deadline: 30)
        batch.reconcile(&store, moved: [99])
        check(store.groups == [old], "撤销后恢复原分组中的成员和布局")
    }

    /// The isolated template contains only the unique bundle launched by this test.
    static func exerciseWindow(at url: URL) async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        guard AXIsProcessTrusted(), let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
              id.hasPrefix("local.xtools.fixture."), let executable = bundle.executableURL else {
            throw CocoaError(.fileReadNoPermission)
        }
        let child = Process()
        child.executableURL = executable
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let pid = child.processIdentifier
        let controller = WindowGatherController(workspaceStore: WorkspaceTemplateStore(
            directory: url.deletingLastPathComponent().appendingPathComponent("workspace")))
        defer { controller.stop() }
        let template = WorkspaceTemplate(name: "测试", apps: [.init(bundleID: id, displayName: "验收窗口", regionIndex: 0)],
                                         layout: .init(mode: .tiled, preset: .columns, columns: [0.53], row: 0.5))
        try controller.replaceWorkspaceTemplates([template])
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(100))
            if NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == id,
               !WindowGatherAX.windows(for: pid).isEmpty { break }
        }
        guard child.isRunning, controller.showWorkspacePreview(id: template.id),
              let plan = controller.activeWorkspacePreview, plan.items.count == 1,
              plan.items.first?.selectedPID == pid, let window = WindowGatherAX.windows(for: pid).first,
              let original = WindowGatherAX.frame(of: window) else {
            print("Could not verify fixture PID and AX window, no windows moved")
            exit(1)
        }
        let receipt = await controller.restoreWorkspace(plan)
        guard let placed = WindowGatherAX.frame(of: window), !WindowGatherAX.matches(placed, intended: original),
              controller.undoBatch?.moves.count == 1 else {
            print("Unexpected placement", receipt.summary, receipt.results.map { $0.detail ?? "" })
            print("frame", original, WindowGatherAX.frame(of: window) as Any, "undo records", controller.undoBatch?.moves.count as Any)
            print("Has launch date:", NSRunningApplication(processIdentifier: pid)?.launchDate != nil)
            exit(1)
        }
        await controller.undoWorkspaceMove()
        guard let restored = WindowGatherAX.frame(of: window), WindowGatherAX.matches(restored, intended: original),
              controller.undoBatch == nil, child.isRunning else {
            print("Undo failed", controller.statusNotice ?? "")
            exit(1)
        }
        print("PASS fixture restore + undo", original, placed, restored)
        guard controller.showWorkspacePreview(id: template.id), let retry = controller.activeWorkspacePreview,
              retry.items.first?.selectedPID == pid else { throw CocoaError(.fileReadUnknown) }
        _ = await controller.restoreWorkspace(retry)
        let adjusted = original.offsetBy(dx: 15, dy: 15)
        guard await WindowGatherAX.placeFrame(adjusted, on: window) else { throw CocoaError(.fileWriteUnknown) }
        await controller.undoWorkspaceMove()
        guard let actual = WindowGatherAX.frame(of: window), WindowGatherAX.matches(actual, intended: adjusted) else {
            print("Manual adjustment was overwritten")
            exit(1)
        }
        print("PASS manual adjustment preserved, test app still running")
    }

    static func displayFallback() {
        let internalDisplay = workspaceDisplay("internal", width: 1500)
        let external = workspaceDisplay("external", width: 2160)
        var displays = [internalDisplay, external]
        let processes = [110, 120].map { WorkspaceRunningProcess(pid: pid_t($0), bundleID: "test.duplicate", name: "B") }
        let env = WorkspaceRestoreEnvironment(displays: { displays }, runningProcesses: { processes },
            installedAppURL: { _ in URL(fileURLWithPath: "/tmp/NotLaunched.app") },
            openApplication: { _, _ in check(false, "预览不得启动应用") })
        let planner = WorkspaceRestorePlanner(environment: env)
        let template = WorkspaceTemplate(name: "fixture", apps: [
            .init(bundleID: "test.duplicate", displayName: "B", regionIndex: 0),
            .init(bundleID: "test.other", displayName: "A", regionIndex: 1)
        ], layout: .init(mode: .tiled, preset: .columns, columns: [0.62], row: 0.5), preferredDisplayID: external.id)
        var plan = planner.preview(template)
        plan.items[0].selectedPID = 120
        plan.items[1].shouldLaunch = false
        displays = [internalDisplay]
        let next = planner.refreshIfDisplayDisconnected(plan, invocationDisplayID: internalDisplay.id)
        check(next.targetDisplay == internalDisplay && next.id != plan.id, "拔屏后重新确认")
        check(next.items[0].selectedPID == 120 && !next.items[1].shouldLaunch, "拔屏保留选定进程和不启动偏好")
        displays = [workspaceDisplay("internal", width: 1220)]
        let resized = planner.refreshIfDisplayDisconnected(next)
        check(resized.id != next.id && resized.targetDisplay?.frame.width == 1220, "同屏可用范围变化后重新确认")
    }
}
