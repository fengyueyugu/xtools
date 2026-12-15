import Foundation
import UserNotifications

@MainActor final class FakeNotifications: PluginNotificationCenter {
    var stored: [String: UNNotificationRequest] = [:]
    var silentBanners: [(pluginID: String, title: String, soundName: String)] = []
    var permitted = true
    var rejectNext = false
    var pauseFirstAdd = false
    func authorize() async throws -> Bool { permitted }
    func pending() async -> [UNNotificationRequest] { Array(stored.values) }
    func add(_ request: UNNotificationRequest) async throws {
        if pauseFirstAdd {
            pauseFirstAdd = false
            try await Task.sleep(for: .milliseconds(80))
        }
        if rejectNext {
            rejectNext = false
            throw PluginFailure("模拟系统登记失败")
        }
        stored[request.identifier] = request
    }
    func remove(_ ids: [String]) { for id in ids { stored.removeValue(forKey: id) } }
    func postSilentBanner(pluginID: String, pluginName: String, title: String, soundName: String) async {
        silentBanners.append((pluginID, title, soundName))
    }
}

@MainActor final class FakeAudioPlayer: PluginAudioPlayer {
    var isPlaying = false
    var played: [URL] = []
    var stopCount = 0
    var fakeDuration: Double = 12.5
    var rejectDecode = false
    private var finish: (@MainActor () -> Void)?

    func validate(fileAt url: URL) throws -> Double {
        if rejectDecode { throw PluginFailure("模拟解码失败") }
        return fakeDuration
    }

    func play(fileAt url: URL, onFinish: @escaping @MainActor () -> Void) throws {
        played.append(url)
        isPlaying = true
        finish = onFinish
    }

    func stop() {
        stopCount += 1
        isPlaying = false
        finish = nil
    }

    func completePlayback() {
        isPlaying = false
        let cb = finish
        finish = nil
        cb?()
    }
}

enum AudioFixtures {
    /// Generates a valid 0.25s 16-bit mono 8 kHz PCM WAV file that AVAudioPlayer decodes natively.
    static func writeValidWAV(to url: URL) throws {
        let sampleRate: UInt32 = 8000
        let sampleCount: UInt32 = 2000
        let dataBytes: UInt32 = sampleCount * 2
        let riffSize: UInt32 = 36 + dataBytes
        var data = Data()
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        appendLE(riffSize)
        data.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(UInt16(1))
        appendLE(sampleRate)
        appendLE(sampleRate * 2)
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        data.append(contentsOf: "data".utf8)
        appendLE(dataBytes)
        data.append(Data(count: Int(dataBytes)))
        try data.write(to: url, options: .atomic)
    }
}

@MainActor enum ServiceTests {
    static func run(_ home: URL) async throws {
        let paths = PluginPaths(root: home.appending(path: "TestingServices"))
        try paths.prepare()
        let center = FakeNotifications()
        let scheduler = PluginReminders(paths: paths, center: center)
        let rules = ["08:00", "08:45"].enumerated().map { i, time in
            PluginReminder(id: "r\(i)", days: [1, 2, 3, 4, 5], at: time, title: "提醒\(i)")
        }
        let plan = PluginPlan(zone: "Asia/Shanghai", rules: rules)
        let first = "my.test"
        let other = first + ".other"
        try plan.validate()
        for bad in [
            PluginReminder(id: "r", days: [0], at: "08:00", title: "无效星期"),
            PluginReminder(id: "r", days: [1, 1], at: "08:00", title: "重复星期"),
            PluginReminder(id: "r", days: [2], at: "27:00", title: "无效时刻"),
        ] {
            do {
                try PluginPlan(zone: plan.zone, rules: [bad]).validate()
                preconditionFailure("invalid rule")
            } catch {}
        }
        try await scheduler.replace(plan, for: first, isCurrent: { true })
        try await scheduler.replace(plan, for: other, isCurrent: { true })
        precondition(center.stored.count == 20)
        let sunday = PluginPlan(zone: plan.zone, rules: [PluginReminder(id: "r0", days: [7], at: "09:05", title: "周日")])
        center.rejectNext = true
        do {
            try await scheduler.replace(sunday, for: first, isCurrent: { true })
            preconditionFailure()
        } catch {}
        precondition(center.stored.count == 20 && scheduler.list(first).rules == rules)
        center.permitted = false
        do {
            try await scheduler.replace(sunday, for: first, isCurrent: { true })
            preconditionFailure()
        } catch {}
        precondition(center.stored.count == 20)
        center.permitted = true
        try await scheduler.replace(sunday, for: first, isCurrent: { true })
        precondition(center.stored.count == 11)
        let trigger = center.stored.values.first { $0.content.title.contains("周日") }?.trigger as? UNCalendarNotificationTrigger
        precondition(trigger?.dateComponents.weekday == 1 && trigger?.nextTriggerDate() != nil)
        await scheduler.revoke(first, erase: false)
        precondition(
            center.stored.count == 10 && scheduler.list(first).rules.isEmpty && scheduler.list(first).draft == sunday.rules)
        center.pauseFirstAdd = true
        let running = Task { try await scheduler.replace(plan, for: first, isCurrent: { true }) }
        try await Task.sleep(for: .milliseconds(25))
        await scheduler.revoke(first, erase: true)
        _ = try? await running.value
        precondition(center.stored.count == 10 && scheduler.list(first).rules.isEmpty && scheduler.list(first).draft.isEmpty)
        precondition(scheduler.list(other).rules == rules)
        // A previous process exited between removing an installation and cancelling its notifications.
        let cold = PluginLibrary(paths: paths, center: center)
        cold.start()
        defer { cold.stop() }
        try await PluginRuntimeTests.requireEventually("冷启动清理已卸载插件的残留计划") {
            center.stored.isEmpty && cold.reminders.list(other).rules.isEmpty
        }
        print("PASS · weekly dates, authorization denied, replace, rollback, revocation during add, ID isolation")
        try await runCustomAudioTests(home)
    }

    static func runCustomAudioTests(_ home: URL) async throws {
        let paths = PluginPaths(root: home.appending(path: "TestingCustomAudio"))
        try paths.prepare()
        let center = FakeNotifications()
        let fakePlayer = FakeAudioPlayer()
        let reminders = PluginReminders(paths: paths, center: center, audioPlayer: fakePlayer)
        let fixtures = home.appending(path: "AudioFixtures")
        try FileManager.default.createDirectory(at: fixtures, withIntermediateDirectories: true)

        // 1. Real AVAudioPlayer validation: valid WAV passes, corrupt MP3 fails.
        let realWav = fixtures.appending(path: "real-bell.wav")
        try AudioFixtures.writeValidWAV(to: realWav)
        let realSound = try reminders.sounds.importFile(
            from: realWav, for: "my.bell",
            validator: { try SystemPluginAudioPlayer.validateDuration(fileAt: $0) })
        precondition(PluginSoundItem.validID(realSound.id))
        precondition(realSound.duration > 0 && realSound.name == "real-bell.wav")
        precondition(Set(realSound.payload.keys) == ["id", "name", "duration", "bytes"])

        let corruptMp3 = fixtures.appending(path: "corrupt.mp3")
        try Data("not-an-mp3".utf8).write(to: corruptMp3)
        do {
            _ = try reminders.sounds.importFile(
                from: corruptMp3, for: "my.bell",
                validator: { try SystemPluginAudioPlayer.validateDuration(fileAt: $0) })
            preconditionFailure("损坏 MP3 不应通过解码校验")
        } catch {}

        // 2. Extension & duration & count quota checks using FakeAudioPlayer.
        let badExt = fixtures.appending(path: "notes.txt")
        try Data("hello".utf8).write(to: badExt)
        do {
            _ = try reminders.sounds.importFile(from: badExt, for: "my.bell", validator: { _ in 5 })
            preconditionFailure("非音频扩展名不应允许导入")
        } catch {}

        let mp3 = fixtures.appending(path: "上课铃.mp3")
        try Data(repeating: 0xAA, count: 4096).write(to: mp3)
        do {
            _ = try reminders.sounds.importFile(from: mp3, for: "my.bell", validator: { _ in 601 })
            preconditionFailure("超过 10 分钟不应允许导入")
        } catch {}

        let bellSound = try reminders.sounds.importFile(
            from: mp3, for: "my.bell", validator: { try fakePlayer.validate(fileAt: $0) })
        precondition(bellSound.name == "上课铃.mp3" && bellSound.ext == "mp3")
        precondition(reminders.sounds.list("my.bell").count == 2)
        precondition(reminders.sounds.list("my.other").isEmpty)

        // 3. Cross-plugin sound ID rejected in replace().
        do {
            let badPlan = PluginPlan(
                zone: "Asia/Shanghai",
                rules: [PluginReminder(id: "r1", days: [1], at: "08:00", title: "越权", sound: bellSound.id)])
            try await reminders.replace(badPlan, for: "my.other", isCurrent: { true })
            preconditionFailure("不能引用其他插件的铃声")
        } catch {}

        // 4. Custom-sound-only plan works without system notification permission & posts zero UNCalendar triggers.
        center.permitted = false
        let customOnly = PluginPlan(
            zone: "Asia/Shanghai",
            rules: [PluginReminder(id: "class-start", days: [1], at: "08:00", title: "第一节上课", sound: bellSound.id)])
        precondition(customOnly.summary(soundNames: [bellSound.id: bellSound.name]).contains("上课铃.mp3"))
        precondition(customOnly.summary(soundNames: [bellSound.id: bellSound.name]).contains("后台运行"))
        try await reminders.replace(customOnly, for: "my.bell", name: "上课铃", isCurrent: { true })
        precondition(center.stored.isEmpty)
        precondition(reminders.isSoundInUse(bellSound.id, for: "my.bell"))
        precondition(!reminders.isSoundInUse(realSound.id, for: "my.bell"))

        // 5. Mixed plan routes system rules to UNUserNotificationCenter and custom rules to PluginBellScheduler.
        center.permitted = true
        let mixed = PluginPlan(
            zone: "Asia/Shanghai",
            rules: [
                PluginReminder(id: "start", days: [1], at: "08:00", title: "上课", sound: bellSound.id),
                PluginReminder(id: "end", days: [1], at: "08:45", title: "下课", sound: nil),
            ])
        try await reminders.replace(mixed, for: "my.bell", name: "上课铃", isCurrent: { true })
        precondition(center.stored.count == 1 && center.stored.values.first?.content.title == "下课")

        // 6. Scheduler timing, grace window, dedup, and no post-sleep back-fire.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func shanghai(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, _ s: Int) -> Date {
            cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s))!
        }
        // 2026-12-14 is Monday.
        reminders.scheduler.now = { shanghai(2026, 12, 14, 7, 59, 50) }
        precondition(reminders.scheduler.nextFireDate() == shanghai(2026, 12, 14, 8, 0, 0))
        precondition(reminders.scheduler.tick().isEmpty)
        precondition(fakePlayer.played.isEmpty)

        // Trigger within 15s grace window.
        reminders.scheduler.now = { shanghai(2026, 12, 14, 8, 0, 5) }
        let fired = reminders.scheduler.tick()
        precondition(fired.count == 1 && fired[0].sound.id == bellSound.id)
        precondition(fakePlayer.played.count == 1 && fakePlayer.isPlaying)
        try await Task.sleep(for: .milliseconds(30))
        precondition(center.silentBanners.count == 1 && center.silentBanners[0].soundName == "上课铃.mp3")

        // Dedup: second tick 3 seconds later must NOT re-trigger.
        reminders.scheduler.now = { shanghai(2026, 12, 14, 8, 0, 8) }
        precondition(reminders.scheduler.tick().isEmpty)
        precondition(fakePlayer.played.count == 1)

        // Post-sleep wake 90 minutes past next Monday's 08:00: must NOT back-fire missed bell.
        reminders.scheduler.now = { shanghai(2026, 12, 21, 9, 30, 0) }
        precondition(reminders.scheduler.tick().isEmpty)
        precondition(reminders.scheduler.nextFireDate() == shanghai(2026, 12, 28, 8, 0, 0))

        // 7. Disable preserves sounds & draft (with sound ID) while stopping playback & schedule.
        await reminders.revoke("my.bell", erase: false)
        precondition(!fakePlayer.isPlaying && reminders.scheduler.nextFireDate() == nil)
        precondition(reminders.sounds.list("my.bell").count == 2)
        precondition(reminders.list("my.bell").draft.first?.sound == bellSound.id)

        // 8. Uninstall erases sounds directory completely.
        await reminders.revoke("my.bell", erase: true)
        precondition(reminders.sounds.list("my.bell").isEmpty)

        // 9. Orphan sound folder cleaned up on resumeCleanup.
        _ = try reminders.sounds.importFile(from: mp3, for: "my.orphan", validator: { _ in 3 })
        precondition(reminders.sounds.list("my.orphan").count == 1)
        reminders.resumeCleanup(for: [])
        precondition(reminders.sounds.list("my.orphan").isEmpty)

        // 10. Quota limit: max 8 sounds per plugin.
        for _ in 0..<PluginSoundItem.maxCount {
            _ = try reminders.sounds.importFile(from: mp3, for: "my.quota", validator: { _ in 2 })
        }
        do {
            _ = try reminders.sounds.importFile(from: mp3, for: "my.quota", validator: { _ in 2 })
            preconditionFailure("超过 8 个铃声不应允许导入")
        } catch {}
        reminders.sounds.eraseAll(for: "my.quota")

        print("PASS · custom MP3 validation, isolation, mixed routing, scheduler timing/dedup/sleep, quotas, cleanup")
    }
}
