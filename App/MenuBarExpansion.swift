import AppKit
import ApplicationServices
import SwiftUI

struct MenuBarExpansionLayout {
    let frame: CGRect
    let columns: Int

    init(screen: CGRect, visible: CGRect, barHeight: CGFloat, anchorX: CGFloat, itemCount: Int, hasNotice: Bool) {
        let margin = min(10, max(0, (visible.width - 1) / 2))
        let width = max(1, min(548, visible.width - margin * 2))
        columns = max(1, Int((width - 18) / 84))
        let rows = itemCount == 0 ? 0 : min(4, (itemCount + columns - 1) / columns)
        let contentHeight: CGFloat = rows == 0 ? 78 : 18 + CGFloat(rows) * 64
        let top = max(visible.minY + 1, min(screen.maxY - barHeight, visible.maxY) - 7)
        let height = max(1, min(43 + contentHeight + (hasNotice ? 29 : 0), top - visible.minY))
        let left = min(max(anchorX - width / 2, visible.minX + margin), visible.maxX - margin - width)
        frame = CGRect(x: left, y: top - height, width: width, height: height)
    }
}

@MainActor final class MenuBarExpansion: NSObject {
    private struct Placement {
        let display: MenuBarDisplay
        let x: CGFloat
        let statusItemArea: CGRect?
        var opensAll = false
    }

    private enum Selection {
        case mirrored([MenuBarCommand])
        case activated(Bool)
    }

    private let state = MenuBarPanelState()
    private let preferences: MenuBarPreferences
    private lazy var overflowMonitor = MenuBarOverflowMonitor(preferences: preferences)
    private var panel: MenuBarPanelWindow?
    private var placement: Placement?
    private var reader: Task<MenuBarItems.Snapshot, Never>?
    private var activating: Task<Selection, Never>?
    private var generation = 0
    private var localMonitor: Any?
    private var globalMonitor: Any?
    var openWorkbench: ((MenuBarDisplay?) -> Void)?
    var openSettings: ((MenuBarDisplay?) -> Void)?
    var requestAccessibility: (() -> Void)?

    init(preferences: MenuBarPreferences) {
        self.preferences = preferences
        super.init()
    }

    func preferencesChanged() {
        overflowMonitor.onClick = { [weak self] display, button in self?.toggleFromSystemOverflow(on: display, button: button) }
        overflowMonitor.update()
        guard let placement else { return }
        if case .permission = state.phase, AXIsProcessTrusted() {
            show(at: placement)
            return
        }
        if !AXIsProcessTrusted() {
            reader?.cancel()
            state.phase = .permission
        }
        if !placement.opensAll { state.scope = preferences.settings(for: placement.display.id).scope }
        layoutPanel()
    }

    func stop() {
        close()
        overflowMonitor.stop()
    }

    private func toggleFromSystemOverflow(on display: MenuBarDisplay, button: CGRect) {
        if placement?.display.id == display.id && panel?.isVisible == true {
            close()
            return
        }
        let center = display.appKitPoint(CGPoint(x: button.midX, y: button.midY))
        let hitArea = CGRect(x: center.x - button.width / 2 - 3, y: center.y - button.height / 2 - 3,
                             width: button.width + 6, height: button.height + 6)
        show(at: Placement(display: display, x: center.x, statusItemArea: hitArea, opensAll: true))
    }

    func toggle(statusButton: NSStatusBarButton, event: NSEvent?) {
        if panel?.isVisible == true {
            close()
            return
        }
        let buttonFrame = statusButton.window.map { $0.convertToScreen(statusButton.convert(statusButton.bounds, to: nil)) }
        let physicalClick = event?.type == .leftMouseUp || event?.type == .leftMouseDown
        let cursor = NSEvent.mouseLocation
        if physicalClick, let display = screenAtMenubar(cursor) {
            let height = display.barHeight + 4
            let clickArea = CGRect(x: cursor.x - 22, y: display.frame.maxY - height, width: 44, height: height)
            show(at: Placement(display: display, x: cursor.x, statusItemArea: clickArea))
        } else if let frame = buttonFrame,
                  let display = screenAtMenubar(CGPoint(x: frame.midX, y: frame.midY)) {
            show(at: Placement(display: display, x: frame.midX, statusItemArea: frame.insetBy(dx: -4, dy: -4)))
        } else {
            toggle(on: NSScreen.main)
        }
    }

    func toggle(on screen: NSScreen?, anchor: CGRect? = nil) {
        if panel?.isVisible == true {
            close()
            return
        }
        guard let screen = screen ?? NSScreen.main, let display = MenuBarDisplay(screen: screen) else { return }
        if let anchor {
            show(at: Placement(display: display, x: anchor.midX, statusItemArea: anchor, opensAll: true))
        } else {
            preview(display)
        }
    }

    func preview(_ display: MenuBarDisplay) {
        show(at: Placement(display: display, x: display.visibleFrame.maxX - 115, statusItemArea: nil))
    }

    func close() {
        generation &+= 1
        activating?.cancel()
        activating = nil
        reader?.cancel()
        reader = nil
        panel?.orderOut(nil)
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        placement = nil
    }

    private func screenAtMenubar(_ point: CGPoint) -> MenuBarDisplay? {
        NSScreen.screens.lazy.compactMap(MenuBarDisplay.init(screen:)).first { display in
            display.frame.insetBy(dx: 0, dy: -1).contains(point) &&
                display.frame.maxY - point.y <= display.barHeight + 4
        }
    }

    private func show(at placement: Placement, notice: String? = nil) {
        close()
        self.placement = placement
        state.displayName = placement.display.name
        // The chevron is an entry point to the whole bar, even when a
        // previous preview used the hidden-only filter.
        state.scope = placement.opensAll ? .all : preferences.settings(for: placement.display.id).scope
        state.notice = notice
        state.phase = AXIsProcessTrusted() ? .loading : .permission
        let window = panel ?? makePanel()
        panel = window
        layoutPanel()
        window.makeKeyAndOrderFront(nil)
        monitorDismissal()

        guard case .loading = state.phase else { return }
        let apps = NSWorkspace.shared.runningApplications
        let appByPID = Dictionary(apps.map { ($0.processIdentifier, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = apps.filter {
            $0.bundleURL?.pathExtension.lowercased() == "app" || MenuBarItems.systemHosts.contains($0.bundleIdentifier ?? "")
        }.map(\.processIdentifier)
        let agent = apps.first { $0.bundleIdentifier == MenuBarItems.agentBundleID }?.processIdentifier
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let display = placement.display
        let displays = preferences.displays
        let worker = Task.detached(priority: .userInitiated) {
            MenuBarItems.read(processes: candidates, agent: agent, excluding: ownPID, display: display, displays: displays)
        }
        reader = worker
        let request = generation
        Task { [weak self] in
            let found = await worker.value
            guard let self, self.generation == request else { return }
            self.reader = nil
            if AXIsProcessTrusted() {
                let anonymous = Dictionary(grouping: found.items.filter { $0.title == nil }, by: \.owner)
                var index: [pid_t: Int] = [:]
                self.state.phase = .items(found.items.enumerated().map { offset, value in
                    var ordinal: Int?
                    if value.title == nil, (anonymous[value.owner]?.count ?? 0) > 1 {
                        index[value.owner, default: 0] += 1
                        ordinal = index[value.owner]
                    }
                    return MenuBarPanelEntry(id: offset, item: value, hidden: found.hidden.contains(offset),
                                             app: appByPID[value.owner], ordinal: ordinal)
                })
            } else {
                self.state.phase = .permission
            }
            self.layoutPanel()
        }
    }

    private func makePanel() -> MenuBarPanelWindow {
        let window = MenuBarPanelWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
        window.title = MenuBarLabels.feature
        window.identifier = NSUserInterfaceItemIdentifier("XToolsMenuBarExpansion")
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window.contentView = NSHostingView(rootView: MenuBarExpansionView(state: state,
            select: { [weak self] in self?.select($0) },
            changeScope: { [weak self] scope in
                guard let self, let display = self.placement?.display else { return }
                self.state.scope = scope
                self.layoutPanel()
                self.preferences.setScope(scope, for: display.id)
            },
            settings: { [weak self] in
                guard let self else { return }
                let display = self.placement?.display
                self.close()
                self.openSettings?(display)
            },
            requestAccess: { [weak self] in
                self?.close()
                self?.requestAccessibility?()
            },
            workbench: { [weak self] in
                guard let self else { return }
                let display = self.placement?.display
                self.close()
                self.openWorkbench?(display)
            }))
        return window
    }

    private func layoutPanel() {
        guard let placement, let panel else { return }
        let display = placement.display
        var available = display.visibleFrame
        if let anchor = placement.statusItemArea, anchor.minY < available.maxY {
            available.size.height = max(1, anchor.minY - available.minY)
        }
        let layout = MenuBarExpansionLayout(screen: display.frame, visible: available,
                                            barHeight: display.barHeight, anchorX: placement.x,
                                            itemCount: state.entries.count, hasNotice: state.notice != nil)
        state.columns = layout.columns
        panel.setFrame(layout.frame, display: true)
    }

    private func monitorDismissal() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] event in
            self?.dismissIfOutside(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            if event.type == .keyDown {
                if self?.panel?.isVisible == true && event.keyCode == 53 {
                    self?.close()
                    return nil
                }
            } else {
                self?.dismissIfOutside(event)
            }
            return event
        }
    }

    private func dismissIfOutside(_ event: NSEvent) {
        guard let panel, panel.isVisible, let placement else { return }
        let point = event.cgEvent.map { placement.display.appKitPoint($0.location) } ?? NSEvent.mouseLocation
        if !panel.frame.contains(point) && placement.statusItemArea?.contains(point) != true {
            close()
        }
    }

    private func select(_ entry: MenuBarPanelEntry) {
        guard let panel, let placement else { return }
        let cursor = NSEvent.mouseLocation
        let point = panel.frame.contains(cursor) ? cursor : CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        close()
        let request = generation
        let item = entry.item
        let display = placement.display
        let agent = NSRunningApplication.runningApplications(withBundleIdentifier: MenuBarItems.agentBundleID).first?.processIdentifier
        let selection = Task.detached(priority: .userInitiated) {
            guard let active = MenuBarItems.resolve(item, on: display, agent: agent), !Task.isCancelled else {
                return Selection.activated(false)
            }
            let commands = MenuBarItems.commandsForHiddenItem(active, on: display.statusArea)
            if commands.contains(where: { $0.title != nil }) { return Selection.mirrored(commands) }
            let revealed = await MenuBarItems.revealHidden(active, on: display, agent: agent)
            guard !Task.isCancelled else { return Selection.activated(false) }
            guard let current = revealed ?? MenuBarItems.resolve(active, on: display, agent: agent),
                  !Task.isCancelled else { return Selection.activated(false) }
            return Selection.activated(current.activate())
        }
        activating = selection
        Task { [weak self] in
            let result = await selection.value
            guard let self, self.generation == request else { return }
            self.activating = nil
            switch result {
            case .mirrored(let commands):
                let menu = self.makeMenu(commands, title: entry.title)
                menu.popUp(positioning: nil, at: point, in: nil)
            case .activated(false):
                self.show(at: placement, notice: "「\(entry.title)」未响应，已刷新。可按住 ⌥ 点击系统双箭头使用原生菜单。")
            case .activated(true):
                break
            }
        }
    }

    private func makeMenu(_ commands: [MenuBarCommand], title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        for command in commands {
            guard let title = command.title else {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: title, action: #selector(performMenuCommand(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = command
            item.isEnabled = command.enabled
            item.state = command.checked ? .on : .off
            if !command.children.isEmpty { item.submenu = makeMenu(command.children, title: title) }
            menu.addItem(item)
        }
        return menu
    }

    @objc private func performMenuCommand(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? MenuBarCommand else { return }
        Task.detached(priority: .userInitiated) { _ = command.activate() }
    }
}

private final class MenuBarPanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private struct MenuBarPanelEntry: Identifiable {
    private static let systemSymbols = [
        "battery": "battery.75percent", "wifi": "wifi", "clock": "clock", "bluetooth": "dot.radiowaves.left.and.right",
        "sound": "speaker.wave.2", "display": "display", "displays": "display", "controlcenter": "switch.2",
        "focusmode": "moon", "timemachine": "clock.arrow.circlepath", "airplay": "rectangle.on.rectangle",
        "audiovideo": "video.fill", "airdrop": "airdrop", "spotlight": "magnifyingglass",
        "nowplaying": "play.circle", "musicrecognition": "shazam.logo", "vpn": "network.badge.shield.half.filled",
        "keyboardbrightness": "light.max", "screenmirroring": "rectangle.on.rectangle",
        "user": "person.crop.circle", "textinput": "keyboard", "accessibility": "accessibility"
    ]

    let id: Int
    let item: MenuBarItem
    let hidden: Bool
    let title: String
    let help: String
    let icon: NSImage

    init(id: Int, item: MenuBarItem, hidden: Bool, app: NSRunningApplication?, ordinal: Int?) {
        self.id = id
        self.item = item
        self.hidden = hidden
        let owner = app?.localizedName ?? "状态栏图标"
        let identifier = item.identifier ?? ""
        let key = String(identifier.split(separator: ".").last ?? "").lowercased()
        let system = identifier.lowercased().hasPrefix("com.apple.menuextra.")
        let input = app?.bundleURL?.path.contains("/Input Methods/") == true || owner.contains("拼音") || owner == "TextInputMenuAgent"
        let search = item.title == "搜索" || item.title == "Spotlight"
        let shortNames = ["wifi": "Wi-Fi", "audiovideo": "音视频", "battery": "电池", "controlcenter": "控制中心"]
        let name = owner == "TextInputMenuAgent" ? "输入法" : owner
        let fallback = ordinal.map { name + " · " + String($0) } ?? name
        title = system ? shortNames[key] ?? item.title ?? fallback : item.title ?? fallback
        help = system || owner == title ? item.title ?? title : "\(owner) · \(title)"
        let symbol = input ? "keyboard" : search ? "magnifyingglass" : (system ? Self.systemSymbols[key] : nil)
        let source = item.iconData.flatMap { NSImage(data: $0) }
        let native = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        icon = source ?? native ?? app?.icon ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
    }
}

@MainActor private final class MenuBarPanelState: ObservableObject {
    enum Phase {
        case loading, permission, items([MenuBarPanelEntry])
    }

    @Published var phase: Phase = .loading
    @Published var notice: String?
    @Published var columns = 1
    @Published var scope = MenuBarScope.all
    @Published var displayName = ""

    var entries: [MenuBarPanelEntry] {
        guard case .items(let entries) = phase else { return [] }
        return scope == .all ? entries : entries.filter(\.hidden)
    }
}

private struct MenuBarExpansionView: View {
    @ObservedObject var state: MenuBarPanelState
    @Environment(\.colorScheme) private var scheme
    let select: (MenuBarPanelEntry) -> Void
    let changeScope: (MenuBarScope) -> Void
    let settings: () -> Void
    let requestAccess: () -> Void
    let workbench: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "menubar.rectangle").workbenchSecondaryText().accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(MenuBarLabels.feature).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text(state.displayName).font(.caption).workbenchSecondaryText().lineLimit(1)
                }
                Spacer()
                if case .items = state.phase {
                    Picker("图标显示范围", selection: Binding(get: { state.scope }, set: changeScope)) {
                    Text("隐藏").tag(MenuBarScope.hidden)
                        Text("全部").tag(MenuBarScope.all)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 125)
                }
                Button(action: settings) { Image(systemName: "gearshape") }
                    .workbenchGlassButton().help(MenuBarLabels.options).accessibilityLabel(MenuBarLabels.options)
                Button(action: workbench) {
                    Label("工作台", systemImage: "arrow.up.right.square")
                }.workbenchGlassButton().font(.callout)
            }.padding(.horizontal, 15).frame(height: 44)
            Divider().padding(.horizontal, 12)
            if let notice = state.notice {
                Text(notice).font(.caption).workbenchSecondaryText().lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading).padding(.horizontal, 15)
            }
            switch state.phase {
            case .loading:
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small)
                    Text("正在读取菜单栏…").workbenchSecondaryText()
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            case .permission:
                VStack(spacing: 8) {
                    Text("开启辅助功能后，可在这里打开菜单栏图标。").workbenchSecondaryText()
                    Button("授权辅助功能", action: requestAccess).workbenchGlassButton(prominent: true)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            case .items:
                let items = state.entries
                if items.isEmpty {
                    Text(state.scope == .hidden ? "这块屏幕上未发现被挡住或挤出的图标。" : "当前未找到可操作的菜单栏图标。")
                        .workbenchSecondaryText()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: state.columns), spacing: 5) {
                            ForEach(items) { item in
                                MenuBarExpansionTile(entry: item) { select(item) }
                            }
                        }.padding(9)
                    }
                }
            }
        }
        .font(.callout)
        .tint(WorkbenchColors.controlTint(for: scheme))
        .modifier(WorkbenchSurface(radius: 20, prominence: .floating))
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }
}

private struct MenuBarExpansionTile: View {
    let entry: MenuBarPanelEntry
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(nsImage: entry.icon).resizable().scaledToFit().frame(width: 25, height: 25)
                    .accessibilityHidden(true)
                Text(entry.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }.frame(maxWidth: .infinity).frame(height: 59)
                .background(.primary.opacity(hovered ? 0.12 : 0.055), in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .onHover { hovered = $0 }
            .help(entry.help)
            .accessibilityLabel(entry.help)
    }
}
