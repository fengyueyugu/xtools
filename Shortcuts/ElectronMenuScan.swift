import AppKit

/// Reads literal shortcut declarations in Electron main/menu resources. App code is never run.
enum ElectronMenuScan {
    struct Item: Hashable {
        let action: String
        let chord: ShortcutChord
    }

    private static let aliases: [String: String] = [
        "space":" ", "tab":"\t", "return":"\r", "enter":"\r", "escape":"\u{1b}", "esc":"\u{1b}",
        "backspace":"\u{7f}", "delete":"\u{f728}", "up":"\u{f700}", "down":"\u{f701}", "left":"\u{f702}", "right":"\u{f703}", "plus":"+"
    ]
    private static let titles = ["reload":"重新加载", "forcereload":"强制重新加载", "togglefullscreen":"切换全屏",
        "pasteandmatchstyle":"粘贴并匹配样式", "toggledevtools":"切换开发者工具", "zoomin":"放大", "zoomout":"缩小",
        "resetzoom":"还原缩放", "Settings":"设置", "Zoom In":"放大", "Zoom Out":"缩小", "Toggle Full Screen":"切换全屏",
        "New Window":"新建窗口", "Reload":"重新加载", "Show Settings":"显示设置", "Close":"关闭", "Quit":"退出应用",
        "quit":"退出应用", "undo":"撤销", "redo":"重做", "paste":"粘贴", "copy":"复制", "cut":"剪切", "selectall":"全选",
        "close":"关闭", "minimize":"最小化", "hide":"隐藏应用", "Open":"打开", "Toggle Developer Tools":"切换开发者工具"]

    static func combo(_ spec: String, layout: ShortcutKeyMap) -> ShortcutChord? {
        let parts = spec.lowercased().components(separatedBy: "+")
        guard let last = parts.last, !last.isEmpty else { return nil }
        var flags: NSEvent.ModifierFlags = []
        for part in parts.dropLast() {
            switch part {
            case "commandorcontrol","cmdorctrl","command","cmd","meta","super": flags.insert(.command)
            case "control","ctrl": flags.insert(.control)
            case "alt","option": flags.insert(.option)
            case "shift": flags.insert(.shift)
            default: return nil
            }
        }
        let fkeys: [UInt16] = [122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90]
        if last.first == "f", let number = Int(last.dropFirst()), (1...fkeys.count).contains(number) {
            return ShortcutChord(keyCode: fkeys[number-1], modifiers: flags)
        }
        return layout.chord(aliases[last] ?? last, modifiers: flags)
    }

    // Read only literal property assignments at their own brace depth. JavaScript is never evaluated.
    private enum Token {
        case word(Range<Int>), string(Range<Int>), symbol(UInt8), opaque
    }

    private struct Lexer {
        let source: [UInt8]
        var index = 0
        var expectsOperand = true
        var controlKeyword = false
        var controlParentheses: [Bool] = []
        var failed = false
        // A slash can mean division or a regex literal. Bound lookahead for malformed/minified input.
        var regexBudget: Int

        init(source: [UInt8]) {
            self.source = source
            self.regexBudget = source.count * 2 + 1024
        }

        func literal(_ span: Range<Int>, max: Int = 480) -> String? {
            guard span.count <= max else { return nil }
            let bytes = source[span]
            guard bytes.contains(92) else { return String(bytes: bytes, encoding: .utf8) }
            // Handle common quoted JS literals. Unsupported JS escapes are ignored conservatively.
            var encoded: [UInt8] = [34]
            var i = span.lowerBound
            while i < span.upperBound {
                let b = source[i]
                i += 1
                if b == 92 {
                    guard i < span.upperBound else { return nil }
                    let escaped = source[i]
                    i += 1
                    if escaped == 39 || escaped == 96 { encoded.append(escaped) }
                    else if escaped == 120 {
                        guard i + 2 <= span.upperBound else { return nil }
                        encoded += [92,117,48,48,source[i],source[i + 1]]; i += 2
                    } else { encoded += [92, escaped] }
                } else if b == 34 { encoded += [92,34] }
                else { encoded.append(b) }
            }
            encoded.append(34)
            return try? JSONDecoder().decode(String.self, from: Data(encoded))
        }

        static func wordByte(_ b: UInt8) -> Bool {
            (65...90).contains(b) || (97...122).contains(b) || (48...57).contains(b) || b == 36 || b == 95 || b >= 128
        }

        mutating func next(templateDepth: Int = 0) -> Token? {
            while index < source.count {
                let b = source[index]
                index += 1
                if b <= 32 { continue }
                if b == 47, index < source.count {
                    if source[index] == 47 {
                        while index < source.count && source[index] != 10 && source[index] != 13 { index += 1 }
                        continue
                    }
                    if source[index] == 42 {
                        index += 1
                        while index + 1 < source.count && !(source[index] == 42 && source[index + 1] == 47) { index += 1 }
                        guard index + 1 < source.count else { failed = true; return nil }
                        index += 2; continue
                    }
                    if expectsOperand {
                        if let end = regexEnd() {
                            index = end; expectsOperand = false; controlKeyword = false
                            return .opaque
                        }
                        if failed { return nil }
                    }
                }

                if b == 39 || b == 34 || b == 96 {
                    let start = index
                    var dynamic = false
                    while index < source.count {
                        let c = source[index]
                        index += 1
                        if c == b {
                            expectsOperand = false; controlKeyword = false
                            return dynamic ? .opaque : .string(start..<(index-1))
                        }
                        if c == 92 {
                            if index < source.count { index += 1 }
                        } else if b == 96 && c == 36 && index < source.count && source[index] == 123 {
                            // Skip interpolated code, including nested templates and quoted braces.
                            guard templateDepth < 32 else { failed = true; return nil }
                            dynamic = true; index += 1; expectsOperand = true
                            var braces = 1
                            while braces > 0, let part = next(templateDepth: templateDepth + 1) {
                                if case .symbol(123) = part { braces += 1 }
                                if case .symbol(125) = part { braces -= 1 }
                            }
                            if braces != 0 { failed = true; return nil }
                        } else if b != 96 && (c == 10 || c == 13) {
                            failed = true; return nil
                        }
                    }
                    failed = true; return nil
                }

                if Self.wordByte(b) {
                    let start = index - 1
                    while index < source.count, Self.wordByte(source[index]) { index += 1 }
                    let span = start..<index
                    let word = span.count <= 10 ? String(decoding: source[span], as: UTF8.self) : ""
                    controlKeyword = ["if","while","for","with","switch","catch"].contains(word)
                    expectsOperand = ["return","throw","case","else","do","new","delete","void","typeof","await","yield","instanceof","in","of"].contains(word)
                    return .word(span)
                }
                if b == 40 {
                    guard controlParentheses.count < 256 else { failed = true; return nil }
                    controlParentheses.append(controlKeyword); expectsOperand = true
                } else if b == 41 {
                    expectsOperand = controlParentheses.popLast() ?? false
                } else if (b == 43 || b == 45) && index < source.count && source[index] == b {
                    index += 1; controlKeyword = false
                    return .opaque
                } else { expectsOperand = b != 93 && b != 46 }
                controlKeyword = false
                return .symbol(b)
            }
            return nil
        }

        private mutating func regexEnd() -> Int? {
            var i = index, bracket = false
            while i < source.count {
                regexBudget -= 1
                guard regexBudget >= 0 else { failed = true; return nil }
                let c = source[i]; i += 1
                if c == 10 || c == 13 { return nil }
                if c == 92 { i = min(source.count, i + 1); continue }
                if c == 91 { bracket = true }
                if c == 93 { bracket = false }
                if c == 47 && !bracket {
                    while i < source.count && Self.wordByte(source[i]) { i += 1 }
                    return i
                }
            }
            return nil
        }
    }

    private struct Context {
        enum Field: String { case label, role, accelerator, disabled, enabled, visible, registerAccelerator }
        enum Phase { case key, colon, value, bang, literal, skip }
        let close: UInt8
        let mark: Int
        var phase = Phase.key
        var field: Field?
        var pending: String?
        var label: String?, role: String?, accelerator: String?
        var disabled: Set<Field> = []
        var ambiguousKeys = false

        mutating func finishProperty() {
            if let field, phase == .literal, let pending {
                switch field {
                case .label: label = pending
                case .role: role = pending
                case .accelerator: accelerator = pending
                case .disabled:
                    if pending == "true" { disabled.insert(field) }
                case .enabled, .visible, .registerAccelerator:
                    if pending == "false" { disabled.insert(field) }
                }
            }
            phase = .key; field = nil; pending = nil
        }

        mutating func read(_ token: Token, using lexer: Lexer) {
            guard close == 125 else { return }
            if case .symbol(44) = token { finishProperty(); return }
            switch phase {
            case .key:
                switch token {
                case .string(let span), .word(let span): field = lexer.literal(span,max:28).flatMap(Field.init(rawValue:))
                case .symbol(46), .symbol(91): ambiguousKeys = true; field = nil
                default: field = nil
                }
                guard let field else { phase = .skip; return }
                // A later shorthand, method or dynamic value overrides an earlier literal.
                switch field {
                case .label: label = nil
                case .role: role = nil
                case .accelerator: accelerator = nil
                default: disabled.remove(field)
                }
                phase = .colon
            case .colon:
                guard case .symbol(58) = token else { phase = .skip; return }
                phase = .value
            case .value:
                switch (field, token) {
                case (.label?, .string(let span)), (.role?, .string(let span)), (.accelerator?, .string(let span)):
                    pending = lexer.literal(span); phase = .literal
                case (.disabled?, .word(let span)), (.enabled?, .word(let span)), (.visible?, .word(let span)), (.registerAccelerator?, .word(let span)):
                    pending = lexer.literal(span,max:5); phase = .literal
                case (.disabled?, .symbol(33)), (.enabled?, .symbol(33)), (.visible?, .symbol(33)), (.registerAccelerator?, .symbol(33)):
                    phase = .bang
                default: phase = .skip
                }
            case .bang:
                if case .word(let span) = token, span.count == 1,
                   (48...49).contains(lexer.source[span.lowerBound]) {
                    pending = lexer.source[span.lowerBound] == 48 ? "true" : "false"; phase = .literal
                } else { phase = .skip }
            case .literal: phase = .skip
            case .skip: break
            }
        }
    }

    static func items(in data: Data, layout: ShortcutKeyMap) -> Set<Item> {
        guard data.count <= 4 * 1024 * 1024, data.range(of: Data("accelerator".utf8)) != nil else { return [] }
        var lexer = Lexer(source: Array(data))
        var scopes: [Context] = [], matches: [Item] = []
        var nextCheck = 0
        while let token = lexer.next() {
            if lexer.index >= nextCheck {
                guard !Task.isCancelled else { return [] }
                nextCheck = lexer.index + 16_384
            }
            if case .symbol(let c) = token {
                if c == 125 || c == 41 || c == 93 {
                    guard var scope = scopes.popLast(), scope.close == c else { return [] }
                    if c == 125 {
                        scope.finishProperty()
                        if !scope.disabled.isEmpty {
                            // Includes any static descendants of a disabled submenu.
                            matches.removeSubrange(scope.mark..<matches.count)
                        } else if matches.count < 1_000, !scope.ambiguousKeys,
                                  let literal = scope.accelerator, let chord = combo(literal,layout:layout),
                                  let raw = (scope.label ?? scope.role)?.replacingOccurrences(of:"&",with:""), !raw.isEmpty {
                            matches.append(Item(action:titles[raw] ?? titles[raw.lowercased()] ?? ShortcutResource.label(raw),chord:chord))
                        }
                    }
                    continue
                }
                if c == 123 || c == 40 || c == 91 {
                    guard scopes.count < 256 else { return [] }
                    if !scopes.isEmpty { scopes[scopes.count-1].read(token,using:lexer) }
                    scopes.append(Context(close:c == 123 ? 125 : (c == 40 ? 41 : 93),mark:matches.count))
                    continue
                }
            }
            if !scopes.isEmpty { scopes[scopes.count-1].read(token,using:lexer) }
        }
        guard !lexer.failed, scopes.isEmpty else { return [] }
        return Set(matches)
    }

    static func scan(app: ShortcutInstalledApp, layout: ShortcutKeyMap, report: inout ShortcutReport) {
        let resources = app.url.appendingPathComponent("Contents/Resources")
        let framework = app.url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        let containers: [ResourceTree?] = [
            Archive(file: resources.appendingPathComponent("app.asar")),
            FileManager.default.fileExists(atPath: framework.path)
                ? Expanded(directory: resources.appendingPathComponent("app", isDirectory: true)) : nil
        ]
        for case let container? in containers {
            guard let manifest = container.bytes(at: "package.json", limit: 512 * 1024),
                  let pkg = try? JSONSerialization.jsonObject(with: manifest) as? [String:Any] else { continue }
            scan(tree: container, package: pkg, app: app, layout: layout, report: &report)
            return
        }
    }

    private static func scan(tree: ResourceTree, package pkg: [String:Any], app: ShortcutInstalledApp,
                             layout: ShortcutKeyMap, report: inout ShortcutReport) {
        var candidates: [String] = []
        var main = pkg["main"] as? String ?? "index.js"
        if main.hasPrefix("./") { main.removeFirst(2) }
        if (main as NSString).pathExtension.isEmpty { main += ".js" }
        if components(main) != nil { candidates.append(main) }
        var dirs = Set(["", (main as NSString).deletingLastPathComponent, "main", "dist/main", "out/main", "build/main"])
        if let parent = candidates.first.map({ ($0 as NSString).deletingLastPathComponent }) { dirs.insert(parent) }
        for dir in dirs.sorted() {
            for name in tree.names(in:dir).sorted() where name.lowercased().contains("menu") &&
                ["js", "mjs", "cjs", "json"].contains((name as NSString).pathExtension.lowercased()) {
                candidates.append(dir.isEmpty ? name : dir + "/" + name)
            }
        }
        var seen = Set<String>(), remaining = 8 * 1024 * 1024
        for path in candidates.prefix(16) {
            guard !Task.isCancelled, remaining > 0 else { return }
            guard seen.insert(path).inserted, let data = tree.bytes(at:path, limit:min(4 * 1024 * 1024,remaining)) else { continue }
            remaining -= data.count
            for item in items(in:data,layout:layout) {
                report.facts.insert(ShortcutFact(chord:item.chord,scope:.declaration,owner:app.id,name:app.name,
                    action:item.action,source:"Electron 菜单资源声明 · 平台与启用条件未核实",path:tree.location + "/" + path))
                report.note(app.id,"Electron 菜单声明")
            }
        }
    }

    private protocol ResourceTree {
        var location: String { get }
        func names(in directory: String) -> [String]
        func bytes(at path: String, limit: Int) -> Data?
    }

    private static func components(_ path: String) -> [String]? {
        guard path.utf8.count <= 1024, !path.contains("\0") else { return nil }
        let parts = path.components(separatedBy: "/")
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return parts
    }

    private struct Expanded: ResourceTree {
        let location = "Contents/Resources/app"
        let root: URL
        init?(directory: URL) {
            guard let info = try? directory.resourceValues(forKeys: [.isDirectoryKey,.isSymbolicLinkKey]),
                  info.isDirectory == true, info.isSymbolicLink != true else { return nil }
            root = directory.resolvingSymlinksInPath().standardizedFileURL
        }
        private func url(_ path: String) -> URL? {
            guard ElectronMenuScan.components(path) != nil else { return nil }
            let resolved = root.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
            return resolved.path.hasPrefix(root.path + "/") ? resolved : nil
        }
        func names(in directory: String) -> [String] {
            guard let location = directory.isEmpty ? root : url(directory),
                  let files = FileManager.default.enumerator(at: location, includingPropertiesForKeys: [],
                    options: [.skipsHiddenFiles,.skipsSubdirectoryDescendants]) else { return [] }
            var names: [String] = []
            for case let file as URL in files.prefix(2048) {
                if file.lastPathComponent.lowercased().contains("menu") { names.append(file.lastPathComponent) }
            }
            return names
        }
        func bytes(at path: String, limit: Int) -> Data? {
            guard let file = url(path) else { return nil }
            return ShortcutResource.data(file,limit:limit)
        }
    }

    /// ASAR has an 8-byte Pickle prefix and a 4-byte length-prefixed JSON header.
    private final class Archive: ResourceTree {
        let location = "Contents/Resources/app.asar"
        let file: FileHandle
        let dataOffset: UInt64
        let length: UInt64
        let root: [String: Any]

        init?(file url: URL) {
            guard let info = try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size >= 16,
                  let handle = try? FileHandle(forReadingFrom:url) else { return nil }
            var accepted = false
            defer { if !accepted { try? handle.close() } }
            guard let prefix = try? handle.read(upToCount:16), prefix.count == 16 else { return nil }
            func u32(_ start: Int) -> UInt64 {
                (0..<4).reduce(UInt64(0)) { $0 | UInt64(prefix[start + $1]) << UInt64($1 * 8) }
            }
            let pickle = u32(4), json = u32(12)
            guard u32(0) == 4, pickle >= 8, u32(8) + 4 == pickle, json > 0, json <= pickle-8,
                  json <= 8 * 1024 * 1024, 8 + pickle <= UInt64(size),
                  let header = try? handle.read(upToCount:Int(json)), header.count == json,
                  let parsed = try? JSONSerialization.jsonObject(with:header) as? [String: Any],
                  let entries = parsed["files"] as? [String: Any] else { return nil }
            self.file = handle; self.dataOffset = 8 + pickle; self.length = UInt64(size); self.root = entries
            accepted = true
        }
        deinit { try? file.close() }
        private func entry(for path: String) -> [String: Any]? {
            guard let parts = ElectronMenuScan.components(path) else { return nil }
            var current = root
            for (index, part) in parts.enumerated() {
                guard let entry = current[part] as? [String: Any], entry["link"] == nil else { return nil }
                if index == parts.count - 1 { return entry }
                guard let children = entry["files"] as? [String: Any] else { return nil }
                current = children
            }
            return nil
        }
        func names(in directory: String) -> [String] {
            if directory.isEmpty { return Array(root.keys) }
            guard let files = entry(for:directory)?["files"] as? [String: Any] else { return [] }
            return Array(files.keys)
        }
        func bytes(at path: String, limit: Int) -> Data? {
            guard let entry = entry(for:path), entry["unpacked"] as? Bool != true,
                  let text = entry["offset"] as? String, let offset = UInt64(text), let size = entry["size"] as? Int,
                  size > 0, size <= limit, offset <= length-dataOffset, UInt64(size) <= length-dataOffset-offset else { return nil }
            do { try file.seek(toOffset:dataOffset+offset); return try file.read(upToCount:size) } catch { return nil }
        }
    }
}
