import AppKit
import ApplicationServices
import Combine
import FinderSync
import ServiceManagement

enum ToolPage: String, CaseIterable, Identifiable {
    case overview, settings, windowGather, menuBar, gestures, shortcuts, finder, selection, screenshots, recording, ocr, fans, power
    var id: Self { self }

    var title: String {
        switch self {
        case .overview: "工作台"
        case .settings: "通用设置"
        case .windowGather: "窗口汇聚"
        case .menuBar: MenuBarLabels.feature
        case .shortcuts: "快捷键查询"
        case .screenshots: "屏幕截图"
        case .recording: "录制视频"
        case .ocr: "屏幕 OCR"
        case .fans: "风扇控制"
        case .power: "电源与休眠"
        case .gestures: "触控板手势"
        case .finder: "Finder 扩展"
        case .selection: "划词复制"
        }
    }

    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .settings: "gearshape"
        case .windowGather: "macwindow.on.rectangle"
        case .menuBar: "menubar.rectangle"
        case .shortcuts: "keyboard"
        case .screenshots: "camera.viewfinder"
        case .recording: "record.circle"
        case .ocr: "text.viewfinder"
        case .fans: "fanblades"
        case .power: "bolt.shield"
        case .gestures: "hand.tap"
        case .finder: "folder"
        case .selection: "text.cursor"
        }
    }
}

struct PermissionProbe {
    var accessibility: () -> Bool = { AXIsProcessTrusted() }
    var screen: () -> Bool = { CGPreflightScreenCaptureAccess() }
    var prompt: () -> Void = {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
}

struct PermissionStatus {
    let trusted: Bool
    let screenAllowed: Bool
    var accessibility: String { trusted ? "辅助功能可用" : "辅助功能待授权" }
    var capture: String { screenAllowed ? "截图与录屏可用" : "截图与录屏待授权" }
}

enum WorkbenchRoute: Equatable {
    case builtin(ToolPage)
    case plugin(String)
}

@MainActor final class ToolModel: ObservableObject {
    let plugins: PluginLibrary
    private var pluginObservation: AnyCancellable?
    @Published private(set) var route: WorkbenchRoute = .builtin(.overview)
    // Existing menu, hotkey and repair actions always navigate back to a built-in page.
    var page: ToolPage {
        get {
            if case .builtin(let page) = route { return page }
            return .settings
        }
        set { route = .builtin(newValue) }
    }
    var activePlugin: PluginListing? {
        guard case .plugin(let id) = route else { return nil }
        return plugins.enabled.first { $0.id == id }
    }

    func navigate(_ destination: WorkbenchRoute) {
        if case .plugin(let id) = destination {
            guard plugins.enabled.contains(where: { $0.id == id }) else { page = .settings; return }
            highlightedShortcut = nil
        }
        route = destination
    }
    @Published var highlightedShortcut: String?
    @Published var shelfCount = 0
    @Published var actionsKey: ShortcutChord?
    @Published var actionKeyError: String?
    @Published var pointerShakeMenuEnabled: Bool {
        didSet { settings.set(pointerShakeMenuEnabled, forKey: "actions.shakeMenu") }
    }
    private var clearHighlight: Task<Void, Never>?
    private let quickActionKey = CaptureHotKey(purpose: .actions)
    var showActions: (() -> Void)?
    var showFailure: ((String, ToolPage) -> Void)?
    var hasExternalApp: (() -> Bool)?

    static func destination(_ target: ShortcutReviewTarget) -> ToolPage {
        switch target {
        case .gesture: return .gestures
        case .screenshots: return .screenshots
        case .recording: return .recording
        case .actions: return .settings
        case .frontApp: return .shortcuts
        case .menuBar: return .menuBar
        case .shelf: return .overview
        case .recognition: return .ocr
        case .repeatArea: return .screenshots
        case .workspace: return .windowGather
        }
    }

    func revealShortcut(_ target: ShortcutReviewTarget) {
        clearHighlight?.cancel()
        highlightedShortcut = target.row
        page = Self.destination(target)
        clearHighlight = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.highlightedShortcut = nil
        }
    }

    func setActionsKey(_ key: ShortcutChord?) {
        do {
            try quickActionKey.replace(with: key)
            if let key { settings.set(try JSONEncoder().encode(key), forKey: "actions.shortcut") }
            else { settings.removeObject(forKey: "actions.shortcut") }
            actionsKey = key
            actionKeyError = nil
        } catch { actionKeyError = error.localizedDescription }
    }

    var shortcutsSuspended: Bool { gestureController.testing || ShortcutRecorder.isRecording }

    func dispatch(_ command: XToolsCommand, source: ToolCommandSource) -> ToolCommandOutcome {
        let result = toolCommandDispatcher.dispatch(command, context: ToolCommandContext(
            source: source, isPreviewMode: gestureController.testing, isRecordingShortcut: ShortcutRecorder.isRecording))
        if case .dispatched = result { return result }
        if !shortcutsSuspended {
            showFailure?(Self.describe(result), Self.destination(.command(command)))
        }
        return result
    }
    @Published var pendingGestureAdoption: GestureAdoptionRequest?
    var showGestureBindings: (() -> Void)?
    var toggleMenuBar: (() -> Void)?
    var previewMenuBar: ((MenuBarDisplay) -> Void)?
    @Published var querySeed: ShortcutChord?
    let screenshots = ScreenshotTool()
    let menuBarPreferences = MenuBarPreferences()
    let windowGather = WindowGatherController()
    let powerSleep = PowerSleepController()
    let toolCommandDispatcher = ToolCommandDispatcher()
    var shelfItemCountProvider: (() -> Int)?
    @Published var isMigratingConfiguration = false
    var workbenchFocusedProvider: (() -> Bool)?
    lazy var onlineUpdater: OnlineUpdateController = OnlineUpdateController(
        readiness: UpdateReadiness { [weak self] in
            guard let self else { return UpdateActivityState() }
            return UpdateActivityState(
                screenshotBusy: self.screenshots.busy,
                windowGatherBusy: self.windowGather.isBusy,
                windowGatherHasActiveGroups: self.windowGather.assignedAppCount > 0,
                pinnedScreenshotCount: self.screenshots.pinnedCount,
                shelfItemCount: self.shelfItemCountProvider?() ?? 0,
                ocrPreviewOpen: self.screenshots.isOCRPreviewOpen,
                shortRecordingActiveOrReview: self.screenshots.isRecordingOrReviewing,
                finderTransferActive: FinderIntegration.shared.activeID != nil,
                fanAuthorizationActive: FanController.shared.busy || FanController.shared.mayStop,
                powerSessionActive: self.powerSleep.hasActiveSession,
                configMigrationActive: self.isMigratingConfiguration,
                workbenchFocused: self.workbenchFocusedProvider?() ?? false
            )
        },
        source: GitHubSourceUpdate.bundled
    )
    lazy var toolCommandHotKeys = ToolCommandHotKeys(
        captureHotKeyProvider: { [weak self] in self?.screenshots.hotKey }
    )
    var onShowFrontAppShortcuts: (() -> Void)?
    var onOpenShelf: (() -> Void)?
    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.1" }

    func query(_ seed: ShortcutChord?) {
        querySeed = seed
        page = .shortcuts
    }
    @Published private(set) var wantsGestures: Bool
    @Published private(set) var wantsSelection: Bool
    @Published private(set) var trusted = false
    @Published private(set) var finderEnabled = false
    @Published private(set) var screenAllowed = false
    @Published private(set) var accessPromptIssued = false
    let identity = PermissionIdentity.current()
    private let permissions: PermissionProbe
    private var permissionRefresh: Task<Void, Never>?
    var onTrustChange: (() -> Void)?
    var permissionStatus: PermissionStatus { PermissionStatus(trusted: trusted, screenAllowed: screenAllowed) }
    @Published private(set) var gestureDetail = ""
    @Published private(set) var lastGestureAction: String?
    @Published private(set) var lastSelectionResult: String?
    @Published private(set) var loginStatus = SMAppService.Status.notRegistered
    @Published var feedback: String?
    @Published var showingPermissions = false
    @Published var showingPluginManager = false

    private let gestureController = GestureController()
    private let selectionController = SelectionCopyController()
    func cancelWindowDragSelection() { selectionController.cancelWindowDrag() }
    private let settings = UserDefaults.standard
    private var gesturesRunning = false
    private var selectionRunning = false

    init(permissions: PermissionProbe = .init(), plugins: PluginLibrary? = nil) {
        self.plugins = plugins ?? PluginLibrary()
        self.permissions = permissions
        pointerShakeMenuEnabled = settings.object(forKey: "actions.shakeMenu") as? Bool ?? true
        wantsGestures = XToolsCapabilities.isGesturesBuilt && settings.bool(forKey: "gestures.enabled")
        wantsSelection = settings.bool(forKey: "selection.enabled")
        selectionController.onOutcome = { [weak self] result in
            if self?.lastSelectionResult != result { self?.lastSelectionResult = result }
        }
        gestureController.onActionOutcome = { [weak self] message in
            self?.lastGestureAction = message
        }
        gestureController.onStatusChange = { [weak self] message in
            self?.gestureDetail = message
        }
        gestureController.onAdopt = { [weak self] request in
            guard let self else { return }
            pendingGestureAdoption = request
            page = .gestures
            showGestureBindings?()
        }
        gestureController.onToolCommand = { [weak self] command, desc in
            guard let self else { return }
            let outcome = self.dispatch(command, source: .gesture)
            self.lastGestureAction = desc + " · " + Self.describe(outcome)
        }
        toolCommandDispatcher.onRecognizeRegion = { [weak self] in
            guard let self else { return .blocked("应用未就绪") }
            guard !self.screenshots.busy else { return .busy("当前正在截屏或取字") }
            guard CGPreflightScreenCaptureAccess() else {
                self.screenshots.captureTextArea()
                return .unauthorized("需要屏幕录制权限")
            }
            self.screenshots.captureTextArea()
            return .dispatched("已发起框选取字")
        }
        toolCommandDispatcher.onRepeatCapture = { [weak self] in
            guard let self else { return .blocked("应用未就绪") }
            guard self.screenshots.lastRegion != nil else { return .blocked("尚无上次截图选区") }
            guard !self.screenshots.busy else { return .busy("当前正在使用截屏工具") }
            guard CGPreflightScreenCaptureAccess() else { return .unauthorized("需要屏幕录制权限") }
            self.screenshots.repeatArea()
            return .dispatched("已发起重复截图")
        }
        toolCommandDispatcher.onRestoreWorkspace = { [weak self] id in
            guard let self else { return .blocked("应用未就绪") }
            guard !self.windowGather.isBusy else { return .busy("窗口调整中，请稍后重试") }
            if self.windowGather.showWorkspacePreview(id: id) {
                return .dispatched("已打开工作区恢复预览")
            }
            return .missingTemplate(id)
        }
        toolCommandDispatcher.onShowFrontAppShortcuts = { [weak self] in
            guard let self, let show = self.onShowFrontAppShortcuts else { return .blocked("速查面板未就绪") }
            guard self.hasExternalApp?() == true else { return .blocked("请先切换到要速查的应用") }
            show()
            return .dispatched("已打开当前应用快捷键速查")
        }
        toolCommandDispatcher.onToggleMenuBar = { [weak self] in
            guard let self, let toggle = self.toggleMenuBar else { return .blocked("菜单栏面板尚未就绪。") }
            guard !self.screenshots.busy else { return .busy("请先完成当前屏幕操作。") }
            toggle()
            return .dispatched("已切换菜单栏面板")
        }
        toolCommandDispatcher.onQuickTool = { [weak self] kind in
            guard let self else { return .blocked("工具尚未就绪") }
            let recording = self.screenshots.shortRecording.state
            if kind == .toggleRecording {
                switch recording {
                case .finalizing: return .busy("正在生成视频，请稍候。")
                case .selecting, .preparing, .recording:
                    self.screenshots.startShortRecording()
                    return .dispatched(recording.actionTitle)
                case .idle, .review: break
                }
            }
            guard !self.screenshots.busy else { return .busy("请先完成当前屏幕操作。") }
            if kind == .captureArea || kind == .scrollCapture || (kind == .toggleRecording && recording == .idle) {
                guard CGPreflightScreenCaptureAccess() else { return .unauthorized("需要屏幕录制权限") }
            }
            switch kind {
            case .captureArea: self.screenshots.captureArea()
            case .scrollCapture: self.screenshots.captureScrollingArea()
            case .toggleRecording: self.screenshots.startShortRecording()
            case .openShelf: self.onOpenShelf?()
            case .quickActions: self.showActions?()
            default: return .blocked("此操作不受支持。")
            }
            return .dispatched(XToolsCommand(kind: kind).label)
        }
        windowGather.affectedBindingsForWorkspace = { [weak self] templateID in
            var affected: [String] = []
            for rule in GestureBindingStore.shared.bindings {
                if case .toolCommand(let cmd) = rule.action, cmd.workspaceID == templateID {
                    affected.append("手势：\(rule.trigger.label)（\(rule.scope.label)）")
                }
            }
            if let self {
                for hk in self.toolCommandHotKeys.bindings where hk.command.workspaceID == templateID {
                    affected.append("热键：\(hk.chord.displayName)")
                }
            }
            return affected
        }
        toolCommandHotKeys.onTrigger = { [weak self] command in
            guard let self else { return }
            _ = self.dispatch(command, source: .hotkey)
        }
        screenshots.canUseDirectHotKey = { [weak self] in self?.shortcutsSuspended == false }
        toolCommandHotKeys.loadPersisted()
        quickActionKey.pressed = { [weak self] in
            guard let self, !self.shortcutsSuspended else { return }
            self.showActions?()
        }
        if let data = settings.data(forKey: "actions.shortcut"),
           let key = try? JSONDecoder().decode(ShortcutChord.self, from: data) {
            actionsKey = key
            setActionsKey(key)
        }
        pluginObservation = self.plugins.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        self.plugins.didChange = { [weak self] in
            guard let self else { return }
            if case .plugin = self.route, self.activePlugin == nil { self.page = .settings }
            if let pinned = self.settings.string(forKey: "actions.pinned"), pinned.hasPrefix("plugin."),
               !self.plugins.enabled.contains(where: { "plugin." + $0.id == pinned }) {
                self.settings.removeObject(forKey: "actions.pinned")
            }
        }
    }

    private static func describe(_ outcome: ToolCommandOutcome) -> String {
        switch outcome {
        case .dispatched(let msg): return msg
        case .blocked(let msg): return msg
        case .busy(let msg): return msg
        case .unauthorized(let msg): return msg
        case .missingTemplate: return "工作区模板不存在，请重新绑定"
        }
    }

    func refresh() {
        refreshAccess()
        let screen = permissions.screen()
        screenshots.refreshScreenPermission(allowed: screen)
        if screenAllowed != screen { screenAllowed = screen }
        let finder = XToolsCapabilities.isFinderBuilt ? FIFinderSyncController.isExtensionEnabled : false
        if finderEnabled != finder { finderEnabled = finder }
        let login = SMAppService.mainApp.status
        if loginStatus != login { loginStatus = login }
    }

    func refreshOnActivation() {
        permissionRefresh?.cancel()
        refresh()
        // Settings can activate us just before the new grant becomes visible to the process.
        guard !trusted || !screenAllowed else { return }
        permissionRefresh = Task { [weak self] in
            for delay in [300, 850] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self else { return }
                self.refresh()
                if self.trusted && self.screenAllowed { return }
            }
        }
    }

    func refreshAccess() {
        let access = permissions.accessibility()
        if trusted != access {
            trusted = access
            onTrustChange?()
        }
        if access && accessPromptIssued { accessPromptIssued = false }
        let allowGestures = XToolsCapabilities.isGesturesBuilt && wantsGestures && access
        if gesturesRunning != allowGestures {
            gesturesRunning = allowGestures
            gestureController.setEnabled(allowGestures)
        }
        let allowSelection = wantsSelection && access
        if selectionRunning != allowSelection {
            selectionRunning = allowSelection
            selectionController.setEnabled(allowSelection)
        }
    }

    func enable(_ tool: ToolPage, _ enabled: Bool) {
        switch tool {
        case .gestures:
            guard XToolsCapabilities.isGesturesBuilt else {
                feedback = XToolsCapabilities.disabledReason(for: .gestures)
                return
            }
            wantsGestures = enabled
            settings.set(enabled, forKey: "gestures.enabled")
        case .selection:
            wantsSelection = enabled
            settings.set(enabled, forKey: "selection.enabled")
        default: return
        }
        refresh()
        // Enabling a tool records the user's intent. Only the permission button opens a system request.
    }

    func status(for tool: ToolPage) -> String {
        switch tool {
        case .overview, .settings, .menuBar, .shortcuts, .screenshots, .recording, .ocr, .fans: return ""
        case .power: return powerSleep.summaryStatus
        case .windowGather:
            return windowGather.isActive ? "\(windowGather.groups.count) 个分组 · \(windowGather.assignedAppCount) 个应用" : "桌面分组与平铺"
        case .finder:
            guard XToolsCapabilities.isFinderBuilt else { return "当前构建未包含" }
            return finderEnabled ? "已启用扩展" : "Finder 服务可用"
        case .selection:
            return wantsSelection ? (trusted ? "已开启" : "等待授权") : "已关闭"
        case .gestures:
            guard XToolsCapabilities.isGesturesBuilt else { return "当前构建未包含" }
            guard wantsGestures else { return "已关闭" }
            guard trusted else { return "等待授权" }
            return gestureDetail.isEmpty ? "已开启" : gestureDetail
        }
    }

    func showTest() {
        guard XToolsCapabilities.isGesturesBuilt else {
            feedback = XToolsCapabilities.disabledReason(for: .gestures)
            return
        }
        gestureController.showTestWindow()
    }

    func requestAccessibility() {
        refreshAccess()
        guard !trusted else { return }
        // This records UI history only. TCC may be reset without changing false to true.
        accessPromptIssued = true
        permissions.prompt()
        refreshOnActivation()
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func openFinderSettings() {
        guard XToolsCapabilities.isFinderBuilt else {
            feedback = XToolsCapabilities.disabledReason(for: .finder)
            return
        }
        FIFinderSyncController.showExtensionManagementInterface()
    }

    func changeLogin(_ enable: Bool) {
        do {
            if enable { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch {
            feedback = "登录项设置失败。\(error.localizedDescription)"
        }
        refresh()
    }

    func stop() {
        plugins.stop()
        permissionRefresh?.cancel()
        windowGather.stop()
        powerSleep.shutdown()
        screenshots.cancel()
        gestureController.stop()
        selectionController.setEnabled(false)
    }
}
