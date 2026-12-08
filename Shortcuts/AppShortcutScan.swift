import AppKit
import ApplicationServices
import CoreServices

struct ShortcutRunningApp {
    let id: String
    let pid: pid_t
    let url: URL
    let name: String
}

struct ShortcutInstalledApp {
    let id: String
    let name: String
    let url: URL
    let info: [String: Any]
}

enum AppShortcutScan {
    static func inventory(running: [ShortcutRunningApp]) -> [ShortcutInstalledApp] {
        let fm = FileManager.default
        let roots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications",
                     "/System/Library/CoreServices/Applications"]
        var candidates = running.map(\.url)
        candidates.append(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        for path in roots {
            guard let files = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in files {
                if url.pathExtension.lowercased() == "app" { candidates.append(url); files.skipDescendants() }
            }
        }
        // Include applications installed outside standard roots if the volume is indexed by Spotlight.
        if !Task.isCancelled, let query = MDQueryCreate(nil, "kMDItemContentType == 'com.apple.application-bundle'" as CFString, nil, nil),
           MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) {
            for i in 0..<MDQueryGetResultCount(query) {
                guard let result = MDQueryGetResultAtIndex(query, i) else { continue }
                let item = Unmanaged<MDItem>.fromOpaque(result).takeUnretainedValue()
                if let path = MDItemCopyAttribute(item, kMDItemPath) as? String,
                   !path.contains("/Contents/"), !path.contains("/.Trash/") {
                    candidates.append(URL(fileURLWithPath: path))
                }
            }
        }
        var seen = Set<String>(), apps: [ShortcutInstalledApp] = []
        for url in candidates {
            if Task.isCancelled { break }
            guard let info = ShortcutResource.plist(url.appendingPathComponent("Contents/Info.plist")) as? [String:Any],
                  let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty,
                  info["LSBackgroundOnly"] as? Bool != true, seen.insert(bundleID).inserted else { continue }
            let name = fm.displayName(atPath: url.path)
            let display = name.hasSuffix(".app") ? String(name.dropLast(4)) : name
            apps.append(ShortcutInstalledApp(id:bundleID,name:display,url:url,info:info))
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func archivedMenus(for app: ShortcutInstalledApp) -> [ArchivedMenuShortcut] {
        let base = app.url.appendingPathComponent("Contents/Resources")
        var stems: [String] = [], roots = [base]
        for key in ["NSMainNibFile","NSMainStoryboardFile"] {
            if let stem = app.info[key] as? String, !stem.isEmpty,
               !stem.contains("/"), stem != ".." { stems.append((stem as NSString).deletingPathExtension) }
        }
        for loc in ["Base", "zh-Hans", "zh_CN", "en", "English"] {
            roots.append(base.appendingPathComponent(loc + ".lproj"))
        }
        let names = Set(stems + ["MainMenu"])
        var files: [URL] = []
        for stem in names {
            for root in roots {
                let menu = root.appendingPathComponent(stem + ".nib")
                if FileManager.default.fileExists(atPath: menu.path) {
                    files.append(menu)
                    break
                }
            }
        }
        if let storyboard = app.info["NSMainStoryboardFile"] as? String, !storyboard.contains("/") {
            for root in roots {
                let directory = root.appendingPathComponent((storyboard as NSString).deletingPathExtension + ".storyboardc")
                let nibs = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
                files += nibs.filter { $0.lastPathComponent.localizedCaseInsensitiveContains("menu") && $0.pathExtension == "nib" }
            }
        }
        var rows: [ArchivedMenuShortcut] = []
        for file in Set(files) {
            let name = file.deletingPathExtension().lastPathComponent
            let bytes = ShortcutResource.data(file) ?? ShortcutResource.data(file.appendingPathComponent("keyedobjects.nib"))
            if let bytes, let found = MenuArchive.read(bytes, chinese: ShortcutResource.localizedTable(base, base:name)) {
                rows += found
            }
        }
        return rows
    }

    static func scan(app: ShortcutInstalledApp, layout: ShortcutKeyMap, common: [String:String],
                     report: inout ShortcutReport) {
        report.appNames[app.id] = app.name
        let overrides = ShortcutResource.preference("NSUserKeyEquivalents", domain:app.id) as? [String:String] ?? [:]
        let known = common.merging(overrides) { _, local in local }
        let menus = archivedMenus(for: app)
        for row in menus {
            let flags = NSEvent.ModifierFlags(rawValue:row.flags)
            let custom = known[row.title] ?? known[row.originalTitle]
            let chord = custom.map { layout.equivalent($0) } ?? layout.chord(row.key, modifiers:flags)
            guard let chord else { continue }
            let source = custom == nil ? "内置菜单资源" : "自定义菜单快捷键"
            report.facts.insert(ShortcutFact(chord:chord,scope:.app,owner:app.id,name:app.name,
                action:ShortcutResource.label(row.title),source:source,path:row.parentTitle.map(ShortcutResource.label) ?? ""))
            report.note(app.id, source)
        }
        if !menus.isEmpty { report.staticCount += 1 }
        for (title,spec) in overrides {
            if let chord = layout.equivalent(spec) {
                report.note(app.id, "用户设置")
                if !report.facts.contains(where: { $0.owner == app.id && $0.chord == chord && $0.action == ShortcutResource.label(title) }) {
                    report.facts.insert(ShortcutFact(chord:chord,scope:.app,owner:app.id,name:app.name,
                        action:ShortcutResource.label(title),source:"用户设置 · 匹配菜单时生效"))
                }
            }
        }
        let keys = CFPreferencesCopyKeyList(app.id as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? []
        for key in keys where key.hasPrefix("KeyboardShortcuts_") {
            guard let raw = ShortcutResource.preference(key, domain:app.id) as? String,
                  let data = raw.data(using:.utf8), data.count < 512,
                  let entry = try? JSONSerialization.jsonObject(with:data) as? [String:Int],
                  let code = entry["carbonKeyCode"], let flags = entry["carbonModifiers"],
                  let chord = ShortcutKeyMap.carbon(code:code,mask:flags) else { continue }
            report.facts.insert(ShortcutFact(chord:chord,scope:.globalPreference,owner:app.id,name:app.name,
                action:ShortcutResource.label(String(key.dropFirst("KeyboardShortcuts_".count))),
                source:"KeyboardShortcuts 用户配置 · 注册状态未知"))
            report.note(app.id, "全局快捷键配置")
        }
    }
}

enum LiveShortcutMenus {
    private static func attr(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success ? value : nil
    }
    static func scan(_ app: ShortcutRunningApp, map: ShortcutKeyMap, report: inout ShortcutReport) {
        let root = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(root, 0.10)
        guard let value = attr(root,kAXMenuBarAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return }
        let menu = value as! AXUIElement
        var stack: [(AXUIElement,String)] = [(menu, "")], count = 0
        let keys = [kAXRoleAttribute, kAXTitleAttribute, kAXMenuItemCmdCharAttribute,
                    kAXMenuItemCmdVirtualKeyAttribute, kAXMenuItemCmdModifiersAttribute, kAXChildrenAttribute] as CFArray
        let deadline = ProcessInfo.processInfo.systemUptime + 1
        var inspected = false
        while !stack.isEmpty, count < 1600, ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled {
            let (node, path) = stack.removeLast()
            count += 1
            AXUIElementSetMessagingTimeout(node, 0.10)
            var answer: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(node, keys, [], &answer) == .success,
                  let values = answer as? [Any], values.count == 6 else { continue }
            let title = values[1] as? String ?? ""
            let role = values[0] as? String ?? ""
            let key = values[2] as? String ?? ""
            let code = (values[3] as? NSNumber)?.intValue
            if role == kAXMenuItemRole, !title.isEmpty, let mods = (values[4] as? NSNumber)?.intValue,
               !key.isEmpty || (code ?? 0) > 0 {
                var flags: NSEvent.ModifierFlags = []
                if mods & 8 == 0 { flags.insert(.command) }
                if mods & 1 != 0 { flags.insert(.shift) }
                if mods & 2 != 0 { flags.insert(.option) }
                if mods & 4 != 0 { flags.insert(.control) }
                let chord: ShortcutChord?
                if let code, (0..<128).contains(code) { chord = ShortcutChord(keyCode:UInt16(code),modifiers:flags) }
                else { chord = map.chord(key.lowercased(),modifiers:flags) }
                if let chord {
                    report.facts.insert(ShortcutFact(chord:chord,scope:.app,owner:app.id,name:app.name,
                        action:ShortcutResource.label(title),source:"运行中菜单",path:path))
                }
            }
            if role == kAXMenuItemRole || role == kAXMenuBarItemRole { inspected = true }
            if let kids = values[5] as? [AXUIElement] {
                let childPath = title.isEmpty || role == kAXMenuRole ? path : [path,ShortcutResource.label(title)].filter { !$0.isEmpty }.joined(separator:" › ")
                stack += kids.prefix(1600 - min(1600,stack.count)).reversed().map { ($0,childPath) }
            }
        }
        if inspected {
            report.liveCount += 1
            report.note(app.id, stack.isEmpty ? "运行中菜单" : "部分运行中菜单")
        }
        if !stack.isEmpty { report.bound = true }
    }
}
