import SwiftUI

struct WorkbenchHome: View {
    @ObservedObject var model: ToolModel
    @ObservedObject private var screenshots: ScreenshotTool
    @ObservedObject private var hotKeys: ToolCommandHotKeys
    @ObservedObject private var rules = GestureBindingStore.shared

    init(model: ToolModel) {
        self.model = model
        _screenshots = ObservedObject(wrappedValue: model.screenshots)
        _hotKeys = ObservedObject(wrappedValue: model.toolCommandHotKeys)
    }

    private var ocrChord: String? {
        hotKeys.bindings.first { $0.command == .recognizeRegion }?.chord.displayName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            section("快速开始") {
                HStack(spacing: 12) {
                    LaunchTile(symbol: "camera.viewfinder", tint: FeatureTint.capture, title: "屏幕截图",
                               detail: "框选 · 标注 · 钉图", shortcut: screenshots.hotKey?.displayName,
                               disabled: screenshots.busy,
                               run: screenshots.captureArea, configure: { model.page = .screenshots })
                    LaunchTile(symbol: screenshots.shortRecording.state.actionIcon,
                               tint: screenshots.shortRecording.state == .recording ? FeatureTint.recording : FeatureTint.device,
                               title: screenshots.shortRecording.state.actionTitle,
                               detail: "区域录制 · 拖拽剪辑", shortcut: screenshots.recordingHotKey?.displayName,
                               disabled: screenshots.shortRecording.state == .finalizing || (screenshots.busy && !screenshots.isRecordingOrReviewing),
                               run: screenshots.startShortRecording, configure: { model.page = .recording })
                    LaunchTile(symbol: "text.viewfinder", tint: FeatureTint.ocr, title: "屏幕 OCR",
                               detail: "框选 · 离线识别", shortcut: ocrChord,
                               disabled: screenshots.busy,
                               run: screenshots.captureTextArea, configure: { model.page = .ocr })
                }
            }

            section("常用入口") {
                HStack(spacing: 8) {
                    chip("临时架", "tray.full") { model.onOpenShelf?() }
                    chip("当前应用速查", "command.square") { model.onShowFrontAppShortcuts?() }
                    chip("展开菜单栏图标", "menubar.rectangle") { model.toggleMenuBar?() }
                    chip("测试手势", "hand.tap") { model.showTest() }
                    Spacer(minLength: 0)
                }
            }

            section("全部工具") {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ToolTile(page: .gestures, tint: FeatureTint.input,
                             detail: "\(rules.bindings.filter(\.enabled).count) 条规则 · \(model.status(for: .gestures))") { open(.gestures) }
                    ToolTile(page: .shortcuts, tint: FeatureTint.input, detail: "查询组合键归属与冲突") { open(.shortcuts) }
                    ToolTile(page: .selection, tint: FeatureTint.input, detail: model.status(for: .selection)) { open(.selection) }
                    ToolTile(page: .windowGather, tint: FeatureTint.window, detail: model.status(for: .windowGather)) { open(.windowGather) }
                    ToolTile(page: .menuBar, tint: FeatureTint.window, detail: "按显示器管理菜单栏图标") { open(.menuBar) }
                    ToolTile(page: .finder, tint: FeatureTint.file, detail: model.status(for: .finder)) { open(.finder) }
                    ToolTile(page: .fans, tint: FeatureTint.device, detail: "温度、转速与限时控制") { open(.fans) }
                }
            }
        }
    }

    private func open(_ page: ToolPage) {
        if page == .shortcuts { model.query(nil) } else { model.page = page }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
                .padding(.leading, 2)
            content()
        }
    }

    private func chip(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, 11).padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.78), in: Capsule())
                .overlay { Capsule().strokeBorder(.primary.opacity(0.09)) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Large launch tile: the whole tile runs the action, the corner button opens its settings page.
private struct LaunchTile: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    let shortcut: String?
    var disabled = false
    let run: () -> Void
    let configure: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: run) {
            VStack(alignment: .leading, spacing: 0) {
                SymbolTile(symbol: symbol, tint: tint, size: 40)
                Spacer(minLength: 14)
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary).padding(.top, 2)
                ShortcutBadge(text: shortcut).padding(.top, 10)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.82))
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(LinearGradient(colors: [tint.opacity(hovered ? 0.20 : 0.12), tint.opacity(0.02)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(tint.opacity(hovered ? 0.38 : 0.16))
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
        .overlay(alignment: .topTrailing) {
            Button(action: configure) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(.primary.opacity(hovered ? 0.07 : 0.0), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("打开\(title)设置")
            .padding(10)
        }
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.15), value: hovered)
        .accessibilityElement(children: .contain)
    }
}

private struct ToolTile: View {
    let page: ToolPage
    let tint: Color
    let detail: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SymbolTile(symbol: page.icon, tint: tint, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(page.title).font(.system(size: 13, weight: .semibold))
                    Text(detail.isEmpty ? " " : detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Color(nsColor: .controlBackgroundColor).opacity(hovered ? 0.95 : 0.78),
                        in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(.primary.opacity(hovered ? 0.14 : 0.08))
            }
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.15), value: hovered)
    }
}
