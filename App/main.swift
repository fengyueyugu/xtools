import AppKit
import SwiftUI
import Combine

@MainActor private final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let model = ToolModel()
    private lazy var menuBarExpansion = MenuBarExpansion(preferences: model.menuBarPreferences)
    private lazy var statusItem = XToolsStatusItem(model.menuBarPreferences)
    private lazy var shakeMonitor = WindowShakeMonitor(controller: model.windowGather)
    private let pointerShakeMenu = PointerShakeMenu()
    private var pointerShakeObservation: AnyCancellable?
    private var statusMenu: NSMenu?
    private var window: NSWindow?
    private var launched = false
    private var activationObserver: NSObjectProtocol?
    private var activeStatusMenuScreen: NSScreen?
    private var lastExternalApp: (running: ShortcutRunningApp, nsApp: NSRunningApplication)?
    private lazy var shelfPanel = ShelfPanel(store: ShelfStore(
        persistentDirectory: URL.applicationSupportDirectory.appending(path: "XTools/Shelf", directoryHint: .isDirectory)
    ))
    private let actions = QuickActionPanel()
    private let notices = ActionFeedback()
    private var shelfObservation: AnyCancellable?
    private var captureObservation: AnyCancellable?
    private var workbenchDismissedForCapture = false
    private lazy var frontAppShortcutPanel = FrontAppShortcutPanel { [weak self] chord in
        guard let self else { return }
        self.model.query(chord)
        self.showPanel()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppearanceMode.stored.apply()
        model.plugins.start()
        DispatchQueue.global(qos: .background).async { TemporaryMedia.afterLaunch() }
        installApplicationMenu()
        statusItem.clicked = { [weak self] in self?.statusItemClicked($0) }
        statusItem.overflowClicked = { [weak self] window, showMenu in
            guard let self else { return }
            if showMenu {
                self.popUpToolMenu(on: window.screen)
            } else {
                self.activeStatusMenuScreen = nil
                self.menuBarExpansion.toggle(on: window.screen, anchor: window.frame)
            }
        }
        captureObservation = model.screenshots.$busy.removeDuplicates().sink { [weak self] busy in
            guard let self else { return }
            if busy { self.pointerShakeMenu.cancel() }
            self.statusItem.setCapturing(busy)
            self.shelfPanel.setCaptureHidden(busy || self.model.screenshots.shortRecording.state == .recording)
        }
        model.screenshots.onBeginScreenOperation = { [weak self] in
            guard let self else { return }
            self.workbenchDismissedForCapture = true
            self.actions.close()
            self.frontAppShortcutPanel.close(restoreFocus: false)
            self.menuBarExpansion.close()
            self.shakeMonitor.cancel()
            self.notices.close()
            self.window?.orderOut(nil)
        }
        let menu = NSMenu(title: "XTools")
        menu.delegate = self
        statusMenu = menu
        statusItem.start()

        model.toggleMenuBar = { [weak self] in self?.toggleMenuBar() }
        model.previewMenuBar = { [weak self] in self?.menuBarExpansion.preview($0) }
        model.menuBarPreferences.onChange = { [weak self] in self?.menuBarExpansion.preferencesChanged() }
        menuBarExpansion.openWorkbench = { [weak self] display in
            self?.presentPanel(on: self?.screen(for: display))
        }
        menuBarExpansion.openSettings = { [weak self] display in
            self?.openMenuBarSettings(display: display)
        }
        model.onTrustChange = { [weak self] in
            self?.menuBarExpansion.preferencesChanged()
            self?.model.windowGather.scheduleProfileSwitch()
        }
        menuBarExpansion.requestAccessibility = { [weak self] in self?.model.requestAccessibility() }
        model.windowGather.onOpenWorkbench = { [weak self] display in
            guard let self else { return }
            self.model.page = .windowGather
            self.presentPanel(on: self.screen(for: display))
        }
        model.windowGather.onGatheringCompleted = { [weak self] in
            guard let self, self.model.page == .windowGather else { return }
            self.window?.close()
        }
        model.showGestureBindings = { [weak self] in self?.showPanel() }
        model.onShowFrontAppShortcuts = { [weak self] in self?.showFrontAppShortcuts() }
        model.onOpenShelf = { [weak self] in self?.showShelf() }
        model.showActions = { [weak self] in self?.quickActions() }
        model.hasExternalApp = { [weak self] in self?.externalApp != nil }
        model.showFailure = { [weak self] text, page in
            self?.notices.show(text, on: self?.currentInteractionScreen()) { [weak self] in
                self?.model.page = page
                self?.showPanel()
            }
        }
        shelfObservation = shelfPanel.store.$items.map(\.count).removeDuplicates().sink { [weak self] in
            self?.model.shelfCount = $0
        }
        model.shelfItemCountProvider = { [weak self] in self?.shelfPanel.store.updateBlockingCount ?? 0 }
        model.workbenchFocusedProvider = { [weak self] in self?.window?.isKeyWindow == true }
        model.screenshots.onRecordingState = { [weak self] state in
            self?.updateRecordingIndicator(state)
        }
        model.onlineUpdater.start()
        model.screenshots.onNeedsAttention = { [weak self] target in
            guard let self else { return }
            let page: ToolPage = switch target {
            case .capture: .screenshots
            case .recording: .recording
            case .recognition: .ocr
            }
            if self.model.page == page && self.window?.isKeyWindow == true { return }
            self.model.page = page
            self.showPanel()
        }
        model.screenshots.onRevision = { [weak self] in self?.shelfPanel.store.invalidateEarlierVersions(of: $0) }
        model.screenshots.isOnShelf = { [weak self] in self?.shelfPanel.store.containsImage($0) == true }
        shelfPanel.onPin = { [weak self] itemID in
            guard let self else { throw CancellationError() }
            let image = try await self.shelfPanel.store.imageForPin(id: itemID)
            try await self.model.screenshots.pinImage(image) {
                guard let item = self.shelfPanel.store.validatedItems(ids: [itemID]).first else { return false }
                return item.revision == image.revision && self.shelfPanel.isOpen
            }
        }
        model.screenshots.onStageCaptureToShelf = { [weak self] result, text in
            guard let self else { throw CancellationError() }
            try await self.shelfPanel.store.stage(result, text: text)
            self.shelfPanel.show(on: self.currentInteractionScreen())
        }
        FinderIntegration.shared.onStageFiles = { [weak self] urls in
            guard let self else { return }
            do {
                _ = try self.shelfPanel.store.addFinderFiles(urls)
                self.shelfPanel.show(on: self.currentInteractionScreen())
            } catch {
                self.model.feedback = error.localizedDescription
            }
        }
        FinderIntegration.shared.start()
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let activated = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor in
                guard let self else { return }
                if let app = activated,
                   app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                   let bundleID = app.bundleIdentifier,
                   let url = app.bundleURL {
                    let item = ShortcutRunningApp(
                        id: bundleID,
                        pid: app.processIdentifier,
                        url: url,
                        name: app.localizedName ?? bundleID,
                        policy: app.activationPolicy
                    )
                    self.lastExternalApp = (item, app)
                }
                guard self.model.wantsGestures || self.model.wantsSelection else { return }
                self.model.refreshAccess()
            }
        }
        model.refresh()
        model.windowGather.startGroupProfiles()
        model.windowGather.onShakenWindowFeedback = { [weak self] message in
            self?.notices.show(message, on: self?.currentInteractionScreen())
        }
        shakeMonitor.canPresent = { [weak self] in
            guard let self else { return false }
            return !self.model.screenshots.busy && !self.model.isMigratingConfiguration &&
                self.model.screenshots.shortRecording.state != .recording
        }
        shakeMonitor.didMove = { [weak self] in self?.model.cancelWindowDragSelection() }
        shakeMonitor.start()
        pointerShakeMenu.canPresent = { [weak self] in
            guard let self else { return false }
            let recording = self.model.screenshots.shortRecording.state
            return !self.model.screenshots.busy && (recording == .idle || recording.isReviewing) &&
                !self.model.isMigratingConfiguration && !self.model.shortcutsSuspended &&
                !self.actions.visible && !self.frontAppShortcutPanel.isOpen && self.activeStatusMenuScreen == nil
        }
        pointerShakeMenu.isReviewing = { [weak self] in self?.model.screenshots.shortRecording.state.isReviewing == true }
        pointerShakeMenu.willPresent = { [weak self] in
            self?.shakeMonitor.cancel()
            self?.menuBarExpansion.close()
        }
        pointerShakeMenu.onCommand = { [weak self] command in
            // Let NSMenu restore focus before the selection overlay asks for
            // keyboard input. Otherwise Esc can go to the previous app.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.model.pointerShakeMenuEnabled, self.pointerShakeMenu.canPresent() else { return }
                _ = self.model.dispatch(command, source: .menu)
            }
        }
        pointerShakeObservation = model.$pointerShakeMenuEnabled.removeDuplicates().sink { [weak self] enabled in
            if enabled { self?.pointerShakeMenu.start() } else { self?.pointerShakeMenu.stop() }
        }
        menuBarExpansion.preferencesChanged()
        launched = true
        if !UserDefaults.standard.bool(forKey: "hasOpenedPanel") {
            showPanel()
            UserDefaults.standard.set(true, forKey: "hasOpenedPanel")
        }
    }

    private weak var recordingItem: NSMenuItem?

    private func updateRecordingIndicator(_ state: ShortRecordingState) {
        recordingItem?.title = state.actionTitle
        recordingItem?.isEnabled = state != .finalizing
        let active = state == .recording
        shelfPanel.setCaptureHidden(model.screenshots.busy || active || state == .preparing)
        statusItem.setRecording(active, showIndicator: UserDefaults.standard.object(forKey: "recording.menuIndicator") as? Bool != false)
    }

    private func installApplicationMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let commands = NSMenu(title: "XTools")
        appItem.submenu = commands
        commands.addItem(withTitle: "打开 XTools 工具面板", action: #selector(showPanel), keyEquivalent: ",").target = self
        commands.addItem(withTitle: MenuBarLabels.feature, action: #selector(toggleMenuBar), keyEquivalent: "").target = self
        commands.addItem(withTitle: MenuBarLabels.options + "…", action: #selector(showMenuBarSettings), keyEquivalent: "").target = self
        commands.addItem(withTitle: "当前应用快捷键…", action: #selector(showFrontAppShortcuts), keyEquivalent: "").target = self
        commands.addItem(withTitle: "暂存架…", action: #selector(showShelf), keyEquivalent: "").target = self
        commands.addItem(withTitle: "屏幕 OCR…", action: #selector(captureTextArea), keyEquivalent: "").target = self
        let record = commands.addItem(withTitle: "开始录制", action: #selector(startShortRecording), keyEquivalent: "")
        record.target = self
        recordingItem = record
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

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: MenuBarLabels.feature, action: #selector(toggleMenuBar), keyEquivalent: "").target = self
        menu.addItem(withTitle: MenuBarLabels.options + "…", action: #selector(showMenuBarSettings), keyEquivalent: "").target = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        model.refresh()
        menu.removeAllItems()
        @discardableResult
        func add(_ title: String, _ selector: Selector, symbol: String? = nil, key: String = "",
                 into target: NSMenu? = nil) -> NSMenuItem {
            let item = (target ?? menu).addItem(withTitle: title, action: selector, keyEquivalent: key)
            item.target = self
            if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            return item
        }
        func section(_ title: String) {
            menu.addItem(.separator())
            menu.addItem(NSMenuItem.sectionHeader(title: title))
        }
        let shots = model.screenshots

        add("打开 XTools 工作台", #selector(showPanelFromMenu), symbol: "square.grid.2x2")
        add("快捷操作…", #selector(quickActions), symbol: "command")

        section("屏幕截图")
        add(shots.busy ? "取消截图" : "开始截图", #selector(capture), symbol: "camera.viewfinder")
        if !shots.busy {
            add("滚动长截图", #selector(captureScrollingArea), symbol: "rectangle.expand.vertical")
            if shots.lastRegion != nil { add("重复上次选区", #selector(repeatCapture), symbol: "arrow.counterclockwise") }
            if shots.recent != nil { add("上次截图", #selector(showRecentCapture), symbol: "photo") }
        }
        if shots.pinnedCount > 0 { add("关闭全部钉图", #selector(closeCapturePins), symbol: "pin.slash") }
        let shelfCount = shelfPanel.store.items.count
        add(shelfCount > 0 ? "暂存架（\(shelfCount)）" : "暂存架", #selector(showShelf), symbol: "tray.full")

        section("录制视频")
        if shots.isRecordingOrReviewing || !shots.busy {
            let state = shots.shortRecording.state
            add(state.actionTitle, #selector(startShortRecording), symbol: state.actionIcon).isEnabled = state != .finalizing
        }

        section("屏幕 OCR")
        if !shots.busy { add("框选识别文字", #selector(captureTextArea), symbol: "text.viewfinder") }

        section("窗口与桌面")
        add("窗口汇聚…", #selector(showWindowGather), symbol: "macwindow.on.rectangle")
        if !model.windowGather.workspaceTemplates.isEmpty {
            let wsMenu = NSMenu(title: "恢复工作区")
            for template in model.windowGather.workspaceTemplates {
                add(template.name, #selector(previewWorkspaceFromMenu(_:)), into: wsMenu).representedObject = template.id
            }
            let wsRoot = NSMenuItem(title: "恢复工作区", action: nil, keyEquivalent: "")
            wsRoot.image = NSImage(systemSymbolName: "rectangle.3.group", accessibilityDescription: nil)
            wsRoot.submenu = wsMenu
            menu.addItem(wsRoot)
        }
        add(MenuBarLabels.feature, #selector(toggleMenuBar), symbol: "menubar.rectangle")

        section("输入")
        add(model.wantsGestures && !model.trusted ? "触控板手势（等待授权）" : "触控板手势", #selector(toggleGestures),
            symbol: "hand.tap").state = model.wantsGestures ? .on : .off
        add(model.wantsSelection && !model.trusted ? "划词复制（等待授权）" : "划词复制", #selector(toggleSelection),
            symbol: "text.cursor").state = model.wantsSelection ? .on : .off
        add("快捷键查询…", #selector(showShortcuts), symbol: "keyboard")
        add("当前应用速查", #selector(showFrontAppShortcuts), symbol: "command.square")

        section("文件与设备")
        add("Finder 扩展…", #selector(showFinder), symbol: "folder")
        add("风扇控制…", #selector(showFans), symbol: "fanblades")
        add("电源与休眠（\(model.powerSleep.mode.title)）…", #selector(showPower), symbol: "bolt.shield")

        menu.addItem(.separator())
        add("权限与签名…", #selector(showPermissions), symbol: "lock.shield")
        if !model.trusted && (model.wantsGestures || model.wantsSelection) {
            add("打开辅助功能设置…", #selector(openPermissions))
        }
        add("退出 XTools", #selector(quit), key: "q")
    }

    private func screenAtPoint(_ point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }
    }

    private func screen(for display: MenuBarDisplay?) -> NSScreen? {
        guard let display else { return nil }
        return NSScreen.screens.first { MenuBarDisplay(screen: $0)?.id == display.id }
    }

    private func currentInteractionScreen() -> NSScreen? {
        activeStatusMenuScreen ?? screenAtPoint(NSEvent.mouseLocation) ?? NSScreen.main ?? NSScreen.screens.first
    }

    @objc private func showPanel() {
        presentPanel(on: currentInteractionScreen())
    }

    @objc private func showPanelFromMenu() {
        presentPanel(on: currentInteractionScreen())
    }

    private func presentPanel(on targetScreen: NSScreen?) {
        workbenchDismissedForCapture = false
        let resolvedScreen = targetScreen ?? currentInteractionScreen()
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if window == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1048, height: 710),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            panel.title = "XTools"
            panel.titleVisibility = .hidden
            panel.collectionBehavior.insert(.moveToActiveSpace)
            configureGlassWindow(panel)
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: ControlCenter(model: model))
            panel.contentMinSize = NSSize(width: 808, height: 568)
            panel.delegate = self
            window = panel
        }
        if let panel = window, let screen = resolvedScreen {
            let visible = screen.visibleFrame
            let targetSize = CGSize(
                width: min(max(panel.frame.width, panel.contentMinSize.width), visible.width),
                height: min(max(panel.frame.height, panel.contentMinSize.height), visible.height)
            )
            let origin = WindowGatherGeometry.centeredWindowOrigin(windowSize: targetSize, visibleFrame: visible)
            panel.setFrame(NSRect(origin: origin, size: targetSize), display: true)
            model.windowGather.updateTargetScreen(screen)
        }
        activeStatusMenuScreen = nil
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
        let wasUsingTool = model.screenshots.busy || model.screenshots.ownsBackgroundFocus || model.windowGather.isBusy
        DispatchQueue.main.async { [weak self] in
            guard let self, self.launched, NSApp.isActive else { return }
            // System Settings may return to an already-key sheet; update both independent grants.
            self.model.refreshOnActivation()
            self.statusItem.refresh()
            self.menuBarExpansion.preferencesChanged()
            // A tool can activate XTools while the workbench is closed.
            guard NSApp.activationPolicy() == .regular else { return }
            if !self.workbenchDismissedForCapture && !wasUsingTool && !self.actions.visible && !self.frontAppShortcutPanel.isOpen && NSApp.modalWindow == nil && !self.model.showingPermissions { self.restoreWindow() }
        }
    }

    private func restoreWindow() {
        guard !model.screenshots.busy, !model.screenshots.ownsBackgroundFocus, !model.windowGather.isBusy, !actions.visible, !frontAppShortcutPanel.isOpen else { return }
        let documents = NSApp.orderedWindows.filter { $0.styleMask.contains(.titled) && $0.canBecomeMain }
        if let visible = documents.first(where: {
            $0.isVisible && !$0.isMiniaturized && ($0.isOnActiveSpace || $0 === window)
        }) {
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
        if let screen = window?.screen {
            model.windowGather.updateTargetScreen(screen)
        }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if let screen = window?.screen {
            model.windowGather.updateTargetScreen(screen)
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow, closed === window else { return }
        window = nil
        model.windowGather.closeStagePreview()
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.onlineUpdater.mayTerminateForInstallation() else { return .terminateCancel }
        if shelfPanel.store.hasPendingWrites {
            notices.show("暂存架正在保存，请稍后再退出。", on: currentInteractionScreen())
            return .terminateCancel
        }
        let screen = model.powerSleep.blackout
        if screen.needsRestore && !screen.restore() {
            model.page = .power
            showPanel()
            let alert = NSAlert()
            alert.messageText = "尚未恢复内建屏亮度"
            alert.informativeText = "请先按亮度键调亮屏幕，或返回电源与休眠页面重试。退出后将无法再次恢复原亮度。"
            alert.addButton(withTitle: "返回重试")
            alert.addButton(withTitle: "仍然退出")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        return FinderIntegration.shared.shouldTerminate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        actions.close()
        notices.close()
        statusItem.stop()
        shakeMonitor.stop()
        pointerShakeObservation?.cancel()
        pointerShakeMenu.stop()
        menuBarExpansion.stop()
        shelfPanel.shutdown()
        model.toolCommandHotKeys.shutdown()
        model.onlineUpdater.stop()
        model.stop()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        shakeMonitor.cancel()
        pointerShakeMenu.updateDisplayFrames()
        menuBarExpansion.close()
        shelfPanel.repositionIfNeeded()
        model.menuBarPreferences.refreshDisplays()
        statusItem.refresh(afterHostChange: true)
        model.windowGather.scheduleProfileSwitch()
        model.windowGather.refreshDiscovery()
        if model.windowGather.isActive {
            model.windowGather.layoutSwitcherWindow()
        }
    }

    @objc private func statusItemClicked(_ button: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popUpToolMenu(on: screenAtPoint(NSEvent.mouseLocation) ?? button.window?.screen)
        } else {
            activeStatusMenuScreen = nil
            menuBarExpansion.toggle(statusButton: button, event: event)
        }
    }

    private func popUpToolMenu(on screen: NSScreen?) {
        activeStatusMenuScreen = screen
        defer { activeStatusMenuScreen = nil }
        menuBarExpansion.close()
        statusMenu?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func toggleMenuBar() { menuBarExpansion.toggle(on: currentInteractionScreen()) }
    @objc private func showWindowGather() {
        model.page = .windowGather
        presentPanel(on: currentInteractionScreen())
    }
    @objc private func previewWorkspaceFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        model.page = .windowGather
        let displayID = currentInteractionScreen().flatMap(MenuBarDisplay.init(screen:))?.id
        _ = model.windowGather.showWorkspacePreview(id: id, invocationDisplayID: displayID)
    }
    @objc private func showMenuBarSettings() {
        let screen = currentInteractionScreen()
        openMenuBarSettings(display: screen.flatMap(MenuBarDisplay.init(screen:)), explicitScreen: screen)
    }

    private func openMenuBarSettings(display: MenuBarDisplay?, explicitScreen: NSScreen? = nil) {
        if let display { model.menuBarPreferences.selectedDisplay = display.id }
        model.page = .menuBar
        presentPanel(on: explicitScreen ?? screen(for: display) ?? currentInteractionScreen())
    }
    @objc private func toggleGestures() { model.enable(.gestures, !model.wantsGestures) }
    @objc private func toggleSelection() { model.enable(.selection, !model.wantsSelection) }
    @objc private func showTest() { model.showTest() }
    @objc private func openPermissions() { model.openAccessibilitySettings() }
    @objc private func showPermissions() { showPanel(); model.showingPermissions = true }
    @objc private func showShortcuts() { model.query(nil); showPanel() }
    private var externalApp: NSRunningApplication? {
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() { return app }
        if let last = lastExternalApp?.nsApp, !last.isTerminated { return last }
        return nil
    }

    @objc private func quickActions() {
        actions.toggle(model: model, screen: currentInteractionScreen(), external: externalApp,
            navigate: { [weak self] destination in
                self?.model.navigate(destination)
                self?.showPanel()
            }, selectFiles: { [weak self] in
                guard let self else { return }
                let picker = NSOpenPanel()
                picker.allowsMultipleSelection = true
                picker.canChooseDirectories = false
                picker.prompt = "放入暂存架"
                guard picker.runModal() == .OK else { return }
                do {
                    _ = try self.shelfPanel.store.addFinderFiles(picker.urls)
                    self.showShelf()
                } catch {
                    self.model.showFailure?(error.localizedDescription, .finder)
                }
            })
    }

    @objc private func showFrontAppShortcuts() {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ownPID,
           let bundleID = front.bundleIdentifier,
           let url = front.bundleURL {
            let item = ShortcutRunningApp(
                id: bundleID,
                pid: front.processIdentifier,
                url: url,
                name: front.localizedName ?? bundleID,
                policy: front.activationPolicy
            )
            frontAppShortcutPanel.show(app: item, previousApp: front)
            return
        }
        if let saved = lastExternalApp, !saved.nsApp.isTerminated {
            frontAppShortcutPanel.show(app: saved.running, previousApp: saved.nsApp)
            return
        }
        model.feedback = "当前没有可速查的外部前台应用，请先切换到目标应用后再试。"
    }
    @objc private func showFans() { model.page = .fans; showPanel() }
    @objc private func showPower() { model.page = .power; showPanel() }
    @objc private func capture() {
        if model.screenshots.busy { model.screenshots.cancel() }
        else { model.screenshots.capture() }
    }
    @objc private func repeatCapture() { model.screenshots.repeatArea() }
    @objc private func captureTextArea() { model.screenshots.captureTextArea() }
    @objc private func startShortRecording() { model.screenshots.startShortRecording() }
    @objc private func captureScrollingArea() { model.screenshots.captureScrollingArea() }
    @objc private func showRecentCapture() { model.screenshots.showRecentResult() }
    @objc private func closeCapturePins() { model.screenshots.closePins(asking: true) }
    @objc private func showFinder() { model.page = .finder; showPanel() }
    @objc private func showShelf() { shelfPanel.show(on: currentInteractionScreen()) }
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
    let preflightTx = ConfigurationMigrationTransaction(adapters: ConfigurationAdapters())
    _ = preflightTx.recoverBeforeLaunch()
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
