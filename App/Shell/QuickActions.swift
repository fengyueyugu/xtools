import AppKit
import SwiftUI

struct QuickAction: Identifiable {
    let id: String
    let title: String
    let icon: String
    let shortcut: String?
    let target: ShortcutReviewTarget?
    let run: @MainActor () -> Void

    init(_ id: String, _ title: String, _ icon: String, key: String? = nil,
         target: ShortcutReviewTarget? = nil, run: @escaping @MainActor () -> Void) {
        self.id = id
        self.title = title
        self.icon = icon
        self.shortcut = key
        self.target = target
        self.run = run
    }

    static func matches(_ all: [Self], query: String, pinned: String) -> [Self] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var rows = all.filter { action in
            if needle.isEmpty || action.title.localizedCaseInsensitiveContains(needle) ||
                action.id.localizedCaseInsensitiveContains(needle) { return true }
            // Retain the previous search terms without displaying the old name.
            if (action.id == "page.menuBar" || action.target == .menuBar) &&
                "展开隐藏图标".localizedCaseInsensitiveContains(needle) { return true }
            if action.id == "page.menuBar" { return "菜单栏设置".localizedCaseInsensitiveContains(needle) }
            if action.target == .menuBar { return "展开菜单栏图标".localizedCaseInsensitiveContains(needle) }
            return false
        }
        if let index = rows.firstIndex(where: { $0.id == pinned }) {
            rows.insert(rows.remove(at: index), at: 0)
        }
        return needle.isEmpty ? Array(rows.prefix(5)) : rows
    }
}

@MainActor final class QuickActionPanel: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    var visible: Bool { panel?.isVisible == true }

    func toggle(model: ToolModel, screen: NSScreen?, external: NSRunningApplication?,
                navigate: @escaping (WorkbenchRoute) -> Void, selectFiles: @escaping () -> Void) {
        if visible { close(); return }
        guard !model.shortcutsSuspended else { return }
        let destination = external?.isTerminated == false ? external : nil
        let actions = QuickActionList(model: model, tool: model.screenshots, windows: model.windowGather,
                                      app: destination, navigate: navigate, selectFiles: selectFiles) { [weak self] in self?.close() }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 495, height: 359),
                            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "XTools 快捷操作"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.animationBehavior = .none
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: actions)
        if let frame = (screen ?? NSScreen.main)?.visibleFrame {
            panel.setFrameOrigin(CGPoint(x: frame.midX - panel.frame.width / 2,
                                         y: frame.midY - panel.frame.height * 0.4))
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func windowDidResignKey(_ notification: Notification) { close() }
    func close() {
        let current = panel
        panel = nil
        current?.delegate = nil
        current?.orderOut(nil)
        current?.contentView = nil
        current?.close()
    }
}

private struct QuickActionList: View {
    @ObservedObject var model: ToolModel
    @ObservedObject var tool: ScreenshotTool
    @ObservedObject var windows: WindowGatherController
    let app: NSRunningApplication?
    let navigate: (WorkbenchRoute) -> Void
    let selectFiles: () -> Void
    let close: () -> Void
    @AppStorage("actions.pinned") private var pinned = ""
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var searching: Bool
    @Environment(\.colorScheme) private var scheme

    private func command(_ cmd: XToolsCommand, title: String, icon: String) -> QuickAction {
        let key = model.toolCommandHotKeys.bindings.first { $0.command == cmd }?.chord.displayName
        let target = ShortcutReviewTarget.command(cmd)
        return QuickAction(target.row, title, icon, key: key, target: target) {
            _ = model.dispatch(cmd, source: .menu)
        }
    }

    private var rows: [QuickAction] {
        var list = [QuickAction]()
        let state = tool.shortRecording.state
        if state.isBusyOrReview && state != .finalizing {
            list.append(QuickAction("record", state.actionTitle, state.actionIcon, key: tool.recordingHotKey?.displayName,
                                    target: .recording, run: tool.startShortRecording))
        }
        if app?.bundleIdentifier == "com.apple.finder" {
            list.append(QuickAction("files", "选择文件放入暂存架…", "folder.badge.plus", run: selectFiles))
        }
        if !tool.busy, let recent = tool.recent {
            list.append(QuickAction("proof", "上次截图取字并校对", "doc.text.viewfinder") { tool.recognizeResult(recent) })
            list.append(QuickAction("recent", "打开上次截图", "photo", run: tool.showRecentResult))
        }
        if !tool.busy {
            list.append(QuickAction("capture", "框选截图", "camera.viewfinder",
                                   key: tool.hotKey?.displayName, target: .screenshots, run: tool.captureArea))
            list.append(command(.recognizeRegion, title: "屏幕取字 · OCR", icon: "text.viewfinder"))
        }
        if let app, !app.isTerminated {
            list.append(command(.showFrontAppShortcuts, title: (app.localizedName ?? "前台应用") + " 快捷键速查", icon: "command.square"))
        }
        list.append(QuickAction("shelf", "打开暂存架 · \(model.shelfCount) 项", "tray") { model.onOpenShelf?() })
        if !tool.busy {
            if tool.lastRegion != nil { list.append(command(.repeatCapture, title: "重复上次选区", icon: "arrow.counterclockwise")) }
            if state == .idle {
                list.append(QuickAction("record", state.actionTitle, state.actionIcon, key: tool.recordingHotKey?.displayName,
                                        target: .recording, run: tool.startShortRecording))
            }
            list.append(QuickAction("long", "滚动长截图", "rectangle.expand.vertical", run: tool.captureScrollingArea))
        }
        if !windows.isBusy {
            for template in windows.workspaceTemplates {
                list.append(command(.restoreWorkspace(template.id), title: "恢复工作区 · " + template.name, icon: "macwindow.on.rectangle"))
            }
        }
        list.append(command(.toggleMenuBar, title: MenuBarLabels.feature, icon: "menubar.rectangle"))
        list.append(QuickAction("learn", "测试手势", "hand.tap", run: model.showTest))
        for page in ToolPage.allCases {
            let label = page == .menuBar ? MenuBarLabels.options : "打开" + page.title
            list.append(QuickAction("page." + page.rawValue, label, page.icon) { navigate(.builtin(page)) })
        }
        for item in model.plugins.enabled {
            list.append(QuickAction("plugin." + item.id, "打开" + item.manifest.name + " · 用户自定义", item.symbol) {
                navigate(.plugin(item.id))
            })
        }
        return QuickAction.matches(list, query: query, pinned: pinned)
    }

    private func choose(_ row: QuickAction) {
        close()
        row.run()
    }

    var body: some View {
        let results = rows
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").font(.title3).foregroundStyle(.secondary)
                TextField("搜索截图、录屏、工作区或设置", text: $query)
                    .textFieldStyle(.plain).font(.system(size: 16)).focused($searching)
                    .onSubmit { if results.indices.contains(selected) { choose(results[selected]) } }
                    .xtoolsOnChange(of: query) { _, _ in selected = 0 }
                    .xtoolsOnVerticalArrows(
                        down: { selected = min(selected + 1, max(0, results.count - 1)) },
                        up: { selected = max(selected - 1, 0) }
                    )
                Button(action: close) { Text("Esc").font(.caption.monospaced()) }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 10).frame(height: 42)
            Divider()
            if results.isEmpty {
                XToolsEmptyStateView("没有匹配的操作", systemImage: "magnifyingglass", description: "试试「取字」或「设置」。")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 3) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, action in
                                row(action, isSelected: selected == index)
                                    .id(index)
                                    .onHover { if $0 { selected = index } }
                            }
                        }
                    }.xtoolsOnChange(of: selected) { _, next in proxy.scrollTo(next) }
                }
            }
            Divider()
            HStack {
                Text(app?.localizedName ?? "XTools").lineLimit(1)
                Spacer()
                Text("↑ ↓ 选择    ↵ 执行")
                Button("快捷操作设置") {
                    close()
                    model.revealShortcut(.actions)
                    navigate(.builtin(.settings))
                }.buttonStyle(.link)
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
        }
        .padding(13).frame(width: 495, height: 359)
        .tint(WorkbenchColors.accent(for: scheme))
        .background(.background)
        .onAppear { searching = true }
    }

    private func row(_ action: QuickAction, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            Button { choose(action) } label: {
                HStack(spacing: 11) {
                    Image(systemName: action.icon).frame(width: 23).foregroundStyle(WorkbenchColors.accent(for: scheme))
                    Text(action.title).lineLimit(1)
                    Spacer()
                    if let key = action.shortcut { ShortcutBadge(text: key) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let target = action.target {
                Button {
                    close()
                    model.revealShortcut(target)
                    navigate(.builtin(model.page))
                } label: { Image(systemName: "slider.horizontal.3") }
                    .help("查看或修改快捷键").buttonStyle(.plain)
            }
            Button { pinned = pinned == action.id ? "" : action.id } label: {
                Image(systemName: pinned == action.id ? "pin.fill" : "pin")
            }.buttonStyle(.plain).help(pinned == action.id ? "取消固定" : "固定在首位")
        }
        .padding(.horizontal, 12).frame(height: 43)
        .background(isSelected ? WorkbenchColors.accent(for: scheme).opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 9))
    }
}

/// Brief and non-activating. Opening the relevant settings is always explicit.
@MainActor final class ActionFeedback {
    private var panel: NSPanel?
    private var dismissal: Task<Void, Never>?

    func show(_ text: String, on screen: NSScreen?, repair: (() -> Void)? = nil) {
        close()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 376, height: 64),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let body = HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
            Text(text).font(.callout).lineLimit(2)
            Spacer(minLength: 5)
            if let repair {
                Button("查看设置") { [weak self] in self?.close(); repair() }.controlSize(.small)
            }
        }.padding(14).frame(width: 376, height: 64)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        panel.contentView = NSHostingView(rootView: body)
        if let frame = (screen ?? NSScreen.main)?.visibleFrame {
            panel.setFrameOrigin(CGPoint(x: frame.midX - 188, y: frame.maxY - 86))
        }
        self.panel = panel
        panel.orderFrontRegardless()
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.close()
        }
    }

    func close() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }
}
