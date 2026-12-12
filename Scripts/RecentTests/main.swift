import AppKit
import ApplicationServices

@main @MainActor
enum RecentTests {
    static var failures = 0

    static func check(_ success: Bool, _ message: String) {
        if !success {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() async throws {
        do { try await shelf() } catch { check(false, "shelf error \(error)") }
        menu()
        await powerDevices()
        do { try await watchdog() } catch { check(false, "watchdog error \(error)") }
        let plist: [String: Any] = ["Label": "test.app", "Program": "/tmp/example", "KeepAlive": true]
        check(SleepBlockerScanner.matchesAgent(plist, label: "test.app", executable: "/tmp/example"), "recoverable KeepAlive service")
        check(!SleepBlockerScanner.matchesAgent(plist, label: "test.app", executable: "/tmp/other"), "mismatched executable")
        check(!SleepBlockerScanner.matchesAgent(["Label": "test.app"], label: "test.app"), "unverified service cannot be paused")
        check(!UpdateActivityState(powerSessionActive: true).isIdleForAutoInstall, "online updates must wait for power sessions")
        let suite = "xtools.recent.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        gestures(defaults)
        let controller = PowerSleepController(defaults: defaults)
        defer { controller.shutdown() }
        controller.lowBatteryThreshold = 100
        check(defaults.integer(forKey: "power.lowBatteryThreshold") == 40, "clamped threshold is persisted")
        controller.lowBatteryThreshold = 15
        controller.setMode(.serverAwake)
        let ac = PowerSourceSnapshot(isOnACPower: true, batteryPercent: 88, hasBattery: true, sleepDisabled: false)
        let battery = PowerSourceSnapshot(isOnACPower: false, batteryPercent: 88, hasBattery: true, sleepDisabled: false)
        _ = controller.evaluateSafetyFallback(snapshot: ac)
        check(controller.evaluateSafetyFallback(snapshot: battery) && controller.mode == .travelSleep,
              "AC unplug stops server mode even without an active clamshell lease")
        controller.setMode(.travelSleep)
        if failures > 0 { exit(1) }
        print("Recent feature regressions passed")
    }

    static func shelf() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = root.appendingPathComponent("pin.png")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func replace(width: Int) throws {
            let ctx = CGContext(data: nil, width: width, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let bytes = try CaptureRaster.encode(ctx.makeImage()!, format: "png")
            if !FileManager.default.fileExists(atPath: file.path) { try bytes.write(to: file) }
            else {
                let handle = try FileHandle(forWritingTo: file)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: bytes)
                try handle.close()
            }
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(width))],
                                                  ofItemAtPath: file.path)
        }
        try replace(width: 4)
        let store = ShelfStore(sessionDirectory: root.appendingPathComponent("session"))
        let id = try store.addFinderFiles([file])[0].id
        let first = try await store.imageForPin(id: id)
        var staged = first
        staged.isStagedOnly = true
        let transfer = try await staged.preparingTransfer()
        check(transfer.isStagedOnly && transfer.encodedPNG != nil && transfer.revision == first.revision,
              "preparing a shelf PNG preserves the delivery status and revision")
        let same = try await store.imageForPin(id: id)
        check(store.containsImage(first) && same.id == first.id, "unchanged Finder image reuses pin")
        try replace(width: 8)
        _ = store.validatedItems()
        let next = try await store.imageForPin(id: id)
        check(!store.containsImage(first), "refresh must not mark old pixels as saved")
        check(next.image.width == 8 && next.id != first.id && next.revision != first.revision,
              "in-place Finder edits get a distinct pin identity")
        check(store.containsImage(next), "updated Finder pixels can be pinned")
        _ = try await store.stage(first)
        check(store.containsImage(first) && store.containsImage(next), "both revisions can be kept independently")
    }

    static func menu() {
        func item(_ proxy: pid_t, _ key: String?) -> MenuBarItem {
            MenuBarItem(element: AXUIElementCreateApplication(proxy), owner: 500, identifier: key, title: "同步",
                        frame: nil, action: kAXPressAction)
        }
        let direct = item(1001, nil), a = item(1002, "a"), b = item(1003, "b")
        let ambiguous = MenuBarItems.merge(direct: [direct], hosted: [b, a])
        check(ambiguous.allSatisfy { $0.alternate == nil }, "ambiguous menu titles must never cross-link controls")
        let exact = MenuBarItems.merge(direct: [direct], hosted: [b, item(1001, "a")])
        check(exact.count == 2 && exact.first?.identifier == "a", "exact menu element wins over an earlier same-name match")
    }
}
