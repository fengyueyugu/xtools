import AppKit
import ApplicationServices

enum ExternalHotkeyScan {
    private struct Reference {
        let action: String
        let chord: ShortcutChord
        let source: String
        let path: String
    }

    static func scan(app: ShortcutInstalledApp, layout: ShortcutKeyMap, report: inout ShortcutReport) {
        let id = app.id.lowercased(), owner = app.id
        var observed = Set<String>()
        func add(_ action: String, _ chord: ShortcutChord, _ source: String, _ path: String) {
            report.facts.insert(ShortcutFact(chord: chord, scope: .globalPreference, owner: owner,
                                             name: app.name, action: action, source: source, path: path))
            report.note(owner, source)
            observed.insert(action)
        }

        if id == "com.raycast.macos",
           let hotkey = ShortcutResource.preference("raycastGlobalHotkey", domain: owner) as? String {
            if let chord = raycast(hotkey) {
                add("显示 Raycast", chord, "Raycast 启动器偏好 · 注册状态未知", "raycastGlobalHotkey")
            } else if hotkey.isEmpty {
                observed.insert("显示 Raycast")
                report.note(owner, "Raycast 启动热键为空")
            }
        }
        if id == "org.pqrs.karabiner-elements.settings" {
            let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/karabiner/karabiner.json")
            if let data = ShortcutResource.data(file, limit: 4_194_304) {
                for rule in karabiner(data) {
                    add(rule.action, rule.chord, "Karabiner 当前配置 · 实际命中受规则约束", rule.detail)
                }
            }
        }

        let captureApps: Set<String> = ["com.tencent.xinwechat", "com.tencent.qq", "com.tencent.weworkmac",
            "cn.better365.ishot", "cn.better365.ishotpro", "com.electron.lark", "com.bytedance.macos.feishu",
            "com.getcleanshot.cleanshotx", "cc.ffitch.shottr", "cn.better365.betterandbetter"]
        if captureApps.contains(id) {
            let keys = CFPreferencesCopyKeyList(owner as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []
            let visible = report.trusted && !Task.isCancelled ? SettingsShortcuts.captureSettings(bundle: owner, layout: layout) : []
            for (action, chord) in visible {
                add(action, chord, "应用设置窗口实读 · 注册状态未知", "快捷键设置")
            }
            let liveActions = Set(visible.map { $0.0 })
            for key in keys {
                guard let action = screenshotPreferenceAction(key), !liveActions.contains(action),
                      let value = ShortcutResource.preference(key, domain: owner) else { continue }
                if let chord = preferenceChord(value, layout: layout) {
                    add(action, chord, "应用快捷键偏好 · 注册状态未知", key)
                } else if let text = value as? String, text.isEmpty {
                    observed.insert(action)
                    report.note(owner, "截屏快捷键偏好为空")
                }
            }
        }
        for item in references(for: id, layout: layout) where !observed.contains(item.action) {
            report.facts.insert(ShortcutFact(chord: item.chord, scope: .vendorDefault, owner: owner, name: app.name,
                                             action: item.action, source: item.source, path: item.path))
            report.referenceSources[owner, default: []].insert(item.source)
        }
    }

    // Defaults are discoverability hints for installed apps, never inclusion in the
    // live conflict count. The Tencent records are historical observations rather
    // than a claim that their current version retains the shortcut.
    private static func references(for id: String, layout: ShortcutKeyMap) -> [Reference] {
        func ref(_ key: String, _ mods: NSEvent.ModifierFlags, _ name: String, _ source: String, _ path: String) -> Reference? {
            guard let chord = layout.chord(key, modifiers: mods) else { return nil }
            return Reference(action: name, chord: chord, source: source, path: path)
        }
        switch id {
        case "com.tencent.xinwechat", "com.tencent.qq":
            // Recorded QQ / WeChat settings screenshots, including remapping:
            // https://www.crifan.com/mac_qq_screenshot_keep_control_command_a_set_to_1x_image_quality_but_not_take_effect/
            return [ref("a", [.control,.command], "截取屏幕", "旧版本配置示例 · 本机绑定待核验",
                        "设置 → 快捷键 → 截取屏幕（保留设置页后重新扫描）")].compactMap { $0 }
        case "cn.better365.ishot", "cn.better365.ishotpro":
            // https://www.better365.cn/h-col-106.html
            return [("a","截取屏幕"),("z","截图光标下的窗口"),("o","OCR 文字识别"),("r","带壳截图")]
                .compactMap { ref($0.0, .option, $0.1, "iShot 文档默认 · 本机绑定待核验", "iShot 设置 → 快捷键") }
        case "com.electron.lark", "com.bytedance.macos.feishu":
            // https://www.feishu.cn/hc/zh-CN/articles/319286513754
            return [ref("a", [.shift,.command], "截取屏幕", "飞书帮助中心默认 · 本机绑定待核验", "设置 → 快捷键")].compactMap { $0 }
        case "com.raycast.macos":
            // https://manual.raycast.com/settings
            return [ref(" ", .option, "显示 Raycast", "Raycast 文档默认 · 本机绑定待核验", "Settings → General → Raycast Hotkey")].compactMap { $0 }
        case "com.runningwithcrayons.alfred":
            // https://www.alfredapp.com/help/getting-started/cheatsheet/
            return [ref(" ", .option, "显示 Alfred", "Alfred 文档默认 · 本机绑定待核验", "Preferences → General → Alfred Hotkey")].compactMap { $0 }
        default: return []
        }
    }

    static func raycast(_ text: String) -> ShortcutChord? {
        let parts = text.components(separatedBy: "-")
        guard let last = parts.last, let code = UInt16(last), code < 128, parts.count > 1,
              let flags = modifiers(Array(parts.dropLast())) else { return nil }
        let chord = ShortcutChord(keyCode: code, modifiers: flags)
        return chord.isUsable ? chord : nil
    }

    private static func modifiers(_ parts: [String]) -> NSEvent.ModifierFlags? {
        var flags: NSEvent.ModifierFlags = []
        for part in parts {
            switch part.lowercased() {
            case "control","ctrl","⌃": flags.insert(.control)
            case "command","cmd","⌘": flags.insert(.command)
            case "option","alt","⌥": flags.insert(.option)
            case "shift","⇧": flags.insert(.shift)
            default: return nil
            }
        }
        return flags
    }

    static func screenshotPreferenceAction(_ key: String) -> String? {
        let normalized = key.lowercased().filter { $0.isLetter }
        let actions = ["screenshot":"截取屏幕", "screencapture":"截取屏幕", "capturescreen":"截取屏幕",
                       "capturearea":"截取屏幕", "capturewindow":"截图光标下的窗口", "capturefullscreen":"全屏截图"]
        for (token, action) in actions {
            for format in ["hotkey", "shortcut", "keyboardshortcut"] {
                for prefix in ["", "global"] where normalized == prefix + token + format || normalized == prefix + format + token {
                    return action
                }
            }
        }
        return nil
    }

    static func preferenceChord(_ raw: Any, layout: ShortcutKeyMap) -> ShortcutChord? {
        if let value = raw as? String { return displayedChord(value, layout: layout) }
        guard let fields = raw as? [String:Any] else { return nil }
        func integer(_ key: String) -> Int? {
            guard let n = fields[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  (0...Double(Int32.max)).contains(n.doubleValue), n.doubleValue == Double(n.intValue) else { return nil }
            return n.intValue
        }
        if let code = integer("carbonKeyCode"), let flags = integer("carbonModifiers") {
            return ShortcutKeyMap.carbon(code: code, mask: flags)
        }
        guard let code = integer("keyCode"), (0..<128).contains(code),
              let flags = integer("modifierFlags"),
              UInt(flags) & ~ShortcutChord.supportedModifiers.rawValue == 0 else { return nil }
        let chord = ShortcutChord(keyCode: UInt16(code), modifiers: .init(rawValue: UInt(flags)))
        return chord.isUsable && !chord.modifiers.isEmpty ? chord : nil
    }

    static func displayedChord(_ text: String, layout: ShortcutKeyMap) -> ShortcutChord? {
        guard !text.isEmpty, text.count <= 64 else { return nil }
        let normalized = text.replacingOccurrences(of: "⌘", with: " Command ")
            .replacingOccurrences(of: "⌃", with: " Control ").replacingOccurrences(of: "⇧", with: " Shift ")
            .replacingOccurrences(of: "⌥", with: " Option ")
        let words = normalized.split { $0.isWhitespace || $0 == "+" || $0 == "-" }.map(String.init)
        guard words.count > 1, let key = words.last, let flags = modifiers(Array(words.dropLast())) else { return nil }
        if let code = physicalSpecial[key.lowercased()] { return .init(keyCode: code, modifiers: flags) }
        guard key.count == 1 else { return nil }
        return layout.chord(key.lowercased(), modifiers: flags)
    }

    static let physicalSpecial: [String:UInt16] = [
        "space":49, "spacebar":49, "空格":49, "tab":48, "return":36, "enter":36, "escape":53, "esc":53,
        "delete":51, "left_arrow":123, "right_arrow":124, "down_arrow":125, "up_arrow":126,
        "f1":122,"f2":120,"f3":99,"f4":118,"f5":96,"f6":97,"f7":98,"f8":100,"f9":101,
        "f10":109,"f11":103,"f12":111,"f13":105,"f14":107,"f15":113,"f16":106,"f17":64,"f18":79,"f19":80,"f20":90
    ]

    private static let physicalANSI: [String:UInt16] = [
        "a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,"q":12,"w":13,"e":14,"r":15,"y":16,"t":17,
        "1":18,"2":19,"3":20,"4":21,"6":22,"5":23,"equal_sign":24,"9":25,"7":26,"hyphen":27,"8":28,"0":29,
        "close_bracket":30,"o":31,"u":32,"open_bracket":33,"i":34,"p":35,"l":37,"j":38,"quote":39,"k":40,
        "semicolon":41,"backslash":42,"comma":43,"slash":44,"n":45,"m":46,"period":47,"grave_accent_and_tilde":50
    ]

    struct Remap {
        let chord: ShortcutChord
        let action: String
        let detail: String
    }
    static func karabiner(_ data: Data) -> [Remap] {
        // Decode the documented trigger fields only; never decode per-action shell
        // commands, environment variables, workflow history, or arbitrary scripts.
        struct Config: Decodable {
            var profiles: [Profile]
            struct Profile: Decodable { var selected: Bool?; var complex_modifications: Complex? }
            struct Complex: Decodable { var rules: [Rule]? }
            struct Rule: Decodable { var manipulators: [Manipulator]? }
            struct Manipulator: Decodable { var type: String?; var from: Origin?; var to: [Output]?; var conditions: [Condition]? }
            struct Origin: Decodable { var key_code: String?; var modifiers: Mods? }
            struct Mods: Decodable { var mandatory, optional: [String]? }
            struct Output: Decodable { var key_code: String?; var modifiers: [String]? }
            struct Condition: Decodable { var type: String? }
        }
        guard let config = try? JSONDecoder().decode(Config.self, from: data),
              let active = config.profiles.first(where: { $0.selected == true }) else { return [] }
        var found: [Remap] = []
        for rule in active.complex_modifications?.rules ?? [] {
            for m in rule.manipulators ?? [] where m.type == "basic" {
                guard let origin = m.from, let key = origin.key_code,
                      let code = physicalANSI[key] ?? physicalSpecial[key] else { continue }
                let required = origin.modifiers?.mandatory ?? []
                let optional = origin.modifiers?.optional ?? []
                let generic: (String) -> String = { $0.replacingOccurrences(of: "left_", with: "").replacingOccurrences(of: "right_", with: "") }
                guard let flags = modifiers(required.map(generic)) else { continue }
                var combos = [flags]
                let extra = optional.contains("any") ? ["control","option","shift","command"] : optional.map(generic)
                for name in Set(extra) {
                    guard let option = modifiers([name]) else { continue }
                    combos += combos.filter { !$0.contains(option) }.map { $0.union(option) }
                }
                var restrictions: [String] = ["当前选中配置"]
                if (m.conditions?.isEmpty == false) { restrictions.append("存在生效条件") }
                if (optional + required).contains(where: { $0.hasPrefix("left_") || $0.hasPrefix("right_") }) { restrictions.append("区分左右修饰键") }
                var action = "执行键盘重映射规则"
                if let outputs = m.to, outputs.count == 1, let output = outputs.first, let name = output.key_code {
                    if (physicalANSI[name] ?? physicalSpecial[name]) != nil, modifiers((output.modifiers ?? []).map(generic)) != nil {
                        // Use the documented physical identifiers. ShortcutChord.displayName
                        // consults HIToolbox and is deliberately reserved for the UI thread.
                        let parts = (output.modifiers ?? []).map(generic) + [name]
                        action = "重映射到 " + parts.joined(separator: " + ")
                    } else if output.modifiers?.isEmpty != false {
                        action = "重映射到 " + name
                    }
                }
                found += combos.map { Remap(chord: .init(keyCode: code, modifiers: $0), action: action, detail: restrictions.joined(separator:" · ")) }
            }
        }
        return found
    }
}

// A private preference store can remain inaccessible even when the app exposes
// its configured accelerator in Settings. Inspect only an already-open keyboard
// settings pane. Never activate an app, open a settings pane, or read normal windows.
private enum SettingsShortcuts {
    private static let settingsTitles: Set<String> = ["设置","設定","偏好设置","偏好設定","settings","preferences",
        "微信设置","微信設定","微信偏好设置","wechat settings","qq设置","qq 设置","qq settings","企业微信设置"]
    private static let shortcutTitles: Set<String> = ["快捷键","快捷鍵","快捷键设置","快捷鍵設定","快捷按键","快捷按鍵",
        "shortcuts","keyboard shortcuts","hotkeys","shortcut settings"]
    private static let containers: Set<String> = ["AXWindow","AXGroup","AXSplitGroup","AXScrollArea","AXTabGroup","AXList",
        "AXScrollView","AXOutline","AXRow","AXTable","AXCell","AXToolbar","AXRadioGroup"]
    private static let actions: [String:String] = ["截取屏幕":"截取屏幕","截取螢幕":"截取屏幕","截图":"截取屏幕",
        "截圖":"截取屏幕","截屏":"截取屏幕","截取区域":"截取屏幕","截取屏幕截图":"截取屏幕","capture screen":"截取屏幕",
        "take a screenshot":"截取屏幕","screenshot":"截取屏幕","screen capture":"截取屏幕","capture area":"截取屏幕",
        "全屏截图":"全屏截图","capture fullscreen":"全屏截图","捕捉屏幕":"截取屏幕"]

    private static func attribute(_ key: String, _ node: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node,key as CFString,&value) == .success else { return nil }
        return value
    }
    private static func children(_ node: AXUIElement) -> [AXUIElement] {
        guard let list = attribute(kAXChildrenAttribute,node) as? [AXUIElement], list.count <= 100 else { return [] }
        return list
    }
    private static func title(_ node: AXUIElement) -> String {
        (attribute(kAXTitleAttribute,node) as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
    }
    private static func hasSelectedShortcutTab(_ window: AXUIElement, deadline: TimeInterval) -> Bool {
        var stack = [window], count = 0
        while let node = stack.popLast(), count < 180, ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled {
            count += 1
            let role = attribute(kAXRoleAttribute,node) as? String ?? ""
            if ["AXRadioButton","AXRow","AXTab","AXButton","AXCheckBox"].contains(role) {
                let label = title(node)
                if shortcutTitles.contains(label) &&
                    ((attribute(kAXSelectedAttribute,node) as? Bool == true) || (attribute(kAXValueAttribute,node) as? NSNumber)?.boolValue == true) {
                    return true
                }
            }
            if containers.contains(role) { stack.append(contentsOf: children(node)) }
        }
        return false
    }

    // A shortcut is attributed only when its action label and accelerator are
    // presented in the same small row. Never pair arbitrary neighboring rows.
    private static func readRows(_ window: AXUIElement, layout: ShortcutKeyMap, deadline: TimeInterval) -> [(String,ShortcutChord)] {
        var stack = [window], count = 0, rows: [(String,ShortcutChord)] = []
        while let node = stack.popLast(), count < 240, ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled {
            count += 1
            guard let role = attribute(kAXRoleAttribute,node) as? String, containers.contains(role) else { continue }
            let items = children(node)
            stack.append(contentsOf: items)
            guard (2...6).contains(items.count) else { continue }
            var names = Set<String>(), bindings = Set<ShortcutChord>()
            for child in items {
                guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { return rows }
                guard let childRole = attribute(kAXRoleAttribute,child) as? String,
                      ["AXStaticText","AXButton","AXPopUpButton"].contains(childRole) else { continue }
                var labels = [title(child)]
                // No access to editable fields, secure inputs, web areas, or document text.
                if childRole == "AXStaticText", let value = attribute(kAXValueAttribute,child) as? String, value.count <= 64 {
                    labels.append(value.trimmingCharacters(in:.whitespacesAndNewlines).lowercased())
                }
                for label in labels {
                    if let name = actions[label] { names.insert(name) }
                    if let chord = ExternalHotkeyScan.displayedChord(label, layout: layout) { bindings.insert(chord) }
                }
            }
            if names.count == 1, bindings.count == 1, let name = names.first, let chord = bindings.first { rows.append((name,chord)) }
        }
        return rows
    }

    static func captureSettings(bundle: String, layout: ShortcutKeyMap) -> [(String,ShortcutChord)] {
        guard let instance = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { return [] }
        let app = AXUIElementCreateApplication(instance.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.08)
        guard let windows = attribute(kAXWindowsAttribute,app) as? [AXUIElement] else { return [] }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.55
        for window in windows.prefix(16) where !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
            let label = title(window)
            if shortcutTitles.contains(label) || (settingsTitles.contains(label) && hasSelectedShortcutTab(window, deadline: deadline)) {
                return readRows(window, layout: layout, deadline: deadline)
            }
        }
        return []
    }
}
