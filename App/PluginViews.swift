import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

extension PluginListing {
    var symbol: String {
        let icon = manifest.sidebar.icon
        return NSImage(systemSymbolName: icon, accessibilityDescription: nil) == nil ? "puzzlepiece.extension" : icon
    }
}

struct PluginSettings: View {
    @ObservedObject var model: ToolModel
    @State private var showingGuide = false

    var body: some View {
        SettingsCard {
            SettingsRow(
                title: "用户插件开发说明", caption: "写下需求，把生成的提示词交给本机 AI Agent 开发并安装插件。",
                symbol: "puzzlepiece.extension"
            ) {
                Button("生成提示词…") { showingGuide = true }
                    .workbenchActionButton()
                    .accessibilityLabel("用户插件开发说明，生成提示词")
            }
            SettingsDivider()
            SettingsRow(title: "插件管理", caption: summary, symbol: "slider.horizontal.3") {
                Button("管理插件…") { model.showingPluginManager = true }.workbenchActionButton()
            }
        }
        .sheet(isPresented: $showingGuide) { PluginGuide() }
    }

    private var summary: String {
        if let issue = model.plugins.issue { return issue }
        let total = model.plugins.items.count
        if total == 0 { return "还没有安装插件。" }
        return "已启用 \(model.plugins.enabled.count) 个，共 \(total) 个。可在此置顶、停用或卸载。"
    }
}

struct PluginManager: View {
    @ObservedObject var model: ToolModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var removing: PluginListing?
    @State private var failure: String?
    @State private var guide = false
    @State private var installing = false
    @State private var installed: String?

    private var library: PluginLibrary { model.plugins }
    private var results: [PluginListing] { library.search(search) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("插件管理").font(.title2.weight(.semibold))
                Spacer()
                Button("安装插件包…", action: choosePackage).workbenchGlassButton().disabled(installing)
                Button("开发新插件…") { guide = true }.workbenchGlassButton()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).workbenchActionButton(primary: true)
            }
            Text("侧栏最多显示 \(PluginLibrary.sidebarLimit) 个插件，可置顶 \(PluginLibrary.pinLimit) 个。其他插件可在这里或通过 ⌘K 打开。")
                .font(.callout).workbenchSecondaryText()
            if installing {
                ProgressView("正在校验并安装…").controlSize(.small)
            } else if let installed {
                Label(installed, systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
            }
            if let issue = failure ?? library.issue {
                HStack {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout).lineLimit(3)
                        .help(issue)
                    Spacer()
                    Button("重新检查") {
                        failure = nil
                        library.reload()
                    }
                }
            }
            if library.items.isEmpty {
                ContentUnavailableView(
                    "还没有安装插件", systemImage: "puzzlepiece.extension",
                    description: Text("点「开发新插件」写下想法，生成给 AI Agent 的提示词。"))
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索名称或插件 ID", text: $search).textFieldStyle(.plain)
                    if !search.isEmpty {
                        Button {
                            search = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.borderless).accessibilityLabel("清空搜索")
                    }
                    Text("已启用 \(library.enabled.count) / \(library.items.count)").font(.caption).workbenchSecondaryText()
                }
                .padding(.horizontal, 11).padding(.vertical, 8)
                .background(.background, in: RoundedRectangle(cornerRadius: 9))
                if results.isEmpty {
                    ContentUnavailableView("没有匹配的插件", systemImage: "magnifyingglass", description: Text("请换个关键词试试。"))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(results) { item in
                                managerRow(item)
                                if item.id != results.last?.id { Divider().padding(.leading, 48) }
                            }
                        }
                    }
                    .background(.background, in: RoundedRectangle(cornerRadius: 13))
                }
            }
        }
        .padding(22).frame(width: 636, height: 456)
        .background { WorkbenchBackdrop().ignoresSafeArea() }
        .sheet(isPresented: $guide) { PluginGuide() }
        .alert(item: $removing) { item in
            Alert(
                title: Text("卸载「\(item.manifest.name)」？"),
                message: Text("\(item.id)\n将移除菜单、本机设置和待发提醒。已导出的插件包与源码会保留。"),
                primaryButton: .destructive(Text("卸载")) {
                    perform { try library.uninstall(item) }
                }, secondaryButton: .cancel(Text("取消")))
        }
    }

    private func managerRow(_ item: PluginListing) -> some View {
        let fixed = library.pinned.contains(item.id)
        let canPin = item.enabled && (fixed || library.pinned.count < PluginLibrary.pinLimit)
        return HStack(spacing: 12) {
            Image(systemName: item.symbol).font(.system(size: 18)).frame(width: 24)
                .foregroundStyle(item.enabled ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.manifest.name).font(.headline).lineLimit(1)
                    Text(item.manifest.version).font(.caption).workbenchSecondaryText()
                }
                Text(item.id).font(.caption).lineLimit(1).truncationMode(.middle).workbenchSecondaryText().help(item.id)
            }
            Spacer(minLength: 4)
            Button {
                perform { try library.togglePin(item) }
            } label: {
                Image(systemName: fixed ? "pin.fill" : "pin").frame(width: 20)
            }.buttonStyle(.borderless).disabled(!canPin)
                .help(fixed ? "取消置顶" : (canPin ? "置顶到侧栏" : "请先启用插件，最多置顶 2 个"))
                .accessibilityLabel((fixed ? "取消置顶" : "置顶") + item.manifest.name)
            Button("打开") {
                dismiss()
                model.navigate(.plugin(item.id))
            }
            .workbenchGlassButton().disabled(!item.enabled)
            Toggle(
                "启用" + item.manifest.name,
                isOn: Binding(
                    get: { item.enabled },
                    set: { value in
                        perform { try library.setEnabled(value, item: item) }
                    })
            ).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .help(item.enabled ? "停用，保留设置并撤销提醒" : "启用")
            Button {
                removing = item
            } label: {
                Image(systemName: "trash").frame(width: 20)
            }
            .buttonStyle(.borderless).help("卸载插件").accessibilityLabel("卸载" + item.manifest.name)
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
    }

    private func choosePackage() {
        let panel = NSOpenPanel()
        panel.title = "安装本地插件"
        panel.message = "仅安装来源可信的 .xtplugin 文件。打开插件时会运行包内网页脚本。"
        panel.prompt = "确认安装"
        panel.allowedContentTypes = [UTType(filenameExtension: "xtplugin") ?? .data]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        failure = nil
        installed = nil
        installing = true
        Task {
            defer { installing = false }
            do {
                let result = try await PluginImport.install(url)
                search = ""
                switch result.status {
                case "registered": installed = "「\(result.name)」已安装，可直接打开。"
                case "disabled": installed = "「\(result.name)」已安装，仍处于停用状态。"
                default: failure = "已写入插件，尚未确认菜单注册，请重新检查。"
                }
                library.reload()
            } catch { failure = error.localizedDescription }
        }
    }

    private func perform(_ action: () throws -> Void) {
        installed = nil
        do {
            try action()
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}

/// Keep space for CJK ascenders *inside* the clip view, including when the caret scrolls into view.
private struct PluginRequirementEditor: NSViewRepresentable {
    @Binding var requirement: String

    final class Coordinator: NSObject, NSTextViewDelegate {
        var binding: Binding<String>

        init(_ binding: Binding<String>) { self.binding = binding }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView, !editor.hasMarkedText() else { return }
            binding.wrappedValue = editor.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($requirement) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false

        let editor = NSTextView(frame: scroll.contentView.bounds)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.drawsBackground = false
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.font = .systemFont(ofSize: 14)
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 8, height: 12)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 20
        paragraph.lineSpacing = 3
        editor.defaultParagraphStyle = paragraph
        editor.typingAttributes[.paragraphStyle] = paragraph
        editor.setAccessibilityLabel("原始需求")
        editor.delegate = context.coordinator
        scroll.documentView = editor
        DispatchQueue.main.async { [weak editor] in
            guard let editor, let window = editor.window else { return }
            window.makeFirstResponder(editor)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.binding = $requirement
        guard let editor = scroll.documentView as? NSTextView, !editor.hasMarkedText(),
            editor.string != requirement
        else { return }
        // Only programmatic changes (the example or returning from preview) reset the viewport.
        editor.string = requirement
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.scroll(.zero)
    }
}

struct PluginGuide: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("plugins.packageOutput") private var folder = ""
    @State private var requirement: String
    @State private var workspace = "src-" + UUID().uuidString.lowercased().prefix(10)
    @State private var preview = false
    @State private var copied = false
    @State private var copyError = false

    init(requirement: String = "") { _requirement = State(initialValue: requirement) }

    private var output: URL { folder.isEmpty ? PluginPrompt.defaultOutput : URL(fileURLWithPath: folder) }
    private var generator: PluginPrompt {
        PluginPrompt(kit: PluginPrompt.bundledKit, output: output, workspace: workspace)
    }
    private var prompt: String { generator.render(requirement) }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("用户插件开发说明").font(.title2.weight(.semibold))
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).workbenchGlassButton()
            }
            Text("描述你想要的功能，把提示词发给本机的 Codex 或 Antigravity。插件安装后，左侧会出现「用户自定义」分组。")
                .font(.callout).workbenchSecondaryText().fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(preview ? "给 AI Agent 的完整提示词" : "我的需求").font(.headline)
                if preview { Text("\(prompt.count) 字符").font(.caption).workbenchSecondaryText() }
                Spacer()
                if requirement.isEmpty {
                    Button("填入示例") {
                        requirement = "做一个上课铃，每周一到五 08:00 提醒上课，08:45 提醒下课。时间可修改，关掉面板后继续提醒。"
                    }.buttonStyle(.link)
                } else {
                    Button(preview ? "编辑需求" : "预览提示词") {
                        preview.toggle()
                    }
                    .buttonStyle(.link).disabled(prompt.isEmpty)
                }
            }
            Group {
                if preview {
                    ScrollView {
                        Text(verbatim: prompt).textSelection(.enabled).font(.system(size: 13)).lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(13)
                    }
                } else {
                    ZStack(alignment: .topLeading) {
                        if requirement.isEmpty {
                            Text("例如，每个工作日下午 3 点提醒我休息，时间可以修改。")
                                .font(.system(size: 14)).foregroundStyle(.tertiary)
                                .padding(.horizontal, 13).padding(.top, 13).allowsHitTesting(false)
                        }
                        PluginRequirementEditor(requirement: $requirement)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 105, maxHeight: .infinity)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.12)) }
            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text("输出位置")
                Text(verbatim: (output.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).workbenchSecondaryText().help(output.path)
                Spacer()
                Button("更改…", action: chooseFolder).workbenchGlassButton()
            }.font(.callout)
            Divider()
            HStack(spacing: 12) {
                if copied {
                    Label("已复制完整提示词，共 \(prompt.count) 字符。", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green).font(.callout)
                } else if copyError {
                    Text("复制失败，请在预览中手动复制。").font(.callout).foregroundStyle(.orange)
                } else {
                    Text("仅在本机生成。请勿填写密码或密钥。")
                        .font(.callout).workbenchSecondaryText()
                }
                Spacer()
                Button(copied ? "再次复制" : "生成并复制提示词", action: copyPrompt)
                    .workbenchActionButton(primary: true).disabled(prompt.isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(23).frame(width: 594, height: 410)
        .background { WorkbenchBackdrop().ignoresSafeArea() }
        .onChange(of: requirement) { _, _ in
            copied = false
            copyError = false
        }
        .onChange(of: folder) { _, _ in
            copied = false
            copyError = false
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = output
        panel.prompt = "选择输出位置"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        folder = url.path
    }

    private func copyPrompt() {
        copied = generator.copy(requirement, to: .general)
        copyError = !copied
    }
}

struct PluginPage: View {
    let item: PluginListing
    let library: PluginLibrary
    @State private var session: PluginWebSession?
    @State private var page: WKWebView?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let failure {
                ContentUnavailableView {
                    Label("无法打开插件", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(failure)
                } actions: {
                    Button("重新加载") { attempt += 1 }
                }
            } else if let page {
                HostedPluginPage(webView: page)
            } else {
                ProgressView("正在加载插件…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: attempt) {
            session?.invalidate()
            failure = nil
            page = nil
            let next = PluginWebSession(item: item, library: library)
            session = next
            next.onError = { [weak next] text in
                guard session === next else { return }
                failure = text
            }
            do {
                let view = try await next.makeView()
                if !Task.isCancelled && session === next { page = view } else { next.invalidate() }
            } catch {
                if !Task.isCancelled && session === next { failure = error.localizedDescription }
            }
        }
        .onDisappear {
            session?.invalidate()
            session = nil
            page = nil
        }
    }
}

private struct HostedPluginPage: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
