import AppKit
import SwiftUI

private extension ToolPage {
    var summary: String {
        switch self {
        case .overview: ""
        case .settings: "快捷操作、启动选项、用户插件与可携带配置。"
        case .windowGather: "把应用汇聚到不同桌面，按布局平铺或在顶部浮动栏切换。"
        case .menuBar: "查看菜单栏中被遮挡的图标，或按显示器浏览全部图标。"
        case .gestures: "为触控板手势绑定快捷键，按应用分别生效。"
        case .shortcuts: "查询任意组合键的归属与冲突，或打开当前应用速查。"
        case .finder: "把文件操作放进 Finder 的上下文菜单。"
        case .selection: "选择划词方向、工具栏外观和文本操作。"
        case .screenshots: "框选、标注与交付截图。"
        case .recording: "区域录制视频，结束后拖拽剪辑。"
        case .ocr: "框选屏幕区域，离线识别文字。"
        case .fans: "查看芯片温度、风扇转速与散热记录。"
        case .power: "在出行休眠与服务器常驻间一键切换，体检阻止休眠应用并支持远程防偷窥黑屏与合盖常驻。"
        }
    }
}

struct ControlCenter: View {
    @ObservedObject var model: ToolModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionRail
    @State private var showingVersionHistory = false
    @AppStorage("plugins.sidebar.collapsed") private var pluginsCollapsed = false

    private let groups: [(String, [ToolPage])] = [
        ("捕获与识别", [.screenshots, .recording, .ocr]),
        ("输入", [.gestures, .shortcuts, .selection]),
        ("窗口与桌面", [.windowGather, .menuBar]),
        ("文件与设备", [.finder, .fans, .power])
    ]
    private var accent: Color { WorkbenchColors.accent(for: scheme) }

    var body: some View {
        HStack(spacing: 12) {
            sidebar
            VStack(spacing: 10) {
                workspaceHeader
                workspaceContent
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 12).padding(.top, 5).padding(.bottom, 12)
        .background { WorkbenchBackdrop().ignoresSafeArea() }
        .tint(WorkbenchColors.controlTint(for: scheme))
        .environment(\.highlightedShortcut, model.highlightedShortcut)
        .sheet(isPresented: $model.showingPluginManager) { PluginManager(model: model) }
        .sheet(isPresented: $model.showingPermissions) { PermissionPanel(model: model) }
        .sheet(isPresented: $showingVersionHistory) { VersionUpdatePanel(updater: model.onlineUpdater, version: model.version) }
        .alert("XTools", isPresented: Binding(get: { model.feedback != nil }, set: { if !$0 { model.feedback = nil } })) {
            Button("好") { model.feedback = nil }
        } message: { Text(model.feedback ?? "") }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: Brand.mark(size: 43)).accessibilityHidden(true)
                Text("XTools").font(.system(size: 22, weight: .semibold, design: .rounded))
            }.padding(.leading, 6).padding(.bottom, 10)
            ScrollViewReader { reader in
                ScrollView {
                    nav(.overview).id("builtin-overview")
                    if !model.plugins.enabled.isEmpty { pluginGroup }
                    ForEach(groups, id: \.0) { group in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.0).font(.system(size: 11.5, weight: .semibold)).workbenchSecondaryText()
                                .padding(.leading, 12)
                            ForEach(group.1) { nav($0) }
                        }.padding(.top, 6)
                    }
                }.scrollIndicators(.automatic)
                .xtoolsOnChange(of: model.plugins.enabled.map(\.id)) { old, new in
                    if new.contains(where: { !old.contains($0) }) { reader.scrollTo("builtin-overview") }
                }
                .xtoolsOnChange(of: model.route) { _, route in
                    if case .plugin = route {
                        pluginsCollapsed = false
                        reader.scrollTo("builtin-overview")
                    }
                }
            }
            Divider().padding(.vertical, 8)
            HStack(spacing: 2) {
                nav(.settings)
                WorkbenchVersionButton(version: model.version, updater: model.onlineUpdater) {
                    showingVersionHistory = true
                }
            }
            HStack(spacing: 8) {
                Text("外观").font(.callout)
                Spacer(minLength: 4)
                AppearancePicker().frame(width: 104)
            }
            .padding(.horizontal, 7).padding(.top, 10)
        }
        .padding(12).frame(width: 190)
        .modifier(WorkbenchSurface(radius: 24, tint: accent.opacity(0.06)))
    }

    private var pluginGroup: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Button {
                    pluginsCollapsed.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: pluginsCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold)).frame(width: 10)
                        Text("用户自定义").font(.system(size: 11.5, weight: .semibold))
                        Text(String(model.plugins.enabled.count)).font(.caption.monospacedDigit())
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).workbenchSecondaryText()
                .help(pluginsCollapsed ? "展开用户自定义" : "收起用户自定义")
                Button { model.showingPluginManager = true } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 22, height: 20)
                }
                .buttonStyle(.plain).workbenchSecondaryText()
                .accessibilityLabel("插件管理").help("管理全部插件")
            }.padding(.horizontal, 8)
            if !pluginsCollapsed {
                ForEach(model.plugins.sidebarItems(active: model.activePlugin)) { plugin in
                    navButton(.plugin(plugin.id), title: plugin.manifest.name, icon: plugin.symbol)
                }
            }
        }.padding(.top, 6)
    }

    private var workspaceHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.activePlugin?.manifest.name ?? model.page.title)
                    .font(.system(size: 23, weight: .semibold, design: .rounded)).accessibilityAddTraits(.isHeader)
                    .lineLimit(1)
                if let plugin = model.activePlugin {
                    Text("用户自定义 · " + plugin.id).font(.callout).workbenchSecondaryText().lineLimit(1)
                } else if model.page != .overview { Text(model.page.summary).font(.callout).workbenchSecondaryText() }
            }
            Spacer()
            if (model.page == .gestures && XToolsCapabilities.isGesturesBuilt) || model.page == .selection {
                let page = model.page
                Toggle("启用" + page.title, isOn: Binding(
                    get: { page == .gestures ? model.wantsGestures : model.wantsSelection },
                    set: { model.enable(page, $0) })).labelsHidden().toggleStyle(.switch)
            } else if model.page == .overview {
                Button {
                    model.refresh()
                    model.showingPermissions = true
                } label: {
                    HStack(spacing: 10) {
                        permissionStatus(model.permissionStatus.capture, granted: model.screenAllowed)
                        Divider().frame(height: 13)
                        permissionStatus(model.permissionStatus.accessibility, granted: model.trusted)
                    }
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .background(.primary.opacity(0.045), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(WorkbenchPress())
                .help("权限与签名")
                .accessibilityLabel("权限与签名，" + model.permissionStatus.capture + "，" + model.permissionStatus.accessibility)
            }
            Button { model.showActions?() } label: {
                Label("快捷操作", systemImage: "command").font(.callout.weight(.medium))
            }
            .keyboardShortcut("k", modifiers: .command)
            .help("搜索和执行快捷操作（⌘K）")
        }.padding(.horizontal, 19).padding(.vertical, 9)
    }

    private func permissionStatus(_ text: String, granted: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: granted ? "checkmark.circle.fill" : "lock.circle")
            Text(text).lineLimit(1)
        }
        .font(.callout.weight(.medium))
        .foregroundStyle(granted ? WorkbenchColors.success(for: scheme) : WorkbenchColors.attention(for: scheme))
        .fixedSize()
    }

    private var workspaceContent: some View {
        let shape = RoundedRectangle(cornerRadius: 22)
        return Group {
            if let plugin = model.activePlugin {
                PluginPage(item: plugin, library: model.plugins).id(plugin.digest)
            } else if model.page == .shortcuts {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsCard {
                        HStack(spacing: 0) {
                            ToolCommandHotKeyRow(hotKeys: model.toolCommandHotKeys, title: "当前应用速查",
                                                 caption: "全局快捷键呼出前台应用的快捷键浮窗",
                                                 symbol: "command.square", command: .showFrontAppShortcuts)
                            Button { model.onShowFrontAppShortcuts?() } label: { Label("打开", systemImage: "arrow.up.forward.app") }
                                .controlSize(.small).padding(.trailing, 16)
                        }
                    }
                    ShortcutInspectorView(initialChord: model.querySeed, openLocalSettings: model.revealShortcut)
                        .id(model.querySeed)
                }
                .padding(17).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) { pageContents }
                            .frame(maxWidth: 850, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20).padding(.vertical, 18)
                    }
                    .task(id: model.highlightedShortcut) {
                        guard let key = model.highlightedShortcut else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        reader.scrollTo(key, anchor: .center)
                    }
                }.id(model.page)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { shape.fill(Color(nsColor: .windowBackgroundColor)) }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false) }
    }

    private func nav(_ page: ToolPage) -> some View {
        navButton(.builtin(page), title: page.title, icon: page.icon)
    }

    private func navButton(_ destination: WorkbenchRoute, title: String, icon: String) -> some View {
        let selected = model.route == destination
        return Button {
            if destination == .builtin(.shortcuts) { model.query(nil) } else { model.navigate(destination) }
        } label: {
            HStack(spacing: 11) {
                Image(systemName: icon).font(.system(size: 14, weight: .medium)).frame(width: 20)
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .lineLimit(1)
            }.padding(.leading, 11).padding(.trailing, 4)
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 30)
                .background {
                    if selected {
                        Capsule().fill(accent.opacity(scheme == .dark ? 0.22 : 0.12))
                            .matchedGeometryEffect(id: "rail", in: selectionRail)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.route)
                .foregroundStyle(selected ? accent : .primary).contentShape(Rectangle())
        }.buttonStyle(WorkbenchPress()).help(title)
    }

    @ViewBuilder private var pageContents: some View {
        switch model.page {
        case .overview:
            WorkbenchHome(model: model)
        case .settings:
            SettingsCard(title: "快捷操作", caption: "工作台中按 ⌘K 即可搜索。另设全局键，即可从其他应用直接呼出。") {
                SettingsRow(title: "全局快捷键", symbol: "command.square") {
                    HStack {
                        ShortcutRecorder(chord: Binding(get: { model.actionsKey }, set: model.setActionsKey)).frame(width: 170)
                        if model.actionsKey != nil { Button("清除") { model.setActionsKey(nil) }.controlSize(.small) }
                    }
                }.shortcutDestination("actions.shortcut")
                if let issue = model.actionKeyError { SettingsNotice(text: issue, tone: .orange) }
                SettingsDivider()
                SettingsRow(title: "晃动鼠标打开快捷菜单", caption: "松开鼠标按键，4 秒内连续往返 6 次，在指针旁选择截图、录屏等操作。",
                            symbol: "computermouse") {
                    Toggle("晃动鼠标打开快捷菜单", isOn: $model.pointerShakeMenuEnabled)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
            SettingsCard {
                SettingsRow(title: "登录时启动", caption: model.loginStatus == .requiresApproval ? "等待系统批准" : nil,
                            symbol: "power") {
                    Toggle("登录时启动", isOn: Binding(
                        get: { [.enabled, .requiresApproval].contains(model.loginStatus) },
                        set: model.changeLogin))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
            PluginSettings(model: model)
            WorkbenchPreferences()
            ConfigurationMigrationView(model: model)
            BuildCompatibilityCard()
        case .windowGather:
            WindowGatherView(controller: model.windowGather, trusted: model.trusted, authorize: model.requestAccessibility)
            WorkspaceHotKeysCard(hotKeys: model.toolCommandHotKeys, windowGather: model.windowGather)
        case .menuBar:
            MenuBarSettingsView(preferences: model.menuBarPreferences, trusted: model.trusted,
                                authorize: model.requestAccessibility, preview: { model.previewMenuBar?($0) })
            SettingsCard(title: "全局快捷键") {
                ToolCommandHotKeyRow(hotKeys: model.toolCommandHotKeys, title: MenuBarLabels.feature,
                                     caption: "在任意应用中打开或收起图标面板", symbol: "menubar.rectangle",
                                     command: .toggleMenuBar)
            }
        case .gestures:
            if XToolsCapabilities.isGesturesBuilt {
                HStack {
                    Text(model.status(for: .gestures)).font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Button(action: model.showTest) { Label("测试手势", systemImage: "hand.tap") }
                }
                GestureBindingsView(adoption: $model.pendingGestureAdoption).padding(16)
                if let last = model.lastGestureAction {
                    LabeledContent("最近后台动作", value: last).font(.callout)
                }
                permission
            } else {
                XToolsDisabledFeatureView(feature: .gestures)
            }
        case .finder:
            if XToolsCapabilities.isFinderBuilt {
                HStack {
                    LabeledContent("Finder 右键菜单", value: model.status(for: .finder))
                    Button("管理扩展", action: model.openFinderSettings)
                }
                Divider()
                FinderMenuSettingsView()
                FinderTransferHistoryView()
            } else {
                XToolsDisabledFeatureView(feature: .finder)
            }
        case .selection: SelectionSettingsView(lastResult: model.lastSelectionResult).padding(16); permission
        case .screenshots:
            ScreenshotSettingsView(tool: model.screenshots, inspect: model.query, openShelf: { model.onOpenShelf?() },
                                   extraShortcuts: AnyView(
                                    ToolCommandHotKeyRow(hotKeys: model.toolCommandHotKeys, title: "重复上次选区",
                                                         symbol: "arrow.counterclockwise", command: .repeatCapture)))
        case .recording:
            RecordingSettingsView(tool: model.screenshots, inspect: model.query)
        case .ocr:
            OCRSettingsView(tool: model.screenshots, hotKeys: model.toolCommandHotKeys, inspect: model.query)
        case .fans:
            if XToolsCapabilities.isFansBuilt {
                FanControlView()
            } else {
                XToolsDisabledFeatureView(feature: .fans)
            }
        case .power: PowerSleepView(controller: model.powerSleep)
        case .shortcuts: EmptyView()
        }
    }

    private var permission: some View {
        HStack(spacing:10) {
            Image(systemName: model.trusted ? "checkmark.shield" : "lock.shield").foregroundStyle(accent)
            Text(model.trusted ? "辅助功能已授权" : "辅助功能待授权").font(.callout)
            if model.page == .overview {
                Text("·").foregroundStyle(.tertiary)
                Text(model.screenAllowed ? "屏幕录制已授权" : "屏幕录制待授权").font(.callout)
            }
            Spacer()
            Button("查看权限") { model.refresh(); model.showingPermissions = true }
        }.padding(.horizontal,12).padding(.vertical,8)
    }
}

private struct WorkbenchVersionButton: View {
    let version: String
    @ObservedObject var updater: OnlineUpdateController
    let show: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let hasUpdate = updater.phase.hasNewVersion
        Button(action: show) {
            ZStack(alignment: .topTrailing) {
                Text("v" + version)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .workbenchSecondaryText()
                    .frame(width: 52, height: 32, alignment: .trailing)
                    .offset(y: hasUpdate ? 6 : 0)
                if hasUpdate {
                    Text("new")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(WorkbenchColors.accent(for: scheme), in: Capsule())
                }
            }
            .padding(.trailing, 7).padding(.leading, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkbenchPress())
        .help("版本与更新")
        .accessibilityLabel("版本与更新，v" + version)
        .accessibilityValue(hasUpdate ? "有新版本" : "")
    }
}

private struct BuildCompatibilityCard: View {
    @Environment(\.colorScheme) private var scheme
    @State private var expanded = false

    var body: some View {
        SettingsCard(
            title: "系统兼容与构建能力",
            caption: "\(XToolsCapabilities.runtimeOSLabel) · 编译基线 \(XToolsCapabilities.compiledSDKLabel) · 最低运行 \(XToolsCapabilities.minimumSystemLabel)"
        ) {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(XToolsCapabilities.diagnosticRows.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { SettingsDivider() }
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: item.active ? "checkmark.circle.fill" : "minus.circle")
                                .foregroundStyle(item.active ? WorkbenchColors.success(for: scheme) : .secondary)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.title).font(.callout.weight(.medium))
                                    Spacer()
                                    Text(item.status).font(.caption.monospacedDigit()).workbenchSecondaryText()
                                }
                                Text(item.detail).font(.caption).workbenchSecondaryText()
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }
                .padding(.top, 4)
            } label: {
                Text(expanded ? "收起兼容矩阵详情" : "查看各模块与系统 API 兼容状态")
                    .font(.callout)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }
}
