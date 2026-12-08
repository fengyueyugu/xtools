import AppKit
import ApplicationServices
import CoreServices

struct ShortcutRunningApp: Hashable {
    let id: String
    let pid: pid_t
    let url: URL
    let name: String
    var policy: NSApplication.ActivationPolicy = .regular
}

struct ShortcutInstalledApp {
    let id: String
    let name: String
    let url: URL
    let info: [String: Any]
}

enum AppShortcutScan {
    private static let applicationRoots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications",
                                           "/System/Library/CoreServices/Applications"]

    private static func discoverInstalledApps() -> [URL] {
        let fm = FileManager.default, roots = applicationRoots
        var candidates: [URL] = []
        candidates.append(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        for path in roots {
            guard let files = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in files {
                if Task.isCancelled { return [] }
                if url.pathExtension.lowercased() == "app" { candidates.append(url); files.skipDescendants() }
            }
        }
        candidates += ShortcutScanLocations.additionalApps()
        // Include applications installed outside standard roots if the volume is indexed by Spotlight.
        if !Task.isCancelled, let query = MDQueryCreate(nil, "kMDItemContentType == 'com.apple.application-bundle'" as CFString, nil, nil),
           MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) {
            for i in 0..<MDQueryGetResultCount(query) {
                if Task.isCancelled { return [] }
                guard let result = MDQueryGetResultAtIndex(query, i) else { continue }
                let item = Unmanaged<MDItem>.fromOpaque(result).takeUnretainedValue()
                if let path = MDItemCopyAttribute(item, kMDItemPath) as? String,
                   !path.contains("/Contents/"), !path.contains("/.Trash/") {
                    candidates.append(URL(fileURLWithPath: path))
                }
            }
        }
        return candidates
    }

    static func inventory(running: [ShortcutRunningApp], scope: ShortcutSearchScope, report: inout ShortcutReport,
                          discoverInstalled: (() -> [URL])? = nil) -> [ShortcutInstalledApp] {
        let fm = FileManager.default, roots = applicationRoots
        let processes = Dictionary(running.map { ($0.id,$0) }, uniquingKeysWith: { first,_ in first })
        let runningIDs = Set(processes.keys)
        var candidates = running.map(\.url)
        if scope == .all { candidates += (discoverInstalled ?? discoverInstalledApps)() }
        var seen = Set<String>(), seenPath = Set<String>(), apps: [ShortcutInstalledApp] = []
        for url in candidates {
            if Task.isCancelled { break }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            guard seenPath.insert(resolved.path).inserted else { continue }
            guard !resolved.path.contains("/Contents/"), !resolved.path.contains("/.Trash/"),
                  let info = ShortcutResource.plist(url.appendingPathComponent("Contents/Info.plist")) as? [String:Any],
                  let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty,
                  (runningIDs.contains(bundleID) || info["LSBackgroundOnly"] as? Bool != true),
                  (scope == .all || processes[bundleID] != nil),
                  (info["CFBundlePackageType"] as? String == "APPL" || info["CFBundlePackageType"] == nil ||
                   roots.contains(where: { resolved.path.hasPrefix($0+"/") }) || runningIDs.contains(bundleID) || bundleID == "com.apple.finder"),
                  let exe = info["CFBundleExecutable"] as? String, exe == (exe as NSString).lastPathComponent,
                  fm.isExecutableFile(atPath:url.appendingPathComponent("Contents/MacOS/"+exe).path) else {
                report.excludedBundles += 1; continue
            }
            guard seen.insert(bundleID).inserted else { report.duplicateCopies += 1; continue }
            if scope == .running {
                switch processes[bundleID]?.policy {
                case .regular: report.appKinds[bundleID] = "运行中应用"
                case .accessory: report.appKinds[bundleID] = "菜单栏或辅助应用"
                default: report.appKinds[bundleID] = "独立后台应用"
                }
            } else if roots.contains(where: { resolved.path.hasPrefix($0+"/") }) {
                report.appKinds[bundleID] = "应用目录"
            } else if resolved.path.hasPrefix("/System/Library/") { report.appKinds[bundleID] = "系统组件" }
            else if resolved.path.hasPrefix("/Library/Developer/") || resolved.path.contains("/DerivedData/") ||
                        resolved.path.contains("/build/") || resolved.path.contains("/Build/") {
                report.appKinds[bundleID] = "开发或构建目录"
            } else { report.appKinds[bundleID] = "其他位置" }
            let name = fm.displayName(atPath: url.path)
            let display = name.hasSuffix(".app") ? String(name.dropLast(4)) : name
            apps.append(ShortcutInstalledApp(id:bundleID,name:display,url:url,info:info))
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func archivedMenus(for app: ShortcutInstalledApp) -> [ArchivedMenuShortcut] {
        let primary = app.url.appendingPathComponent("Contents/Resources")
        let fm = FileManager.default
        let executable = app.info["CFBundleExecutable"] as? String ?? ""
        let frameworks = app.url.appendingPathComponent("Contents/Frameworks")
        let brandedRoots = ((try? fm.contentsOfDirectory(at:frameworks,includingPropertiesForKeys:nil)) ?? [])
            .filter { !executable.isEmpty && $0.pathExtension == "framework" &&
                $0.deletingPathExtension().lastPathComponent.lowercased().hasPrefix(executable.lowercased()) }
            .map { $0.appendingPathComponent("Resources") }
        var all: [ArchivedMenuShortcut] = []
        for base in [primary] + brandedRoots {
            if Task.isCancelled { break }
            let localeRoots = ["zh-Hans","zh_CN","zh-Hans-CN","Chinese","zh_TW","Base","en","English"]
                .map { base.appendingPathComponent($0 + ".lproj") } + [base]
            var menus: [String:URL] = [:]
            let declared = app.info["NSMainNibFile"] as? String ?? ""
            let stem = (declared as NSString).deletingPathExtension
            for root in localeRoots {
                let files = (try? fm.contentsOfDirectory(at:root,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? []
                for file in files where file.pathExtension == "nib" {
                    let name = file.deletingPathExtension().lastPathComponent
                    let lower = name.lowercased()
                    guard name == stem || lower.contains("mainmenu") || lower == "applicationmenu" ||
                            lower == (executable.lowercased() + "menu") else { continue }
                    if menus[name] == nil { menus[name] = file }
                }
                for board in files where board.pathExtension == "storyboardc" {
                    let metadata = ShortcutResource.plist(board.appendingPathComponent("Info.plist")) as? [String:Any]
                    let declared = metadata?["NSStoryboardMainMenu"] as? String ?? "MainMenu"
                    let nib = (metadata?["NSViewControllerIdentifiersToNibNames"] as? [String:String])?[declared] ?? declared
                    guard nib == (nib as NSString).lastPathComponent, !nib.isEmpty else { continue }
                    let id = board.lastPathComponent + "/" + nib
                    if menus[id] == nil {
                        let file = board.appendingPathComponent(nib + ".nib")
                        if fm.fileExists(atPath:file.path) { menus[id] = file }
                    }
                }
            }
            for file in menus.values {
                let name = file.deletingPathExtension().lastPathComponent
                let bytes = ShortcutResource.data(file) ?? ShortcutResource.data(file.appendingPathComponent("keyedobjects.nib"))
                guard let bytes else { continue }
                var translations = ShortcutResource.localizedTable(base,base:name)
                if file.deletingLastPathComponent().pathExtension == "storyboardc" {
                    let board = file.deletingLastPathComponent().deletingPathExtension().lastPathComponent
                    translations.merge(ShortcutResource.localizedTable(base,base:board)) { existing,_ in existing }
                }
                if let entries = MenuArchive.read(bytes,chinese:translations) { all += entries }
            }
        }
        return all
    }

    static func scan(app: ShortcutInstalledApp, layout: ShortcutKeyMap, common: [String:String],
                     report: inout ShortcutReport) {
        report.appNames[app.id] = app.name
        ExternalHotkeyScan.scan(app:app,layout:layout,report:&report)
        EditorShortcutScan.scan(app:app,layout:layout,report:&report)
        ElectronMenuScan.scan(app:app,layout:layout,report:&report)
        IDEShortcuts.scan(app:app,layout:layout,report:&report)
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
        if !menus.isEmpty { report.staticApps.insert(app.id) }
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
    static func scan(_ app: ShortcutRunningApp, map: ShortcutKeyMap, seconds: Double, nodeLimit: Int, report: inout ShortcutReport) {
        let root = AXUIElementCreateApplication(app.pid)
        AXUIElementSetMessagingTimeout(root, 0.10)
        var stack: [(AXUIElement,String)] = []
        for name in [kAXExtrasMenuBarAttribute, kAXMenuBarAttribute] {
            guard let value = attr(root,name), CFGetTypeID(value) == AXUIElementGetTypeID() else { continue }
            stack.append((value as! AXUIElement, name == kAXExtrasMenuBarAttribute ? "菜单栏附加项" : ""))
        }
        guard !stack.isEmpty else { return }
        var count = 0
        let keys = [kAXRoleAttribute, kAXTitleAttribute, kAXMenuItemCmdCharAttribute,
                    kAXMenuItemCmdVirtualKeyAttribute, kAXMenuItemCmdModifiersAttribute, kAXChildrenAttribute] as CFArray
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        var inspected = false
        while !stack.isEmpty, count < nodeLimit, ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled {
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
            if role == kAXMenuItemRole { inspected = true }
            if let kids = values[5] as? [AXUIElement] {
                let childPath = title.isEmpty || role == kAXMenuRole ? path : [path,ShortcutResource.label(title)].filter { !$0.isEmpty }.joined(separator:" › ")
                stack += kids.prefix(nodeLimit - min(nodeLimit,stack.count)).reversed().map { ($0,childPath) }
            }
        }
        if inspected {
            report.liveApps.insert(app.id)
            report.note(app.id, stack.isEmpty ? "运行中菜单" : "部分运行中菜单")
        }
        if !stack.isEmpty { report.incompleteApps.insert(app.id) }
    }
}
