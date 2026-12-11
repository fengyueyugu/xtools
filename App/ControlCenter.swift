import AppKit
import SwiftUI

private extension ToolPage {
    var summary: String {
        switch self {
        case .overview: ""
        case .windowGather: "把应用汇聚到不同桌面，按布局平铺或在顶部浮动栏切换。"
        case .menuBar: "为每块显示器选择图标范围与双箭头联动。"
        case .gestures: "为触控板手势绑定快捷键，按应用分别生效。"
        case .shortcuts: "查询任意组合键的归属与冲突，或打开当前应用速查。"
        case .finder: "把文件操作放进 Finder 的上下文菜单。"
        case .selection: "选择划词方向、工具栏外观和文本操作。"
        case .screenshots: "框选、标注与交付截图。"
        case .recording: "区域录制视频，结束后拖拽剪辑。"
        case .ocr: "框选屏幕区域，离线识别文字。"
        case .fans: "查看芯片温度、风扇转速与散热记录。"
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

    private let groups: [(String, [ToolPage])] = [
        ("捕获与识别", [.screenshots, .recording, .ocr]),
        ("输入", [.gestures, .shortcuts, .selection]),
        ("窗口与桌面", [.windowGather, .menuBar]),
        ("文件与设备", [.finder, .fans])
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
                VStack(alignment: .leading, spacing: 2) {
                    Text("XTools").font(.system(size: 22, weight: .semibold, design: .rounded))
                    Text("v" + model.version).font(.system(size: 11, weight: .medium, design: .monospaced)).workbenchSecondaryText()
                }
            }.padding(.leading, 6).padding(.bottom, 15)
            ScrollView {
                nav(.overview)
                ForEach(groups, id: \.0) { group in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.0).font(.system(size: 11.5, weight: .semibold)).workbenchSecondaryText()
                            .padding(.leading, 12)
                        ForEach(group.1) { nav($0) }
                    }.padding(.top, 8)
                }
            }.scrollIndicators(.hidden)
            Divider().padding(.vertical, 8)
            Button {
                showingVersionHistory = true
            } label: {
                Label("版本与更新", systemImage: "arrow.clockwise.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.workbenchActionButton()
            Toggle("登录时启动", isOn: Binding(
                get: { [.enabled, .requiresApproval].contains(model.loginStatus) },
                set: model.changeLogin))
                .toggleStyle(.switch).controlSize(.mini).font(.callout).padding(.horizontal, 7).padding(.top, 9)
            if model.loginStatus == .requiresApproval { Text("等待系统批准").font(.caption) }
        }
        .padding(12).frame(width: 190)
        .modifier(WorkbenchSurface(radius: 24, tint: accent.opacity(0.06)))
    }

    private var workspaceHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.page == .overview ? "工作台" : model.page.title)
                    .font(.system(size: 28, weight: .semibold, design: .rounded)).accessibilityAddTraits(.isHeader)
                if model.page != .overview { Text(model.page.summary).font(.callout).workbenchSecondaryText() }
            }
            Spacer()
            if [.gestures, .selection].contains(model.page) {
                let page = model.page
                Toggle("启用" + page.title, isOn: Binding(
                    get: { page == .gestures ? model.wantsGestures : model.wantsSelection },
                    set: { model.enable(page, $0) })).labelsHidden().toggleStyle(.switch)
            } else if model.page == .overview {
                let ready = model.trusted && model.screenAllowed
                let tone = ready ? WorkbenchColors.success(for: scheme) : WorkbenchColors.attention(for: scheme)
                Button {
                    model.refresh()
                    model.showingPermissions = true
                } label: {
                    Label(ready ? "访问权限就绪" : "权限待配置", systemImage: ready ? "checkmark.shield.fill" : "lock.shield")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(tone)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(tone.opacity(scheme == .dark ? 0.14 : 0.10), in: Capsule())
                        .overlay { Capsule().strokeBorder(tone.opacity(0.32)) }
                        .contentShape(Capsule())
                }
                .buttonStyle(WorkbenchPress())
            }
        }.padding(.horizontal, 19).padding(.vertical, 13)
            .modifier(WorkbenchSurface(radius: 21))
    }

    private var workspaceContent: some View {
        let shape = RoundedRectangle(cornerRadius: 22)
        return Group {
            if model.page == .shortcuts {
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
                    ShortcutInspectorView(initialChord: model.querySeed,
                        openLocalSettings: { target in
                            switch target {
                            case .gestures: model.page = .gestures
                            case .screenshots: model.page = .screenshots
                            case .toolCommands: model.page = .ocr
                            }
                        })
                        .id(model.querySeed)
                }
                .padding(17).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) { pageContents }
                        .frame(maxWidth: 760, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20).padding(.vertical, 18)
                }.id(model.page)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { shape.fill(Color(nsColor: .windowBackgroundColor).opacity(reduceTransparency ? 1 : (scheme == .dark ? 0.84 : 0.86))) }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false) }
    }

    private func nav(_ page: ToolPage) -> some View {
        let child = page == .recording
        return Button {
            if page == .shortcuts { model.query(nil) } else { model.page = page }
        } label: {
            HStack(spacing: 10) {
                if child {
                    RoundedRectangle(cornerRadius: 1).fill(.primary.opacity(0.14)).frame(width: 1.5, height: 18)
                        .padding(.leading, 9).padding(.trailing, 2)
                }
                Image(systemName: page.icon)
                    .font(.system(size: child ? 12.5 : 14, weight: .medium))
                    .frame(width: child ? 16 : 20)
                Text(page.title)
                    .font(.system(size: child ? 12.5 : 13, weight: model.page == page ? .semibold : .medium))
                Spacer()
            }.padding(.horizontal, 11).frame(height: child ? 27 : 30)
                .background {
                    if model.page == page {
                        if #available(macOS 26.0, *), !reduceTransparency {
                            ZStack {
                                Capsule().fill(.clear)
                                    .glassEffect(.regular.tint(accent.opacity(scheme == .dark ? 0.26 : 0.18)), in: Capsule())
                                Capsule().fill(accent.opacity(scheme == .dark ? 0.18 : 0.12))
                            }
                            .matchedGeometryEffect(id:"rail",in:selectionRail)
                        } else {
                            Capsule().fill(accent.opacity(0.14))
                                .matchedGeometryEffect(id:"rail",in:selectionRail)
                        }
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration:0.18),value:model.page)
                .foregroundStyle(model.page == page ? accent : .primary).contentShape(Rectangle())
        }.buttonStyle(WorkbenchPress())
    }

    @ViewBuilder private var pageContents: some View {
        switch model.page {
        case .overview:
            WorkbenchHome(model:model)
            ConfigurationMigrationView(model: model)
        case .windowGather:
            WindowGatherView(controller: model.windowGather, trusted: model.trusted, authorize: model.requestAccessibility)
            WorkspaceHotKeysCard(hotKeys: model.toolCommandHotKeys, windowGather: model.windowGather)
        case .menuBar:
            MenuBarSettingsView(preferences: model.menuBarPreferences, trusted: model.trusted,
                                authorize: model.requestAccessibility, preview: { model.previewMenuBar?($0) })
        case .gestures:
            HStack {
                Text(model.status(for: .gestures)).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(action: model.showTest) { Label("测试手势", systemImage: "hand.tap") }
            }
            GestureBindingsView(adoption: $model.pendingGestureAdoption).padding(16).modifier(WorkbenchSurface())
            if let last = model.lastGestureAction {
                LabeledContent("最近后台动作", value: last).font(.callout)
            }
            permission
        case .finder:
            HStack {
                LabeledContent("Finder 右键菜单", value: model.status(for: .finder))
                Button("管理扩展", action: model.openFinderSettings)
            }
            Divider()
            FinderMenuSettingsView()
            FinderTransferHistoryView()
        case .selection: SelectionSettingsView(lastResult: model.lastSelectionResult).padding(16).modifier(WorkbenchSurface()); permission
        case .screenshots:
            ScreenshotSettingsView(tool: model.screenshots, inspect: model.query, openShelf: { model.onOpenShelf?() },
                                   extraShortcuts: AnyView(
                                    ToolCommandHotKeyRow(hotKeys: model.toolCommandHotKeys, title: "重复上次选区",
                                                         symbol: "arrow.counterclockwise", command: .repeatCapture)))
        case .recording:
            RecordingSettingsView(tool: model.screenshots, inspect: model.query)
        case .ocr:
            OCRSettingsView(tool: model.screenshots, hotKeys: model.toolCommandHotKeys, inspect: model.query)
        case .fans: FanControlView()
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
