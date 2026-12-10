import AppKit
import SwiftUI

private func require(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    guard condition() else {
        FileHandle.standardError.write(Data("Scope regression, line \(line): \(message)\n".utf8))
        exit(1)
    }
}

private func service(_ title: String, bundle: String? = nil) -> [String: Any] {
    var item: [String:Any] = ["NSMenuItem":["default":title], "NSMessage":title, "NSKeyEquivalent":"k"]
    item["NSBundleIdentifier"] = bundle
    return item
}

private func bundle(_ name: String, id: String, root: URL) throws -> ShortcutInstalledApp {
    let url = root.appendingPathComponent(name + ".app")
    let info: [String: Any] = [
        "CFBundleIdentifier":id, "CFBundleName":name, "CFBundlePackageType":"APPL", "CFBundleExecutable":"ScopeFixture",
        "NSServices":[service(name + " bundle service")]
    ]
    let contents = url.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at:contents,withIntermediateDirectories:true)
    let bytes = try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0)
    try bytes.write(to:contents.appendingPathComponent("Info.plist"))
    let executable = contents.appendingPathComponent("MacOS/ScopeFixture")
    try FileManager.default.createDirectory(at:executable.deletingLastPathComponent(),withIntermediateDirectories:true)
    try Data("#!/bin/sh\nexit 42\n".utf8).write(to:executable)
    try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:executable.path)
    return ShortcutInstalledApp(id:id,name:name,url:url,info:info)
}

@MainActor private func inventoryAndServiceTests(root: URL, layout: ShortcutKeyMap) throws -> (ShortcutInstalledApp, ShortcutInstalledApp, ShortcutRunningApp) {
    // This installed identity has known vendor defaults. Neither fixture is launched.
    let open = try bundle("Scope Open",id:"com.tencent.xinWeChat",root:root)
    let closed = try bundle("Scope Closed",id:"com.tencent.qq",root:root)
    let running = ShortcutRunningApp(id:open.id,pid:getpid(),url:open.url,name:open.name)
    var installedCalls = 0
    func discover() -> [URL] { installedCalls += 1; return [closed.url,open.url] }
    var current = ShortcutReport()
    let currentApps = AppShortcutScan.inventory(running:[running],scope:.running,report:&current,discoverInstalled:discover)
    require(installedCalls == 0,"running scope enumerated installed locations")
    require(currentApps.map(\.id) == [open.id],"running scope included a closed or unrelated app")

    var all = ShortcutReport()
    let allApps = AppShortcutScan.inventory(running:[running],scope:.all,report:&all,discoverInstalled:discover)
    require(installedCalls == 1,"all scope did not consult installed locations exactly once")
    require(Set(allApps.map(\.id)) == [open.id,closed.id] && allApps.count == 2,"all scope failed to include or deduplicate installed apps")

    let registry = [service("Running service",bundle:open.id),service("Closed service",bundle:closed.id),
                    service("Unknown provider service")]
    ServicesShortcutScan.scan(apps:currentApps,layout:layout,report:&current,
                              registeredProvidersOnly:true,registered:registry,preferences:[:])
    let runningServices = current.facts.filter { $0.scope == .services }
    require(runningServices.contains { $0.action == "Running service" },"registered service of a running provider missing")
    require(runningServices.allSatisfy { $0.owner == open.id },"closed or unknown service provider leaked into running scope")

    ServicesShortcutScan.scan(apps:allApps,layout:layout,report:&all,
                              registeredProvidersOnly:false,registered:registry,preferences:[:])
    require(all.facts.contains { $0.owner == closed.id && $0.action == "Closed service" },"all scope lost a registered closed provider")
    require(all.facts.contains { $0.owner == closed.id && $0.action == closed.name + " bundle service" },"all scope lost bundle-declared services")

    let defaultScan = ShortcutInventory.scan(map:layout,running:[running],trusted:false)
    require(Set(defaultScan.appNames.keys) == [open.id],"default scan is not bounded to the injected live set")
    require(defaultScan.runningIDs == [open.id],"default scan reports incorrect active IDs")
    let references = defaultScan.facts.filter { $0.scope == .vendorDefault }
    require(references.allSatisfy { $0.owner == open.id },"running scope included a reference for a closed application")
    require(references.contains { $0.owner == open.id && !$0.scope.global } ||
            defaultScan.facts.contains { $0.owner == open.id && $0.scope == .globalPreference && $0.action == "截取屏幕" },
            "running WeChat lost its distinct capture reference or verified setting")
    require(defaultScan.referenceSources.keys.allSatisfy { $0 == open.id },"closed reference coverage leaked into running scope")
    for app in allApps { AppShortcutScan.scan(app:app,layout:layout,common:[:],report:&all) }
    require(all.facts.contains { $0.owner == closed.id && ($0.scope == .vendorDefault || $0.scope == .globalPreference) },
            "closed QQ capture reference was not available in all-app scope")
    require(defaultScan.facts.contains { $0.scope == .text || $0.scope == .system },"running scope lost macOS sources")
    require(defaultScan.facts.filter { $0.scope == .services }.allSatisfy { $0.owner == open.id },"PBS providers leaked through the complete scan")
    let empty = AppShortcutScan.inventory(running:[],scope:.running,report:&current,discoverInstalled:discover)
    require(empty.isEmpty && installedCalls == 1,"empty running scope fell back to installed apps")
    let liveSnapshot = ShortcutInventory.running()
    var actual = ShortcutReport()
    let realApps = AppShortcutScan.inventory(running:liveSnapshot,scope:.running,report:&actual) {
        require(false,"real running snapshot traversed installation directories"); return []
    }
    require(Set(realApps.map(\.id)).isSubset(of:Set(liveSnapshot.map(\.id))),"real inventory contains a closed ID")
    print("Running scope: zero installation enumeration, closed providers/references excluded, live references separate. All scope includes closed QQ and its service. Real NSWorkspace snapshot: \(realApps.count) bundles.")
    return (open,closed,running)
}

private final class ScanGate: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value:0)
    private var allStarts = 0
    private var runningScans: [Set<pid_t>] = []
    private var returnedFirst = false
    let open: ShortcutInstalledApp
    let closed: ShortcutInstalledApp

    init(_ open: ShortcutInstalledApp, _ closed: ShortcutInstalledApp) { self.open = open; self.closed = closed }

    var firstAllStarted: Bool { lock.withLock { allStarts > 0 } }
    var allReadCount: Int { lock.withLock { allStarts } }
    var staleResultReturned: Bool { lock.withLock { returnedFirst } }
    var runningBatches: [Set<pid_t>] { lock.withLock { runningScans } }
    func releaseFirstAll() { release.signal() }

    func scan(_ scope: ShortcutSearchScope, _ running: [ShortcutRunningApp], _ trusted: Bool, _ deep: Bool) -> ShortcutReport {
        if scope == .running { lock.withLock { runningScans.append(Set(running.map(\.pid))) } }
        var result = ShortcutReport()
        result.trusted = trusted; result.deep = deep
        result.runningIDs = Set(running.map(\.id))
        for app in running {
            result.appNames[app.id] = app.name
            result.facts.insert(ShortcutFact(chord:.init(keyCode:1,modifiers:.command),scope:.services,owner:app.id,
                name:app.name, action:"Service PID \(app.pid)", source:"服务索引"))
        }
        if scope == .all {
            let sequence = lock.withLock { allStarts += 1; return allStarts }
            if sequence == 1 {
                require(release.wait(timeout:.now()+10) == .success,"first all-scope test scan never released")
                result.appNames[closed.id] = "stale-all"
                lock.withLock { returnedFirst = true }
            } else { result.appNames[closed.id] = "fresh-all" }
        }
        return result
    }
}

@MainActor private func cacheReentryTests(open: ShortcutInstalledApp, closed: ShortcutInstalledApp, live: ShortcutRunningApp) async {
    let gate = ScanGate(open, closed)
    let firstRead = Date(timeIntervalSinceReferenceDate: 1000)
    var now = firstRead
    var running = [live]
    var access = false
    var locations = ["/initial-app-folder"]
    let model = ShortcutInspectorModel(running: { running }, trusted: { access },
        extraLocations: { locations }, now: { now },
        scan: { scope, apps, trusted, deep in gate.scan(scope, apps, trusted, deep) })
    model.enter()
    await eventually("initial cache was not populated") { model.completed == firstRead }

    model.leave()
    now = firstRead.addingTimeInterval(3600)
    model.enter()
    require(model.completed == firstRead && model.report.appNames[live.id] == live.name && model.progress.isEmpty,
            "reopening after the old cache window did not display the completed index immediately")
    require(gate.runningBatches == [[live.pid]], "reopening an unchanged scope started another scan")

    let newcomer = ShortcutRunningApp(id: closed.id, pid: live.pid + 1, url: closed.url, name: closed.name)
    model.leave()
    running.append(newcomer)
    model.enter()
    require(model.report.appNames[live.id] == live.name, "a newly launched app hid the previous results")
    await eventually("the new process was not indexed") { model.report.appNames[newcomer.id] == newcomer.name }
    require(gate.runningBatches == [[live.pid], [newcomer.pid]], "reopening after an app launch read the whole index")

    model.refresh()
    await eventually("manual refresh did not rebuild the index") { model.completed == now }
    require(gate.runningBatches.last == [live.pid, newcomer.pid], "manual refresh skipped a running application")

    model.leave()
    access = true
    model.enter()
    require(model.completed == nil, "a snapshot built under different permissions was reused")
    await eventually("permissions change did not rebuild the index") { model.completed == now && model.report.trusted }
    require(gate.runningBatches.count == 4, "permissions change did not trigger exactly one full read")

    gate.releaseFirstAll()
    model.select(.all)
    await eventually("all-app cache was not populated") { model.completed == now && gate.allReadCount == 1 }
    let allRead = now
    now = now.addingTimeInterval(3600)
    model.select(.running)
    model.select(.all)
    require(model.completed == allRead && model.progress.isEmpty && gate.allReadCount == 1,
            "returning to all apps caused another full read")

    locations = ["/new-app-folder"]
    model.select(.running)
    require(model.completed == allRead && gate.runningBatches.count == 4,
            "additional installation locations invalidated the running cache")
    model.select(.all)
    require(model.completed == nil, "the all-app index was reused after its scan locations changed")
    await eventually("changed locations did not rebuild the all-app index") { model.completed == now && gate.allReadCount == 2 }
    model.leave()
    print("Reentry reused both indexes past the old timeout and rebuilt only the affected context")
}

@MainActor private func eventually(_ label: String, _ condition: () -> Bool) async {
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    while !condition() && ProcessInfo.processInfo.systemUptime < deadline { try? await Task.sleep(nanoseconds:10_000_000) }
    require(condition(),label)
}

@MainActor private func recorder(in view: NSView) -> ChordRecorderButton? {
    if let button = view as? ChordRecorderButton { return button }
    return view.subviews.lazy.compactMap { recorder(in:$0) }.first
}

@MainActor private func modelAndViewTests(open: ShortcutInstalledApp, closed: ShortcutInstalledApp, live: ShortcutRunningApp) async {
    let gate = ScanGate(open, closed)
    var liveList = [live]
    let model = ShortcutInspectorModel(running:{ liveList }, trusted:{ false },
        scan:{ scope, apps, trusted, deep in gate.scan(scope, apps, trusted, deep) })
    require(model.scope == .running,"new inspector must open on running apps")
    let initial = ShortcutChord(keyCode:1,modifiers:[.command,.control])
    let userChord = ShortcutChord(keyCode:0,modifiers:[.command,.control])
    let rect = NSRect(x:0,y:0,width:800,height:560)
    let window = NSWindow(contentRect:rect,styleMask:.borderless,backing:.buffered,defer:false)
    let host = NSHostingView(rootView:ShortcutInspectorView(initialChord:initial,model:model))
    window.contentView = host
    host.frame = rect
    host.layoutSubtreeIfNeeded()
    model.enter()
    await eventually("initial running report missing") { model.report.appNames[open.id] == open.name }
    guard let button = recorder(in:host) else { require(false,"real shortcut recorder was not rendered"); return }
    require(button.value == initial,"seeded chord missing from UI")
    button.onRecord?(userChord) // Real SwiftUI binding, no OS key event or global hotkey.
    await eventually("accepted chord did not update rendered recorder") { host.layoutSubtreeIfNeeded(); return recorder(in:host)?.value == userChord }
    model.select(.all)
    await eventually("delayed all-app scan was not started") { gate.firstAllStarted }
    model.select(.running)
    await eventually("return to running failed") { model.completed != nil && model.report.appNames[open.id] == open.name }
    gate.releaseFirstAll()
    await eventually("cancelled scanner failed to deliver its stale result") { gate.staleResultReturned }
    try? await Task.sleep(nanoseconds:100_000_000)
    require(model.scope == .running && model.report.appNames[closed.id] == nil,"late all-app completion replaced the running cache")
    require(recorder(in:host)?.value == userChord,"racing scope changes erased the user's query")
    model.select(.all)
    await eventually("fresh all report missing or stale cancelled cache reused") { model.completed != nil && model.report.appNames[closed.id] == "fresh-all" }
    host.layoutSubtreeIfNeeded()
    require(recorder(in:host)?.value == userChord,"switch to all replaced the user's chord")
    model.select(.running)
    await eventually("second return kept closed results") { model.completed != nil && model.report.appNames[closed.id] == nil }
    host.layoutSubtreeIfNeeded()
    require(recorder(in:host)?.value == userChord,"round trip replaced the user's chord")
    let replacement = ShortcutRunningApp(id:closed.id,pid:live.pid+1,url:closed.url,name:closed.name)
    liveList = [replacement]
    model.syncRunning()
    require(model.report.appNames[open.id] == nil && !model.report.facts.contains { $0.owner == open.id },
            "terminated provider or its service remained visible")
    await eventually("newly launched provider failed to appear in the running scope") {
        model.report.appNames[closed.id] == closed.name && model.report.facts.contains { $0.action == "Service PID \(replacement.pid)" }
    }
    liveList = [ShortcutRunningApp(id:closed.id,pid:replacement.pid+1,url:closed.url,name:closed.name)]
    model.syncRunning()
    await eventually("restarted application retained obsolete PID-bound data") {
        model.report.facts.contains { $0.action == "Service PID \(replacement.pid+1)" } &&
        !model.report.facts.contains { $0.action == "Service PID \(replacement.pid)" }
    }
    model.leave()
    window.contentView = nil
    print("Offscreen native query: user chord persisted across running → all → running; delayed cancelled all report never repopulated UI or cache.")
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    Task { @MainActor in
        do {
            let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
            let (open,closed,live) = try inventoryAndServiceTests(root:root,layout:ShortcutKeyMap())
            await modelAndViewTests(open:open,closed:closed,live:live)
            await cacheReentryTests(open:open,closed:closed,live:live)
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Scope fixture failed: \(error)\n".utf8))
            exit(1)
        }
    }
}
RunLoop.main.run()
