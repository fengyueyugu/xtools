import AppKit
import SwiftUI

private struct GlassSidebar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private extension ToolPage {
    var summary: String {
        switch self {
        case .overview: ""
        case .gestures: "编辑触控板手势、适用应用和快捷键。"
        case .shortcuts: "默认查看运行中的程序，系统快捷键单独列出。"
        case .finder: "把文件操作放进 Finder 的上下文菜单。"
        case .selection: "选择划词方向、工具栏外观和文本操作。"
        case .screenshots: "选择截取范围、输出位置与图像格式。"
        case .fans: "查看风扇转速，管理散热模式。"
        }
    }
}

struct ControlCenter: View {
    @ObservedObject var model: ToolModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("finder.favoriteDirectory") private var favoriteDirectory = ""

    private let groups: [(String, [ToolPage])] = [
        ("输入与交互", [.gestures, .shortcuts, .selection]),
        ("文件与图像", [.finder, .screenshots]),
        ("设备", [.fans])
    ]
    private var accent: Color { scheme == .dark ? Color(red: 0.65, green: 0.85, blue: 0.79) : Color(red: 0.14, green: 0.36, blue: 0.33) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(nsImage: Brand.mark(size: 42)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("XTools").font(.system(size: 22, weight: .semibold))
                        Text("v" + model.version).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    }
                }.padding(.leading, 9).padding(.bottom, 23)
                nav(.overview)
                ForEach(groups, id: \.0) { group in
                    Text(group.0).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.top, 18).padding(.bottom, 5).padding(.leading, 12)
                    ForEach(group.1) { nav($0) }
                }
                Spacer(minLength: 12)
                Divider()
                Toggle("登录时启动", isOn: Binding(
                    get: { [.enabled, .requiresApproval].contains(model.loginStatus) },
                    set: model.changeLogin))
                    .toggleStyle(.switch).controlSize(.mini).font(.callout)
                    .padding(.horizontal, 8).padding(.top, 13)
                if model.loginStatus == .requiresApproval { Text("等待系统批准").font(.caption) }
            }
            .padding(.horizontal, 12).padding(.vertical, 20).frame(width: 190)
            .background { if reduceTransparency { Color(nsColor: .controlBackgroundColor) } else { GlassSidebar().ignoresSafeArea() } }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(model.page.title).font(.system(size: 27, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        if model.page != .overview { Text(model.page.summary).font(.callout).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 8)
                    if [.gestures, .selection].contains(model.page) {
                        let page = model.page
                        Toggle("启用" + page.title, isOn: Binding(get: { page == .gestures ? model.wantsGestures : model.wantsSelection },
                                                           set: { model.enable(page, $0) })).labelsHidden().toggleStyle(.switch)
                    }
                }.padding(.horizontal, 26).padding(.top, 23).padding(.bottom, 18)
                Divider()
                if model.page == .shortcuts {
                    ShortcutInspectorView(initialChord: model.querySeed).id(model.querySeed)
                        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) { pageContents }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(24)
                    }.id(model.page)
                }
            }.background(Color(nsColor: .windowBackgroundColor))
        }
        .tint(accent)
        .alert("XTools", isPresented: Binding(get: { model.feedback != nil }, set: { if !$0 { model.feedback = nil } })) {
            Button("好") { model.feedback = nil }
        } message: { Text(model.feedback ?? "") }
    }

    private func nav(_ page: ToolPage) -> some View {
        Button {
            if page == .shortcuts { model.query(nil) } else { model.page = page }
        } label: {
            HStack(spacing: 11) {
                Image(systemName: page.icon).font(.system(size: 14, weight: .medium)).frame(width: 20)
                Text(page.title).font(.system(size: 13, weight: model.page == page ? .semibold : .regular))
                Spacer()
            }.padding(.horizontal, 11).frame(height: 33)
                .background {
                    if model.page == page {
                        if #available(macOS 26.0, *), !reduceTransparency {
                            RoundedRectangle(cornerRadius: 9).fill(.clear)
                                .glassEffect(.regular.tint(accent.opacity(0.15)), in: RoundedRectangle(cornerRadius: 9))
                        } else { RoundedRectangle(cornerRadius: 9).fill(accent.opacity(0.14)) }
                    }
                }
                .foregroundStyle(model.page == page ? accent : .primary).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var pageContents: some View {
        switch model.page {
        case .overview:
            HStack(alignment: .center, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("快捷键查询").font(.system(size: 21, weight: .semibold))
                    Text("选择组合键，查看运行中的应用命令与系统占用。").font(.callout).foregroundStyle(.white.opacity(0.80))
                    Button { model.query(nil) } label: {
                        HStack(spacing: 6) {
                            Text("查询其他组合键")
                            Image(systemName: "arrow.right")
                        }.font(.callout.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.white.opacity(0.12), in: Capsule())
                    }.buttonStyle(.plain).padding(.top, 5)
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 6) {
                    keyButton(["⌃", "A"], 0, .control)
                    keyButton(["⌘", "W"], 13, .command)
                    keyButton(["⌃", "⌘", "A"], 0, [.control,.command])
                }
            }.padding(21).foregroundStyle(.white)
                .background(Color(red: 0.105, green: 0.169, blue: 0.18), in: RoundedRectangle(cornerRadius: 15))
            VStack(spacing: 0) {
                ForEach([ToolPage.gestures, .finder, .selection, .screenshots, .fans]) { item in
                    Button { model.page = item } label: {
                        HStack(spacing: 14) {
                            Image(systemName: item.icon).font(.system(size: 17)).foregroundStyle(accent).frame(width: 27)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).font(.body.weight(.medium))
                                Text(item.summary).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(model.status(for: item)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }.padding(.horizontal, 14).padding(.vertical, 10).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if item != .fans { Divider().padding(.leading, 54) }
                }
            }.background(.background, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)))
            permission
        case .gestures:
            HStack {
                Text(model.status(for: .gestures)).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(action: model.showTest) { Label("测试手势", systemImage: "hand.tap") }
            }
            GestureBindingsView()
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
            LabeledContent("常用目录") {
                Text(favoriteDirectory.isEmpty ? "尚未设置" : favoriteDirectory)
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Button("选择…") {
                    let picker = NSOpenPanel()
                    picker.canChooseDirectories = true; picker.canChooseFiles = false
                    if picker.runModal() == .OK, let directory = picker.url { favoriteDirectory = directory.path }
                }
            }
            Text("常用目录可以从右键打开，也会作为“复制到”和“移动到”的起始目录。").font(.callout).foregroundStyle(.secondary)
            Divider()
            ForEach([("新建文件","TXT、Markdown、RTF"),("文件操作","复制路径、剪切、粘贴移动、复制到、移动到"),("终端","iTerm2、系统终端")], id: \.0) { item in
                LabeledContent(item.0, value: item.1)
            }
        case .selection: SelectionSettingsView(); permission
        case .screenshots: ScreenshotSettingsView(tool: model.screenshots, inspect: model.query)
        case .fans: FanControlView()
        case .shortcuts: EmptyView()
        }
    }

    private func keyButton(_ keys: [String], _ code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> some View {
        Button { model.query(ShortcutChord(keyCode: code, modifiers: modifiers)) } label: {
            HStack(spacing: 4) {
                ForEach(keys, id: \.self) { key in
                    Text(key).font(.system(size: 12, weight: .semibold, design: .rounded))
                        .frame(width: 27, height: 20)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.26)))
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("查询 " + keys.joined())
    }

    private var permission: some View {
        HStack(spacing: 10) {
            Image(systemName: model.trusted ? "checkmark.shield" : "hand.raised").foregroundStyle(accent)
            Text(model.trusted ? "辅助功能已授权" : "辅助功能等待授权").font(.callout)
            Spacer()
            if !model.trusted && (model.wantsGestures || model.wantsSelection) {
                Button("请求授权", action: model.requestAccessibility)
            }
            Button("系统设置", action: model.openAccessibilitySettings)
        }
    }
}
