import AppKit
import Carbon

enum ShortcutSearchScope: String, CaseIterable, Hashable {
    case running = "运行中"
    case all = "全部应用"
}

enum ShortcutScope: String, CaseIterable {
    case system = "系统全局", globalPreference = "应用全局配置", app = "前台应用", services = "服务与快速操作", vendorDefault = "产品与历史参考", declaration = "应用内置声明", text = "文本编辑", gestureOutput = "手势输出"
    var global: Bool { self == .system || self == .globalPreference }
}

struct ShortcutFact: Hashable {
    var chord: ShortcutChord
    var scope: ShortcutScope
    var owner: String
    var name: String
    var action: String
    var source: String
    var path: String = ""
    var localTarget: ShortcutReviewTarget? = nil
}

struct ShortcutReport {
    var facts: Set<ShortcutFact> = []
    var appNames: [String: String] = [:]
    var sources: [String: Set<String>] = [:]
    var unavailable: [String: String] = [:]
    var referenceSources: [String:Set<String>] = [:]
    var appKinds: [String:String] = [:]
    var duplicateCopies = 0
    var excludedBundles = 0
    var deep = false
    var runningIDs: Set<String> = []
    var trusted = false
    var staticApps: Set<String> = []
    var liveApps: Set<String> = []
    var incompleteApps: Set<String> = []
    var staticCount: Int { staticApps.count }
    var liveCount: Int { liveApps.count }
    var symbolicCount = 0
    var bound: Bool { !incompleteApps.isEmpty }

    mutating func note(_ appID: String, _ source: String) { sources[appID, default: []].insert(source) }
}

/// Capture the layout on the main thread. Resource/AX workers thereafter operate only on immutable data.
struct ShortcutKeyMap: Equatable {
    private var chars: [String: ShortcutChord] = [:]
    init() {
        if let input = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
           let prop = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData),
           let bytes = CFDataGetBytePtr(Unmanaged<CFData>.fromOpaque(prop).takeUnretainedValue()) {
            let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
            let type = UInt32(LMGetKbdType())
            // ANSI/ISO/JIS text keys before the numeric keypad. Unshifted values get precedence.
            for shifted in [false, true] {
                for code in (Array(0...50) + [93,94,95,102]) {
                    var dead: UInt32 = 0, length = 0
                    var out = [UniChar](repeating: 0, count: 8)
                    let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay),
                        shifted ? 2 : 0, type, OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, out.count, &length, &out)
                    guard status == noErr, length > 0 else { continue }
                    let character = String(utf16CodeUnits: out, count: length)
                    if chars[character] == nil {
                        chars[character] = ShortcutChord(keyCode: UInt16(code), modifiers: shifted ? .shift : [])
                    }
                }
            }
        }
        let special: [UInt32: UInt16] = [8:51, 9:48, 13:36, 27:53, 32:49, 127:51, 0xf700:126,
            0xf701:125, 0xf702:123, 0xf703:124, 0xf728:117, 0xf729:115, 0xf72b:119, 0xf72c:116, 0xf72d:121]
        for (scalar, code) in special { chars[String(UnicodeScalar(scalar)!)] = ShortcutChord(keyCode: code, modifiers: []) }
        for (index, code) in [122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90].enumerated() {
            chars[String(UnicodeScalar(0xf704 + index)!)] = ShortcutChord(keyCode: UInt16(code), modifiers: [])
        }
    }

    func chord(_ key: String, modifiers: NSEvent.ModifierFlags) -> ShortcutChord? {
        guard !modifiers.contains(.function), let mapped = chars[key] else { return nil }
        return ShortcutChord(keyCode: mapped.keyCode, modifiers: modifiers.union(mapped.modifiers))
    }

    func equivalent(_ string: String) -> ShortcutChord? {
        guard let key = string.last else { return nil }
        let symbols: [Character: NSEvent.ModifierFlags] = ["@": .command, "$": .shift, "~": .option, "^": .control]
        var flags: NSEvent.ModifierFlags = []
        for prefix in string.dropLast() {
            guard let flag = symbols[prefix] else { return nil }
            flags.insert(flag)
        }
        return chord(String(key), modifiers: flags)
    }

    static func carbon(code: Int, mask: Int) -> ShortcutChord? {
        let mapper: [(Int, NSEvent.ModifierFlags)] = [(cmdKey,.command),(shiftKey,.shift),(optionKey,.option),(controlKey,.control)]
        let supported = mapper.reduce(0) { $0 | $1.0 }
        guard (0..<128).contains(code), mask & ~supported == 0 else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for (bit, flag) in mapper where mask & bit != 0 { flags.insert(flag) }
        return ShortcutChord(keyCode: UInt16(code), modifiers: flags)
    }
}

enum ShortcutResource {
    static func data(_ url: URL, limit: Int = 8_388_608) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= limit else { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: size + 1), bytes.count == size else { return nil }
        return bytes
    }
    static func plist(_ url: URL) -> Any? {
        guard let bytes = data(url) else { return nil }
        return try? PropertyListSerialization.propertyList(from: bytes, options: [], format: nil)
    }
    static func localizedTable(_ resource: URL, base: String) -> [String: String] {
        if let table = plist(resource.appendingPathComponent(base + ".loctable")) as? [String: Any] {
            for key in ["zh_CN", "zh-Hans", "zh_TW"] {
                if let strings = table[key] as? [String: String] { return strings }
            }
        }
        for loc in ["zh-Hans", "zh_CN", "zh-Hans-CN", "zh_TW"] {
            if let strings = plist(resource.appendingPathComponent(loc + ".lproj/" + base + ".strings")) as? [String: String] {
                return strings
            }
        }
        return [:]
    }
    static func preference(_ key: String, domain: String) -> Any? {
        CFPreferencesCopyValue(key as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
    private static let common = ["Line Start":"移到行首","Line End":"移到行尾",
            "Move Cursor to Logical Line Start":"移到逻辑行首","Move Cursor to Logical Line End":"移到逻辑行尾",
            "markdown.editor.cursorLogicalLineStart":"移到 Markdown 逻辑行首","markdown.editor.cursorLogicalLineEnd":"移到 Markdown 逻辑行尾",
            "Close":"关闭","Close All":"全部关闭","Close Other Tabs":"关闭其他标签页",
            "File":"文件","Edit":"编辑","View":"显示","Window":"窗口","Tab":"标签页","Format":"格式",
            "Tools":"工具","Bookmarks":"书签","History":"历史记录","Go":"前往","Find Next":"查找下一个",
            "Find Previous":"查找上一个","New":"新建","Open…":"打开…","Save As…":"另存为…",
            "Close Window":"关闭窗口","Close Tab":"关闭标签页","Save":"保存","Select All":"全选",
            "Cut":"剪切","Copy":"复制","Paste":"粘贴","Find":"查找","Find…":"查找…","Undo":"撤销",
            "Redo":"重做","New Window":"新建窗口","New Tab":"新建标签页","Print…":"打印…",
            "Hide Others":"隐藏其他应用","Minimize":"最小化","Preferences…":"偏好设置…","Settings…":"设置…",
            "toggleAttachedLauncher":"切换启动器","Show":"显示","Help":"帮助"]
    static func label(_ raw: String) -> String {
        return common[raw] ?? raw
    }
}

enum ShortcutSystemIndex {
    static func scan(_ map: ShortcutKeyMap, into report: inout ShortcutReport) {
        let resources = URL(fileURLWithPath: "/System/Library/ExtensionKit/Extensions/KeyboardSettings.appex/Contents/Resources")
        let labels = ShortcutResource.localizedTable(resources, base: "DefaultShortcutsTable")
        let prefs = ShortcutResource.preference("AppleSymbolicHotKeys", domain: "com.apple.symbolichotkeys") as? [String:[String:Any]] ?? [:]
        var names: [ShortcutChord: Set<String>] = [:]
        func collect(_ rows: [[String:Any]]) {
            for row in rows {
                if let children = row["elements"] as? [[String:Any]] { collect(children) }
                guard let name = row["name"] as? String, let id = row["sybmolichotkey"] as? Int else { continue }
                let pref = prefs[String(row["prefs_sybmolichotkey"] as? Int ?? id)] ?? prefs[String(id)]
                if pref?["enabled"] as? Bool == false { continue }
                let params = (pref?["value"] as? [String: Any])?["parameters"] as? [Int]
                let code = params.flatMap { $0.count == 3 ? $0[1] : nil } ?? row["key"] as? Int
                let mask = params.flatMap { $0.count == 3 ? $0[2] : nil } ?? row["modifier"] as? Int
                guard let code, (0..<128).contains(code), let mask else { continue }
                let flags = NSEvent.ModifierFlags(rawValue: UInt(truncatingIfNeeded: mask))
                guard !flags.contains(.function) else { continue }
                let key = ShortcutChord(keyCode: UInt16(code), modifiers: flags)
                let label = name.replacingOccurrences(of: "DO_NOT_LOCALIZE: ", with: "")
                names[key, default: []].insert(labels[label] ?? label)
            }
        }
        for loc in ["zh_CN", "en", "Base"] {
            if let rows = ShortcutResource.plist(resources.appendingPathComponent(loc + ".lproj/DefaultShortcutsTable.xml")) as? [[String:Any]] {
                collect(rows); break
            }
        }

        var list: Unmanaged<CFArray>?
        if CopySymbolicHotKeys(&list) == noErr, let rows = list?.takeRetainedValue() as? [[String:Any]] {
            for row in rows where row[kHISymbolicHotKeyEnabled as String] as? Bool == true {
                guard let code = row[kHISymbolicHotKeyCode as String] as? Int, let mask = row[kHISymbolicHotKeyModifiers as String] as? Int,
                      let chord = ShortcutKeyMap.carbon(code: code, mask: mask) else { continue }
                let known: [ShortcutChord: String] = [
                    ShortcutChord(keyCode:48, modifiers:.command):"切换到下一个应用",
                    ShortcutChord(keyCode:48, modifiers:[.command,.shift]):"反向切换应用",
                    ShortcutChord(keyCode:53, modifiers:[.command,.option]):"打开强制退出窗口"]
                let actions = names[chord] ?? [known[chord] ?? "系统已启用此快捷键，未公开动作名称"]
                for action in actions {
                    report.facts.insert(ShortcutFact(chord:chord,scope:.system,owner:"macOS",name:"macOS",action:action,source:"系统热键注册表"))
                }
                report.symbolicCount += 1
            }
        }
        let systemURL = URL(fileURLWithPath: "/System/Library/Frameworks/AppKit.framework/Resources/StandardKeyBinding.dict")
        let userURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/KeyBindings/DefaultKeyBinding.dict")
        let defaults = ShortcutResource.plist(systemURL) as? [String:Any] ?? [:]
        let custom = ShortcutResource.plist(userURL) as? [String:Any] ?? [:]
        let translations = ["moveToBeginningOfParagraph:":"移到段落开头","moveToEndOfParagraph:":"移到段落末尾",
            "moveToBeginningOfLine:":"移到行首","moveToEndOfLine:":"移到行末","moveForward:":"向前移动一个字符",
            "moveBackward:":"向后移动一个字符","moveUp:":"向上移动一行","moveDown:":"向下移动一行",
            "moveLeft:":"向左移动一个字符","moveRight:":"向右移动一个字符",
            "moveWordLeft:":"向左移动一个词","moveWordRight:":"向右移动一个词",
            "moveWordForward:":"向前移动一个词","moveWordBackward:":"向后移动一个词",
            "moveParagraphForward:":"向前移动一个段落","moveParagraphBackward:":"向后移动一个段落",
            "moveToBeginningOfDocument:":"移到文档开头","moveToEndOfDocument:":"移到文档末尾",
            "moveToLeftEndOfLine:":"移到本行左端","moveToRightEndOfLine:":"移到本行右端",
            "scrollToBeginningOfDocument:":"滚动到文档开头","scrollToEndOfDocument:":"滚动到文档末尾",
            "pageUp:":"向上翻页","pageDown:":"向下翻页","scrollPageUp:":"向上滚动一页","scrollPageDown:":"向下滚动一页",
            "centerSelectionInVisibleArea:":"将选区居中显示","complete:":"补全文本","cancelOperation:":"取消操作",
            "deleteWordForward:":"删除后一个词","deleteWordBackward:":"删除前一个词","deleteToBeginningOfLine:":"删除至行首",
            "deleteBackwardByDecomposingPreviousCharacter:":"分解并删除前一字符","delete:":"删除",
            "yank:":"插入上次剪除的文本","insertBacktab:":"插入反向制表符","insertLineBreak:":"插入换行符",
            "insertNewlineIgnoringFieldEditor:":"在字段中插入换行","insertTabIgnoringFieldEditor:":"在字段中插入制表符",
            "insertSingleQuoteIgnoringSubstitution:":"插入直单引号","insertDoubleQuoteIgnoringSubstitution:":"插入直双引号",
            "insertRightToLeftSlash:":"插入从右到左的斜线","togglePlatformInputSystem:":"切换输入系统",
            "selectNextKeyView:":"聚焦下一控件","selectPreviousKeyView:":"聚焦上一控件",
            "cycleToNextInputKeyboardLayout:":"切换到下一个键盘布局","cycleToNextInputScript:":"切换到下一种输入文字",
            "makeBaseWritingDirectionLeftToRight:":"段落书写方向从左至右","makeBaseWritingDirectionRightToLeft:":"段落书写方向从右至左",
            "makeBaseWritingDirectionNatural:":"使用自然段落方向","makeTextWritingDirectionLeftToRight:":"文本方向从左至右",
            "makeTextWritingDirectionRightToLeft:":"文本方向从右至左","makeTextWritingDirectionNatural:":"使用自然文本方向",
            "deleteForward:":"向前删除","deleteBackward:":"向后删除","deleteToEndOfParagraph:":"删除到段落末尾",
            "transpose:":"交换相邻字符","selectAll:":"全选","insertNewline:":"插入换行","insertTab:":"插入制表符"]
        for (spec, raw) in defaults.merging(custom, uniquingKeysWith:{ _, new in new }) {
            guard let chord = map.equivalent(spec), let command = raw as? String, command != "noop:" else { continue }
            let suffix = "AndModifySelection:"
            let extending = command.hasSuffix(suffix)
            let base = extending ? String(command.dropLast(suffix.count)) + ":" : command
            let title = (translations[base] ?? base) + (extending ? "并扩展选区" : "")
            report.facts.insert(ShortcutFact(chord:chord,scope:.text,owner:"AppKit",name:"macOS 原生文本框",
                action:title,source:custom[spec] == nil ? "AppKit 系统文本绑定" : "用户文本绑定"))
        }
    }
}
