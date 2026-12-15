import AppKit
import SwiftUI
import WebKit

@MainActor @main struct PluginWorkbenchCheck {
    static func checkPromptDisplay(_ window: NSWindow) throws {
        func textViews(_ view: NSView) -> [NSTextView] {
            if let text = view as? NSTextView { return [text] }
            return view.subviews.flatMap(textViews)
        }
        guard let editor = textViews(window.contentView!).first(where: { $0.isEditable && $0.string.contains("08:45") }),
            let container = editor.textContainer, let layout = editor.layoutManager
        else {
            throw PluginFailure("没有找到原始需求")
        }
        layout.ensureLayout(for: container)
        let first = layout.glyphRange(forCharacterRange: NSRange(location: 0, length: 1), actualCharacterRange: nil)
        let ink = layout.boundingRect(forGlyphRange: first, in: container)
            .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
        let inset = ink.minY - editor.visibleRect.minY
        let line = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        print("首字可见区顶部间距", inset, "行高", line.height, "pt")
        guard inset >= 6, line.height >= 18, editor.visibleRect.contains(ink) else {
            throw PluginFailure("输入首行缺少字形顶部保护空间")
        }
        guard editor.string.hasSuffix("继续提醒。"), let scroll = editor.enclosingScrollView,
            scroll.hasVerticalScroller
        else { throw PluginFailure("示例末尾或滚动条缺失") }
        let last = NSRange(location: (editor.string as NSString).length - 1, length: 1)
        let glyphs = layout.glyphRange(forCharacterRange: last, actualCharacterRange: nil)
        let lastInk = layout.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: editor.textContainerOrigin.x, dy: editor.textContainerOrigin.y)
        editor.scrollRangeToVisible(last)
        guard editor.visibleRect.insetBy(dx: -1, dy: -1).contains(lastInk) else {
            throw PluginFailure("最后一个字没有完整进入可视区域")
        }
        print("PASS · first glyph and last glyph fully visible, wrapped Chinese text")
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let location = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let library = PluginLibrary(paths: PluginPaths(root: home.appending(path: "Library/Application Support/XTools")))
        let model = ToolModel(plugins: library)
        let panel = NSWindow(
            contentRect: NSRect(x: 40, y: 120, width: 1048, height: 710),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.titleVisibility = .hidden
        panel.title = "XTools 插件验收"
        configureGlassWindow(panel)
        panel.contentView = NSHostingView(rootView: ControlCenter(model: model))
        panel.appearance = NSAppearance(named: .aqua)
        panel.orderBack(nil)
        Task { @MainActor in
            do {
                defer {
                    panel.orderOut(nil)
                    panel.close()
                    model.stop()
                }
                @MainActor func snap(_ window: NSWindow, _ name: String) async throws {
                    try await Task.sleep(for: .milliseconds(650))
                    window.displayIfNeeded()
                    let grab = Process()
                    grab.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    let url = location.appending(path: name + ".png")
                    grab.arguments = ["-x", "-o", "-l", String(window.windowNumber), url.path]
                    try grab.run()
                    grab.waitUntilExit()
                    guard grab.terminationStatus == 0, NSImage(contentsOf: url) != nil else { throw PluginFailure("截图失败") }
                }
                model.page = .settings
                library.start()
                try await PluginRuntimeTests.requireEventually("插件识别") { library.enabled.count == 2 }
                try await snap(panel, "settings")
                let guide = NSWindow(
                    contentRect: NSRect(x: 65, y: 100, width: 600, height: 460), styleMask: [.titled, .closable],
                    backing: .buffered, defer: false)
                guide.title = "XTools"
                guide.isReleasedWhenClosed = false
                guide.contentView = NSHostingView(
                    rootView: PluginGuide(requirement: "做一个上课铃，每周一到五 08:00 提醒上课，08:45 提醒下课。时间可修改，关掉面板后继续提醒。"))
                guide.appearance = NSAppearance(named: .aqua)
                guide.orderBack(nil)
                try await snap(guide, "guide")
                try checkPromptDisplay(guide)
                let longText = String(repeating: "早上 08:00 提醒上课，08:45 提醒下课。\n", count: 35) + "关掉面板后继续提醒。"
                guide.contentView = NSHostingView(rootView: PluginGuide(requirement: longText))
                guide.appearance = NSAppearance(named: .darkAqua)
                try await snap(guide, "guide-multiline")
                try checkPromptDisplay(guide)
                guide.orderOut(nil)
                guide.close()
                let bell = library.enabled.first { $0.id == "example.class-bell" }!
                let palette = library.enabled.first { $0.id == "example.palette" }!
                model.navigate(.plugin(bell.id))
                precondition(model.activePlugin == bell)
                try await snap(panel, "class-bell")
                model.page = .shortcuts
                precondition(model.activePlugin == nil && model.page == .shortcuts)
                model.navigate(.plugin(palette.id))
                panel.setContentSize(NSSize(width: 808, height: 568))
                panel.appearance = NSAppearance(named: .darkAqua)
                try await snap(panel, "palette-compact")
                try library.setEnabled(false, item: palette)
                precondition(model.activePlugin == nil && model.page == .settings)
                model.navigate(.plugin(palette.id))
                precondition(model.activePlugin == nil)
                try await snap(panel, "settings-compact")
                try library.togglePin(bell)
                model.showingPluginManager = true
                try await PluginRuntimeTests.requireEventually("原生插件管理窗口") { panel.attachedSheet != nil }
                if let sheet = panel.attachedSheet { try await snap(sheet, "manager") }
                model.showingPluginManager = false
                try await PluginRuntimeTests.requireEventually("关闭管理窗口") { panel.attachedSheet == nil }
                precondition(library.pinned == [bell.id])

                print("PASS · native workbench · settings, prompt sheet, custom plugin, built-in navigation, disabled item")
            } catch {
                print("FAIL · \(error)")
                exit(1)
            }
            exit(0)
        }
        app.run()
    }
}
