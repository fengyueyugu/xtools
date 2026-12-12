import AppKit
import Carbon

private final class TestSlot: HotKeySlotRegistrar {
    var slot: UInt32?
    func register(chord: ShortcutChord, id: UInt32) -> OSStatus { slot = id; return noErr }
    func unregister(id: UInt32) { slot = nil }
}

extension ExperienceTests {
    static func resumeVideo() async throws {
        let controller = ShortRecordingController(durationLoader: { _ in 15 })
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let url = scratch.appendingPathComponent("recording.mp4")
        let token = controller.beginSession(stopStream: {}, finalize: {url})!
        controller.markFirstFrameArrived(token: token)
        controller.stop()
        for _ in 0..<80 where !controller.state.isReviewing { try await Task.sleep(for: .milliseconds(5)) }
        guard case .review(let id, _, _) = controller.state else { check(false, "应进入回看态"); return }
        let draft = ShortRecordingController.ReviewDraft(assetID: id, start: 2, end: 11, position: 8, savedURL: nil)
        controller.saveDraft(draft)
        controller.saveDraft(.init(assetID: UUID(), start: 0, end: 15, position: 0, savedURL: nil))
        check(controller.draft == draft, "保留裁剪范围与播放头，不接受其他素材的草稿")
        check(controller.beginExport(assetID: id) && !controller.beginExport(assetID: id), "同一时间只导出一份")
        controller.dismissReview()
        check(controller.state.isReviewing, "导出期间不可丢弃原片")
        controller.endExport()
        controller.dismissReview()
        check(controller.state == .idle && controller.draft == nil, "丢弃后清除草稿")
    }

    static func scrubAndRecord() {
        var sent: [(Double, Bool)] = []
        var completions: [@MainActor () -> Void] = []
        let scrub = RecordingScrubber()
        scrub.seek = { time, precise, done in
            sent.append((time, precise))
            completions.append(done)
        }
        for time in 0...200 { scrub.move(to: Double(time) / 10, final: false) }
        scrub.move(to: 21.234, final: true)
        check(sent.count == 1 && scrub.active, "快速拖动只允许一次定位在途")
        completions.removeFirst()()
        check(sent.count == 2 && sent.last?.0 == 21.234 && sent.last?.1 == true, "松手定位最后目标")
        scrub.reset()
        scrub.move(to: 9, final: true)
        completions.removeFirst()()
        check(scrub.active, "旧素材的完成回调不会覆盖新请求")
        completions.removeFirst()()
        check(!scrub.active, "定位任务已结束")
        let controller = ShortRecordingController()
        controller.beginSelecting()
        check(controller.state.actionTitle == "取消框选", "选区热键提示")
        controller.cancelSelection()
        let token = controller.beginSession(stopStream: {}, finalize: { throw CancellationError() })!
        check(controller.state.actionTitle == "取消准备", "准备阶段不显示正在采集")
        controller.markFirstFrameArrived(token: token)
        check(controller.state.actionTitle == "停止录制", "有效帧到达后显示停止")
        controller.stop(reason: .interrupted("test"))
        let review = ShortRecordingState.review(assetID: UUID(), url: URL(fileURLWithPath: "/dev/null"), duration: 10)
        check(review.actionTitle == "继续剪辑" && review.actionIcon == "scissors", "回看不显示录制中")
        check(CaptureHotKey.Purpose.recording != .capture, "录屏和截图热键独立")
    }

    static func freshShortcuts() async throws {
        let a = ShortcutRunningApp(id: "demo.A", pid: 7001, url: URL(fileURLWithPath: "/tmp/Example A.app"), name: "A", policy: .regular)
        let b = ShortcutRunningApp(id: "demo.B", pid: 7002, url: URL(fileURLWithPath: "/tmp/Example B.app"), name: "B", policy: .regular)
        let model = FrontAppShortcutModel(scanner: { app, _, _ in
            var report = ShortcutReport()
            report.appNames[app.id] = app.name
            return report
        })
        model.open(for: a)
        try await Task.sleep(for: .milliseconds(60))
        check(model.report?.appNames[a.id] == "A", "当前应用初次索引")
        model.open(for: b)
        check(model.report == nil && model.lastUpdatedAt == nil, "切换目标时清空前一应用的旧报告")
        try await Task.sleep(for: .milliseconds(60))
        model.close()
        check(model.report == nil && model.targetApp == nil, "关闭后仅留有限缓存")
    }

    static func targets() {
        let workspace = UUID()
        let rule = UUID()
        let expected: [(ShortcutReviewTarget, ToolPage)] = [
            (.screenshots, .screenshots), (.recording, .recording), (.actions, .settings),
            (.gesture(rule), .gestures), (.command(.recognizeRegion), .ocr),
            (.command(.showFrontAppShortcuts), .shortcuts), (.command(.repeatCapture), .screenshots),
            (.command(.toggleMenuBar), .menuBar),
            (.command(.restoreWorkspace(workspace)), .windowGather)
        ]
        for (target, page) in expected {
            check(ToolModel.destination(target) == page, "定位到所属功能")
        }
        check(Set(expected.map { $0.0.row }).count == expected.count, "配置行唯一")
        let actions = (0..<8).map { i in QuickAction(String(i), "任务" + String(i), "tray") {} }
        let initial = QuickAction.matches(actions, query: "", pinned: "7")
        check(initial.count == 5 && initial.first?.id == "7", "上下文首屏五项且固定优先")
        check(QuickAction.matches(actions, query: "任务6", pinned: "7").first?.id == "6", "搜索未展示项")
        let menuActions = [
            QuickAction(ShortcutReviewTarget.menuBar.row, MenuBarLabels.feature, "menubar.rectangle", target: .menuBar) {},
            QuickAction("page.menuBar", MenuBarLabels.options, "menubar.rectangle") {}
        ]
        check(ToolPage.menuBar.title == "状态栏图标" && ToolPage.menuBar.title == ShortcutReviewTarget.menuBar.title, "入口与快捷键名称一致")
        check(QuickAction.matches(menuActions, query: "菜单栏设置", pinned: "").map(\.id) == ["page.menuBar"], "旧配置页名称仍可搜到")
        check(QuickAction.matches(menuActions, query: "展开菜单栏图标", pinned: "").map(\.id) == ["command.toggleMenuBar"], "旧操作名称仍可搜到")
        for query in ["状态栏图标", "展开隐藏图标", "隐藏图标"] {
            check(QuickAction.matches(menuActions, query: query, pinned: "").count == 2, "新旧名称均可选择执行或配置")
        }
    }

    static func suppressedPress() throws {
        let suite = "xtools.experience.keys." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let slots = TestSlot()
        var secure = true
        var consumed = false
        let keys = ToolCommandHotKeys(defaults: defaults, registrar: slots,
            routeRecording: { _, _, _ in consumed }, secureInputProvider: { secure })
        try keys.replace([.init(command: .repeatCapture, chord: ShortcutChord(keyCode: 8, modifiers: .control))])
        var calls = 0
        keys.onTrigger = { _ in calls += 1 }
        func send(_ down: Bool) {
            keys.handleSlotEvent(id: slots.slot!, isDown: down, timestamp: ProcessInfo.processInfo.systemUptime)
        }
        send(true)
        secure = false
        send(true)
        send(false)
        check(calls == 0, "安全输入期间按下，恢复后不补触发")
        consumed = true
        send(true)
        consumed = false
        send(true)
        send(false)
        check(calls == 0, "录入期间按下，结束后不补触发")
        send(true)
        send(true)
        send(false)
        check(calls == 1, "再次独立按下触发一次")
        keys.shutdown()
    }
}
