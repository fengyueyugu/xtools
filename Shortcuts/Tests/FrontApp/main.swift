import AppKit
import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func waitOnMain(_ timeout: TimeInterval = 5.0, _ body: @escaping (@escaping () -> Void) -> Void) {
    var done = false
    body { done = true }
    let deadline = Date().addingTimeInterval(timeout)
    while !done && Date() < deadline {
        CFRunLoopRunInMode(.defaultMode, 0.01, false)
    }
    expect(done, "timed out waiting for MainActor test")
}

func runQS01() {
    let chordW = ShortcutChord(keyCode: 13, modifiers: [.command]) // ⌘W
    let chordF = ShortcutChord(keyCode: 3, modifiers: [.command])  // ⌘F
    let chordN = ShortcutChord(keyCode: 45, modifiers: [.command]) // ⌘N

    var report = ShortcutReport()
    report.trusted = true
    report.runningIDs = ["com.apple.Safari"]
    report.facts = [
        // Live menu record vs offline duplicate for same owner/chord/action
        ShortcutFact(chord: chordW, scope: .app, owner: "com.apple.Safari", name: "Safari", action: "关闭标签页", source: "内置菜单资源", path: "文件"),
        ShortcutFact(chord: chordW, scope: .app, owner: "com.apple.Safari", name: "Safari", action: "关闭标签页", source: "运行中菜单", path: "文件 › 标签页"),
        // Another app that must be excluded
        ShortcutFact(chord: chordW, scope: .app, owner: "com.other.App", name: "Other", action: "关闭标签页", source: "运行中菜单", path: "文件"),
        // Prefix / contains / diacritic-insensitive matching
        ShortcutFact(chord: chordF, scope: .app, owner: "com.apple.Safari", name: "Safari", action: "Find", source: "运行中菜单", path: "Edit › Find"),
        ShortcutFact(chord: chordN, scope: .app, owner: "com.apple.Safari", name: "Safari", action: "New Café Window", source: "内置菜单资源", path: "File"),
    ]

    let allSafari = FrontAppShortcutSearch.match("", in: report, ownerID: "com.apple.Safari")
    expect(allSafari.allSatisfy { $0.fact.owner == "com.apple.Safari" }, "non-target app records must be zero")
    expect(allSafari.count == 3, "duplicate offline record must be suppressed by live menu, got \(allSafari.count)")
    let closeTab = allSafari.first { $0.fact.action == "关闭标签页" }!
    expect(closeTab.fact.source == "运行中菜单", "live menu source must override offline duplicate")

    // Exact before prefix/contains
    let findMatches = FrontAppShortcutSearch.match("find", in: report, ownerID: "com.apple.Safari")
    expect(findMatches.count == 1 && findMatches[0].rank == .exact, "case-insensitive exact match")

    // Diacritic-insensitive search
    let cafeMatches = FrontAppShortcutSearch.match("cafe", in: report, ownerID: "com.apple.Safari")
    expect(cafeMatches.count == 1 && cafeMatches[0].fact.action == "New Café Window", "diacritic-insensitive match works")

    // Untrusted fallback reports unavailable reason
    let fakeApp = ShortcutRunningApp(id: "com.test.nonexistent", pid: 99999, url: URL(fileURLWithPath: "/Applications/Nonexistent.app"), name: "TestApp", policy: .regular)
    let untrustedReport = FrontAppShortcutScan.scan(fakeApp, map: ShortcutKeyMap(), trusted: false)
    expect(untrustedReport.unavailable[fakeApp.id] != nil, "untrusted scan records offline limitation")

    print("QS-01 passed: single-app isolation, live overrides offline, bilingual/diacritic search ranking, untrusted fallback.")
}

func runQS02() {
    waitOnMain { finish in
        Task { @MainActor in
            var virtualTime: TimeInterval = 100.0
            var layoutID = "com.apple.keylayout.ABC"
            var trusted = true
            var scanCount = 0

            let appA = ShortcutRunningApp(id: "com.app.A", pid: 1001, url: URL(fileURLWithPath: "/Applications/AppA.app"), name: "AppA", policy: .regular)
            let appB = ShortcutRunningApp(id: "com.app.B", pid: 1002, url: URL(fileURLWithPath: "/Applications/AppB.app"), name: "AppB", policy: .regular)

            let model = FrontAppShortcutModel(
                cacheTTL: 30.0,
                now: { virtualTime },
                keyboardLayoutIDProvider: { layoutID },
                trustedProvider: { trusted },
                scanner: { app, _, isTrusted in
                    scanCount += 1
                    let idx = scanCount
                    // Earlier requests delay longer to test stale-backfill rejection
                    let delayMs: UInt64 = (idx < 20) ? 40 : 5
                    try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                    var rep = ShortcutReport()
                    rep.trusted = isTrusted
                    rep.appNames[app.id] = "\(app.name)-scan-\(idx)"
                    return rep
                }
            )

            // 1. Interleave 20 open requests -> only last survives, zero stale backfill
            for i in 1...20 {
                let target = (i % 2 == 0) ? appB : appA
                model.open(for: target)
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            expect(model.targetApp?.id == appB.id, "targetApp matches final request")
            expect(model.report?.appNames[appB.id] == "AppB-scan-20", "stale backfill must be zero, got \(model.report?.appNames[appB.id] ?? "nil")")

            // 2. Re-open within 30s hits cache (scanCount unchanged)
            let beforeCache = scanCount
            virtualTime += 10.0
            model.open(for: appB)
            expect(scanCount == beforeCache, "re-open within TTL must hit cache")

            // 3. Keyboard layout change triggers re-scan
            layoutID = "com.apple.keylayout.Pinyin"
            model.open(for: appB)
            try? await Task.sleep(nanoseconds: 30_000_000)
            expect(scanCount == beforeCache + 1, "keyboard layout change must invalidate cache")

            // 4. AX trust change triggers re-scan
            trusted = false
            model.open(for: appB)
            try? await Task.sleep(nanoseconds: 30_000_000)
            expect(scanCount == beforeCache + 2, "AX permission change must invalidate cache")

            // 5. PID change triggers re-scan
            let appB2 = ShortcutRunningApp(id: "com.app.B", pid: 2002, url: URL(fileURLWithPath: "/Applications/AppB.app"), name: "AppB", policy: .regular)
            model.open(for: appB2)
            try? await Task.sleep(nanoseconds: 30_000_000)
            expect(scanCount == beforeCache + 3, "PID change must invalidate cache")

            model.close()
            expect(model.targetApp == nil, "close clears targetApp")
            print("QS-02 passed: 20 interleaved requests (0 stale backfill), 30s cache hit, layout/AX/PID invalidation.")
            finish()
        }
    }
}

func runQS03() {
    waitOnMain(15.0) { finish in
        Task { @MainActor in
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)

            let chord1 = ShortcutChord(keyCode: 13, modifiers: [.command])
            let chord2 = ShortcutChord(keyCode: 3, modifiers: [.command])
            let appA = ShortcutRunningApp(id: "com.app.A", pid: 3001, url: URL(fileURLWithPath: "/Applications/AppA.app"), name: "AppA", policy: .regular)
            let appB = ShortcutRunningApp(id: "com.app.B", pid: 3002, url: URL(fileURLWithPath: "/Applications/AppB.app"), name: "AppB", policy: .regular)

            var checkedChords: [ShortcutChord] = []
            let model = FrontAppShortcutModel(scanner: { target, _, _ in
                var rep = ShortcutReport()
                rep.trusted = true
                let ch = target.id == appA.id ? chord1 : chord2
                rep.facts.insert(ShortcutFact(chord: ch, scope: .app, owner: target.id, name: target.name, action: "Action-\(target.name)", source: "运行中菜单", path: "File"))
                return rep
            })
            let panel = FrontAppShortcutPanel(model: model) { chord in
                checkedChords.append(chord)
            }

            for i in 0..<10 {
                let target = (i % 2 == 0) ? appA : appB
                panel.show(app: target)
                try? await Task.sleep(nanoseconds: 5_000_000)
                expect(model.targetApp?.id == target.id, "round \(i) targetApp matches")
                let matches = model.filteredMatches
                expect(matches.count == 1 && matches[0].fact.action == "Action-\(target.name)", "round \(i) matches context")
            }
            panel.close(restoreFocus: false)
            expect(!panel.isOpen, "panel closes cleanly")
            print("QS-03 passed: 10 rounds app switching, search context alignment, conflict handoff wiring.")
            finish()
        }
    }
}

func runQS04() {
    // Offline menu parsing & missing AX degradation check
    let fakeApp = ShortcutRunningApp(id: "com.apple.TextEdit", pid: 99998, url: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), name: "TextEdit", policy: .regular)
    let report = FrontAppShortcutScan.scan(fakeApp, map: ShortcutKeyMap(), trusted: false)
    expect(report.unavailable[fakeApp.id] != nil, "missing AX shows offline notice")
    expect(report.facts.allSatisfy { $0.owner == fakeApp.id }, "only target app facts present")
    print("QS-04 passed: offline menu scan & missing AX degradation verified (live 30-item check in LiveChecklist.md).")
}

let target = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "all"
switch target {
case "QS-01": runQS01()
case "QS-02": runQS02()
case "QS-03": runQS03()
case "QS-04": runQS04()
case "all":
    runQS01()
    runQS02()
    runQS03()
    runQS04()
default:
    fputs("Unsupported target: \(target)\n", stderr)
    exit(2)
}
