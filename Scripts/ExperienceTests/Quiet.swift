import AppKit

extension ExperienceTests {
    static func quietApps() {
        let name = "xtools.selectiontest." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        var now = Date(timeIntervalSince1970: 500)
        let rules = SelectionRules(defaults: defaults, now: { now })
        rules.update("demo.reader", option: true)
        check(!rules.allows("demo.reader", modifiers: []) && rules.allows("demo.reader", modifiers: .option), "按应用限制划词修饰键")
        rules.pause("demo.reader")
        check(!rules.allows("demo.reader", modifiers: .option) && rules.allows("demo.other", modifiers: []), "只暂停选定的应用")
        now.addTimeInterval(3599)
        let restored = SelectionRules(defaults: defaults, now: { now })
        check(restored.paused("demo.reader"), "暂停跨重启生效")
        now.addTimeInterval(1)
        check(!restored.paused("demo.reader") && !restored.allows("demo.reader", modifiers: []), "到期保留原有修饰键偏好")
        restored.reset("demo.reader")
        check(restored.allows("demo.reader", modifiers: []) && restored.apps.isEmpty, "解除应用偏好")
        check(!FanController.needsSamples(visible: false, controlling: false), "遮挡时停止纯展示读数")
        check(FanController.needsSamples(visible: true, controlling: false), "页面出现时恢复读数")
        check(FanController.needsSamples(visible: false, controlling: true), "控制期间不能因遮挡中断监测")
    }
}
