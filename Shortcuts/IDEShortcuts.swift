import AppKit
import Compression

/// Only read named XML and localization entries; never extract or execute a plug-in.
private final class PluginJar {
    private struct Entry { let method: Int; let packed: Int; let size: Int; let offset: Int }
    private let file: FileHandle
    private var entries: [String:Entry] = [:]
    private let size: Int
    private static func uint(_ d: Data, _ pos: Int, _ n: Int) -> Int {
        (0..<n).reduce(0) { $0 | (Int(d[pos + $1]) << ($1*8)) }
    }
    init?(_ url: URL) {
        guard let file = try? FileHandle(forReadingFrom:url), let length = try? file.seekToEnd(), length >= 22, length <= 800_000_000 else { return nil }
        self.file = file; size = Int(length)
        let tail = min(size,65557)
        guard (try? file.seek(toOffset:length-UInt64(tail))) != nil, let d = try? file.read(upToCount:tail),
              let r = d.range(of:Data([0x50,0x4b,5,6]),options:.backwards), r.lowerBound+22 <= d.count else { return nil }
        let pos = r.lowerBound, n = Self.uint(d,pos+10,2), bytes = Self.uint(d,pos+12,4), at = Self.uint(d,pos+16,4)
        guard bytes <= 4_194_304, n < 50_000, at <= size-bytes,
              (try? file.seek(toOffset:UInt64(at))) != nil, let cd = try? file.read(upToCount:bytes) else { return nil }
        var i = 0
        for _ in 0..<n {
            guard i + 46 <= cd.count, Self.uint(cd,i,4)==0x02014b50 else { return nil }
            let nameSize = Self.uint(cd,i+28,2), start = i+46, end = start+nameSize
            guard end <= cd.count else { return nil }
            let next = end + Self.uint(cd,i+30,2) + Self.uint(cd,i+32,2)
            guard next <= cd.count else { return nil }
            if nameSize < 150, let name = String(data:cd[start..<end],encoding:.utf8),
               name == "plugin.xml" || name.hasSuffix(".properties") {
                entries[name] = Entry(method:Self.uint(cd,i+10,2),packed:Self.uint(cd,i+20,4),
                    size:Self.uint(cd,i+24,4),offset:Self.uint(cd,i+42,4))
            }
            i = next
        }
    }
    func read(_ name: String) -> Data? {
        guard let e = entries[name], (1...3_145_728).contains(e.size), (1...3_145_728).contains(e.packed),
              e.offset+30 <= size, (try? file.seek(toOffset:UInt64(e.offset))) != nil,
              let header = try? file.read(upToCount:30), header.count==30, Self.uint(header,0,4)==0x04034b50 else { return nil }
        let offset = e.offset+30+Self.uint(header,26,2)+Self.uint(header,28,2)
        guard offset <= size-e.packed, (try? file.seek(toOffset:UInt64(offset))) != nil,
              let data = try? file.read(upToCount:e.packed), data.count==e.packed else { return nil }
        if e.method == 0 { return data.count==e.size ? data : nil }
        guard e.method == 8 else { return nil }
        var decoded = Data(count:e.size)
        let actual = decoded.withUnsafeMutableBytes { (target:UnsafeMutableRawBufferPointer) in
            data.withUnsafeBytes { (source:UnsafeRawBufferPointer) in
                compression_decode_buffer(target.bindMemory(to:UInt8.self).baseAddress!,e.size,
                    source.bindMemory(to:UInt8.self).baseAddress!,e.packed,nil,COMPRESSION_ZLIB)
            }
        }
        return actual == e.size ? decoded : nil
    }
}

private final class EclipseContributions: NSObject, XMLParserDelegate {
    var point = ""
    var commands: [String:String] = [:]
    var keys: [[String:String]] = []
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes a: [String:String]) {
        if elementName == "extension" { point = a["point"] ?? "" }
        if point == "org.eclipse.ui.commands", elementName == "command", let id = a["id"], let name = a["name"] { commands[id] = name }
        if point == "org.eclipse.ui.bindings", elementName == "key",
           a["platform"].map({ $0 == "cocoa" || $0 == "carbon" }) ?? true { keys.append(a) }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "extension" { point = "" }
    }
    static func read(_ bytes: Data) -> EclipseContributions? {
        // Eclipse plug-in manifests do not require DTD declaration or external entities.
        guard bytes.range(of:Data("<!DOCTYPE".utf8)) == nil, bytes.range(of:Data("<!ENTITY".utf8)) == nil else { return nil }
        let parser = XMLParser(data:bytes), delegate = EclipseContributions()
        parser.shouldResolveExternalEntities = false; parser.delegate = delegate
        return parser.parse() ? delegate : nil
    }
}

enum IDEShortcuts {
    static func scan(app: ShortcutInstalledApp, layout: ShortcutKeyMap, report: inout ShortcutReport) {
        if app.id == "com.apple.dt.Xcode" {
            let resource = app.url.appendingPathComponent("Contents/Frameworks/IDEKit.framework/Resources/IDEDefaultKeyBindings.idekeybindings")
            let custom = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Developer/Xcode/UserData/KeyBindings")
            let current = (ShortcutResource.preference("IDEKeyBindingCurrentPreferenceSet",domain:app.id) as? String) ?? "Default"
            let paths = [resource] + ((current == (current as NSString).lastPathComponent) ?
                [custom.appendingPathComponent((current as NSString).deletingPathExtension+".idekeybindings")] : [])
            var commands: [String:String] = [:]
            for path in paths {
                let dict = ShortcutResource.plist(path) as? [String:Any]
                let text = (dict?["Text Key Bindings"] as? [String:Any])?["Key Bindings"] as? [String:Any] ?? [:]
                for (key, value) in text { commands[key] = value as? String }
            }
            let labels = ["joinParagraphs:":"合并段落","nextCompletion:":"下一个补全建议","previousCompletion:":"上一个补全建议",
                          "moveSubWordForward:":"前移一个子词","moveSubWordBackward:":"后移一个子词","deleteToEndOfText:":"删除到文末",
                          "moveToBeginningOfText:":"移至文本开头","moveToEndOfText:":"移至文本末尾","deleteToBeginningOfText:":"删除至文首"]
            for (key,command) in commands where !command.isEmpty {
                guard let chord = layout.equivalent(key) else { continue }
                report.facts.insert(.init(chord:chord,scope:.app,owner:app.id,name:app.name,action:labels[command] ?? command,
                    source:"Xcode IDE 文本键位",path:"源代码编辑器"))
                report.note(app.id,"Xcode IDE 键位")
            }
        }
        let plugins = app.url.appendingPathComponent("Contents/Eclipse/plugins")
        guard let jars = try? FileManager.default.contentsOfDirectory(at:plugins,includingPropertiesForKeys:nil) else { return }
        var commands: [String:String] = [:], keys: [[String:String]] = []
        for url in jars.filter({ $0.pathExtension == "jar" }).prefix(1500) {
            if Task.isCancelled { return }
            autoreleasepool {
                guard let jar = PluginJar(url), let xml = jar.read("plugin.xml"),
                      xml.range(of:Data("org.eclipse.ui.".utf8)) != nil, let parsed = EclipseContributions.read(xml) else { return }
                keys += parsed.keys
                if !parsed.commands.isEmpty {
                    var strings: [String:String] = [:]
                    for path in ["plugin.properties","OSGI-INF/l10n/bundle.properties","plugin_zh.properties","OSGI-INF/l10n/bundle_zh.properties",
                                 "plugin_zh_CN.properties","OSGI-INF/l10n/bundle_zh_CN.properties"] {
                        guard let bytes = jar.read(path), let text = String(data:bytes,encoding:.utf8) ?? String(data:bytes,encoding:.isoLatin1) else { continue }
                        for line in text.components(separatedBy:.newlines) where !line.hasPrefix("#") && !line.hasPrefix("!") {
                            guard let eq = line.firstIndex(of:"=") else { continue }
                            let k = line[..<eq].trimmingCharacters(in:.whitespaces)
                            let v = line[line.index(after:eq)...].trimmingCharacters(in:.whitespaces)
                            strings[k] = v.contains("\\u") ? (v.applyingTransform(StringTransform("Hex-Any/Java"), reverse:false) ?? v) : v
                        }
                    }
                    for (id, name) in parsed.commands { commands[id] = name.hasPrefix("%") ? strings[String(name.dropFirst())] ?? id : name }
                }
            }
        }
        for binding in keys {
            guard let id = binding["commandId"], let seq = binding["sequence"], !id.isEmpty,
                  let first = seq.split(whereSeparator:\.isWhitespace).first,
                  let key = layout.namedChord(String(first)) else { continue }
            let details = [binding["contextId"],binding["schemeId"],seq.contains(" ") ? "完整序列 "+seq : nil].compactMap { $0 }.joined(separator:" · ")
            report.facts.insert(.init(chord:key,scope:.declaration,owner:app.id,name:app.name,
                action:ShortcutResource.label(commands[id] ?? id),source:"Eclipse 随包插件声明",path:details))
            report.note(app.id,"Eclipse 插件键位")
        }
    }
}
