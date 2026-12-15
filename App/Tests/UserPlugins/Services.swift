import Foundation
import UserNotifications

@MainActor final class FakeNotifications: PluginNotificationCenter {
    var stored: [String: UNNotificationRequest] = [:]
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
    }
}
