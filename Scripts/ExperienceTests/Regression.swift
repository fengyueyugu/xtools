import AppKit
import Foundation

@main @MainActor struct ExperienceTests {
    static var failures = [String]()

    static func check(_ condition: Bool, _ name: String) {
        if !condition { failures.append(name); print("FAIL · \(name)") }
    }

    static func sample(_ width: Int = 128, _ height: Int = 128) throws -> CaptureResult {
        let ctx = try CaptureRaster.context(width: width, height: height)
        ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.4, blue: 0.85, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return CaptureResult(image: ctx.makeImage()!, mode: .area, format: "png", file: nil, displayID: nil)
    }

    static func masked(_ before: CaptureResult) throws -> CaptureResult {
        let cover = CaptureMark(tool: .cover, start: CGPoint(x: 8, y: 8), end: CGPoint(x: 120, y: 120))
        let draft = try CaptureEditDocument(image: before.image, size: CGSize(width: 128, height: 128), marks: [cover])
        return CaptureResult(id: before.id, image: try draft.rendered(), mode: .area, format: "png", file: nil,
                             displayID: nil, editDocument: draft, isEdited: true)
    }

    static func shelf() async throws {
        let store = ShelfStore(maxItems: 1)
        let drag = ShelfFileDrag()
        defer { store.cleanupSession(); drag.cleanupAllLeases() }
        let original = try sample()
        let first = try store.addCapture(original)
        let restored = try await store.imageForPin(id: first.id)
        check(restored.id == original.id && restored.revision == original.revision && store.containsImage(restored),
              "从暂存架重新钉图保留标识与修订号")
        let originalBytes = try Data(contentsOf: first.fileURL)
        let accepted = try drag.begin(items: store.validatedItems())
        drag.complete(leaseID: accepted.id, accepted: true)
        let newer = try masked(original)
        let expected = try CaptureRaster.encode(newer.image, format: "png")
        let second = try store.addCapture(newer)
        check(!store.containsImage(restored) && store.containsImage(newer), "仅当前修订版免去关闭提示")
        let latest = try drag.begin(items: store.validatedItems())
        check(second.id == first.id && store.items.count == 1, "修订替换不占额外位置")
        check(try Data(contentsOf: latest.urls[0]) == expected && expected != originalBytes, "遮盖后交付新版")
        check(try Data(contentsOf: accepted.urls[0]) == originalBytes, "不修改此前已交付的副本")
        let same = try store.addCapture(newer.saving(to: second.fileURL))
        check(same.fileURL == second.fileURL, "另存不导致同版重复入架")
        drag.complete(leaseID: latest.id, accepted: false)
    }

    static func cancellation() async throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let before = pb.changeCount
        let controller = CaptureOCRController { _ in
            try await Task.sleep(for: .milliseconds(60))
            return [CaptureTextLine(text: "demo", boundingBox: .zero, confidence: 1)]
        }
        let preview = CaptureOCRPreview(pasteboardProvider: { pb },
                                         currentGenerationProvider: { [weak controller] in controller?.currentGeneration ?? 0 })
        controller.onBeginRecognizing = { preview.presentLoading(request: $0) }
        controller.onPublishPreview = { preview.present(request: $0, lines: $1) }
        controller.onDismissPreview = { preview.dismiss(restoreFocus: false) }
        controller.submit(image: try sample().image, source: .region)
        check(preview.isOpen, "OCR 先出现加载反馈")
        preview.windowWillClose(Notification(name: NSWindow.willCloseNotification))
        try await Task.sleep(for: .milliseconds(150))
        check(!preview.isOpen && pb.changeCount == before, "关闭 OCR 后迟到结果不再打开预览")
        controller.cancel()
    }

    static func pairAndFeed() async throws {
        let store = ShelfStore(maxItems: 2)
        let drag = ShelfFileDrag()
        defer { store.cleanupSession(); drag.cleanupAllLeases() }
        let first = try sample()
        let second = try masked(first)
        let text = " # 工单\n  复现步骤"
        try await store.stage(first, text: text)
        let urls = try drag.begin(items: store.validatedItems()).urls
        check(urls.count == 2 && store.selection.count == 2, "图文同时选中")
        check(try String(contentsOf: urls[1], encoding: .utf8) == text, "保留用户校对与缩进")
        store.invalidateEarlierVersions(of: second)
        check(store.validatedItems().isEmpty, "修订立即撤销旧图与旧文字的交付资格")
        try await store.stage(second)
        check(store.items.count == 1 && store.validatedItems().count == 1, "新版不复用旧文字")
        try await store.stage(second, text: "修订后")
        do {
            try await store.stage(first, text: text)
            check(false, "迟到的旧图不能覆盖已更新成品")
        } catch ShelfError.staleRevision {}
        if let staged = store.items.first {
            try Data("changed".utf8).write(to: staged.fileURL, options: .atomic)
            check(!store.validatedItems().contains(where: { $0.id == staged.id }), "被替换的临时成品不得交付")
        }
        let saturated = ShelfStore(maxItems: 1)
        defer { saturated.cleanupSession() }
        do {
            try await saturated.stage(first, text: text)
            check(false, "架满拒绝整批交付")
        } catch ShelfError.itemLimitExceeded { check(saturated.isEmpty, "架满时零部分写入") }
        let feed = """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
        <sparkle:version>100</sparkle:version><sparkle:shortVersionString>0.1.98</sparkle:shortVersionString>
        <enclosure url="https://example.invalid/x.zip"/></item></channel></rss>
        """
        check(ReleaseFeed.parse(Data(feed.utf8)).kind == .available(version: "0.1.98", build: 100), "读取实际 appcast 结构")
        if case .failed = ReleaseFeed.parse(Data("<html/>".utf8)).kind {} else { check(false, "拒绝错误页") }
    }

    static func update() async throws {
        let suite = "xtools.audit." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        for url in [nil, "file:///missing-xtools-local-test.xml"] as [String?] {
            let c = OnlineUpdateController(defaults: defaults, feedURL: url)
            c.start()
            c.checkNow()
            try await Task.sleep(for: .milliseconds(50))
            check(!c.phase.label.contains("已是最新"), "缺失或无效渠道不能声称最新")
            c.stop()
        }
    }

    static func main() async throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--window-smoke" {
            try await exerciseWindow(at: URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }
        if CommandLine.arguments.contains("--measure-shelf") { try await measureShelf(); return }
        if CommandLine.arguments.contains("--gallery") { try await workbench(); return }
        NSApplication.shared.setActivationPolicy(.prohibited)
        for mode in CaptureMode.allCases {
            let options = CaptureOptions(mode: mode, format: "png", delay: 0, sound: false, shadow: false, cursor: false)
            check(options.waitNanoseconds == (mode.usesSelection ? 0 : 220_000_000), "仅系统截图保留隐藏缓冲")
            var timer = options
            timer.delay = 3
            check(timer.waitNanoseconds - options.waitNanoseconds == 3_000_000_000, "保留用户倒计时")
        }
        try await shelf()
        try await pairAndFeed()
        try await cancellation()
        try await update()
        try await presentationAndPair()
        try scrollingUndo()
        try compactRecall()
        try suppressedPress()
        scrubAndRecord()
        try await resumeVideo()
        try await freshShortcuts()
        targets()
        quietApps()
        displayFallback()
        undoEligibility()
        if !failures.isEmpty { exit(1) }
        print("XTools experience regression checks passed")
    }
}
