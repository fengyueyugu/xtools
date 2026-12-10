import AppKit
import SwiftUI

private extension ToolPage {
    var summary: String {
        switch self {
        case .overview: ""
        case .menuBar: "为每块显示器选择图标范围与双箭头联动。"
        case .gestures: "编辑触控板手势、适用应用和快捷键。"
        case .shortcuts: "默认查看运行中的程序，系统快捷键单独列出。"
        case .finder: "把文件操作放进 Finder 的上下文菜单。"
        case .selection: "选择划词方向、工具栏外观和文本操作。"
        case .screenshots: "选择截取范围、输出位置与图像格式。"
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

    private let groups: [(String, [ToolPage])] = [
        ("输入与交互", [.menuBar, .gestures, .shortcuts, .selection]),
        ("文件与图像", [.finder, .screenshots]),
        ("设备", [.fans])
    ]
    private var accent: Color { scheme == .dark ? Color(red: 1.0, green: 0.62, blue: 0.44) : Color(red: 0.63, green: 0.22, blue: 0.12) }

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
        .tint(accent)
        .sheet(isPresented: $model.showingPermissions) { PermissionPanel(model: model) }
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
                    Text("v" + model.version).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                }
            }.padding(.leading, 6).padding(.bottom, 15)
            ScrollView {
                nav(.overview)
                ForEach(groups, id: \.0) { group in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(group.0).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                            .padding(.leading, 12)
                        ForEach(group.1) { nav($0) }
                    }.padding(.top, 8)
                }
            }.scrollIndicators(.hidden)
            Divider().padding(.vertical, 8)
            Button {
                model.refresh()
                model.showingPermissions = true
            } label: {
                Label("权限与签名", systemImage: "lock.shield").frame(maxWidth: .infinity, alignment: .leading)
            }.workbenchGlassButton()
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
                if model.page != .overview { Text(model.page.summary).font(.callout).foregroundStyle(.secondary) }
            }
            Spacer()
            if [.gestures, .selection].contains(model.page) {
                let page = model.page
                Toggle("启用" + page.title, isOn: Binding(
                    get: { page == .gestures ? model.wantsGestures : model.wantsSelection },
                    set: { model.enable(page, $0) })).labelsHidden().toggleStyle(.switch)
            } else if model.page == .overview {
                Button {
                    model.refresh()
                    model.showingPermissions = true
                } label: {
                    Label(model.trusted && model.screenAllowed ? "访问权限就绪" : "权限待配置",
                          systemImage: model.trusted && model.screenAllowed ? "checkmark.shield" : "lock.shield")
                }.workbenchGlassButton()
            }
        }.padding(.horizontal, 19).padding(.vertical, 13)
            .modifier(WorkbenchSurface(radius: 21))
    }

    private var workspaceContent: some View {
        let shape = RoundedRectangle(cornerRadius: 22)
        return Group {
            if model.page == .shortcuts {
                ShortcutInspectorView(initialChord: model.querySeed,
                    openLocalSettings: { model.page = $0 == .gestures ? .gestures : .screenshots })
                    .id(model.querySeed).padding(17).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) { pageContents }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(17)
                }.id(model.page)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { shape.fill(Color(nsColor: .windowBackgroundColor).opacity(reduceTransparency ? 1 : 0.78)) }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.09)).allowsHitTesting(false) }
    }

    private func nav(_ page: ToolPage) -> some View {
        Button {
            if page == .shortcuts { model.query(nil) } else { model.page = page }
        } label: {
            HStack(spacing: 11) {
                Image(systemName: page.icon).font(.system(size: 14, weight: .medium)).frame(width: 20)
                Text(page.title).font(.system(size: 13, weight: model.page == page ? .semibold : .regular))
                Spacer()
            }.padding(.horizontal, 11).frame(height: 30)
                .background {
                    if model.page == page {
                        if #available(macOS 26.0, *), !reduceTransparency {
                            Capsule().fill(.clear)
                                .glassEffect(.regular.tint(accent.opacity(0.20)), in: Capsule())
                                .matchedGeometryEffect(id:"rail",in:selectionRail)
                        } else {
                            Capsule().fill(accent.opacity(0.12))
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
        case .screenshots: ScreenshotSettingsView(tool: model.screenshots, inspect: model.query).padding(16).modifier(WorkbenchSurface())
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
