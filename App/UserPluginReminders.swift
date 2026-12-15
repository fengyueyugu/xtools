import Foundation
import UserNotifications

struct PluginReminder: Codable, Equatable {
    let id: String
    let days: [Int]
    let at: String
    let title: String
    let sound: String?

    init(id: String, days: [Int], at: String, title: String, sound: String? = nil) {
        self.id = id
        self.days = days
        self.at = at
        self.title = title
        self.sound = sound
    }
}

struct PluginPlan: Codable {
    let zone: String
    let rules: [PluginReminder]
    var draft: [PluginReminder] = []
    var count: Int { rules.reduce(0) { $0 + $1.days.count } }
    var hasCustomSound: Bool { rules.contains { $0.sound != nil } }
    var systemRules: [PluginReminder] { rules.filter { $0.sound == nil } }
    var customSoundRules: [PluginReminder] { rules.filter { $0.sound != nil } }
    static let empty = PluginPlan(zone: "Asia/Shanghai", rules: [])

    func validate() throws {
        guard zone == "Asia/Shanghai", count <= 48, Set(rules.map(\.id)).count == rules.count,
            rules.allSatisfy({ rule in
                PluginManifest.matches(rule.id, "[a-z0-9-]{1,24}")
                    && PluginManifest.matches(rule.at, "(?:[01][0-9]|2[0-3]):[0-5][0-9]")
                    && PluginManifest.plainText(rule.title, limit: 40) && !rule.days.isEmpty
                    && Set(rule.days).count == rule.days.count && rule.days.allSatisfy { (1...7).contains($0) }
                    && (rule.sound == nil || PluginSoundItem.validID(rule.sound!))
            })
        else { throw PluginFailure("每周提醒规则无效或超过 48 次。") }
    }

    var summary: String { summary(soundNames: [:]) }

    func summary(soundNames: [String: String]) -> String {
        if rules.isEmpty { return "清除此插件的所有每周提醒。" }
        let names = ["一", "二", "三", "四", "五", "六", "日"]
        let header: String
        if !hasCustomSound {
            header = "每周 \(count) 次 · 上海时间 · 系统提示音\n"
        } else if systemRules.isEmpty {
            header = "每周 \(count) 次 · 上海时间 · 自定义铃声（需保持 XTools 后台运行且 Mac 未睡眠）\n"
        } else {
            header = "每周 \(count) 次 · 上海时间 · 含自定义铃声（自定义铃声需保持 XTools 后台运行且 Mac 未睡眠）\n"
        }
        return header
            + rules.map { rule in
                let days = rule.days.sorted().map { names[$0 - 1] }.joined(separator: "、")
                let soundTag: String
                if let soundID = rule.sound {
                    soundTag = "  [\(soundNames[soundID] ?? soundID)]"
                } else if hasCustomSound {
                    soundTag = "  [系统提示音]"
                } else {
                    soundTag = ""
                }
                return "\(rule.at)  周\(days)  \(rule.title)\(soundTag)"
            }.joined(separator: "\n")
    }

    func requests(for id: String, pluginName: String) -> [UNNotificationRequest] {
        systemRules.flatMap { rule in
            rule.days.map { day in
                var parts = DateComponents()
                parts.calendar = Calendar(identifier: .gregorian)
                parts.timeZone = TimeZone(identifier: zone)
                parts.weekday = day % 7 + 1
                parts.hour = Int(rule.at.prefix(2))
                parts.minute = Int(rule.at.suffix(2))
                parts.second = 0
                let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: true)
                let content = UNMutableNotificationContent()
                content.title = rule.title
                content.body = "用户自定义 · " + pluginName
                content.sound = .default
                return UNNotificationRequest(identifier: "xtplugin:\(id):\(rule.id):\(day)", content: content, trigger: trigger)
            }
        }
    }
}

@MainActor protocol PluginNotificationCenter {
    func authorize() async throws -> Bool
    func pending() async -> [UNNotificationRequest]
    func add(_ request: UNNotificationRequest) async throws
    func remove(_ ids: [String])
    func postSilentBanner(pluginID: String, pluginName: String, title: String, soundName: String) async
}

extension PluginNotificationCenter {
    func postSilentBanner(pluginID: String, pluginName: String, title: String, soundName: String) async {}
}

final class SystemPluginNotifications: NSObject, PluginNotificationCenter, UNUserNotificationCenterDelegate {
    // UserNotifications raises an Objective-C exception for unpackaged command-line hosts.
    private var service: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return nil }
        return UNUserNotificationCenter.current()
    }

    func prepareForPresentation() { service?.delegate = self }

    func authorize() async throws -> Bool {
        guard let service else { throw PluginFailure("请从 XTools.app 中启用系统通知。") }
        service.delegate = self
        return try await service.requestAuthorization(options: [.alert, .sound])
    }
    func pending() async -> [UNNotificationRequest] { await service?.pendingNotificationRequests() ?? [] }
    func add(_ request: UNNotificationRequest) async throws {
        guard let service else { throw PluginFailure("当前运行环境不支持通知。") }
        try await service.add(request)
    }
    func remove(_ ids: [String]) { service?.removePendingNotificationRequests(withIdentifiers: ids) }

    func postSilentBanner(pluginID: String, pluginName: String, title: String, soundName: String) async {
        guard let service else { return }
        let settings = await service.notificationSettings()
        guard settings.authorizationStatus == .authorized else { return }
        service.delegate = self
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = "用户自定义 · \(pluginName) · \(soundName)"
        content.sound = nil
        let request = UNNotificationRequest(
            identifier: "xtplugin-bell:\(pluginID):\(UUID().uuidString.lowercased())",
            content: content, trigger: nil)
        try? await service.add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let id = notification.request.identifier
        if id.hasPrefix("xtplugin-bell:") {
            completion([.banner])
        } else if id.hasPrefix("xtplugin:") {
            completion(notification.request.content.sound == nil ? [.banner] : [.banner, .sound])
        } else {
            completion([])
        }
    }
}

/// Web pages may submit a plan only after the host has confirmed it. Delivery does not depend on a web timer.
@MainActor final class PluginReminders {
    private let paths: PluginPaths
    private let center: PluginNotificationCenter
    let sounds: PluginSoundStore
    let scheduler: PluginBellScheduler
    private var activePlugins: [String: String] = [:]
    private var editing: Set<String> = []
    private var revoked: Set<String> = []
    private var clearing: Set<String> = []
    var reportFailure: ((String) -> Void)?

    init(paths: PluginPaths, center: PluginNotificationCenter, audioPlayer: PluginAudioPlayer? = nil) {
        self.paths = paths
        self.center = center
        let store = PluginSoundStore(paths: paths)
        self.sounds = store
        self.scheduler = PluginBellScheduler(sounds: store, player: audioPlayer)
        self.scheduler.deliverSilentBanner = { [center] pluginID, pluginName, title, soundName in
            await center.postSilentBanner(pluginID: pluginID, pluginName: pluginName, title: title, soundName: soundName)
        }
    }

    func isSoundInUse(_ soundID: String, for pluginID: String) -> Bool {
        list(pluginID).rules.contains { $0.sound == soundID }
    }

    func syncEnabled(_ items: [PluginListing]) {
        var names: [String: String] = [:]
        for item in items where item.enabled && item.manifest.capabilities.contains("notifications.weekly") {
            names[item.id] = item.manifest.name
        }
        activePlugins = names
        syncScheduler()
    }

    private func syncScheduler() {
        let plans = activePlugins.keys.sorted().map { id in
            (pluginID: id, pluginName: activePlugins[id] ?? "插件", plan: list(id))
        }
        scheduler.sync(plans: plans)
    }

    func prepareForPresentation() {
        (center as? SystemPluginNotifications)?.prepareForPresentation()
    }

    func list(_ id: String) -> PluginPlan {
        guard let bytes = try? PluginPaths.read(paths.stateFile(id, "weekly"), limit: 64 * 1024),
            let plan = try? JSONDecoder().decode(PluginPlan.self, from: bytes),
            (try? plan.validate()) != nil,
            (try? PluginPlan(zone: plan.zone, rules: plan.draft).validate()) != nil
        else { return .empty }
        return plan
    }

    private func pending(_ id: String) async -> [UNNotificationRequest] {
        await center.pending().filter { $0.identifier.hasPrefix("xtplugin:\(id):") }
    }

    private func removeExtras(_ id: String, keeping keep: Set<String>) async throws {
        for _ in 0..<5 {
            let actual = Set(await pending(id).map(\.identifier))
            if actual == keep { return }
            let extra = actual.subtracting(keep)
            if !extra.isEmpty { center.remove(Array(extra)) }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw PluginFailure("系统待发提醒与目标计划不一致，请在插件中核对。")
    }

    func replace(_ plan: PluginPlan, for id: String, name: String = "插件", isCurrent: () -> Bool) async throws {
        try plan.validate()
        guard !clearing.contains(id), editing.insert(id).inserted else { throw PluginFailure("已有提醒操作正在处理。") }
        defer {
            editing.remove(id)
            revoked.remove(id)
        }
        func check() throws {
            guard isCurrent(), !revoked.contains(id) else { throw PluginFailure("插件页面已关闭，操作取消。") }
        }
        try check()
        let availableSounds = Set(sounds.list(id).map(\.id))
        guard plan.customSoundRules.allSatisfy({ $0.sound.map(availableSounds.contains) == true }) else {
            throw PluginFailure("所选铃声不存在或已被移除，请重新选择。")
        }
        if !plan.systemRules.isEmpty {
            guard try await center.authorize() else { throw PluginFailure("未获得系统通知许可，请在系统设置中检查 XTools。") }
        }
        try check()
        let old = await pending(id)
        let desired = plan.requests(for: id, pluginName: name)
        try check()
        do {
            for request in desired {
                try await center.add(request)
                try check()
            }
            try await removeExtras(id, keeping: Set(desired.map(\.identifier)))
            try check()
            try JSONEncoder().encode(plan).write(to: paths.stateFile(id, "weekly"), options: .atomic)
            activePlugins[id] = name
            syncScheduler()
        } catch {
            let failure = error
            do {
                for request in old where !revoked.contains(id) { try await center.add(request) }
                try await removeExtras(id, keeping: revoked.contains(id) ? [] : Set(old.map(\.identifier)))
            } catch {
                throw PluginFailure("计划变更失败，无法确认已还原。请检查系统通知设置并重新保存。")
            }
            throw failure
        }
    }

    /// The saved plan doubles as a recovery record until the system confirms removal.
    func resumeCleanup(for items: [PluginListing]) {
        sounds.cleanupOrphans(keeping: Set(items.map(\.id)))
        syncEnabled(items)
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: paths.state.path) else { return }
        for file in files where file.hasSuffix(".weekly") {
            let id = String(file.dropLast(".weekly".count))
            guard PluginManifest.validID(id) else { continue }
            let item = items.first { $0.id == id }
            if item?.enabled == true && item?.manifest.capabilities.contains("notifications.weekly") == true { continue }
            Task { await revoke(id, erase: item == nil) }
        }
    }

    func revoke(_ id: String, erase: Bool) async {
        scheduler.stop(pluginID: id, previewOnly: false)
        activePlugins.removeValue(forKey: id)
        syncScheduler()
        if erase { sounds.eraseAll(for: id) }
        let file = paths.stateFile(id, "weekly")
        guard editing.contains(id) || FileManager.default.fileExists(atPath: file.path) else { return }
        if editing.contains(id) { revoked.insert(id) }
        let old = list(id)
        do {
            if erase || !old.rules.isEmpty {
                let plan = PluginPlan(zone: old.zone, rules: [], draft: erase ? [] : old.rules)
                try JSONEncoder().encode(plan).write(to: file, options: .atomic)
            }
        } catch { reportFailure?("保存停用状态失败。请核对插件数据。") }
        guard clearing.insert(id).inserted else { return }
        defer { clearing.remove(id) }
        do {
            try await removeExtras(id, keeping: [])
            if erase && FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        } catch { reportFailure?("有插件提醒尚未确认撤销，请检查系统通知。") }
    }
}
