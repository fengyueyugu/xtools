import SwiftUI
import ApplicationServices

enum ShortcutInventory {
    @MainActor static func running() -> [ShortcutRunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, let id = app.bundleIdentifier, let url = app.bundleURL,
                  url.pathExtension.lowercased() == "app", !url.path.contains("/Contents/") else { return nil }
            // Workspace also lists system daemons and nested helpers. Only independent application
            // bundles own the settings we can attribute and the menu we can query with this PID.
            if app.activationPolicy != .regular && url.path.hasPrefix("/System/Library/") { return nil }
            return ShortcutRunningApp(id:id,pid:app.processIdentifier,url:url,
                name:app.localizedName ?? url.deletingPathExtension().lastPathComponent,policy:app.activationPolicy)
        }
    }
    static func scan(map: ShortcutKeyMap, running: [ShortcutRunningApp], trusted: Bool, scope: ShortcutSearchScope = .running, deep: Bool = false,
                     progress: (String) -> Void = { _ in }) -> ShortcutReport {
        var result = ShortcutReport()
        result.trusted = trusted
        result.deep = deep
        ShortcutSystemIndex.scan(map, into:&result)
        let common = ShortcutResource.preference("NSUserKeyEquivalents",domain:kCFPreferencesAnyApplication as String) as? [String:String] ?? [:]
        for (name,spec) in common where scope == .all {
            if let combo = map.equivalent(spec) {
                result.facts.insert(ShortcutFact(chord:combo,scope:.app,owner:"NSUserKeyEquivalents",name:"所有应用的同名菜单",
                    action:ShortcutResource.label(name),source:"用户全局菜单偏好 · 匹配标题时生效"))
            }
        }
        let apps = AppShortcutScan.inventory(running:running,scope:scope,report:&result)
        for (index,app) in apps.enumerated() {
            if Task.isCancelled { return result }
            if index % 12 == 0 { progress("正在读取应用菜单 \(index + 1) / \(apps.count)") }
            autoreleasepool { AppShortcutScan.scan(app:app,layout:map,common:common,report:&result) }
        }
        ServicesShortcutScan.scan(apps:apps,layout:map,report:&result,registeredProvidersOnly:scope == .running)
        if trusted {
            let deadline = ProcessInfo.processInfo.systemUptime + (deep ? min(120, max(45,Double(running.count)*2)) : min(60,max(20,Double(running.count))))
            let menuProcesses = running.filter { $0.policy != .prohibited && result.appNames[$0.id] != nil }
            for (index,app) in menuProcesses.enumerated() {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                if remaining <= 0 {
                    result.incompleteApps.formUnion(menuProcesses[index...].map(\.id))
                    break
                }
                if Task.isCancelled { return result }
                progress("正在核对 \(app.name) 的运行中菜单")
                autoreleasepool { LiveShortcutMenus.scan(app,map:map,seconds:min(remaining,deep ? 4 : 1),nodeLimit:deep ? 6000 : 1600,report:&result) }
            }
        }
        result.runningIDs = Set(running.map(\.id)).intersection(result.appNames.keys)
        for app in apps where result.sources[app.id, default: []].isEmpty {
            let staticNote = app.info["NSMainNibFile"] != nil || app.info["NSMainStoryboardFile"] != nil
                ? "主界面资源未提供可解码的菜单绑定" : "未取得内置菜单绑定"
            let dynamicNote = result.runningIDs.contains(app.id)
                ? (trusted ? "运行中菜单未返回可读条目" : "读取运行中菜单需要辅助功能权限") : "应用未运行"
            result.unavailable[app.id] = staticNote + " · " + dynamicNote
        }
        if scope == .running {
            result.facts = result.facts.filter {
                $0.scope == .system || $0.scope == .text || result.runningIDs.contains($0.owner)
            }
        }
        return result
    }
}

@MainActor final class ShortcutInspectorModel: ObservableObject {
    typealias Scanner = @Sendable (ShortcutSearchScope, [ShortcutRunningApp], Bool, Bool) -> ShortcutReport
    private typealias Processes = [String:Set<ShortcutRunningApp>]
    private struct IndexContext: Equatable {
        let trusted: Bool
        let keyMap: ShortcutKeyMap
        let extraLocations: Set<String>
    }

    private struct Snapshot {
        var report: ShortcutReport
        var processes: Processes
        let scanned: Date
        let context: IndexContext
    }

    static let shared = ShortcutInspectorModel()
    @Published private(set) var scope: ShortcutSearchScope = .running
    @Published private(set) var report = ShortcutReport()
    @Published private(set) var completed: Date?
    @Published private(set) var progress = ""
    private let running: () -> [ShortcutRunningApp]
    private let trusted: () -> Bool
    private let extraLocations: () -> [String]
    private let now: () -> Date
    private let scanner: Scanner?
    private var cache: [ShortcutSearchScope:Snapshot] = [:]
    private var work: (context: IndexContext, task: Task<Void,Never>)?
    private var generation = UUID()
    private var workspaceObserver: NSKeyValueObservation?
    private var pendingChange: Task<Void,Never>?
    private var visible = false

    init(running: (() -> [ShortcutRunningApp])? = nil, trusted: (() -> Bool)? = nil,
         extraLocations: @escaping () -> [String] = { ShortcutScanLocations.paths },
         now: @escaping () -> Date = Date.init, scan: Scanner? = nil) {
        self.running = running ?? { ShortcutInventory.running() }
        self.trusted = trusted ?? { AXIsProcessTrusted() }
        self.extraLocations = extraLocations
        self.now = now
        self.scanner = scan
    }

    func enter() {
        guard !visible else { return }
        visible = true
        if scanner == nil {
            workspaceObserver = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _,_ in
                Task { @MainActor [weak self] in self?.scheduleChange() }
            }
        }
        select(.running)
    }

    private func scheduleChange() {
        guard visible else { return }
        pendingChange?.cancel()
        pendingChange = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds:350_000_000)
            guard !Task.isCancelled else { return }
            self?.syncRunning()
        }
    }

    func leave() {
        visible = false
        workspaceObserver = nil
        pendingChange?.cancel()
        pendingChange = nil
        cancelScan()
        scope = .running
        report = ShortcutReport()
        completed = nil
    }

    private func cancelScan() {
        generation = UUID()
        work?.task.cancel()
        work = nil
        progress = ""
    }

    func select(_ requested: ShortcutSearchScope) {
        cancelScan()
        scope = requested
        report = ShortcutReport()
        completed = nil
        guard visible else { return }
        let context = indexContext()
        if let snapshot = cache[scope], snapshot.context == context {
            reconcile(snapshot, with:running())
        } else {
            refresh(context: context, deep: cache[scope]?.report.deep ?? false)
        }
    }

    func refresh(deep: Bool = false) {
        guard visible else { return }
        refresh(context: indexContext(), deep: deep)
    }

    private func indexContext() -> IndexContext {
        IndexContext(trusted: trusted(), keyMap: ShortcutKeyMap(), extraLocations: scope == .all ? Set(extraLocations()) : [])
    }

    private func refresh(context: IndexContext, deep: Bool) {
        cancelScan()
        if cache[scope]?.context != context {
            cache[scope] = nil
            report = ShortcutReport()
            completed = nil
        }
        let apps = running()
        launch(scanScope: scope, apps: apps, allProcesses: apps, context: context, deep: deep, base: nil)
    }

    func syncRunning() {
        guard visible else { return }
        let context = indexContext()
        if let snapshot = cache[scope], snapshot.context == context {
            reconcile(snapshot, with: running())
        } else if work?.context != context {
            refresh(context: context, deep: cache[scope]?.report.deep ?? false)
        }
    }

    private func reconcile(_ snapshot: Snapshot, with apps: [ShortcutRunningApp]) {
        let current = Dictionary(grouping:apps,by:\.id).mapValues(Set.init)
        let changed = Set(current.keys).union(snapshot.processes.keys).filter { current[$0] != snapshot.processes[$0] }
        guard !changed.isEmpty else {
            if completed == nil { publish(snapshot) }
            return
        }

        var next = snapshot
        let changedIDs = Set(changed)
        next.report.prune(changedIDs, retainingInstalled:scope == .all)
        next.report.runningIDs = Set(current.keys).intersection(next.report.appNames.keys)
        publish(next) // an exited app immediately disappears even while a newer scan is pending.
        guard work == nil else { return }
        let newcomers = apps.filter { changedIDs.contains($0.id) }
        if newcomers.isEmpty {
            next.processes = current
            cache[scope] = next
            return
        }
        // Both scopes update only the affected running bundles. Their new PIDs invalidate live menus.
        launch(scanScope: .running, apps: newcomers, allProcesses: apps, context: snapshot.context,
               deep: snapshot.report.deep, base: next)
    }

    private func launch(scanScope: ShortcutSearchScope, apps: [ShortcutRunningApp],
                        allProcesses: [ShortcutRunningApp], context: IndexContext, deep: Bool, base: Snapshot?) {
        generation = UUID()
        let token = generation, chosenScope = scope
        let scanner = self.scanner
        progress = base == nil ? "正在读取系统和应用快捷键" : "正在更新 \(Set(apps.map(\.id)).count) 个运行中应用"
        let task = Task.detached(priority:.utility) { [weak self] in
            let result: ShortcutReport
            if let scanner {
                result = scanner(scanScope, apps, context.trusted, deep)
            } else {
                result = ShortcutInventory.scan(map: context.keyMap, running: apps, trusted: context.trusted,
                                                scope: scanScope, deep: deep) { message in
                    guard base == nil else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == token, self.work != nil else { return }
                        self.progress = message
                    }
                }
            }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.visible, self.scope == chosenScope, self.generation == token else { return }
                let current = self.indexContext()
                guard context == current else {
                    self.refresh(context: current, deep: deep)
                    return
                }
                self.work = nil
                self.progress = ""
                let processes = Dictionary(grouping:allProcesses,by:\.id).mapValues(Set.init)
                var fresh = base ?? Snapshot(report: result, processes: processes, scanned: self.now(), context: context)
                if base != nil { fresh.report.replaceApplications(from:result, retainingLocations:chosenScope == .all) }
                fresh.processes = processes
                fresh.report.trusted = context.trusted
                fresh.report.deep = deep
                fresh.report.runningIDs = Set(processes.keys).intersection(fresh.report.appNames.keys)
                self.cache[chosenScope] = fresh
                self.publish(fresh)
                self.syncRunning() // catch launches/terminations during the worker without rescanning installed apps.
            }
        }
        work = (context, task)
    }

    private func publish(_ snapshot: Snapshot) {
        report = snapshot.report
        completed = snapshot.scanned
    }
}

private extension ShortcutReport {
    static func isLive(_ source: String) -> Bool {
        source.contains("运行中菜单") || source.hasPrefix("应用设置窗口实读")
    }

    mutating func prune(_ ids: Set<String>, retainingInstalled: Bool) {
        facts = facts.filter { !ids.contains($0.owner) || (retainingInstalled && !Self.isLive($0.source)) }
        liveApps.subtract(ids)
        incompleteApps.subtract(ids)
        if !retainingInstalled { staticApps.subtract(ids) }
        for id in ids {
            runningIDs.remove(id)
            if retainingInstalled {
                let keep = (sources[id] ?? []).filter { !Self.isLive($0) }
                sources[id] = keep.isEmpty ? nil : keep
                if keep.isEmpty { unavailable[id] = "未取得可读的离线菜单或配置 · 应用未运行" }
            } else {
                appNames[id] = nil; sources[id] = nil; appKinds[id] = nil
                referenceSources[id] = nil; unavailable[id] = nil
            }
        }
    }

    mutating func replaceApplications(from update: Self, retainingLocations: Bool) {
        let ids = Set(update.appNames.keys)
        let oldKinds = appKinds
        prune(ids,retainingInstalled:false)
        facts.formUnion(update.facts.filter { ids.contains($0.owner) })
        appNames.merge(update.appNames) { _,new in new }
        sources.merge(update.sources) { _,new in new }
        unavailable.merge(update.unavailable) { _,new in new }
        referenceSources.merge(update.referenceSources) { _,new in new }
        for id in ids { appKinds[id] = retainingLocations ? oldKinds[id] ?? "运行中发现" : update.appKinds[id] }
        staticApps.formUnion(update.staticApps)
        liveApps.formUnion(update.liveApps)
        incompleteApps.formUnion(update.incompleteApps)
    }
}

extension ShortcutReviewTarget {
    static func command(_ command: XToolsCommand) -> Self {
        switch command.kind {
        case .recognizeRegion: .recognition
        case .repeatCapture: .repeatArea
        case .showFrontAppShortcuts: .frontApp
        case .toggleMenuBar: .menuBar
        case .captureArea, .scrollCapture: .screenshots
        case .toggleRecording: .recording
        case .openShelf: .shelf
        case .quickActions: .actions
        case .restoreWorkspace: .workspace(command.workspaceID)
        }
    }
}

struct ShortcutInspectorView: View {
    private let initialChord: ShortcutChord?
    private let openLocalSettings: ((ShortcutReviewTarget) -> Void)?
    private let openFrontAppShortcuts: (() -> Void)?
    @State private var evidence: ShortcutFact?
    @State private var measurement: HotKeyMeasurement?
    @ObservedObject private var model: ShortcutInspectorModel
    @ObservedObject private var gestureStore = GestureBindingStore.shared
    @AppStorage("capture.shortcut") private var captureBinding: Data?
    @AppStorage("recording.shortcut") private var recordingBinding: Data?
    @AppStorage("toolCommands.hotkeys.v1") private var commandData: Data?
    @AppStorage("actions.shortcut") private var actionsBinding: Data?
    @State private var query: ShortcutQuery
    @State private var showCoverage = false
    @State private var locations = false

    init(initialChord: ShortcutChord? = nil, model: ShortcutInspectorModel? = nil,
         openLocalSettings: ((ShortcutReviewTarget) -> Void)? = nil,
         openFrontAppShortcuts: (() -> Void)? = nil) {
        self.openLocalSettings = openLocalSettings
        self.openFrontAppShortcuts = openFrontAppShortcuts
        self.initialChord = initialChord
        _model = ObservedObject(wrappedValue:model ?? .shared)
        _query = State(initialValue:ShortcutQuery(seed:initialChord))
    }

    private var matches: [ShortcutFact] {
        guard let chord = query.lookup else { return [] }
        let filter = query.filter
        var original = model.report.facts.filter { $0.chord == chord }
        let all = model.scope == .all
        let running = model.report.runningIDs
        let ownID = Bundle.main.bundleIdentifier ?? "local.xtools.app"
        if (all || running.contains(ownID) || running.contains("local.xtools.app")), let data = captureBinding, let capture = try? JSONDecoder().decode(ShortcutChord.self, from:data), capture == chord {
            original.insert(ShortcutFact(chord:chord,scope:.globalPreference,owner:ownID,name:"XTools",
                action:"启动截图", source:"截图快捷键配置", localTarget: .screenshots))
        }
        if (all || running.contains(ownID) || running.contains("local.xtools.app")), let data = recordingBinding, let rec = try? JSONDecoder().decode(ShortcutChord.self, from:data), rec == chord {
            original.insert(ShortcutFact(chord:chord,scope:.globalPreference,owner:ownID,name:"XTools",
                action:"启动/停止录制视频", source:"录屏快捷键配置", localTarget: .recording))
        }
        if let actionsBinding, let bound = try? JSONDecoder().decode(ShortcutChord.self, from: actionsBinding), bound == chord {
            original.insert(ShortcutFact(chord: chord, scope: .globalPreference, owner: ownID, name: "XTools",
                action: "打开快捷操作", source: "快捷操作配置", localTarget: .actions))
        }
        struct StoredToolHotKey: Decodable {
            let command: XToolsCommand
            let chord: ShortcutChord
        }
        if (all || running.contains(ownID) || running.contains("local.xtools.app")),
           let hkData = commandData,
           let hkBindings = try? JSONDecoder().decode([StoredToolHotKey].self, from: hkData) {
            for item in hkBindings where item.chord == chord {
                original.insert(ShortcutFact(chord: chord, scope: .globalPreference, owner: ownID, name: "XTools",
                    action: item.command.label, source: "XTools 动作热键配置", localTarget: .command(item.command)))
            }
        }
        for rule in gestureStore.bindings where rule.enabled && (all || running.contains(ownID) || running.contains("local.xtools.app")) {
            if !all {
                guard running.contains(where: { id in
                    id != "local.xtools.app" && gestureStore.rule(for: rule.trigger, bundle: id)?.id == rule.id
                        && rule.action.shortcut(for: id) == chord
                }) else { continue }
                switch rule.scope {
                case .application(let id,_) where !running.contains(id): continue
                case .browsers where running.isDisjoint(with:GestureScope.browserIDs): continue
                default: break
                }
            }
            let targets: String
            switch rule.action {
            case .ignore, .toolCommand: continue
            case .chord(let bound):
                guard bound == chord else { continue }
                targets = rule.scope.label
            case .previousTab, .nextTab:
                let ids = GestureScope.browserIDs.filter { (all || running.contains($0)) && rule.scope.priority(for:$0) != nil && rule.action.shortcut(for:$0) == chord }
                guard !ids.isEmpty else { continue }
                targets = rule.scope == .browsers ? (ids.allSatisfy { $0.hasPrefix("com.apple.Safari") } ? "Safari" : "支持的非 Safari 浏览器") : rule.scope.label
            }
            original.insert(ShortcutFact(chord:chord,scope:.gestureOutput,owner:"local.xtools.app",name:"XTools",
                action:rule.trigger.label,source:"手势触发后发送此组合键",path:targets,localTarget:.gesture(rule.id)))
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
                Picker("应用范围",selection:Binding(get:{ model.scope },set:{ value in
                    locations = false
                    showCoverage = false
                    model.select(value)
                })) {
                    ForEach(ShortcutSearchScope.allCases,id:\.self) { scope in Text(scope.rawValue).tag(scope) }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
                Text(model.scope == .running ? "已启动的应用与独立后台工具" : "包含未启动的应用")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let openFrontAppShortcuts {
                    Button(action: openFrontAppShortcuts) {
                        Label("当前应用速查", systemImage: "command.square")
                    }
                    .controlSize(.small)
                }
            }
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
                HotKeyAvailabilityView(chord: chord, measurement: $measurement).id(chord)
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
                                        Button("核对") { evidence = row }
                                            .controlSize(.small)
                                            .accessibilityLabel("核对" + row.name + "的" + row.action)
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
                    Text("\(model.scope.rawValue) · 已读取 \(coverage) / \(model.report.appNames.count) 个应用的菜单或配置")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if model.scope == .all {
                        Button("扫描位置…") { locations = true }.controlSize(.small)
                            .popover(isPresented:$locations) { ShortcutLocationsView { model.refresh() } }
                    }
                    Button("查看扫描范围") { showCoverage = true }.controlSize(.small)

                }
            } else { Spacer() }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .xtoolsOnChange(of: query.lookup) { _,_ in measurement = nil }
        .onAppear { model.enter() }
        .onDisappear { model.leave() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in model.syncRunning() }
        .xtoolsOnChange(of: initialChord) { _, value in if let value { query.recordingChanged(false); query.select(value) } }
        .sheet(isPresented: Binding(get: { evidence != nil }, set: { if !$0 { evidence = nil } })) {
            if let evidence {
                ShortcutEvidenceView(fact: evidence, scope: model.scope, scanned: model.completed,
                    openLocalSettings: openLocalSettings, refresh: { model.refresh() }, measurement: $measurement)
            }
        }
        .sheet(isPresented:$showCoverage) { ShortcutCoverageView(scope:model.scope,report:model.report,completed:model.completed,onDeepScan:{ model.refresh(deep:true) }) }
    }

    @ViewBuilder private func overlap(_ rows: [ShortcutFact]) -> some View {
        let state = ShortcutOverlap(rows)
        switch state {
        case .global, .potentialConflict:
            let text = state == .potentialConflict
                ? "发现全局绑定与其他记录重叠。实际响应取决于注册状态、前台应用和焦点。"
                : "此组合有全局绑定记录，可能在应用菜单之前响应。"
            Label(text,systemImage:"arrow.triangle.branch").foregroundStyle(.secondary).font(.callout)
        case .contextual:
            Label("同一应用有多个候选动作，取决于窗口、选区和当前菜单状态。",systemImage:"macwindow")
                .foregroundStyle(.secondary).font(.callout)
        case .sharedByForegroundApps:
            Label("多个应用复用此组合，由当前前台应用响应。",systemImage:"macwindow.on.rectangle")
                .foregroundStyle(.secondary).font(.callout)
        case .none: EmptyView()
        }
    }
}

private struct ShortcutCoverageView: View {
    let scope: ShortcutSearchScope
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
                Text("扫描范围 · " + scope.rawValue).font(.title2.bold())
                Spacer()
                if report.trusted {
                    Button("深度读取运行中菜单") { dismiss(); onDeepScan() }
                        .help("按需延长每个应用的读取时间，离开查询页时取消")
                }
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Text("已扫描 \(report.appNames.count) 个应用，读取 \(report.staticCount) 个应用的内置菜单、\(report.liveCount) 个应用的运行中菜单。")
            if let completed {
                Text("上次完整读取 \(completed.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if scope == .all {
                let userApps = report.appKinds.values.filter { $0 == "应用目录" }.count
                Text("其中 \(userApps) 项位于应用目录，\(report.appKinds.values.filter { $0 == "系统组件" }.count) 项为系统组件。按标识合并了 \(report.duplicateCopies) 个副本，跳过 \(report.excludedBundles) 个非应用或后台包。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("范围取自在运行的独立应用包，包括菜单栏工具和能定位到应用包的后台进程。系统快捷键及 AppKit 文本绑定单独列出。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(report.trusted ? "已启用辅助功能读取。" : "允许 XTools 使用辅助功能后，可进一步读取运行中应用的菜单。")
                .foregroundStyle(.secondary)
            Text("优先显示系统或应用自带的中文，未提供翻译时保留菜单原名。应用可以按焦点自行解释按键，第三方全局注册也可能不公开。查询覆盖 ⌃、⌥、⇧、⌘ 组合；Fn 层和硬件媒体键未枚举。未匹配不能证明组合空闲。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if report.bound {
                Text("部分运行中菜单超时或过大，仅列出已读取的部分。").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                TextField("查找应用",text:$filter).textFieldStyle(.roundedBorder)
                Picker(scope == .all ? "位置" : "类型",selection:$location) {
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
