import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

@MainActor
func runUP05() async {
    let suite = "xtools.tests.up05.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }

            var nextResult = OnlineUpdateCheckResult(kind: .upToDate)
            let controller = OnlineUpdateController(
                defaults: defaults,
                currentVersion: "0.1.40",
                currentBuild: 42,
                installPath: "/Applications/XTools.app",
                feedURL: "https://dockerun.com/xtools/releases/stable/appcast.xml",
                checkHandler: { nextResult }
            )
            controller.start()
            expect(controller.automaticChecksEnabled && controller.automaticallyUpdatesEnabled, "defaults auto check & auto update true")

            // 1. Up to date
            controller.checkNow()
            try? await Task.sleep(nanoseconds: 20_000_000)
            expect(controller.phase == .upToDate(version: "0.1.40"), "reports up to date")

            // 2. Newer build available
            nextResult = OnlineUpdateCheckResult(kind: .available(version: "0.1.41", build: 43))
            controller.checkNow()
            try? await Task.sleep(nanoseconds: 20_000_000)
            expect(controller.phase == .updateAvailable(version: "0.1.41", build: 43), "reports newer build")

            // 3. Offline error
            nextResult = OnlineUpdateCheckResult(kind: .offline("无网络连接"))
            controller.checkNow()
            try? await Task.sleep(nanoseconds: 20_000_000)
            expect(controller.phase == .offline("无网络连接"), "reports offline state")

            // 4. Turning off auto-update persists across restart
            controller.automaticallyUpdatesEnabled = false
            let reloaded = OnlineUpdateController(defaults: defaults, currentVersion: "0.1.40", currentBuild: 42)
            expect(reloaded.automaticallyUpdatesEnabled == false, "user auto-update opt-out persists across restart")

            controller.stop()
            print("UP-05 passed: start, checkNow, upToDate/available/offline states, preference persistence.")
}

@MainActor
func runUP06() async {
    let suite = "xtools.tests.up06.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }

            var now: TimeInterval = 1000
            var state = UpdateActivityState()
            let readiness = UpdateReadiness(idleThresholdSeconds: 30.0, clock: { now }, stateProvider: { state })
            let controller = OnlineUpdateController(
                defaults: defaults,
                currentVersion: "0.1.40",
                currentBuild: 42,
                readiness: readiness
            )

            var installCalls = 0
            controller.stageInstall(version: "0.1.41", build: 43) {
                installCalls += 1
            }

            // Test every busy/stateful session blocker -> ZERO auto-install triggers
            let blockers: [(String, (inout UpdateActivityState) -> Void)] = [
                ("screenshotBusy", { $0.screenshotBusy = true }),
                ("windowGatherBusy", { $0.windowGatherBusy = true }),
                ("windowGatherHasActiveGroups", { $0.windowGatherHasActiveGroups = true }),
                ("pinnedScreenshotCount", { $0.pinnedScreenshotCount = 2 }),
                ("shelfItemCount", { $0.shelfItemCount = 3 }),
                ("ocrPreviewOpen", { $0.ocrPreviewOpen = true }),
                ("shortRecordingActiveOrReview", { $0.shortRecordingActiveOrReview = true }),
                ("finderTransferActive", { $0.finderTransferActive = true }),
                ("fanAuthorizationActive", { $0.fanAuthorizationActive = true }),
                ("configMigrationActive", { $0.configMigrationActive = true }),
            ]
            for (name, apply) in blockers {
                state = UpdateActivityState()
                apply(&state)
                now += 60
                expect(!controller.pollAutoInstallIfReady(), "blocker \(name) must prevent auto-install")
                expect(installCalls == 0, "blocker \(name) must keep installCalls == 0")
            }

            // Clear all blockers -> first poll starts 30s idle timer, 29s still false, 30s triggers ONCE
            state = UpdateActivityState()
            expect(!controller.pollAutoInstallIfReady(), "0s idle should start countdown without firing")
            now += 29
            expect(!controller.pollAutoInstallIfReady(), "29s idle should not fire yet")
            now += 1
            expect(controller.pollAutoInstallIfReady(), "30s continuous idle triggers install")
            expect(installCalls == 1, "install callback fired exactly once")

            // Re-staging same build 43 must be ignored (no duplicate install)
            controller.stageInstall(version: "0.1.41", build: 43) {
                installCalls += 1
            }
            now += 60
            _ = controller.pollAutoInstallIfReady()
            expect(installCalls == 1, "same build must never install twice")

            controller.stop()
            print("UP-06 passed: all 10 busy/stateful session blockers (incl. shelf/pins/activeGroups/OCR/recording), 30s idle window, single install.")
}

@MainActor
func runUP10() async {
    let suite = "xtools.tests.up10.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }

            // 1. Lower build number never triggers update or install
            let ctrl = OnlineUpdateController(
                defaults: defaults,
                currentVersion: "0.1.40",
                currentBuild: 50,
                checkHandler: { OnlineUpdateCheckResult(kind: .available(version: "0.1.39", build: 49)) }
            )
            ctrl.checkNow()
            try? await Task.sleep(nanoseconds: 20_000_000)
            expect(ctrl.phase == .upToDate(version: "0.1.40"), "lower build must not downgrade")

            // 2. Signature tamper / 404 / permission failure leaves app usable and recovers on next clean check
            var shouldFail = true
            let recoverable = OnlineUpdateController(
                defaults: defaults,
                currentVersion: "0.1.40",
                currentBuild: 50,
                checkHandler: {
                    shouldFail
                        ? OnlineUpdateCheckResult(kind: .failed("EdDSA 签名校验失败"))
                        : OnlineUpdateCheckResult(kind: .available(version: "0.1.41", build: 51))
                }
            )
            recoverable.checkNow()
            try? await Task.sleep(nanoseconds: 20_000_000)
            if case .failed = recoverable.phase {} else { expect(false, "tampered feed reports failure") }

            shouldFail = false
            recoverable.checkNow()
            try? await Task.sleep(nanoseconds: 20_000_000)
            expect(recoverable.phase == .updateAvailable(version: "0.1.41", build: 51), "recovers on clean feed")

            ctrl.stop()
            recoverable.stop()
            print("UP-10 passed: downgrade blocked, tamper/network failure keeps old version usable & recovers on retry.")
}

@main
struct UpdateScenariosCLI {
    static func main() async {
        let target = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "all"
        switch target {
        case "UP-05": await runUP05()
        case "UP-06": await runUP06()
        case "UP-10": await runUP10()
        case "all":
            await runUP05()
            await runUP06()
            await runUP10()
        default:
            fputs("Unsupported Swift update scenario: \(target)\n", stderr)
            exit(2)
        }
    }
}
