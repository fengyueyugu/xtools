import SwiftUI

struct WorkbenchPreferences: View {
    @AppStorage("home.showTasks") private var showTasks = true
    @AppStorage("home.showPreview") private var showPreview = false
    @AppStorage("home.showWorkspaces") private var showWorkspaces = true

    var body: some View {
        SettingsCard(title: "工作台") {
            toggle("最近任务", "显示暂存架、本次运行的截图和未完成的剪辑。", $showTasks)
            SettingsDivider()
            toggle("截图缩略图", "关闭时只显示尺寸，不在首页展示图片内容。", $showPreview)
            SettingsDivider()
            toggle("工作区模板", "固定常用模板，恢复前先查看预览。", $showWorkspaces)
        }
    }

    private func toggle(_ title: String, _ detail: String, _ value: Binding<Bool>) -> some View {
        SettingsRow(title: title, caption: detail) {
            Toggle(title, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

struct WorkbenchHome: View {
    @ObservedObject var model: ToolModel
    @ObservedObject private var screenshots: ScreenshotTool
    @ObservedObject private var hotKeys: ToolCommandHotKeys
    @ObservedObject private var windows: WindowGatherController
    @Environment(\.colorScheme) private var scheme
    @AppStorage("home.showTasks") private var showTasks = true
    @AppStorage("home.showPreview") private var showPreview = false
    @AppStorage("home.showWorkspaces") private var showWorkspaces = true
    @AppStorage("home.workspace") private var favorite = ""
    @State private var preview: CGImage?

    init(model: ToolModel) {
        self.model = model
        _screenshots = ObservedObject(wrappedValue: model.screenshots)
        _hotKeys = ObservedObject(wrappedValue: model.toolCommandHotKeys)
        _windows = ObservedObject(wrappedValue: model.windowGather)
    }

    private var ocrKey: String? {
        hotKeys.bindings.first { $0.command == .recognizeRegion }?.chord.displayName
    }
    private var accent: Color { WorkbenchColors.accent(for: scheme) }
    private var recording: ShortRecordingState { screenshots.shortRecording.state }
    private var templates: [WorkspaceTemplate] {
        let list = windows.workspaceTemplates
        guard let pinned = list.first(where: { $0.id.uuidString == favorite }) else { return list }
        return [pinned] + list.filter { $0.id != pinned.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 11) {
                CaptureLauncher(title: "屏幕截图", icon: "camera.viewfinder", detail: "框选与标注", key: screenshots.hotKey?.displayName,
                    tint: accent, disabled: screenshots.busy, run: screenshots.captureArea,
                    settings: { model.revealShortcut(.screenshots) })
                CaptureLauncher(title: recording.actionTitle, icon: recording.actionIcon, detail: recording.isReviewing ? "继续未完成的片段" : "单屏 · 最长 60 秒",
                    key: screenshots.recordingHotKey?.displayName, tint: recording == .recording ? .red : accent,
                    disabled: recording == .finalizing || (screenshots.busy && recording == .idle),
                    run: screenshots.startShortRecording, settings: { model.revealShortcut(.recording) })
                CaptureLauncher(title: "屏幕取字", icon: "text.viewfinder", detail: "本机中英文 OCR", key: ocrKey,
                    tint: accent, disabled: screenshots.busy, run: screenshots.captureTextArea,
                    settings: { model.revealShortcut(.command(.recognizeRegion)) })
            }
            if showTasks {
                section("继续处理", symbol: "clock") {
                    if recording.isReviewing {
                        row("待剪辑的录屏", "保留在本次会话，尚未丢弃", "film") {
                            Button("继续剪辑", action: screenshots.startShortRecording).buttonStyle(.borderedProminent)
                        }
                        SettingsDivider()
                    }
                    if let result = screenshots.recent {
                        row("上次截图", "\(result.image.width) × \(result.image.height) · \(result.isEdited ? "已编辑" : "成品")", "photo", image: showPreview ? preview : nil) {
                            Button("取字并校对") { screenshots.recognizeResult(result) }.disabled(screenshots.busy)
                            Button("查看", action: screenshots.showRecentResult).disabled(screenshots.busy)
                            Menu {
                                Button("重复上次选区", action: screenshots.repeatArea).disabled(screenshots.lastRegion == nil)
                                Button("清除上次截图与选区", action: screenshots.clearRecent)
                            } label: { Image(systemName: "ellipsis.circle") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(screenshots.busy)
                                .accessibilityLabel("管理最近截图")
                        }
                        .task(id: showPreview ? result.revision : nil) {
                            preview = nil
                            guard showPreview else { return }
                            let thumb = try? await CaptureWorker.shared.run { try CaptureRaster.preview(result.image, maxSide: 104) }
                            if !Task.isCancelled { preview = thumb }
                        }
                        .onDisappear { preview = nil }
                        SettingsDivider()
                    }
                    row("暂存架", model.shelfCount == 0 ? "从截图或 Finder 放入，拖到其他应用" : "\(model.shelfCount) 项材料 · 可多选拖出",
                        model.shelfCount == 0 ? "tray" : "tray.full") {
                        Button("打开") { model.onOpenShelf?() }
                    }
                }
            }
            if showWorkspaces {
                section("项目桌面", symbol: "macwindow.on.rectangle") {
                    if windows.undoBatch != nil {
                        row("已恢复工作区", "30 秒内可撤销未再移动的窗口", "arrow.uturn.backward") {
                            Button("撤销移动") { Task { await windows.undoWorkspaceMove() } }.disabled(windows.isBusy)
                        }
                        SettingsDivider()
                    }
                    if templates.isEmpty {
                        row("保存常用布局", "将日常使用的应用组合成工作区", "rectangle.split.3x1") {
                            Button("配置窗口") { model.page = .windowGather }
                        }
                    } else {
                        ForEach(Array(templates.prefix(2).enumerated()), id: \.element.id) { index, template in
                            if index > 0 { SettingsDivider() }
                            row(template.name, "\(template.apps.count) 个应用 · 恢复前预览", "rectangle.split.3x1") {
                                let pinned = favorite == template.id.uuidString
                                Button { favorite = pinned ? "" : template.id.uuidString } label: {
                                    Image(systemName: pinned ? "pin.fill" : "pin")
                                }.buttonStyle(.plain).help(pinned ? "取消固定" : "固定到首位")
                                Button("预览恢复") { _ = model.dispatch(.restoreWorkspace(template.id), source: .menu) }
                                    .disabled(windows.isBusy)
                            }
                        }
                        if templates.count > 2 {
                            SettingsDivider()
                            Menu("全部工作区") {
                                ForEach(templates) { item in
                                    Button(item.name) { _ = model.dispatch(.restoreWorkspace(item.id), source: .menu) }
                                }
                            }.fixedSize().padding(10)
                        }
                    }
                }
            }
            HStack(spacing: 16) {
                link("当前应用速查", "command.square") { model.onShowFrontAppShortcuts?() }
                if XToolsCapabilities.isGesturesBuilt {
                    link("测试手势", "hand.tap") { model.showTest() }
                }
                link(MenuBarLabels.feature, "menubar.rectangle") { model.toggleMenuBar?() }
                link("电源与休眠", "bolt.shield") { model.page = .power }
                Spacer(minLength: 0)
                Button { model.page = .settings } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.plain).help("自定工作台")
            }.padding(.horizontal, 5)
        }
    }

    private func link(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: symbol).font(.callout) }.buttonStyle(.plain).foregroundStyle(accent)
    }

    private func section<Content: View>(_ title: String, symbol: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: symbol).font(.system(size: 14, weight: .semibold)).padding(.leading, 3)
            SettingsCard { content() }
        }
    }

    private func row<Content: View>(_ title: String, _ detail: String, _ symbol: String, image: CGImage? = nil,
                                    @ViewBuilder actions: () -> Content) -> some View {
        HStack(spacing: 11) {
            if let image {
                Image(decorative: image, scale: 2).resizable().scaledToFit().frame(width: 44, height: 32).clipShape(RoundedRectangle(cornerRadius: 5))
            } else {
                Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(accent).frame(width: 28)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.callout).workbenchSecondaryText().lineLimit(2)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) { actions() }.controlSize(.small)
        }.padding(.horizontal, 15).padding(.vertical, 13)
    }
}

private struct CaptureLauncher: View {
    let title: String
    let icon: String
    let detail: String
    let key: String?
    let tint: Color
    let disabled: Bool
    let run: () -> Void
    let settings: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: run) {
                VStack(alignment: .leading, spacing: 5) {
                    Image(systemName: icon).font(.system(size: 24, weight: .medium)).foregroundStyle(tint)
                        .frame(height: 30).padding(.bottom, 7)
                    Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(detail).font(.callout).workbenchSecondaryText().lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.top, 15)
                    .padding(.bottom, 10).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(disabled)
            Button(action: settings) {
                HStack {
                    if let key { ShortcutBadge(text: key) }
                    else { Text("设置快捷键").foregroundStyle(tint).font(.callout) }
                    Spacer()
                    Image(systemName: "slider.horizontal.3").font(.callout).foregroundStyle(.secondary)
                }.padding(.horizontal, 15).frame(height: 38).contentShape(Rectangle())
            }.buttonStyle(.plain).help("设置" + title + "快捷键")
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14).strokeBorder(hovering ? tint.opacity(0.55) : Color.primary.opacity(contrast == .increased ? 0.38 : 0.10))
                .allowsHitTesting(false)
        }
        .onHover { hovering = $0 }
        .animation(reduced ? nil : .easeOut(duration: 0.12), value: hovering)
    }
}
