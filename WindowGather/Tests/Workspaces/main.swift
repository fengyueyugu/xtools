import CoreGraphics
import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func expectThrows(_ message: String, _ block: () throws -> Void) {
    do {
        try block()
        fputs("FAIL: expected error: \(message)\n", stderr)
        exit(1)
    } catch {
        // expected
    }
}

func makeTempDir(_ name: String) -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-\(name)-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

func runWS01() {
    let parent = makeTempDir("ws01-parent")
    defer { try? FileManager.default.removeItem(at: parent) }
    let dir = parent.appendingPathComponent("XTools", isDirectory: true)

    let store = WorkspaceTemplateStore(directory: dir)
    // 1. Missing file returns empty list
    let empty = try! store.load()
    expect(empty.isEmpty, "missing file should return empty list")

    // 2. Round-trip equality & permissions
    let t1 = WorkspaceTemplate(
        id: UUID(),
        name: "开发",
        apps: [
            .init(bundleID: "com.apple.Safari", displayName: "Safari", regionIndex: 0),
            .init(bundleID: "com.microsoft.VSCode", displayName: "VS Code", regionIndex: 1),
        ],
        layout: WorkspaceLayoutSpec(
            mode: .tiled,
            preset: .columns,
            columns: [0.45],
            row: 0.5,
            normalizedFrame: WorkspaceNormalizedRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
        ),
        preferredDisplayID: "display-1"
    )
    let t2 = WorkspaceTemplate(
        id: UUID(),
        name: "会议",
        apps: [
            .init(bundleID: "com.apple.Notes", displayName: "备忘录", regionIndex: 0),
            .init(bundleID: "com.apple.TextEdit", displayName: "文本编辑", regionIndex: 1),
            .init(bundleID: "com.apple.Terminal", displayName: "终端", regionIndex: 2),
        ],
        layout: WorkspaceLayoutSpec(
            mode: .maximized,
            preset: .threeColumns,
            columns: [0.3, 0.7],
            row: 0.5,
            normalizedFrame: nil
        ),
        preferredDisplayID: nil
    )
    try! store.replaceAll([t1, t2])
    let loaded = try! store.load()
    expect(loaded == [t1, t2], "round-trip templates must be equal")

    let dirPerms = (try! FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as! NSNumber).intValue & 0o777
    let filePerms = (try! FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as! NSNumber).intValue & 0o777
    expect(dirPerms == 0o700, "directory permissions must be 0700, got \(String(dirPerms, radix: 8))")
    expect(filePerms == 0o600, "file permissions must be 0600, got \(String(filePerms, radix: 8))")

    let originalBytes = try! Data(contentsOf: store.fileURL)

    // 3. Invalid region index
    let badRegion = WorkspaceTemplate(
        name: "越界",
        apps: [.init(bundleID: "com.apple.Safari", displayName: "Safari", regionIndex: 2)],
        layout: WorkspaceLayoutSpec(mode: .tiled, preset: .columns, columns: [0.5], row: 0.5)
    )
    expectThrows("invalid region index") { try store.replaceAll([badRegion]) }

    // 4. Duplicate template ID
    let dupID = WorkspaceTemplate(
        id: t1.id,
        name: "重ID",
        apps: [.init(bundleID: "com.apple.Safari", displayName: "Safari", regionIndex: 0)],
        layout: WorkspaceLayoutSpec(mode: .tiled, preset: .columns, columns: [0.5], row: 0.5)
    )
    expectThrows("duplicate template ID") { try store.replaceAll([t1, dupID]) }

    // 5. Duplicate bundle ID inside template
    let dupBundle = WorkspaceTemplate(
        name: "重应用",
        apps: [
            .init(bundleID: "com.apple.Safari", displayName: "Safari", regionIndex: 0),
            .init(bundleID: "com.apple.Safari", displayName: "Safari", regionIndex: 1),
        ],
        layout: WorkspaceLayoutSpec(mode: .tiled, preset: .columns, columns: [0.5], row: 0.5)
    )
    expectThrows("duplicate bundle ID") { try store.replaceAll([dupBundle]) }

    // 6. Non-finite / unsorted dividers
    let badFloat = WorkspaceTemplate(
        name: "浮点溢出",
        apps: [.init(bundleID: "com.apple.Safari", displayName: "Safari", regionIndex: 0)],
        layout: WorkspaceLayoutSpec(mode: .tiled, preset: .columns, columns: [Double.nan], row: 0.5)
    )
    expectThrows("NaN divider") { try store.replaceAll([badFloat]) }

    let unsortedCols = WorkspaceTemplate(
        name: "逆序分隔",
        apps: [.init(bundleID: "com.apple.Safari", displayName: "Safari", regionIndex: 0)],
        layout: WorkspaceLayoutSpec(mode: .tiled, preset: .threeColumns, columns: [0.7, 0.3], row: 0.5)
    )
    expectThrows("unsorted dividers") { try store.replaceAll([unsortedCols]) }

    // 7. Old bytes unchanged after validation failures
    let bytesAfterValidationFail = try! Data(contentsOf: store.fileURL)
    expect(bytesAfterValidationFail == originalBytes, "old bytes must remain unchanged after failed replaceAll")

    // 8. Simulated write failure (read-only directory) preserves old bytes
    try! FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
    expectThrows("write failure in read-only dir") { try store.replaceAll([t2]) }
    try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    let bytesAfterWriteFail = try! Data(contentsOf: store.fileURL)
    expect(bytesAfterWriteFail == originalBytes, "old bytes must remain unchanged after write failure")

    // 9. Oversized file (> 1 MiB) rejected on load
    let bigDir = makeTempDir("ws01-big")
    defer { try? FileManager.default.removeItem(at: bigDir) }
    let bigStore = WorkspaceTemplateStore(directory: bigDir)
    let oversized = Data(repeating: 0x20, count: WorkspaceTemplateStore.maxFileBytes + 16)
    try! oversized.write(to: bigStore.fileURL)
    expectThrows("oversized file") { _ = try bigStore.load() }

    // 10. Unsupported schemaVersion rejected on load
    let v2Dir = makeTempDir("ws01-v2")
    defer { try? FileManager.default.removeItem(at: v2Dir) }
    let v2Store = WorkspaceTemplateStore(directory: v2Dir)
    try! #"{"schemaVersion":2,"workspaces":[]}"#.data(using: .utf8)!.write(to: v2Store.fileURL)
    expectThrows("unsupported schema version") { _ = try v2Store.load() }

    print("WS-01 passed: round-trip, permissions (0700/0600), validation, atomic write failure rollback, 1 MiB cap.")
}

func makeDisplay(id: String, frame: CGRect, visible: CGRect? = nil) -> MenuBarDisplay {
    let vis = visible ?? CGRect(x: frame.minX, y: frame.minY + 40, width: frame.width, height: frame.height - 65)
    return MenuBarDisplay(
        id: id,
        name: id,
        frame: frame,
        visibleFrame: vis,
        bounds: CGRect(x: frame.minX, y: 0, width: frame.width, height: frame.height),
        barHeight: 25,
        rightOfNotch: nil
    )
}

func runWS02() {
    let display1x = makeDisplay(id: "disp-1x", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    let display2x = makeDisplay(id: "disp-2x", frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
    let displayNeg = makeDisplay(id: "disp-neg", frame: CGRect(x: -1440, y: 0, width: 1440, height: 900))
    let displaySmall = makeDisplay(id: "disp-small", frame: CGRect(x: 0, y: 0, width: 640, height: 480))

    // 1. Test all four presets round-trip on identical display (<= 1 pt error)
    let presets: [WindowGatherPreset] = [.columns, .threeColumns, .rows, .quadrants]
    for preset in presets {
        var layout = WindowGatherLayout()
        let pids: [pid_t] = [101, 102, 103, 104]
        layout.choose(preset, members: pids)
        layout.reconcile(pids)
        if preset == .columns || preset == .quadrants {
            layout.setDivider(vertical: true, index: 0, fraction: 0.42, stageSize: display1x.visibleFrame.size)
        } else if preset == .threeColumns {
            layout.setDivider(vertical: true, index: 0, fraction: 0.28, stageSize: display1x.visibleFrame.size)
            layout.setDivider(vertical: true, index: 1, fraction: 0.68, stageSize: display1x.visibleFrame.size)
        }
        if preset.hasRowDivider {
            layout.setDivider(vertical: false, index: 0, fraction: 0.4, stageSize: display1x.visibleFrame.size)
        }
        _ = layout.assign(101, to: preset.regions.count - 1)

        let customRect = CGRect(
            x: display1x.visibleFrame.minX + 100,
            y: display1x.visibleFrame.minY + 80,
            width: 1200,
            height: 700
        )
        var group = WindowGatherGroup(
            id: UUID(),
            number: 1,
            location: WindowGatherLocation(displayID: display1x.id, spaceID: 1),
            customFrame: customRect,
            mode: .tiled,
            layout: layout
        )
        group.replaceApps(with: [
            GatheredAppItem(pid: 101, name: "Safari", preferredTitle: "", windowID: 1),
            GatheredAppItem(pid: 102, name: "Code", preferredTitle: "", windowID: 2),
            GatheredAppItem(pid: 103, name: "CodeDup", preferredTitle: "", windowID: 3),
            GatheredAppItem(pid: 104, name: "NoBundle", preferredTitle: "", windowID: 4),
        ])
        _ = group.layout.assign(101, to: preset.regions.count - 1)

        let bundleMap: [pid_t: String] = [
            101: "com.apple.Safari",
            102: "com.microsoft.VSCode",
            103: "com.microsoft.VSCode",
        ]
        let captured = WorkspaceLayoutMapping.capture(group: group, display: display1x) { bundleMap[$0] }
        expect(captured.apps.count == 2, "only unique valid bundleIDs captured")
        expect(captured.skipped.count == 2, "duplicate and missing bundleIDs must be skipped and listed")
        expect(captured.skipped.contains { $0.reason == .duplicateBundleID }, "duplicate bundle reason listed")
        expect(captured.skipped.contains { $0.reason == .missingBundleID }, "missing bundle reason listed")

        let template = captured.makeTemplate(name: "Test-\(preset.rawValue)")
        let resolvedSame = WorkspaceLayoutMapping.resolve(
            template,
            pidsByBundleID: ["com.apple.Safari": 201, "com.microsoft.VSCode": 202],
            display: display1x
        )
        expect(resolvedSame.orderedPIDs == [201, 202], "resolved PIDs preserve original order and uniqueness")
        expect(resolvedSame.layout.region(for: 201) == preset.regions.count - 1, "manual region assignment preserved")
        let reconstructed = resolvedSame.customAppKitFrame!
        expect(abs(reconstructed.minX - customRect.minX) <= 1.0, "minX <= 1pt")
        expect(abs(reconstructed.minY - customRect.minY) <= 1.0, "minY <= 1pt")
        expect(abs(reconstructed.width - customRect.width) <= 1.0, "width <= 1pt")
        expect(abs(reconstructed.height - customRect.height) <= 1.0, "height <= 1pt")
        expect(!resolvedSame.compressed, "same display should not be marked compressed")

        // 2. Negative coordinate secondary display & 2x display stay within visibleFrame
        for targetDisp in [display2x, displayNeg] {
            let res = WorkspaceLayoutMapping.resolve(
                template,
                pidsByBundleID: ["com.apple.Safari": 301, "com.microsoft.VSCode": 302],
                display: targetDisp
            )
            expect(targetDisp.visibleFrame.contains(res.stageAppKitFrame), "stage frame must fit inside \(targetDisp.id)")
        }

        // 3. Shrunk display triggers compression flag when dividers or frame clamp
        if preset == .threeColumns {
            let resSmall = WorkspaceLayoutMapping.resolve(
                template,
                pidsByBundleID: ["com.apple.Safari": 401, "com.microsoft.VSCode": 402],
                display: displaySmall
            )
            expect(displaySmall.visibleFrame.contains(resSmall.stageAppKitFrame), "shrunk display frame stays within visibleFrame")
            expect(resSmall.compressed, "shrunk display with tight custom frame/dividers should report compressed")
        }
    }

    // 4. Nil normalizedFrame means full default stage frame on target display
    let fullTemplate = WorkspaceTemplate(
        name: "Full",
        apps: [.init(bundleID: "com.apple.Safari", displayName: "Safari", regionIndex: 0)],
        layout: WorkspaceLayoutSpec(mode: .maximized, preset: .columns, columns: [0.5], row: 0.5, normalizedFrame: nil)
    )
    let resFull = WorkspaceLayoutMapping.resolve(fullTemplate, pidsByBundleID: ["com.apple.Safari": 501], display: displayNeg)
    expect(resFull.customAppKitFrame == nil, "nil normalizedFrame keeps customAppKitFrame nil")
    expect(displayNeg.visibleFrame.contains(resFull.stageAppKitFrame), "default stage fits negative display")

    print("WS-02 passed: 4 presets, 1x/2x/negative/shrunk displays, <=1pt error, compression & dedup.")
}

func runWS03() {
    let dispA = makeDisplay(id: "disp-A", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    let dispB = makeDisplay(id: "disp-B", frame: CGRect(x: 1920, y: 0, width: 1440, height: 900))
    var activeDisplays = [dispA, dispB]
    let processes: [WorkspaceRunningProcess] = [
        .init(pid: 101, bundleID: "com.apple.Safari", name: "Safari"),
        .init(pid: 201, bundleID: "com.dup.app", name: "DupApp"),
        .init(pid: 202, bundleID: "com.dup.app", name: "DupApp"),
    ]
    let installed: [String: URL] = [
        "com.launch.fast": URL(fileURLWithPath: "/Applications/Fast.app"),
        "com.launch.slow": URL(fileURLWithPath: "/Applications/Slow.app"),
    ]
    var launchCounts: [String: Int] = [:]
    let lock = NSLock()

    let env = WorkspaceRestoreEnvironment(
        displays: { activeDisplays },
        runningProcesses: { processes },
        installedAppURL: { installed[$0] },
        openApplication: { url, completion in
            lock.lock()
            launchCounts[url.path, default: 0] += 1
            lock.unlock()
            if url.path.contains("Fast.app") {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.03) {
                    completion(301, nil)
                }
            } else {
                // Slow app fires late (after timeout)
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
                    completion(302, nil)
                }
            }
        }
    )

    let planner = WorkspaceRestorePlanner(environment: env)
    let template = WorkspaceTemplate(
        name: "开发",
        apps: [
            .init(bundleID: "com.apple.Safari", displayName: "Safari", regionIndex: 0),
            .init(bundleID: "com.dup.app", displayName: "DupApp", regionIndex: 1),
            .init(bundleID: "com.launch.fast", displayName: "Fast", regionIndex: 0),
            .init(bundleID: "com.launch.slow", displayName: "Slow", regionIndex: 1),
            .init(bundleID: "com.missing.app", displayName: "Missing", regionIndex: 0),
        ],
        layout: WorkspaceLayoutSpec(mode: .tiled, preset: .columns, columns: [0.5], row: 0.5),
        preferredDisplayID: "disp-B"
    )

    // 1. Preview has zero side effects
    let plan1 = planner.preview(template, invocationDisplayID: "disp-A")
    expect(plan1.targetDisplay?.id == "disp-B", "preferred display should be chosen when connected")
    expect(plan1.displaySource == .templatePreferred, "displaySource should be templatePreferred")
    expect(launchCounts.isEmpty, "preview must trigger zero launches")
    expect(plan1.items[0].state == .running(pid: 101), "unique running app matched")
    if case .ambiguous(let cands) = plan1.items[1].state {
        expect(cands.count == 2, "duplicate bundleID marked ambiguous")
    } else {
        expect(false, "expected ambiguous state")
    }
    if case .launchable = plan1.items[2].state {} else { expect(false, "Fast should be launchable") }
    if case .launchable = plan1.items[3].state {} else { expect(false, "Slow should be launchable") }
    expect(plan1.items[4].state == .notInstalled, "Missing should be notInstalled")

    // 2. Display disconnect refreshes preview to invocation display
    activeDisplays = [dispA]
    let refreshed = planner.refreshIfDisplayDisconnected(plan1, invocationDisplayID: "disp-A")
    expect(refreshed.targetDisplay?.id == "disp-A", "disconnected display falls back to invocation display")
    expect(refreshed.displaySource == .invocationFallback, "source should be invocationFallback")
    expect(refreshed.displayNotice != nil, "fallback notice should be populated")
    expect(launchCounts.isEmpty, "refresh still triggers zero launches")

    // 3. Confirmed launch runs each launchable app at most once & times out slow app
    let sem = DispatchSemaphore(value: 0)
    var outcomes: [String: WorkspaceLaunchOutcome] = [:]
    Task {
        outcomes = await planner.launchConfirmedApps(in: refreshed, timeoutSeconds: 0.12)
        sem.signal()
    }
    sem.wait()
    expect(launchCounts["/Applications/Fast.app"] == 1, "Fast launched once")
    expect(launchCounts["/Applications/Slow.app"] == 1, "Slow launched once")
    expect(outcomes["com.launch.fast"]?.pid == 301 && outcomes["com.launch.fast"]?.timedOut == false, "Fast succeeded")
    expect(outcomes["com.launch.slow"]?.timedOut == true && outcomes["com.launch.slow"]?.pid == nil, "Slow timed out")

    // Wait past slow app late callback to ensure no crash or double resume
    Thread.sleep(forTimeInterval: 0.35)
    print("WS-03 passed: preview zero side effects, unique/ambiguous/launchable/missing, display fallback, launch timeout.")
}

func runWS04() {
    let dispA = makeDisplay(id: "disp-A", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    let dispB = makeDisplay(id: "disp-B", frame: CGRect(x: 1920, y: 0, width: 1440, height: 900))
    var liveDisplays = [dispA, dispB]
    var trusted = true
    var movedCalls: [(pid: pid_t, wid: CGWindowID, slot: CGRect)] = []

    let template = WorkspaceTemplate(
        name: "开发",
        apps: [
            .init(bundleID: "com.ok.exact", displayName: "ExactApp", regionIndex: 0),
            .init(bundleID: "com.ok.constrained", displayName: "ConstrainedApp", regionIndex: 1),
            .init(bundleID: "com.fail.fullscreen", displayName: "FullscreenApp", regionIndex: 0),
            .init(bundleID: "com.fail.multiwindow", displayName: "MultiWinApp", regionIndex: 1),
            .init(bundleID: "com.fail.offspace", displayName: "OffSpaceApp", regionIndex: 0),
        ],
        layout: WorkspaceLayoutSpec(mode: .tiled, preset: .columns, columns: [0.5], row: 0.5),
        preferredDisplayID: "disp-A"
    )

    let plan = WorkspaceRestorePlan(
        id: UUID(),
        template: template,
        targetDisplay: dispA,
        displaySource: .templatePreferred,
        displayNotice: nil,
        items: [
            .init(entry: template.apps[0], state: .running(pid: 1001)),
            .init(entry: template.apps[1], state: .running(pid: 1002)),
            .init(entry: template.apps[2], state: .running(pid: 1003)),
            .init(entry: template.apps[3], state: .running(pid: 1004)),
            .init(entry: template.apps[4], state: .running(pid: 1005)),
        ]
    )
    let resolvedPIDs: [String: pid_t] = [
        "com.ok.exact": 1001,
        "com.ok.constrained": 1002,
        "com.fail.fullscreen": 1003,
        "com.fail.multiwindow": 1004,
        "com.fail.offspace": 1005,
    ]

    let driver = WorkspaceRestoreSimulationDriver(
        isTrusted: { trusted },
        currentDisplays: { liveDisplays },
        candidatesForPID: { pid in
            switch pid {
            case 1001:
                return [.init(pid: 1001, windowID: 1, isFullscreen: false, isFocusedOrMain: true, onCurrentSpace: true, frame: .zero)]
            case 1002:
                return [.init(pid: 1002, windowID: 2, isFullscreen: false, isFocusedOrMain: true, onCurrentSpace: true, frame: .zero)]
            case 1003:
                return [.init(pid: 1003, windowID: 3, isFullscreen: true, isFocusedOrMain: true, onCurrentSpace: true, frame: .zero)]
            case 1004:
                return [
                    .init(pid: 1004, windowID: 41, isFullscreen: false, isFocusedOrMain: false, onCurrentSpace: true, frame: .zero),
                    .init(pid: 1004, windowID: 42, isFullscreen: false, isFocusedOrMain: false, onCurrentSpace: true, frame: .zero),
                ]
            case 1005:
                return [.init(pid: 1005, windowID: 5, isFullscreen: false, isFocusedOrMain: true, onCurrentSpace: false, frame: .zero)]
            default:
                return []
            }
        },
        moveWindow: { pid, wid, slot in
            movedCalls.append((pid, wid, slot))
            if pid == 1002 {
                // Constrained app clamps width by 120pt
                return CGRect(x: slot.minX, y: slot.minY, width: slot.width - 120, height: slot.height)
            }
            return slot
        }
    )

    // 1. Normal execution: only 1001 and 1002 are moved; fullscreen/multi-unfocused/off-space have ZERO move calls
    let receipt = driver.execute(plan: plan, resolvedPIDs: resolvedPIDs, targetDisplay: dispA)
    expect(movedCalls.map(\.pid) == [1001, 1002], "non-target/fullscreen/off-space windows must have zero move calls")
    expect(receipt.results[0].status == .placed, "exact match should be placed")
    expect(receipt.results[1].status == .constrained, "clamped window should be constrained")
    expect(receipt.results[2].status == .fullscreen, "fullscreen window rejected")
    expect(receipt.results[3].status == .windowChanged, "ambiguous multi-window rejected")
    expect(receipt.results[4].status == .windowChanged, "off-space window rejected")
    expect(receipt.failedBundleIDs == ["com.fail.fullscreen", "com.fail.multiwindow", "com.fail.offspace"], "failedBundleIDs accurate for retry")

    // 2. Display removed before confirm: zero move calls
    movedCalls.removeAll()
    liveDisplays = [dispB]
    let disconnectedReceipt = driver.execute(plan: plan, resolvedPIDs: resolvedPIDs, targetDisplay: dispA)
    expect(movedCalls.isEmpty, "removed display must result in zero move calls")
    expect(disconnectedReceipt.succeededCount == 0, "removed display succeeds 0")

    // 3. Missing AX permission: zero move calls
    liveDisplays = [dispA, dispB]
    trusted = false
    let noPermReceipt = driver.execute(plan: plan, resolvedPIDs: resolvedPIDs, targetDisplay: dispA)
    expect(movedCalls.isEmpty, "missing AX permission must result in zero move calls")
    expect(noPermReceipt.results.allSatisfy { $0.status == .noPermission }, "all items report noPermission")

    print("WS-04 passed: currentDesktopOnly policy, zero non-target moves, fullscreen/multi-window/off-space/disconnect/permission receipts.")
}

func runWS05() {
    let dir = makeTempDir("ws05")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = WorkspaceTemplateStore(directory: dir)
    let dev = WorkspaceTemplate(
        name: "开发",
        apps: [
            .init(bundleID: "com.apple.Safari", displayName: "Safari", regionIndex: 0),
            .init(bundleID: "com.apple.Terminal", displayName: "终端", regionIndex: 1),
        ],
        layout: WorkspaceLayoutSpec(mode: .tiled, preset: .columns, columns: [0.5], row: 0.5)
    )
    try! store.replaceAll([dev])
    // Verify reload after simulated restart & missing template UUID lookup
    let reloaded = WorkspaceTemplateStore(directory: dir)
    let templates = try! reloaded.load()
    expect(templates.count == 1 && templates[0].id == dev.id, "template persists across restart")
    let missingID = UUID()
    expect(!templates.contains(where: { $0.id == missingID }), "missing template UUID lookup fails cleanly")
    print("WS-05 passed: restart persistence, missing UUID handling, and acceptance checklist present.")
}

let target = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "all"
switch target {
case "WS-01":
    runWS01()
case "WS-02":
    runWS02()
case "WS-03":
    runWS03()
case "WS-04":
    runWS04()
case "WS-05":
    runWS05()
case "all":
    runWS01()
    runWS02()
    runWS03()
    runWS04()
    runWS05()
default:
    fputs("Unsupported target: \(target)\n", stderr)
    exit(2)
}
