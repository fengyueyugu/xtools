import AppKit

extension ShortcutKeyMap {
    /// Shortcut strings used by VS Code extensions, Electron accelerators and IDE keymaps.
    func namedChord(_ string: String) -> ShortcutChord? {
        let raw = string.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = raw.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else { return nil }
        var key = parts.removeLast()
        if key.isEmpty && parts.last == "" { parts.removeLast(); key = "+" }
        var mods: NSEvent.ModifierFlags = []
        for part in parts {
            switch part {
            case "cmd","command","meta","super","cmdorctrl","commandorcontrol","m1": mods.insert(.command)
            case "ctrl","control","m4": mods.insert(.control)
            case "alt","option","opt","m3": mods.insert(.option)
            case "shift","m2": mods.insert(.shift)
            default: return nil
            }
        }
        if key.count == 1 { return chord(key, modifiers: mods) }
        let specials: [String: UInt16] = [
            "tab":48,"space":49,"spacebar":49,"backspace":51,"delete":117,"del":117,
            "escape":53,"esc":53,"enter":36,"return":36,"arrowleft":123,"left":123,"arrowright":124,"right":124,
            "arrowdown":125,"down":125,"arrowup":126,"up":126,"home":115,"end":119,"pageup":116,"pagedown":121,
            "numpad0":82,"numpad1":83,"numpad2":84,"numpad3":85,"numpad4":86,"numpad5":87,"numpad6":88,
            "numpad7":89,"numpad8":91,"numpad9":92,"numpad_enter":76,"numpad_add":69,"numpad_subtract":78,
            "numpad_multiply":67,"numpad_divide":75,"numpad_decimal":65
        ]
        if let code = specials[key] { return ShortcutChord(keyCode:code,modifiers:mods) }
        if key.hasPrefix("f"), let f = Int(key.dropFirst()), (1...20).contains(f),
           let scalar = UnicodeScalar(0xf703 + f) { return chord(String(scalar),modifiers:mods) }
        // Bracketed VS Code scan codes represent US hardware positions independently of the active layout.
        if key.hasPrefix("["), key.hasSuffix("]") {
            let scan = String(key.dropFirst().dropLast())
            let codes: [String: UInt16] = ["a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,
                "b":11,"q":12,"w":13,"e":14,"r":15,"y":16,"t":17,"1":18,"2":19,"3":20,"4":21,"6":22,
                "5":23,"9":25,"7":26,"8":28,"0":29,"o":31,"u":32,"i":34,"p":35,"l":37,"j":38,"k":40,
                "n":45,"m":46,"minus":27,"equal":24,"bracketleft":33,"bracketright":30,"comma":43,
                "period":47,"slash":44,"backslash":42,"semicolon":41,"quote":39,"backquote":50]
            let name = scan.hasPrefix("key") ? String(scan.dropFirst(3)) : (scan.hasPrefix("digit") ? String(scan.dropFirst(5)) : scan)
            if let code = codes[name] ?? specials[name] { return ShortcutChord(keyCode:code,modifiers:mods) }
        }
        return nil
    }
}

enum EditorShortcutScan {
    struct Rule {
        let keys: [ShortcutChord]
        let spec: String
        let command: String
        let label: String
        let condition: String
        let source: String
    }
    private static func json(_ url: URL) -> Any? {
        guard let data = ShortcutResource.data(url) else { return nil }
        return try? JSONSerialization.jsonObject(with:data,options:.json5Allowed)
    }
    private static func directory(_ root: URL, _ name: String) -> [URL] {
        let url = root.appendingPathComponent(name, isDirectory:true)
        return (try? FileManager.default.contentsOfDirectory(at:url,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? []
    }
    private static func safe(_ s: String) -> Bool {
        !s.isEmpty && s != "." && s != ".." && !s.contains("/") && !s.contains("\0")
    }
    private static func normalized(_ condition: String) -> Set<String> {
        // Preserve case, quoted strings and regex interiors. VS Code removal rules use implication.
        Set(condition.components(separatedBy:"&&").map { $0.trimmingCharacters(in:.whitespacesAndNewlines) })
    }
    private static func covers(_ wider: String, _ narrower: String) -> Bool {
        if wider.isEmpty || wider == "true" || wider == narrower { return true }
        guard !narrower.isEmpty, !wider.contains("||"), !narrower.contains("||"),
              !wider.contains("("), !narrower.contains("(") else { return false }
        return normalized(wider).isSubset(of:normalized(narrower))
    }
    static func merged(defaults: [Rule], overrides: [Rule]) -> [Rule] {
        let removals = overrides.filter { $0.command.hasPrefix("-") }
        var result = defaults.filter { declared in
            !removals.contains { removal in
                declared.command == String(removal.command.dropFirst()) &&
                declared.keys.starts(with:removal.keys) && covers(removal.condition,declared.condition)
            }
        }
        for rule in overrides where !rule.command.hasPrefix("-") && !rule.keys.isEmpty {
            // Later rules win in the same context, including an empty command explicitly unbinding a key.
            result.removeAll { $0.keys == rule.keys && covers(rule.condition, $0.condition) }
            if !rule.command.isEmpty { result.append(rule) }
        }
        return result
    }
    private static func rule(_ item: [String:Any], labels: [String:String], source: String,
                             map: ShortcutKeyMap) -> Rule? {
        guard let command = item["command"] as? String else { return nil }
        let spec = (item["mac"] as? String ?? item["key"] as? String ?? "").lowercased()
        let sequence = spec.split(whereSeparator:\.isWhitespace).map(String.init)
        let keys = sequence.compactMap(map.namedChord)
        guard sequence.count == keys.count, !keys.isEmpty || command.hasPrefix("-") else { return nil }
        let when = (item["when"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        if !when.contains("||"), !normalized(when).isDisjoint(with:["isWindows","isLinux","!isMac","false"]) { return nil }
        return Rule(keys:keys,spec:spec,command:command,label:labels[command] ?? command,
                    condition:when,source:source)
    }
    static func scan(app: ShortcutInstalledApp, layout: ShortcutKeyMap, report: inout ShortcutReport,
                     home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let base = app.url.appendingPathComponent("Contents/Resources/app")
        guard let product = json(base.appendingPathComponent("product.json")) as? [String:Any],
              product["darwinBundleIdentifier"] as? String == app.id,
              let userName = product["nameShort"] as? String, safe(userName),
              let dataFolder = product["dataFolderName"] as? String, safe(dataFolder) else { return }
        let user = home.appendingPathComponent("Library/Application Support/\(userName)/User")
        let extHome = home.appendingPathComponent(dataFolder + "/extensions")
        let installed = json(extHome.appendingPathComponent("extensions.json")) as? [[String:Any]] ?? []
        let languagePack = installed.first { row in
            ((row["identifier"] as? [String:Any])?["id"] as? String)?.lowercased() == "ms-ceintl.vscode-language-pack-zh-hans"
        }.flatMap { $0["relativeLocation"] as? String }.flatMap { safe($0) ? extHome.appendingPathComponent($0 + "/translations/extensions") : nil }
        var packages = directory(base, "extensions").map { ($0, "内置扩展") }
        packages += installed.compactMap { row in
            guard let name = row["relativeLocation"] as? String, safe(name) else { return nil }
            return (extHome.appendingPathComponent(name), "已安装扩展")
        }
        var labels: [String:String] = [:], defaults: [Rule] = []
        for (folder, scope) in packages {
            if Task.isCancelled { return }
            guard let manifest = json(folder.appendingPathComponent("package.json")) as? [String:Any],
                  let adds = manifest["contributes"] as? [String:Any],
                  let name = manifest["name"] as? String else { continue }
            let packageID = (manifest["publisher"] as? String ?? "vscode") + "." + name
            let lang = languagePack.flatMap { safe(packageID) ? json($0.appendingPathComponent(packageID + ".i18n.json")) as? [String:Any] : nil }
            let table = (json(folder.appendingPathComponent("package.nls.zh-cn.json")) as? [String:String]) ??
                ((lang?["contents"] as? [String:Any])?["package"] as? [String:String]) ??
                (json(folder.appendingPathComponent("package.nls.json")) as? [String:String]) ?? [:]
            let commands = adds["commands"] as? [[String:Any]] ?? (adds["commands"] as? [String:Any]).map { [$0] } ?? []
            for command in commands {
                guard let id = command["command"] as? String,
                      let raw = command["title"] as? String ?? (command["title"] as? [String:Any])?["value"] as? String else { continue }
                labels[id] = raw.hasPrefix("%") && raw.hasSuffix("%") ? (table[String(raw.dropFirst().dropLast())] ?? id) : raw
            }
            let declarations = adds["keybindings"] as? [[String:Any]] ?? (adds["keybindings"] as? [String:Any]).map { [$0] } ?? []
            defaults += declarations.compactMap { rule($0,labels:labels,source:scope + " · " + packageID,map:layout) }
        }
        func overrides(in file: URL, profile: String) -> [Rule] {
            guard let items = json(file) as? [[String:Any]] else { return [] }
            return items.compactMap { rule($0,labels:labels,source:"用户 keybindings.json · " + profile,map:layout) }
        }
        func add(_ rules: [Rule], profile: String) {
            for r in rules {
                guard let key = r.keys.first else { continue }
                let context = [profile, r.keys.count > 1 ? "完整按键序列 " + r.spec : "", r.condition].filter { !$0.isEmpty }.joined(separator:" · ")
                report.facts.insert(.init(chord:key,scope:r.source.hasPrefix("用户") ? .app : .declaration,owner:app.id,name:app.name,action:ShortcutResource.label(labels[r.command] ?? r.label),
                    source:r.source,path:context))
            }
            if !rules.isEmpty { report.note(app.id,"编辑器条件绑定") }
        }
        let custom = overrides(in:user.appendingPathComponent("keybindings.json"),profile:"默认配置")
        add(merged(defaults:defaults,overrides:custom),profile:"默认配置")
        for folder in directory(user,"profiles") {
            let profile = folder.lastPathComponent
            let changes = overrides(in:folder.appendingPathComponent("keybindings.json"),profile:profile)
            guard !changes.isEmpty else { continue }
            add(merged(defaults:[],overrides:changes),profile:"配置文件 " + profile + " · 选用状态未知")
        }
    }
}
