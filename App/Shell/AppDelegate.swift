import AppKit
import SwiftUI
import Combine

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    let model = ToolModel()
    lazy var menuBarExpansion = MenuBarExpansion(preferences: model.menuBarPreferences)
    lazy var statusItem = XToolsStatusItem(model.menuBarPreferences)
    lazy var shakeMonitor = WindowShakeMonitor(controller: model.windowGather)
    let pointerShakeMenu = PointerShakeMenu()
    private var pointerShakeObservation: AnyCancellable?
    var statusMenu: NSMenu?
    var window: NSWindow?
    private var launched = false
    private var activationObserver: NSObjectProtocol?
    var activeStatusMenuScreen: NSScreen?
    var lastExternalApp: (running: ShortcutRunningApp, nsApp: NSRunningApplication)?
    lazy var shelfPanel = ShelfPanel(store: ShelfStore(
        persistentDirectory: URL.applicationSupportDirectory.appending(path: "XTools/Shelf", directoryHint: .isDirectory)
    ))
    let actions = QuickActionPanel()
    let notices = ActionFeedback()
    private var shelfObservation: AnyCancellable?
    private var captureObservation: AnyCancellable?
    private var workbenchDismissedForCapture = false
    lazy var frontAppShortcutPanel = FrontAppShortcutPanel { [weak self] chord in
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
        if XToolsCapabilities.isFinderBuilt {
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
        }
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

    weak var recordingItem: NSMenuItem?

    private func updateRecordingIndicator(_ state: ShortRecordingState) {
        recordingItem?.title = state.actionTitle
        recordingItem?.isEnabled = state != .finalizing
        let active = state == .recording
        shelfPanel.setCaptureHidden(model.screenshots.busy || active || state == .preparing)
        statusItem.setRecording(active, showIndicator: UserDefaults.standard.object(forKey: "recording.menuIndicator") as? Bool != false)
    }

    func screenAtPoint(_ point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }
    }

    func screen(for display: MenuBarDisplay?) -> NSScreen? {
        guard let display else { return nil }
        return NSScreen.screens.first { MenuBarDisplay(screen: $0)?.id == display.id }
    }

    func currentInteractionScreen() -> NSScreen? {
        activeStatusMenuScreen ?? screenAtPoint(NSEvent.mouseLocation) ?? NSScreen.main ?? NSScreen.screens.first
    }

    @objc func showPanel() {
        presentPanel(on: currentInteractionScreen())
    }

    @objc func showPanelFromMenu() {
        presentPanel(on: currentInteractionScreen())
    }

    func presentPanel(on targetScreen: NSScreen?) {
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
        XToolsAppKitCompat.activateApp()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard XToolsCapabilities.isFinderBuilt else { return }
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

}
