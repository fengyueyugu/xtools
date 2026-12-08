import SwiftUI

private extension ToolPage {
    var tint: Color {
        switch self {
        case .overview, .gestures: Color(nsColor: .systemGreen)
        case .finder: Color(nsColor: .systemBlue)
        case .selection: Color(nsColor: .systemOrange)
        }
    }

    var summary: String {
        switch self {
        case .gestures: "轻点切换浏览器标签，四指双击关闭窗口。"
        case .finder: "复制路径、剪切和移动文件，在当前位置打开 iTerm。"
        case .selection: "用鼠标选中文字，点按浮层即可复制。"
        case .overview: ""
        }
    }
}

struct ControlCenter: View {
    @ObservedObject var model: ToolModel
    @Environment(\.colorScheme) private var scheme
    private var accent: Color { scheme == .dark ? Color(red: 0.60, green: 0.85, blue: 0.70) : Color(red: 0.17, green: 0.39, blue: 0.29) }
    private var cardColor: Color { scheme == .dark ? Color(white: 0.17) : .white }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 9) {
                    Image(nsImage: Brand.mark(size: 34))
                    Text("XTools").font(.system(size: 24, weight: .semibold))
                }
                .padding(.leading, 8).padding(.bottom, 28)
                ForEach(ToolPage.allCases) { page in
                    Button { model.page = page } label: {
                        HStack(spacing: 10) {
                            Image(systemName: page.icon).frame(width: 21)
                            Text(page.title)
                            Spacer()
                        }
                        .font(.system(size: 13, weight: model.page == page ? .semibold : .regular))
                        .foregroundStyle(model.page == page ? accent : .primary)
                        .padding(.horizontal, 12).frame(height: 36)
                        .background(model.page == page ? accent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                Spacer()
                Divider().padding(.bottom, 10)
                Toggle("登录时启动", isOn: Binding(
                    get: { [.enabled, .requiresApproval].contains(model.loginStatus) },
                    set: model.changeLogin))
                    .toggleStyle(.switch).controlSize(.small).padding(.horizontal, 7)
                if model.loginStatus == .requiresApproval {
                    Text("等待系统批准").font(.caption).foregroundStyle(.secondary).padding(.leading, 7)
                }
            }
            .padding(.top, 25).padding(.bottom, 20).padding(.horizontal, 12)
            .frame(width: 175)
            .background(accent.opacity(scheme == .dark ? 0.05 : 0.045))

            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(model.page.title)
                        .font(.system(size: 27, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    if model.page == .overview {
                        overview
                    } else {
                        detail
                    }
                }
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(accent)
        .alert("XTools", isPresented: Binding(get: { model.feedback != nil }, set: { if !$0 { model.feedback = nil } })) {
            Button("好") { model.feedback = nil }
        } message: { Text(model.feedback ?? "") }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach([ToolPage.gestures, .finder, .selection]) { page in
                Button { model.page = page } label: {
                    HStack(spacing: 14) {
                        icon(page)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(page.title).font(.system(size: 15, weight: .semibold))
                            Text(page.summary).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text(model.status(for: page)).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).frame(maxWidth: 85, alignment: .trailing)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                    }
                    .padding(17).frame(maxWidth: .infinity, alignment: .leading)
                    .background(cardColor, in: RoundedRectangle(cornerRadius: 13))
                    .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.08)) }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            permission.padding(.top, 10)
        }
    }

    @ViewBuilder private var detail: some View {
        let page = model.page
        HStack(spacing: 14) {
            icon(page)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.status(for: page)).font(.headline)
                Text(page.summary).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if page == .finder {
                Button("管理扩展", action: model.openFinderSettings)
            } else {
                Toggle("启用" + page.title, isOn: Binding(
                    get: { page == .gestures ? model.wantsGestures : model.wantsSelection },
                    set: { model.enable(page, $0) }))
                    .labelsHidden().toggleStyle(.switch)
            }
        }
        .padding(16)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 13))
        switch page {
        case .gestures:
            VStack(spacing: 0) {
                mapping("双指 · 左侧轻点", "上一个标签页")
                Divider()
                mapping("双指 · 右侧轻点", "下一个标签页")
                Divider()
                mapping("四指轻点两次", "关闭前台窗口")
            }
            Text("双指手势需要一指留在触控板上，另一指在它的左侧或右侧轻点。").font(.callout).foregroundStyle(.secondary)
            Button("打开手势测试窗口", action: model.showTest).controlSize(.large)
            if let last = model.lastGestureAction {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("最近后台动作").font(.caption).foregroundStyle(.secondary)
                    Text(last).font(.callout)
                }
            }
            permission
        case .finder:
            VStack(spacing: 0) {
                mapping("复制路径", "支持选择多个项目")
                Divider()
                mapping("剪切", "在目标文件夹粘贴移动")
                Divider()
                mapping("在 iTerm 中打开", "使用所选文件夹或文件所在目录")
            }
            Text("在 Finder 中右键单击项目。也可以从“服务”子菜单调用 XTools。").font(.callout).foregroundStyle(.secondary)
        case .selection:
            HStack(spacing: 12) {
                Image(systemName: "text.quote").font(.title2).foregroundStyle(accent)
                Text("在支持辅助功能的应用中拖动选中文字，松开后点按「复制」。")
                    .font(.body).fixedSize(horizontal: false, vertical: true)
            }.padding(.vertical, 8)
            permission
        case .overview: EmptyView()
        }
    }

    private func icon(_ page: ToolPage) -> some View {
        Image(systemName: page.icon)
            .font(.system(size: 22, weight: .medium)).foregroundStyle(page.tint)
            .frame(width: 45, height: 45)
            .background(page.tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
    }

    private func mapping(_ name: String, _ action: String) -> some View {
        HStack {
            Text(name).font(.body.weight(.medium))
            Spacer(minLength: 10)
            Text(action).font(.callout).foregroundStyle(.secondary)
        }.padding(.vertical, 12)
    }

    private var permission: some View {
        HStack(spacing: 10) {
            Image(systemName: model.trusted ? "checkmark.shield" : "hand.raised")
                .font(.title3).foregroundStyle(accent)
            VStack(alignment: .leading, spacing: 4) {
                Text("辅助功能权限").font(.callout.weight(.semibold))
                Text(model.trusted ? "已授权" : "触控板动作和划词复制需要此权限。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !model.trusted && (model.wantsGestures || model.wantsSelection) {
                Button("请求授权", action: model.requestAccessibility)
            }
            Button("系统设置", action: model.openAccessibilitySettings)
        }
    }
}
