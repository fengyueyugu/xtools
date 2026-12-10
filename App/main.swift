import AppKit
import SwiftUI

@MainActor private final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let model = ToolModel()
    private lazy var menuBarExpansion = MenuBarExpansion(preferences: model.menuBarPreferences)
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var window: NSWindow?
    private var launched = false
    private var activationObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installApplicationMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Brand.mark(size: 17, template: true)
        item.button?.toolTip = "XTools · 点击展开菜单栏图标 · 右键打开工具菜单"
        item.button?.setAccessibilityLabel("XTools · 展开菜单栏图标")
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked(_:))
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        let menu = NSMenu(title: "XTools")
        menu.delegate = self
        statusMenu = menu
        statusItem = item

        model.toggleMenuBar = { [weak self] in self?.toggleMenuBar() }
        model.previewMenuBar = { [weak self] in self?.menuBarExpansion.preview($0) }
        model.menuBarPreferences.onChange = { [weak self] in self?.menuBarExpansion.preferencesChanged() }
        menuBarExpansion.openWorkbench = { [weak self] in self?.showPanel() }
        menuBarExpansion.openSettings = { [weak self] in self?.openMenuBarSettings(displayID: $0) }
        menuBarExpansion.requestAccessibility = { [weak self] in self?.model.requestAccessibility() }
        model.showGestureBindings = { [weak self] in self?.showPanel() }
        model.screenshots.onNeedsAttention = { [weak self] in
            guard let self else { return }
            if self.model.page == .screenshots && self.window?.isKeyWindow == true { return }
            self.model.page = .screenshots
            self.showPanel()
        }
        FinderIntegration.shared.start()
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let model = self?.model, model.wantsGestures || model.wantsSelection else { return }
                model.refreshAccess()
            }
        }
        model.refresh()
        menuBarExpansion.preferencesChanged()
        launched = true
        if !UserDefaults.standard.bool(forKey: "hasOpenedPanel") {
            showPanel()
            UserDefaults.standard.set(true, forKey: "hasOpenedPanel")
        }
    }

    private func installApplicationMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let commands = NSMenu(title: "XTools")
        appItem.submenu = commands
        commands.addItem(withTitle: "打开 XTools 工具面板", action: #selector(showPanel), keyEquivalent: ",").target = self
        commands.addItem(withTitle: "展开菜单栏图标", action: #selector(toggleMenuBar), keyEquivalent: "").target = self
        commands.addItem(withTitle: "菜单栏设置…", action: #selector(showMenuBarSettings), keyEquivalent: "").target = self
        commands.addItem(withTitle: "测试手势…", action: #selector(showTest), keyEquivalent: "").target = self
        commands.addItem(.separator())
        commands.addItem(withTitle: "隐藏 XTools", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        commands.addItem(withTitle: "退出 XTools", action: #selector(quit), keyEquivalent: "q").target = self
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "编辑")
        editItem.submenu = edit
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(.separator())
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let windows = NSMenu(title: "窗口")
        windowItem.submenu = windows
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.windowsMenu = windows
        NSApp.mainMenu = main
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        model.refresh()
        menu.removeAllItems()
        func add(_ title: String, _ selector: Selector, _ key: String = "") -> NSMenuItem {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.target = self
            return item
        }
        _ = add("打开 XTools 工具面板", #selector(showPanel))
        _ = add("展开菜单栏图标", #selector(toggleMenuBar))
        _ = add("菜单栏设置…", #selector(showMenuBarSettings))
        menu.addItem(.separator())
        add(model.wantsGestures && !model.trusted ? "触控板手势（等待授权）" : "触控板手势", #selector(toggleGestures)).state = model.wantsGestures ? .on : .off
        _ = add("测试手势…", #selector(showTest))
        add(model.wantsSelection && !model.trusted ? "划词复制（等待授权）" : "划词复制", #selector(toggleSelection)).state = model.wantsSelection ? .on : .off
        _ = add("快捷键查询…", #selector(showShortcuts))
        _ = add("Finder 扩展…", #selector(showFinder))
        _ = add(model.screenshots.busy ? "取消截图" : "开始截图", #selector(capture))
        if !model.screenshots.busy {
            _ = add("滚动长截图…", #selector(captureScrollingArea))
            if model.screenshots.lastRegion != nil { _ = add("重复上次选区", #selector(repeatCapture)) }
            if model.screenshots.recent != nil { _ = add("上次截图", #selector(showRecentCapture)) }
        }
        if model.screenshots.pinnedCount > 0 { _ = add("关闭全部钉图", #selector(closeCapturePins)) }
        _ = add("风扇控制…", #selector(showFans))
        _ = add("权限与签名…", #selector(showPermissions))
        if !model.trusted && (model.wantsGestures || model.wantsSelection) {
            _ = add("打开辅助功能设置…", #selector(openPermissions))
        }
        menu.addItem(.separator())
        _ = add("退出 XTools", #selector(quit), "q")
    }

    @objc private func showPanel() {
        if window == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1048, height: 710),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            panel.title = "XTools"
            panel.titleVisibility = .hidden
            configureGlassWindow(panel)
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: ControlCenter(model: model))
            panel.contentMinSize = NSSize(width: 808, height: 568)
            panel.center()
            panel.setFrameAutosaveName("XToolsControlCenter")
            panel.delegate = self
            window = panel
        }
        model.refresh()
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        FinderIntegration.shared.handle(urls: urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        restoreWindow()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        let wasUsingCapture = model.screenshots.busy || model.screenshots.ownsBackgroundFocus
        DispatchQueue.main.async { [weak self] in
            guard let self, self.launched, NSApp.isActive else { return }
            // System Settings may return to an already-key sheet; update both independent grants.
            if self.window?.isVisible == true { self.model.refresh() }
            self.menuBarExpansion.preferencesChanged()
            if !wasUsingCapture && NSApp.modalWindow == nil && !self.model.showingPermissions { self.restoreWindow() }
        }
    }

    private func restoreWindow() {
        guard !model.screenshots.busy, !model.screenshots.ownsBackgroundFocus else { return }
        let documents = NSApp.orderedWindows.filter { $0.styleMask.contains(.titled) && $0.canBecomeMain }
        if let visible = documents.first(where: { $0.isVisible && !$0.isMiniaturized }) {
            visible.makeKeyAndOrderFront(nil)
        } else if let minimized = NSApp.windows.first(where: { $0.isMiniaturized && $0.canBecomeMain }) {
            minimized.deminiaturize(nil)
            minimized.makeKeyAndOrderFront(nil)
        } else {
            showPanel()
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.refresh()
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        FinderIntegration.shared.shouldTerminate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        menuBarExpansion.stop()
        model.stop()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        menuBarExpansion.close()
        model.menuBarPreferences.refreshDisplays()
    }

    @objc private func statusItemClicked(_ button: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            menuBarExpansion.close()
            statusMenu?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        } else {
            menuBarExpansion.toggle(statusButton: button, event: event)
        }
    }

    @objc private func toggleMenuBar() { menuBarExpansion.toggle(on: window?.screen) }
    @objc private func showMenuBarSettings() {
        openMenuBarSettings(displayID: window?.screen.flatMap(MenuBarDisplay.init(screen:))?.id)
    }

    private func openMenuBarSettings(displayID: String?) {
        if let displayID { model.menuBarPreferences.selectedDisplay = displayID }
        model.page = .menuBar
        showPanel()
    }
    @objc private func toggleGestures() { model.enable(.gestures, !model.wantsGestures) }
    @objc private func toggleSelection() { model.enable(.selection, !model.wantsSelection) }
    @objc private func showTest() { model.showTest() }
    @objc private func openPermissions() { model.openAccessibilitySettings() }
    @objc private func showPermissions() { showPanel(); model.showingPermissions = true }
    @objc private func showShortcuts() { model.query(nil); showPanel() }
    @objc private func showFans() { model.page = .fans; showPanel() }
    @objc private func capture() {
        if model.screenshots.busy { model.screenshots.cancel() }
        else { model.screenshots.capture() }
    }
    @objc private func repeatCapture() { model.screenshots.repeatArea() }
    @objc private func captureScrollingArea() { model.screenshots.captureScrollingArea() }
    @objc private func showRecentCapture() { model.screenshots.showRecentResult() }
    @objc private func closeCapturePins() { model.screenshots.closePins() }
    @objc private func showFinder() { model.page = .finder; showPanel() }
    @objc private func quit() { NSApp.terminate(nil) }
}

// LaunchServices can start a read-only diagnostic instance of the signed app for release verification.
if CommandLine.arguments.dropFirst().elementsEqual(["--access-status"]) {
    let identity = PermissionIdentity.current()
    let report: [String: Any] = [
        "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        "path": identity.path, "certificate": identity.certificateFingerprint, "buildHash": identity.shortHash,
        "accessibility": AXIsProcessTrusted(), "screenRecording": CGPreflightScreenCaptureAccess()
    ]
    if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([10]))
    }
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
