import AppKit
import Foundation

// MARK: - Menus & Command Actions

extension AppDelegate {
    func installApplicationMenu() {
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
        if XToolsCapabilities.isGesturesBuilt {
            commands.addItem(withTitle: "测试手势…", action: #selector(showTest), keyEquivalent: "").target = self
        }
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
            menu.addItem(XToolsAppKitCompat.sectionHeader(title: title))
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


    @objc func statusItemClicked(_ button: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popUpToolMenu(on: screenAtPoint(NSEvent.mouseLocation) ?? button.window?.screen)
        } else {
            activeStatusMenuScreen = nil
            menuBarExpansion.toggle(statusButton: button, event: event)
        }
    }

    func popUpToolMenu(on screen: NSScreen?) {
        activeStatusMenuScreen = screen
        defer { activeStatusMenuScreen = nil }
        menuBarExpansion.close()
        statusMenu?.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc func toggleMenuBar() { menuBarExpansion.toggle(on: currentInteractionScreen()) }
    @objc func showWindowGather() {
        model.page = .windowGather
        presentPanel(on: currentInteractionScreen())
    }
    @objc func previewWorkspaceFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        model.page = .windowGather
        let displayID = currentInteractionScreen().flatMap(MenuBarDisplay.init(screen:))?.id
        _ = model.windowGather.showWorkspacePreview(id: id, invocationDisplayID: displayID)
    }
    @objc func showMenuBarSettings() {
        let screen = currentInteractionScreen()
        openMenuBarSettings(display: screen.flatMap(MenuBarDisplay.init(screen:)), explicitScreen: screen)
    }

    func openMenuBarSettings(display: MenuBarDisplay?, explicitScreen: NSScreen? = nil) {
        if let display { model.menuBarPreferences.selectedDisplay = display.id }
        model.page = .menuBar
        presentPanel(on: explicitScreen ?? screen(for: display) ?? currentInteractionScreen())
    }
    @objc func toggleGestures() { model.enable(.gestures, !model.wantsGestures) }
    @objc func toggleSelection() { model.enable(.selection, !model.wantsSelection) }
    @objc func showTest() { model.showTest() }
    @objc func openPermissions() { model.openAccessibilitySettings() }
    @objc func showPermissions() { showPanel(); model.showingPermissions = true }
    @objc func showShortcuts() { model.query(nil); showPanel() }
    var externalApp: NSRunningApplication? {
        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() { return app }
        if let last = lastExternalApp?.nsApp, !last.isTerminated { return last }
        return nil
    }

    @objc func quickActions() {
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

    @objc func showFrontAppShortcuts() {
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
    @objc func showFans() { model.page = .fans; showPanel() }
    @objc func showPower() { model.page = .power; showPanel() }
    @objc func capture() {
        if model.screenshots.busy { model.screenshots.cancel() }
        else { model.screenshots.capture() }
    }
    @objc func repeatCapture() { model.screenshots.repeatArea() }
    @objc func captureTextArea() { model.screenshots.captureTextArea() }
    @objc func startShortRecording() { model.screenshots.startShortRecording() }
    @objc func captureScrollingArea() { model.screenshots.captureScrollingArea() }
    @objc func showRecentCapture() { model.screenshots.showRecentResult() }
    @objc func closeCapturePins() { model.screenshots.closePins(asking: true) }
    @objc func showFinder() { model.page = .finder; showPanel() }
    @objc func showShelf() { shelfPanel.show(on: currentInteractionScreen()) }
    @objc func quit() { NSApp.terminate(nil) }
}

