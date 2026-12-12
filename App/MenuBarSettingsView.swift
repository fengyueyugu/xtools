import SwiftUI

struct MenuBarSettingsView: View {
    @ObservedObject var preferences: MenuBarPreferences
    @Environment(\.colorScheme) private var scheme
    let trusted: Bool
    let authorize: () -> Void
    let preview: (MenuBarDisplay) -> Void

    private var entryDescription: String {
        switch preferences.nativeEntry {
        case .systemArrow: return "系统双箭头 « 可用，已自动收起顶部备用按钮。"
        case .appIcon: return "菜单栏中的 XTools 图标可用，已自动收起顶部备用按钮。"
        case .missing: return "当前无法使用菜单栏入口，已显示顶部备用按钮 «。"
        case .unknown:
            if #available(macOS 27, *), preferences.showOverflowTab,
               [.unconfirmed, .obscured].contains(preferences.presence) {
                return trusted ? "正在确认系统双箭头是否可用。也可以从 Dock 打开「\(MenuBarLabels.feature)」。"
                    : "需要辅助功能权限才能判断系统双箭头是否可用。"
            }
            return preferences.presence.text
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("XTools 入口", systemImage: "menubar.rectangle").font(.headline)
                    Spacer()
                    if preferences.nativeEntry != .unknown || preferences.presence == .obscured || preferences.presence == .registered {
                        Button(MenuBarLabels.feature) {
                            if let display = preferences.displays.first(where: { $0.id == preferences.selectedDisplay })
                                ?? preferences.displays.first { preview(display) }
                        }
                    } else {
                        Button("恢复图标") { preferences.restoreEntry?() }
                    }
                    Button(MenuBarLabels.systemSettings) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                Toggle("在菜单栏的 XTools 图标内显示双箭头 «", isOn: Binding(
                    get: { preferences.showChevrons }, set: preferences.setChevrons))
                    .toggleStyle(.switch).controlSize(.small)
                Toggle("仅在菜单栏入口不可用时显示顶部备用按钮 «", isOn: Binding(
                    get: { preferences.showOverflowTab }, set: preferences.setOverflowTab))
                    .toggleStyle(.switch).controlSize(.small)
                Text(entryDescription).font(.callout).fixedSize(horizontal: false, vertical: true)
                if preferences.showOverflowTab && (preferences.nativeEntry == .missing ||
                    (ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 && [.obscured, .unconfirmed].contains(preferences.presence))) {
                    Text("拖动顶部按钮可调整位置，左键展开图标，右键打开工具菜单。")
                        .font(.caption).workbenchSecondaryText()
                }
                if #available(macOS 26.0, *), preferences.presence == .hidden {
                    Text("系统设置 → 菜单栏 → 允许在菜单栏中显示，确认已开启 XTools。")
                        .font(.caption).workbenchSecondaryText()
                }
                Text("也可右键点击 Dock 中的 XTools，选择「\(MenuBarLabels.feature)」，或在下方设置全局快捷键。")
                    .font(.caption).workbenchSecondaryText().fixedSize(horizontal: false, vertical: true)
            }
            .padding(15)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
            .onAppear { preferences.refreshEntry?() }
            Text("显示器").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 155), spacing: 9)], alignment: .leading, spacing: 9) {
                ForEach(preferences.displays) { display in
                    screenButton(display)
                }
            }
            if let display = preferences.displays.first(where: { $0.id == preferences.selectedDisplay }) {
                displaySettings(display)
            } else {
                Text("当前没有可配置的显示器。").foregroundStyle(.secondary)
            }
        }
    }

    private func screenButton(_ display: MenuBarDisplay) -> some View {
        let selected = preferences.selectedDisplay == display.id
        return Button { preferences.selectedDisplay = display.id } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: display.rightOfNotch == nil ? "display" : "laptopcomputer")
                        .font(.system(size: 19, weight: .medium))
                    Spacer()
                    if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(WorkbenchColors.accent(for: scheme)) }
                }.accessibilityHidden(true)
                Text(display.name).font(.callout.weight(.semibold)).lineLimit(1)
                Text(display.sizeLabel).font(.caption.monospacedDigit()).workbenchSecondaryText()
                if let area = display.rightOfNotch {
                    Text("刘海右侧 \(Int(area.width.rounded())) 点").font(.caption).workbenchSecondaryText()
                } else {
                    Text(preferences.settings(for: display.id).scope.title).font(.caption).workbenchSecondaryText()
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .modifier(WorkbenchSurface(radius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14).strokeBorder(WorkbenchColors.accent(for: scheme).opacity(selected ? 0.52 : 0))
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(WorkbenchPress())
        .accessibilityLabel(display.name)
        .accessibilityValue(selected ? "已选择" : "未选择")
    }

    private func displaySettings(_ display: MenuBarDisplay) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(display.name).font(.headline)
                Spacer()
                Button { preview(display) } label: { Label("在此屏幕预览", systemImage: "arrow.up.right.square") }
                    .workbenchGlassButton()
            }
            Picker("图标显示范围", selection: Binding(
                get: { preferences.settings(for: display.id).scope },
                set: { preferences.setScope($0, for: display.id) })) {
                    ForEach(MenuBarScope.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            Text("仅当前不可见会显示这块屏幕上被遮挡或挤出的图标。全部图标包括系统可读取的项目。")
                .font(.caption).workbenchSecondaryText()
            if #available(macOS 27.0, *) {
                Divider()
                let title = "用 XTools 接管系统双箭头"
                HStack {
                    Text(title).accessibilityHidden(true)
                    Spacer()
                    Toggle(title, isOn: Binding(
                        get: { preferences.settings(for: display.id).replacesSystemOverflow },
                        set: { enabled in
                            var profile = preferences.settings(for: display.id)
                            profile.replacesSystemOverflow = enabled
                            preferences.update(profile, for: display.id)
                        }))
                        .toggleStyle(.switch).labelsHidden().accessibilityLabel(title)
                }
                Text("系统双箭头仅在菜单栏空间不足时出现，与 XTools 图标内的双箭头独立。按住 ⌥ 点击使用系统展开。")
                    .font(.caption).workbenchSecondaryText()
                if trusted && preferences.settings(for: display.id).replacesSystemOverflow && !preferences.systemOverflowInputActive {
                    Text("当前双箭头使用 macOS 展开。可用「在此屏幕预览」打开 XTools 面板。")
                        .font(.caption).workbenchSecondaryText()
                }
            }
            if !trusted {
                Button("授权辅助功能", action: authorize).workbenchGlassButton(prominent: true)
            }
        }
        .padding(16).modifier(WorkbenchSurface())
    }
}
