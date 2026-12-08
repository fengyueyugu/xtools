import SwiftUI
import ApplicationServices

enum ShortcutInventory {
    @MainActor static func running() -> [ShortcutRunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy != .prohibited, let id = app.bundleIdentifier, let url = app.bundleURL,
                  url.pathExtension == "app", !url.path.contains("/Contents/") else { return nil }
            if app.activationPolicy == .accessory && url.path.hasPrefix("/System/Library/") { return nil }
            return ShortcutRunningApp(id:id,pid:app.processIdentifier,url:url,name:app.localizedName ?? url.deletingPathExtension().lastPathComponent)
        }
    }
    static func scan(map: ShortcutKeyMap, running: [ShortcutRunningApp], trusted: Bool, deep: Bool = false,
                     progress: (String) -> Void = { _ in }) -> ShortcutReport {
        var result = ShortcutReport()
        result.trusted = trusted
        result.deep = deep
        ShortcutSystemIndex.scan(map, into:&result)
        let common = ShortcutResource.preference("NSUserKeyEquivalents",domain:kCFPreferencesAnyApplication as String) as? [String:String] ?? [:]
        for (name,spec) in common {
            if let combo = map.equivalent(spec) {
                result.facts.insert(ShortcutFact(chord:combo,scope:.app,owner:"NSUserKeyEquivalents",name:"所有应用的同名菜单",
                    action:ShortcutResource.label(name),source:"用户全局菜单偏好 · 匹配标题时生效"))
            }
        }
        let apps = AppShortcutScan.inventory(running:running,report:&result)
        for (index,app) in apps.enumerated() {
            if Task.isCancelled { return result }
            if index % 12 == 0 { progress("正在读取应用菜单 \(index + 1) / \(apps.count)") }
            autoreleasepool { AppShortcutScan.scan(app:app,layout:map,common:common,report:&result) }
        }
        ServicesShortcutScan.scan(apps:apps,layout:map,report:&result)
        if trusted {
            let deadline = ProcessInfo.processInfo.systemUptime + (deep ? min(120, max(45,Double(running.count)*2)) : min(60,max(20,Double(running.count))))
            for app in running {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 { result.bound = true; break }
                if Task.isCancelled { return result }
                progress("正在核对 \(app.name) 的运行中菜单")
                autoreleasepool { LiveShortcutMenus.scan(app,map:map,seconds:min(remaining,deep ? 4 : 1),nodeLimit:deep ? 6000 : 1600,report:&result) }
            }
        }
        result.runningIDs = Set(running.map(\.id))
        for app in apps where result.sources[app.id, default: []].isEmpty {
            let staticNote = app.info["NSMainNibFile"] != nil || app.info["NSMainStoryboardFile"] != nil
                ? "主界面资源未提供可解码的菜单绑定" : "未取得内置菜单绑定"
            let dynamicNote = result.runningIDs.contains(app.id)
                ? (trusted ? "运行中菜单未返回可读条目" : "读取运行中菜单需要辅助功能权限") : "应用未运行"
            result.unavailable[app.id] = staticNote + " · " + dynamicNote
        }
        return result
    }
}

@MainActor private final class ShortcutInspectorModel: ObservableObject {
    static let shared = ShortcutInspectorModel()
    @Published var report = ShortcutReport()
    @Published var completed: Date?
    @Published var progress = ""
    private var work: Task<Void,Never>?
    private var generation = UUID()

    func enter() {
        let expired = completed.map { Date().timeIntervalSince($0) > 300 } ?? true
        if work == nil && (expired || AXIsProcessTrusted() != report.trusted) {
            refresh()
        }
    }
    func leave() {
        generation = UUID()
        work?.cancel()
        work = nil
        progress = ""
    }
    func refresh(deep: Bool = false) {
        leave()
        let token = generation
        let map = ShortcutKeyMap(), running = ShortcutInventory.running(), trusted = AXIsProcessTrusted()
        progress = "正在读取系统快捷键"
        work = Task.detached(priority:.utility) { [weak self] in
            let result = ShortcutInventory.scan(map:map,running:running,trusted:trusted,deep:deep) { message in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == token, self.work != nil else { return }
                    self.progress = message
                }
            }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.generation == token else { return }
                self.report = result
                self.completed = Date()
                self.progress = ""
                self.work = nil
            }
        }
    }
}

struct ShortcutInspectorView: View {
    private let initialChord: ShortcutChord?
    @ObservedObject private var model = ShortcutInspectorModel.shared
    @ObservedObject private var gestureStore = GestureBindingStore.shared
    @AppStorage("capture.shortcut") private var captureBinding: Data?
    @State private var query: ShortcutQuery
    @State private var showCoverage = false
    @State private var locations = false

    init(initialChord: ShortcutChord? = nil) {
        self.initialChord = initialChord
        _query = State(initialValue:ShortcutQuery(seed:initialChord))
    }

    private var matches: [ShortcutFact] {
        guard let chord = query.lookup else { return [] }
        let filter = query.filter
        var original = model.report.facts.filter { $0.chord == chord }
        if let data = captureBinding, let capture = try? JSONDecoder().decode(ShortcutChord.self, from:data), capture == chord {
            original.insert(ShortcutFact(chord:chord,scope:.globalPreference,owner:"local.xtools.app",name:"XTools",
                action:"启动截图",source:"截图快捷键配置 · 注册状态需在截图页确认"))
        }
        for rule in gestureStore.bindings where rule.enabled {
            let targets: String
            switch rule.action {
            case .chord(let bound):
                guard bound == chord else { continue }
                targets = rule.scope.label
            case .previousTab, .nextTab:
                let ids = GestureScope.browserIDs.filter { rule.scope.priority(for:$0) != nil && rule.action.shortcut(for:$0) == chord }
                guard !ids.isEmpty else { continue }
                targets = rule.scope == .browsers ? (ids.allSatisfy { $0.hasPrefix("com.apple.Safari") } ? "Safari" : "支持的非 Safari 浏览器") : rule.scope.label
            }
            original.insert(ShortcutFact(chord:chord,scope:.gestureOutput,owner:"local.xtools.app",name:"XTools",
                action:rule.trigger.label,source:"手势触发后发送此组合键",path:targets))
        }
        let live = Set(original.filter { $0.source == "运行中菜单" }.map { [$0.owner, $0.action] })
        return original.filter {
            ($0.source == "运行中菜单" || !live.contains([$0.owner,$0.action])) &&
            (filter.isEmpty || [$0.name,$0.action,$0.path,$0.source].contains { $0.localizedCaseInsensitiveContains(filter) })
        }.sorted {
            let leftRunning = model.report.runningIDs.contains($0.owner)
            let rightRunning = model.report.runningIDs.contains($1.owner)
            if leftRunning != rightRunning { return leftRunning }
            if $0.name != $1.name { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if $0.action != $1.action { return $0.action < $1.action }
            return $0.path < $1.path
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:12) {
                ShortcutRecorder(chord:Binding(get:{ query.chord },set:{ query.select($0) }),
                                 onRecordingChange:{ query.recordingChanged($0) }).frame(minWidth:125,maxWidth:205)
                    .fixedSize(horizontal:false,vertical:true)
                TextField("筛选应用或动作",text:$query.filter)
                    .disabled(query.lookup == nil)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth:.infinity)
                Button { model.refresh() } label: { Image(systemName:"arrow.clockwise") }
                    .help("重新读取本机快捷键").accessibilityLabel("刷新快捷键")
                    .disabled(!model.progress.isEmpty)
            }
            Divider()
            if let chord = query.lookup {
                HStack {
                    Text("当前查询").font(.caption).foregroundStyle(.secondary)
                    Text(chord.displayName).font(.headline.monospaced())
                }
                HotKeyAvailabilityView(chord:chord).id(chord)
            } else {
                Text(query.recording ? "正在等待新的组合键…" : "此次未录入新的组合键。请重新录入，或手动选择。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !model.progress.isEmpty {
                HStack { ProgressView().controlSize(.small); Text(model.progress).foregroundStyle(.secondary) }.font(.callout)
            }
            if model.completed != nil, let chord = query.lookup {
                let rows = matches
                let filter = query.filter
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:12) {
                        if filter.isEmpty { overlap(rows) }
                        if rows.isEmpty {
                            Text(filter.isEmpty ? "已读取的来源中没有找到此组合。" : "没有符合筛选条件的结果。")
                                .foregroundStyle(.secondary).padding(.vertical,12)
                        }
                        ForEach(ShortcutScope.allCases,id:\.self) { scope in
                            let contents = rows.filter { $0.scope == scope }
                            if !contents.isEmpty {
                                Text(scope.rawValue).font(.headline).padding(.top,5)
                                ForEach(contents,id:\.self) { row in
                                    HStack(alignment:.top,spacing:12) {
                                        VStack(alignment:.leading,spacing:4) {
                                            Text(row.action).font(.body.weight(.medium)).textSelection(.enabled)
                                            Text(row.path.isEmpty ? row.source : row.source + " · " + row.path)
                                                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                        }
                                        Spacer(minLength:8)
                                        Text(row.name).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                    Divider()
                                }
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,3)
                }
                .id(chord)
                HStack {
                    let coverage = model.report.sources.keys.count
                    Text("已读取 \(coverage) / \(model.report.appNames.count) 个应用的菜单或配置")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("扫描位置…") { locations = true }.controlSize(.small)
                        .popover(isPresented:$locations) { ShortcutLocationsView { model.refresh() } }
                    Button("查看扫描范围") { showCoverage = true }.controlSize(.small)

                }
            } else { Spacer() }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .onAppear { model.enter() }
        .onDisappear { model.leave() }
        .onChange(of:initialChord) { _, value in if let value { query.recordingChanged(false); query.select(value) } }
        .sheet(isPresented:$showCoverage) { ShortcutCoverageView(report:model.report,completed:model.completed,onDeepScan:{ model.refresh(deep:true) }) }
    }

    @ViewBuilder private func overlap(_ rows: [ShortcutFact]) -> some View {
        let receivers = rows.filter { ![.gestureOutput,.vendorDefault,.declaration].contains($0.scope) }
        let globals = receivers.filter { $0.scope.global }
        if !globals.isEmpty {
            let text = receivers.count > 1
                ? "发现全局绑定与其他记录重叠。实际响应取决于注册状态、前台应用和焦点。"
                : "此组合有全局绑定记录，可能在应用菜单之前响应。"
            Label(text,systemImage:"arrow.triangle.branch").foregroundStyle(.secondary).font(.callout)
        } else if Dictionary(grouping: receivers.filter { $0.scope == .app }, by: \.owner)
            .values.contains(where: { Set($0.map(\.action)).count > 1 }) {
            Label("同一应用有多个候选动作，取决于窗口、选区和当前菜单状态。",systemImage:"macwindow")
                .foregroundStyle(.secondary).font(.callout)
        } else if Set(rows.filter { $0.scope == .app }.map(\.owner)).count > 1 {
            Label("多个应用复用此组合，由当前前台应用响应。",systemImage:"macwindow.on.rectangle")
                .foregroundStyle(.secondary).font(.callout)
        }
    }
}

private struct ShortcutCoverageView: View {
    let report: ShortcutReport
    let completed: Date?
    let onDeepScan: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""
    @State private var missingOnly = false
    @State private var location = "全部位置"

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Text("扫描范围").font(.title2.bold())
                Spacer()
                if report.trusted {
                    Button("深度读取运行中菜单") { dismiss(); onDeepScan() }
                        .help("按需延长每个应用的读取时间，离开查询页时取消")
                }
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("已扫描 \(report.appNames.count) 个应用，读取 \(report.staticCount) 个应用的内置菜单、\(report.liveCount) 个应用的运行中菜单。")
            let userApps = report.appKinds.filter { $0.value == "应用目录" }.count
            Text("其中 \(userApps) 项位于应用目录，\(report.appKinds.values.filter { $0 == "系统组件" }.count) 项为系统组件。按标识合并了 \(report.duplicateCopies) 个重复副本，跳过 \(report.excludedBundles) 个非可执行应用或后台包。独立命令行工具无应用菜单。")
                .font(.caption).foregroundStyle(.secondary)
            Text(report.trusted ? "已启用辅助功能读取。" : "允许 XTools 使用辅助功能后，可进一步读取运行中应用的菜单。")
                .foregroundStyle(.secondary)
            Text("优先显示系统或应用自带的中文，未提供翻译时保留菜单原名。应用可以按焦点自行解释按键，第三方全局注册也可能不公开。查询覆盖 ⌃、⌥、⇧、⌘ 组合；Fn 层和硬件媒体键未枚举。未匹配不能证明组合空闲。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if report.bound {
                Text("部分运行中菜单超时或过大，仅列出已读取的部分。").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                TextField("查找应用",text:$filter).textFieldStyle(.roundedBorder)
                Picker("位置",selection:$location) {
                    ForEach(["全部位置"] + Set(report.appKinds.values).sorted(),id:\.self) { name in Text(name) }
                }.labelsHidden().fixedSize()
                Toggle("仅看未覆盖",isOn:$missingOnly)
            }
            List {
                ForEach(report.appNames.keys.sorted { (report.appNames[$0] ?? "") < (report.appNames[$1] ?? "") },id:\.self) { id in
                    let name = report.appNames[id] ?? id
                    let sources = report.sources[id,default:[]]
                    if (location == "全部位置" || report.appKinds[id] == location) && (!missingOnly || sources.isEmpty) && (filter.isEmpty || name.localizedCaseInsensitiveContains(filter) || id.localizedCaseInsensitiveContains(filter)) {
                        VStack(alignment:.leading,spacing:3) {
                            HStack { Text(name).font(.body.weight(.medium)); Spacer(); Text(report.appKinds[id] ?? "").font(.caption).foregroundStyle(.secondary) }
                            if !report.referenceSources[id, default:[]].isEmpty {
                                Text("另有产品或历史参考 · 未验证当前配置").font(.caption).foregroundStyle(.secondary)
                            }
                            Text(sources.isEmpty ? report.unavailable[id, default:"未取得可读菜单或快捷键配置"] : sources.sorted().joined(separator:"、"))
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical,2)
                    }
                }
            }
        }.padding(22).frame(width:530,height:480)
    }
}
