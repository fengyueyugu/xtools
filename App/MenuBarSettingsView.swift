import SwiftUI

struct MenuBarSettingsView: View {
    @ObservedObject var preferences: MenuBarPreferences
    @Environment(\.colorScheme) private var scheme
    let trusted: Bool
    let authorize: () -> Void
    let preview: (MenuBarDisplay) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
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
                Text(display.sizeLabel).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if let area = display.rightOfNotch {
                    Text("刘海右侧 \(Int(area.width.rounded())) 点").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(preferences.settings(for: display.id).scope.title).font(.caption).foregroundStyle(.secondary)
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
                .font(.caption).foregroundStyle(.secondary)
            if #available(macOS 27.0, *) {
                Divider()
                let title = "点击系统双箭头时展开 XTools"
                HStack {
                    Text(title).accessibilityHidden(true)
                    Spacer()
                    Toggle(title, isOn: Binding(
                        get: { preferences.settings(for: display.id).followsSystemOverflow },
                        set: { enabled in
                            var profile = preferences.settings(for: display.id)
                            profile.followsSystemOverflow = enabled
                            preferences.update(profile, for: display.id)
                        }))
                        .toggleStyle(.switch).labelsHidden().accessibilityLabel(title)
                }
                Text("系统显示溢出项时，XTools 面板也会在这块屏幕下方展开。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !trusted {
                Button("授权辅助功能", action: authorize).workbenchGlassButton(prominent: true)
            }
        }
        .padding(16).modifier(WorkbenchSurface())
    }
}
