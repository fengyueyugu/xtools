import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct GestureBindingsView: View {
    @ObservedObject private var store: GestureBindingStore
    @Binding var adoption: GestureAdoptionRequest?
    @State private var editing: BindingDraft?
    @State private var deleting: GestureBinding?

    init(adoption: Binding<GestureAdoptionRequest?> = .constant(nil), store: GestureBindingStore = .shared) {
        _adoption = adoption
        self.store = store
    }

    private func openAdoption() {
        guard let request = adoption, editing == nil, deleting == nil else { return }
        editing = BindingDraft(adopting: request, store: store)
        adoption = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("手势绑定").font(.headline)
                Spacer()
                Button {
                    let available = TrackpadGesture.selectable.first { gesture in
                        !store.bindings.contains { $0.scope == .allApps && $0.trigger == gesture }
                    } ?? .threeTap
                    editing = BindingDraft(trigger: available)
                } label: { Label("添加绑定", systemImage: "plus") }
            }
            if let issue = store.loadIssue { Text(issue).font(.callout).foregroundStyle(.secondary) }
            if store.bindings.isEmpty {
                Text("添加一个手势，选择作用范围并录入快捷键。")
                    .foregroundStyle(.secondary).padding(.vertical, 12)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(store.bindings.enumerated()), id: \.element.id) { index, rule in
                        if index > 0 { Divider() }
                        HStack(spacing: 10) {
                            Toggle(rule.trigger.label, isOn: Binding(get: { rule.enabled }, set: { enabled in
                                var changed = rule
                                changed.enabled = enabled
                                store.save(changed)
                            }))
                            .accessibilityLabel("启用" + rule.trigger.label).labelsHidden().toggleStyle(.switch).controlSize(.small)
                            Button {
                                editing = BindingDraft(rule: rule)
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(rule.trigger.label).font(.body.weight(.medium))
                                        Text(rule.scope.label).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 5)
                                    Text(rule.action.label)
                                        .font(.system(size: 12, weight: .medium))
                                        .padding(.horizontal, 8).padding(.vertical, 4)
                                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("编辑" + rule.trigger.label + "，" + rule.action.label)
                            Menu {
                                Button("编辑绑定…") { editing = BindingDraft(rule: rule) }
                                Button("删除绑定…", role: .destructive) { deleting = rule }
                            } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("管理" + rule.trigger.label)
                        }.padding(.vertical, 9)
                    }
                }
            }
        }
        .onAppear(perform: openAdoption)
        .onChange(of: adoption?.id) { _, _ in openAdoption() }
        .onChange(of: deleting?.id) { _, _ in openAdoption() }
        .sheet(item: $editing, onDismiss: openAdoption) { draft in GestureBindingEditor(initial: draft, store: store) }
        .confirmationDialog("删除这个手势绑定？", isPresented: Binding(get: { deleting != nil },
            set: { if !$0 { deleting = nil } }), presenting: deleting) { rule in
            Button("删除“" + rule.trigger.label + "”", role: .destructive) { store.remove(rule.id) }
        }
    }
}

struct BindingDraft: Identifiable {
    var id = UUID()
    var trigger: TrackpadGesture
    var scope = GestureScope.allApps
    var action = ActionChoice.keys
    var shortcut: ShortcutChord?
    var toolCommand: XToolsCommand = .recognizeRegion
    var enabled = true
    var existing = false

    enum ActionChoice: Hashable { case keys, previous, next, ignore, toolCommand, preset(GestureShortcutPreset) }

    init(adopting request: GestureAdoptionRequest, store: GestureBindingStore) {
        if let exact = store.exactBinding(for: request.trigger, scope: request.scope) {
            self.init(rule: exact)
        } else if let inherited = store.previewRule(for: request.trigger, scope: request.scope) {
            self.init(rule: inherited)
            id = UUID()
            scope = request.scope
            existing = false
            enabled = true
        } else {
            self.init(trigger: request.trigger)
            scope = request.scope
        }
    }

    init(trigger: TrackpadGesture) { self.trigger = trigger }
    init(rule: GestureBinding) {
        id = rule.id
        trigger = rule.trigger
        scope = rule.scope
        enabled = rule.enabled
        existing = true
        switch rule.action {
        case .ignore: action = .ignore
        case .chord(let value):
            shortcut = value
            action = GestureShortcutPreset.allCases.first { $0.chord == value }.map(ActionChoice.preset) ?? .keys
        case .previousTab: action = .previous
        case .nextTab: action = .next
        case .toolCommand(let command):
            toolCommand = command
            action = .toolCommand
        }
    }

    var scopeSupportsBrowserActions: Bool {
        scope == .browsers || GestureScope.browserIDs.contains(scope.identifier)
    }

    var binding: GestureBinding? {
        let operation: GestureBindingAction
        switch action {
        case .ignore: operation = .ignore
        case .preset(let preset): operation = .chord(preset.chord)
        case .keys:
            guard let shortcut else { return nil }
            operation = .chord(shortcut)
        case .previous: operation = .previousTab
        case .next: operation = .nextTab
        case .toolCommand: operation = .toolCommand(toolCommand)
        }
        return GestureBinding(id: id, trigger: trigger, scope: scope, action: operation, enabled: enabled)
    }
}

struct GestureBindingEditor: View {
    @State private var draft: BindingDraft
    @State private var error: String?
    @ObservedObject var store: GestureBindingStore
    @Environment(\.dismiss) private var dismiss

    init(initial: BindingDraft, store: GestureBindingStore) {
        _draft = State(initialValue: initial)
        self.store = store
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(draft.existing ? "编辑手势绑定" : "添加手势绑定")
                .font(.title2.weight(.semibold))
            Form {
                Picker("触控板手势", selection: $draft.trigger) {
                    Section("轻点") {
                        ForEach(TrackpadGesture.selectable.filter { $0.rawValue <= 6 || $0 == .twoTap }) { Text($0.label).tag($0) }
                    }
                    Section("滑动") {
                        ForEach(TrackpadGesture.selectable.filter { $0.rawValue > 6 && $0 != .twoTap }) { Text($0.label).tag($0) }
                    }
                }
                LabeledContent("生效范围") {
                    Menu(draft.scope.label) {
                        Button("所有应用") { draft.scope = .allApps }
                        Button("常用浏览器") { draft.scope = .browsers }
                        Divider()
                        Button("选择应用…", action: pickApp)
                    }
                }
                Picker("触发动作", selection: $draft.action) {
                    Text("自定义组合键").tag(BindingDraft.ActionChoice.keys)
                    Section(draft.scopeSupportsBrowserActions ? "浏览器标签" : "浏览器标签 · 需选择浏览器范围") {
                        Text("上一个浏览器标签页").tag(BindingDraft.ActionChoice.previous)
                            .disabled(!draft.scopeSupportsBrowserActions)
                        Text("下一个浏览器标签页").tag(BindingDraft.ActionChoice.next)
                            .disabled(!draft.scopeSupportsBrowserActions)
                    }
                    ForEach(GestureShortcutPreset.Group.allCases, id: \.self) { group in
                        Section(group.rawValue) {
                            ForEach(GestureShortcutPreset.allCases.filter { $0.specification.group == group }) { preset in
                                Text(preset.label).tag(BindingDraft.ActionChoice.preset(preset))
                            }
                        }
                    }
                    // Built-in XTools actions are configured on their own feature pages. Existing
                    // legacy rules keep working and stay editable, but new rules only send shortcuts.
                    if draft.action == .toolCommand {
                        Text("XTools 内置动作（旧规则）").tag(BindingDraft.ActionChoice.toolCommand)
                    }
                    Text("在此应用忽略手势").tag(BindingDraft.ActionChoice.ignore)
                }
                .onChange(of: draft.action) { _, choice in
                    if case .preset(let preset) = choice { draft.shortcut = preset.chord }
                }
                switch draft.action {
                case .keys, .preset:
                    LabeledContent("快捷键") {
                        ShortcutRecorder(chord: Binding(get: { draft.shortcut }, set: { value in
                            draft.shortcut = value
                            draft.action = .keys
                        })).frame(minWidth: 156, minHeight: 27)
                    }
                case .toolCommand:
                    toolCommandControls
                default: EmptyView()
                }
                Toggle("启用此绑定", isOn: $draft.enabled)
            }
            if draft.action == .ignore {
                Text("在指定应用内阻止本手势的通用绑定。关闭这条排除规则后将恢复继承。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if draft.trigger.mask != 0 {
                Text("macOS 启用同一手势时，系统原有操作也可能触发。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let issue = error ?? draft.binding.flatMap(store.issue) {
                Text(issue).foregroundStyle(.red).font(.callout)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    if let binding = draft.binding, store.save(binding) { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.binding.map { store.issue(for: $0) != nil } ?? true)
            }
        }
        .padding(24).frame(width: 450)
    }

    @ViewBuilder
    private var toolCommandControls: some View {
        Picker("内置动作", selection: Binding<XToolsCommandKind>(
            get: { draft.toolCommand.kind },
            set: { kind in
                if kind == .restoreWorkspace {
                    let templates = Self.loadWorkspaceChoices()
                    draft.toolCommand = XToolsCommand(kind: .restoreWorkspace, workspaceID: templates.first?.id)
                } else {
                    draft.toolCommand = XToolsCommand(kind: kind)
                }
            }
        )) {
            Text("框选取字 (OCR)").tag(XToolsCommandKind.recognizeRegion)
            Text("重复上次截图").tag(XToolsCommandKind.repeatCapture)
            Text("恢复工作区").tag(XToolsCommandKind.restoreWorkspace)
            Text("当前应用快捷键速查").tag(XToolsCommandKind.showFrontAppShortcuts)
        }
        if draft.toolCommand.kind == .restoreWorkspace {
            let templates = Self.loadWorkspaceChoices()
            if templates.isEmpty {
                Text("尚无已保存的工作区模板，请先在「窗口汇聚」中保存。").font(.caption).foregroundStyle(.orange)
            } else {
                Picker("工作区模板", selection: Binding<UUID?>(
                    get: { draft.toolCommand.workspaceID },
                    set: { draft.toolCommand = XToolsCommand(kind: .restoreWorkspace, workspaceID: $0) }
                )) {
                    ForEach(templates, id: \.id) { tpl in
                        Text(tpl.name).tag(Optional(tpl.id))
                    }
                }
            }
        }
    }

    private func pickApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, !id.isEmpty else {
            error = "该应用没有可用的标识符。"
            return
        }
        draft.scope = .application(id: id, name: url.deletingPathExtension().lastPathComponent)
        error = nil
    }

    private struct WorkspaceChoiceEnvelope: Decodable {
        struct Item: Decodable {
            let id: UUID
            let name: String
        }
        let workspaces: [Item]
    }

    private static func loadWorkspaceChoices() -> [(id: UUID, name: String)] {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        let url = base.appendingPathComponent("XTools/workspaces-v1.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(WorkspaceChoiceEnvelope.self, from: data) else {
            return []
        }
        return decoded.workspaces.map { ($0.id, $0.name) }
    }
}
