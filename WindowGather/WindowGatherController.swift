import AppKit
import ApplicationServices
import SwiftUI
import UniformTypeIdentifiers

enum WindowGatherStep: Int, Equatable {
    case selectApps = 1
    case chooseTarget = 2
    case active = 3
}

enum WindowGatherTargetChoice: Equatable {
    case existingSpace(DisplaySpaceInfo)
    case newBlankDesktop
    case customStage
}

struct GatheredAppItem: Identifiable, Equatable {
    let pid: pid_t
    let name: String
    let bundleID: String
    let preferredTitle: String

    var id: pid_t { pid }
}

@MainActor final class WindowGatherController: ObservableObject {
    @Published var step: WindowGatherStep = .selectApps
    @Published private(set) var targetDisplay: MenuBarDisplay?
    @Published private(set) var availableSpaces: [DisplaySpaceInfo] = []
    @Published private(set) var runningApps: [GatherableApp] = []
    @Published var selectedPIDs: Set<pid_t> = []
    @Published var targetChoice: WindowGatherTargetChoice = .newBlankDesktop
    @Published private(set) var customStageAppKitFrame: CGRect = .zero
    @Published private(set) var activeStageAppKitFrame: CGRect = .zero
    @Published private(set) var activeStageAXFrame: CGRect = .zero
    @Published private(set) var gatheredApps: [GatheredAppItem] = []
    @Published private(set) var activePID: pid_t?
    @Published private(set) var statusNotice: String?
    @Published private(set) var isPreviewingStage = false
    @Published private(set) var isBusy = false

    var onOpenWorkbench: ((MenuBarDisplay?) -> Void)?

    private var snapshots: [GatheredWindowSnapshot] = []
    private var stagePreviewWindow: GatherStagePreviewWindow?
    private var switcherWindow: GatherSwitcherWindow?
    private var activationObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    var isActive: Bool { step == .active && !gatheredApps.isEmpty }

    init() {
        refreshTargetDisplay(screen: NSScreen.main ?? NSScreen.screens.first)
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                if self.gatheredApps.contains(where: { $0.pid == pid }) {
                    self.activePID = pid
                }
            }
        }
        terminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.selectedPIDs.remove(pid)
                if self.isActive {
                    self.gatheredApps.removeAll { $0.pid == pid }
                    if self.gatheredApps.isEmpty {
                        self.dismissSwitcherOnly()
                    } else {
                        self.layoutSwitcherWindow()
                    }
                }
            }
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.layoutSwitcherWindow()
                self.switcherWindow?.orderFrontRegardless()
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                self.layoutSwitcherWindow()
                self.switcherWindow?.orderFrontRegardless()
            }
        }
    }

    func stop() {
        closeStagePreview()
        closeSwitcherWindow()
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        if let terminateObserver { NSWorkspace.shared.notificationCenter.removeObserver(terminateObserver) }
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        activationObserver = nil
        terminateObserver = nil
        spaceObserver = nil
        wakeObserver = nil
    }

    func updateTargetScreen(_ screen: NSScreen?) {
        guard let screen = screen ?? NSScreen.main ?? NSScreen.screens.first,
              let display = MenuBarDisplay(screen: screen) else { return }
        let changed = targetDisplay?.id != display.id
        targetDisplay = display
        if changed || customStageAppKitFrame == .zero {
            customStageAppKitFrame = WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: display.visibleFrame)
        }
        refreshDiscovery()
    }

    func refreshTargetDisplay(screen: NSScreen?) {
        updateTargetScreen(screen)
    }

    func refreshDiscovery() {
        let screens = NSScreen.screens
        let displays = screens.compactMap(MenuBarDisplay.init(screen:))
        if targetDisplay == nil || !displays.contains(where: { $0.id == targetDisplay?.id }) {
            targetDisplay = displays.first
        }
        guard let targetDisplay else {
            availableSpaces = []
            runningApps = []
            return
        }
        availableSpaces = WindowGatherSpaceManager.listSpaces(for: targetDisplay.id)
        if customStageAppKitFrame == .zero {
            customStageAppKitFrame = WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: targetDisplay.visibleFrame)
        } else {
            customStageAppKitFrame = WindowGatherGeometry.clampStageFrame(customStageAppKitFrame, within: targetDisplay.visibleFrame)
        }

        let displayBounds = displays.map(\.bounds)
        let targetIndex = displays.firstIndex(where: { $0.id == targetDisplay.id })
        let ownPID = ProcessInfo.processInfo.processIdentifier

        let rawInfo = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        var windowCountByPID: [pid_t: Int] = [:]
        var displaysByPID: [pid_t: Set<String>] = [:]
        var onTargetByPID: [pid_t: Bool] = [:]

        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != ownPID
        }
        let appByPID = Dictionary(regularApps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })

        for entry in rawInfo {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let pidValue = entry[kCGWindowOwnerPID as String] as? Int32,
                  appByPID[pidValue] != nil,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let axRect = CGRect(dictionaryRepresentation: boundsDict),
                  axRect.width >= 120, axRect.height >= 80 else { continue }

            windowCountByPID[pidValue, default: 0] += 1
            if let index = WindowGatherGeometry.matchingDisplayIndex(forAXRect: axRect, displayAXBounds: displayBounds) {
                displaysByPID[pidValue, default: []].insert(displays[index].name)
                if index == targetIndex {
                    onTargetByPID[pidValue] = true
                }
            }
        }

        runningApps = regularApps.map { app in
            let pid = app.processIdentifier
            let icon = app.icon ?? NSWorkspace.shared.icon(for: .applicationBundle)
            let names = Array(displaysByPID[pid] ?? []).sorted()
            return GatherableApp(
                pid: pid,
                bundleID: app.bundleIdentifier ?? "",
                name: app.localizedName ?? "未命名应用",
                icon: icon,
                windowCount: windowCountByPID[pid] ?? 0,
                displayNames: names,
                onTargetDisplay: onTargetByPID[pid] ?? false
            )
        }.sorted { lhs, rhs in
            if lhs.windowCount != rhs.windowCount {
                if (lhs.windowCount > 0) != (rhs.windowCount > 0) { return lhs.windowCount > 0 }
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        let livePIDs = Set(runningApps.map(\.pid))
        selectedPIDs = selectedPIDs.intersection(livePIDs)

        if case .existingSpace(let picked) = targetChoice,
           !availableSpaces.contains(where: { $0.spaceID == picked.spaceID }) {
            targetChoice = availableSpaces.first(where: { !$0.isCurrent }).map { .existingSpace($0) } ?? .newBlankDesktop
        }
    }

    func toggleAppSelection(_ pid: pid_t) {
        if selectedPIDs.contains(pid) {
            selectedPIDs.remove(pid)
        } else {
            selectedPIDs.insert(pid)
        }
    }

    func selectAllApps() {
        selectedPIDs = Set(runningApps.map(\.pid))
    }

    func clearSelection() {
        selectedPIDs.removeAll()
    }

    func proceedToTargetStep() {
        guard !selectedPIDs.isEmpty else {
            statusNotice = "请先勾选至少一个要汇聚的应用。"
            return
        }
        statusNotice = nil
        refreshDiscovery()
        step = .chooseTarget
    }

    func backToAppSelection() {
        closeStagePreview()
        step = .selectApps
    }

    func openNewStageWindow() {
        targetChoice = .customStage
        guard let targetDisplay else { return }
        if customStageAppKitFrame == .zero {
            customStageAppKitFrame = WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: targetDisplay.visibleFrame)
        } else {
            customStageAppKitFrame = WindowGatherGeometry.clampStageFrame(customStageAppKitFrame, within: targetDisplay.visibleFrame)
        }

        if let existing = stagePreviewWindow {
            existing.setFrame(customStageAppKitFrame, display: true)
            existing.makeKeyAndOrderFront(nil)
            isPreviewingStage = true
            return
        }

        let window = GatherStagePreviewWindow(
            contentRect: customStageAppKitFrame,
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "汇聚目标窗口"
        window.titleVisibility = .hidden
        configureGlassWindow(window)
        window.minSize = NSSize(width: 420, height: 300)
        window.level = .floating
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.onFrameChanged = { [weak self] newFrame in
            Task { @MainActor [weak self] in
                guard let self, let display = self.targetDisplay else { return }
                self.customStageAppKitFrame = WindowGatherGeometry.clampStageFrame(newFrame, within: display.visibleFrame)
            }
        }
        window.contentView = NSHostingView(rootView: GatherStagePreviewContent(
            controller: self,
            confirm: { [weak self] in self?.startGathering() },
            cancel: { [weak self] in self?.closeStagePreview() }
        ))
        stagePreviewWindow = window
        isPreviewingStage = true
        window.makeKeyAndOrderFront(nil)
    }

    func closeStagePreview() {
        stagePreviewWindow?.orderOut(nil)
        stagePreviewWindow = nil
        isPreviewingStage = false
    }

    func startGathering() {
        guard !isBusy else { return }
        guard AXIsProcessTrusted() else {
            statusNotice = "需要先授权「辅助功能」权限，才能移动和调整其他应用窗口。"
            return
        }
        guard let targetDisplay else {
            statusNotice = "未检测到目标显示器。"
            return
        }
        let chosenApps = runningApps.filter { selectedPIDs.contains($0.pid) }
        guard !chosenApps.isEmpty else {
            statusNotice = "请先勾选需要汇聚的应用。"
            step = .selectApps
            return
        }

        if let previewFrame = stagePreviewWindow?.frame, case .customStage = targetChoice {
            customStageAppKitFrame = WindowGatherGeometry.clampStageFrame(previewFrame, within: targetDisplay.visibleFrame)
        }
        closeStagePreview()

        let screens = NSScreen.screens
        let displays = screens.compactMap(MenuBarDisplay.init(screen:))
        let primaryHeight = WindowGatherGeometry.primaryDisplayHeight(screens: screens.map(\.frame))
        let stageAppKit: CGRect
        switch targetChoice {
        case .existingSpace, .newBlankDesktop:
            stageAppKit = WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: targetDisplay.visibleFrame)
        case .customStage:
            let base = customStageAppKitFrame == .zero
                ? WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: targetDisplay.visibleFrame)
                : customStageAppKitFrame
            stageAppKit = WindowGatherGeometry.clampStageFrame(base, within: targetDisplay.visibleFrame)
        }
        let stageAX = WindowGatherGeometry.appKitToAX(stageAppKit, primaryHeight: primaryHeight)

        activeStageAppKitFrame = stageAppKit
        activeStageAXFrame = stageAX
        if !isActive {
            snapshots.removeAll()
        }

        // Capture pre-gather snapshots and identify which selected apps currently live on targetDisplay's current Space.
        var appsOnOldTargetSpace: [pid_t] = []
        var preferredTitles: [pid_t: String] = [:]
        for appInfo in chosenApps {
            guard let running = NSRunningApplication(processIdentifier: appInfo.pid), !running.isTerminated else { continue }
            if let axWindow = WindowGatherAX.primaryWindow(for: appInfo.pid) {
                let title = WindowGatherAX.title(of: axWindow)
                preferredTitles[appInfo.pid] = title
                if !snapshots.contains(where: { $0.pid == appInfo.pid }),
                   let originalFrame = WindowGatherAX.frame(of: axWindow) {
                    snapshots.append(GatheredWindowSnapshot(
                        pid: appInfo.pid,
                        windowTitle: title,
                        originalAXFrame: originalFrame,
                        wasMinimized: WindowGatherAX.isMinimized(axWindow),
                        wasHidden: running.isHidden
                    ))
                }
                if appInfo.onTargetDisplay {
                    appsOnOldTargetSpace.append(appInfo.pid)
                }
            }
        }

        let needsSpaceSwitch: Bool
        switch targetChoice {
        case .newBlankDesktop:
            needsSpaceSwitch = true
        case .existingSpace(let space):
            needsSpaceSwitch = WindowGatherSpaceManager.currentSpaceID(for: targetDisplay.id) != space.spaceID
        case .customStage:
            needsSpaceSwitch = false
        }

        if needsSpaceSwitch {
            let transitDisplay = displays.first { $0.id != targetDisplay.id }
            let choice = targetChoice
            isBusy = true
            switch choice {
            case .newBlankDesktop:
                statusNotice = "正在「\(targetDisplay.name)」上新建空白桌面并切换过去…"
            case .existingSpace(let space):
                statusNotice = "正在切换到「\(targetDisplay.name) · \(space.title)」并移动选中应用…"
            case .customStage:
                break
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.isBusy = false }

                // Step 1: On multi-display setups, park apps currently on targetDisplay's old Space onto another display
                // BEFORE switching targetDisplay's Space. Once targetDisplay switches to the target Space, moving them
                // back via AXPosition lands them cleanly inside the new/target Space without swooshing back to Space 1!
                if let transit = transitDisplay, !appsOnOldTargetSpace.isEmpty {
                    let transitBounds = transit.bounds
                    for pid in appsOnOldTargetSpace {
                        guard let axWindow = WindowGatherAX.primaryWindow(for: pid, preferredTitle: preferredTitles[pid]) else { continue }
                        let currentSize = WindowGatherAX.size(of: axWindow) ?? CGSize(width: 900, height: 640)
                        let parkedFrame = CGRect(
                            x: transitBounds.minX + 40,
                            y: transitBounds.minY + 40,
                            width: min(currentSize.width, max(420, transitBounds.width - 80)),
                            height: min(currentSize.height, max(300, transitBounds.height - 80))
                        )
                        WindowGatherAX.setFrame(parkedFrame, on: axWindow)
                    }
                    try? await Task.sleep(nanoseconds: 160_000_000)
                }

                // Step 2: Create or switch to the target Space on targetDisplay.
                let transition: SpaceTransitionResult
                switch choice {
                case .newBlankDesktop:
                    transition = await WindowGatherSpaceManager.createAndSwitchToNewBlankSpace(on: targetDisplay)
                case .existingSpace(let space):
                    transition = await WindowGatherSpaceManager.switchToExistingSpace(space, on: targetDisplay)
                case .customStage:
                    transition = SpaceTransitionResult(succeeded: true, targetSpaceID: nil, stepsFromPreviousSpace: 0, message: nil)
                }

                self.availableSpaces = WindowGatherSpaceManager.listSpaces(for: targetDisplay.id)

                // Step 3: Pull & tile all selected apps into targetDisplay's active (newly switched) Space.
                let label: String
                switch choice {
                case .newBlankDesktop: label = "新建空白桌面"
                case .existingSpace(let space): label = space.title
                case .customStage: label = "当前桌面"
                }
                self.tileChosenApps(
                    chosenApps,
                    preferredTitles: preferredTitles,
                    stageAX: stageAX,
                    stageAppKit: stageAppKit,
                    spaceLabel: transition.succeeded ? label : nil,
                    fallbackMessage: transition.succeeded ? nil : transition.message,
                    skipFocusForPIDs: (transitDisplay == nil && transition.succeeded) ? Set(appsOnOldTargetSpace) : []
                )
            }
            return
        }

        let currentLabel: String?
        if case .existingSpace(let space) = targetChoice { currentLabel = space.title } else { currentLabel = nil }
        tileChosenApps(chosenApps, preferredTitles: preferredTitles, stageAX: stageAX, stageAppKit: stageAppKit, spaceLabel: currentLabel, fallbackMessage: nil, skipFocusForPIDs: [])
    }

    private func tileChosenApps(
        _ chosenApps: [GatherableApp],
        preferredTitles: [pid_t: String],
        stageAX: CGRect,
        stageAppKit: CGRect,
        spaceLabel: String?,
        fallbackMessage: String?,
        skipFocusForPIDs: Set<pid_t>
    ) {
        var items: [GatheredAppItem] = []
        var movedCount = 0

        for appInfo in chosenApps {
            guard let running = NSRunningApplication(processIdentifier: appInfo.pid), !running.isTerminated else { continue }
            if running.isHidden { running.unhide() }
            let preferred = preferredTitles[appInfo.pid] ?? ""
            if let axWindow = WindowGatherAX.primaryWindow(for: appInfo.pid, preferredTitle: preferred) {
                let title = preferred.isEmpty ? WindowGatherAX.title(of: axWindow) : preferred
                if WindowGatherAX.setFrame(stageAX, on: axWindow) {
                    movedCount += 1
                }
                items.append(GatheredAppItem(pid: appInfo.pid, name: appInfo.name, bundleID: appInfo.bundleID, preferredTitle: title))
            } else {
                items.append(GatheredAppItem(pid: appInfo.pid, name: appInfo.name, bundleID: appInfo.bundleID, preferredTitle: preferred))
            }
        }

        gatheredApps = items
        step = .active
        if let fallbackMessage {
            statusNotice = fallbackMessage
        } else if let spaceLabel {
            statusNotice = "已切换到「\(spaceLabel)」，并将 \(items.count) 个应用汇聚至目标区域（\(Int(stageAppKit.width)) × \(Int(stageAppKit.height))）"
        } else {
            statusNotice = movedCount > 0
                ? "已将 \(items.count) 个应用汇聚至目标区域（\(Int(stageAppKit.width)) × \(Int(stageAppKit.height))）"
                : "已开启悬浮切换条，点击图标可切换并对齐窗口。"
        }

        showSwitcherWindow()
        if let first = items.first(where: { !skipFocusForPIDs.contains($0.pid) }) ?? items.first {
            focusApp(first.pid)
        }
    }

    func focusApp(_ pid: pid_t) {
        guard let item = gatheredApps.first(where: { $0.pid == pid }),
              let running = NSRunningApplication(processIdentifier: pid),
              !running.isTerminated else {
            return
        }
        if running.isHidden { running.unhide() }

        if AXIsProcessTrusted() {
            WindowGatherAX.bringApplicationToFront(pid: pid)
            if let axWindow = WindowGatherAX.primaryWindow(for: pid, preferredTitle: item.preferredTitle) {
                let needsRefit: Bool
                if let current = WindowGatherAX.frame(of: axWindow) {
                    needsRefit = abs(current.minX - activeStageAXFrame.minX) > 4
                        || abs(current.minY - activeStageAXFrame.minY) > 4
                        || abs(current.width - activeStageAXFrame.width) > 8
                        || abs(current.height - activeStageAXFrame.height) > 8
                        || WindowGatherAX.isMinimized(axWindow)
                        || WindowGatherAX.isFullscreen(axWindow)
                } else {
                    needsRefit = true
                }
                if needsRefit {
                    WindowGatherAX.setFrame(activeStageAXFrame, on: axWindow)
                }
                WindowGatherAX.raise(axWindow)
            }
        }

        running.activate()
        activePID = pid
        switcherWindow?.orderFrontRegardless()
    }

    func realignAllGatheredWindows() {
        guard AXIsProcessTrusted(), isActive else { return }
        for item in gatheredApps {
            guard let running = NSRunningApplication(processIdentifier: item.pid), !running.isTerminated else { continue }
            if running.isHidden { running.unhide() }
            if let axWindow = WindowGatherAX.primaryWindow(for: item.pid, preferredTitle: item.preferredTitle) {
                WindowGatherAX.setFrame(activeStageAXFrame, on: axWindow)
            }
        }
        if let current = activePID {
            focusApp(current)
        }
        statusNotice = "已重新对齐全部汇聚窗口。"
    }

    func restoreAndExit() {
        if AXIsProcessTrusted() {
            for snapshot in snapshots {
                guard let running = NSRunningApplication(processIdentifier: snapshot.pid), !running.isTerminated else { continue }
                if let axWindow = WindowGatherAX.primaryWindow(for: snapshot.pid, preferredTitle: snapshot.windowTitle) {
                    WindowGatherAX.setFrame(snapshot.originalAXFrame, on: axWindow)
                    if snapshot.wasMinimized {
                        AXUIElementSetAttributeValue(axWindow, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
                    }
                }
                if snapshot.wasHidden {
                    running.hide()
                }
            }
        }
        snapshots.removeAll()
        gatheredApps.removeAll()
        activePID = nil
        closeSwitcherWindow()
        step = .selectApps
        statusNotice = "已恢复原有窗口布局并关闭悬浮切换条。"
        refreshDiscovery()
    }

    func dismissSwitcherOnly() {
        snapshots.removeAll()
        gatheredApps.removeAll()
        activePID = nil
        closeSwitcherWindow()
        step = .selectApps
        refreshDiscovery()
    }

    func icon(for pid: pid_t) -> NSImage {
        if let app = NSRunningApplication(processIdentifier: pid), let icon = app.icon {
            return icon
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    private func showSwitcherWindow() {
        if switcherWindow == nil {
            let panel = GatherSwitcherWindow(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.title = "XTools 窗口切换条"
            panel.identifier = NSUserInterfaceItemIdentifier("XToolsGatherSwitcher")
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.level = .floating
            panel.isMovableByWindowBackground = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = FirstMouseHostingView(rootView: GatherSwitcherBarView(controller: self))
            switcherWindow = panel
        }
        layoutSwitcherWindow()
        switcherWindow?.orderFrontRegardless()
    }

    func layoutSwitcherWindow() {
        guard let panel = switcherWindow, let targetDisplay else { return }
        let appCount = max(1, gatheredApps.count)
        let iconsWidth = CGFloat(appCount) * 40 + CGFloat(max(0, appCount - 1)) * 4
        let controlsWidth: CGFloat = 112
        let horizontalPadding: CGFloat = 24
        let barSize = CGSize(width: iconsWidth + controlsWidth + horizontalPadding, height: 48)
        let frame = WindowGatherGeometry.switcherBarFrame(visibleAppKitFrame: targetDisplay.visibleFrame, barSize: barSize, topMargin: 8)
        panel.setFrame(frame, display: true)
    }

    private func closeSwitcherWindow() {
        switcherWindow?.orderOut(nil)
        switcherWindow = nil
    }
}

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

private final class GatherSwitcherWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class GatherStagePreviewWindow: NSWindow, NSWindowDelegate {
    var onFrameChanged: ((CGRect) -> Void)?

    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        delegate = self
    }

    func windowDidMove(_ notification: Notification) {
        onFrameChanged?(frame)
    }

    func windowDidResize(_ notification: Notification) {
        onFrameChanged?(frame)
    }
}

private struct GatherStagePreviewContent: View {
    @ObservedObject var controller: WindowGatherController
    @Environment(\.colorScheme) private var scheme
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        let accent = WorkbenchColors.accent(for: scheme)
        ZStack {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(accent.opacity(0.82), style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                .padding(4)
            VStack(spacing: 12) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(accent)
                Text("汇聚目标窗口")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                Text("拖动空白区域移动位置，拖拽边缘调整大小；\n所选应用将平铺填满此区域（非全屏独占）。")
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .workbenchSecondaryText()
                Text("\(Int(controller.customStageAppKitFrame.width.rounded())) × \(Int(controller.customStageAppKitFrame.height.rounded())) 点")
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.primary.opacity(0.08), in: Capsule())
                HStack(spacing: 10) {
                    Button("取消", action: cancel)
                        .workbenchGlassButton()
                    Button("在此区域汇聚", action: confirm)
                        .workbenchGlassButton(prominent: true)
                }
                .padding(.top, 4)
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier(WorkbenchSurface(radius: 18, tint: accent.opacity(0.08), prominence: .floating))
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .tint(WorkbenchColors.controlTint(for: scheme))
    }
}

private struct GatherSwitcherBarView: View {
    @ObservedObject var controller: WindowGatherController
    @Environment(\.colorScheme) private var scheme
    @State private var hoveredPID: pid_t?

    var body: some View {
        let accent = WorkbenchColors.accent(for: scheme)
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(controller.gatheredApps) { item in
                    let active = controller.activePID == item.pid
                    let hovered = hoveredPID == item.pid
                    Button {
                        controller.focusApp(item.pid)
                    } label: {
                        VStack(spacing: 2) {
                            Image(nsImage: controller.icon(for: item.pid))
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .frame(width: 26, height: 26)
                            Circle()
                                .fill(active ? accent : .clear)
                                .frame(width: 4, height: 4)
                        }
                        .frame(width: 38, height: 38)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(accent.opacity(scheme == .dark ? 0.24 : 0.16))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 10)
                                            .strokeBorder(accent.opacity(0.55), lineWidth: 1)
                                    }
                            } else if hovered {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(.primary.opacity(0.09))
                            }
                        }
                        .scaleEffect(hovered ? 1.06 : 1.0)
                        .animation(.easeOut(duration: 0.12), value: hovered)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { isOver in hoveredPID = isOver ? item.pid : (hoveredPID == item.pid ? nil : hoveredPID) }
                    .help(item.name)
                    .accessibilityLabel("切换到 " + item.name)
                }
            }

            Divider().frame(height: 22).padding(.horizontal, 2)

            HStack(spacing: 4) {
                barAction(symbol: "rectangle.inset.filled", help: "重新对齐全部窗口") {
                    controller.realignAllGatheredWindows()
                }
                barAction(symbol: "slider.horizontal.3", help: "打开汇聚设置") {
                    controller.onOpenWorkbench?(controller.targetDisplay)
                }
                Menu {
                    Button("恢复原有位置并退出") { controller.restoreAndExit() }
                    Button("仅关闭悬浮切换条") { controller.dismissSwitcherOnly() }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("退出窗口汇聚")
                .accessibilityLabel("退出窗口汇聚")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .modifier(WorkbenchSurface(radius: 22, tint: accent.opacity(0.05), prominence: .floating))
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .tint(WorkbenchColors.controlTint(for: scheme))
    }

    private func barAction(symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(WorkbenchPress())
        .help(help)
        .accessibilityLabel(help)
    }
}
