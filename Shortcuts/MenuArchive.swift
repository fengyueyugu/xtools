// Read only the metadata tables of a compiled menu. Nib classes are never instantiated.
// Format reference: https://github.com/matsmattsson/nibsqueeze/blob/master/NibArchive.md
import Foundation

struct ArchivedMenuShortcut {
    let title: String
    let originalTitle: String
    let parentTitle: String?
    let key: String
    let flags: UInt
}

enum MenuArchive {
    private enum Failure: Error { case invalid }
    private struct Reader {
        let data: Data
        var at: Int

        mutating func take(_ size: Int) throws -> Range<Int> {
            guard size >= 0, at >= 0, at <= data.count, size <= data.count - at else { throw Failure.invalid }
            let start = at
            at += size
            return start..<at
        }
        mutating func number(_ size: Int) throws -> Int {
            let range = try take(size)
            return range.enumerated().reduce(0) { $0 | (Int(data[$1.element]) << (8 * $1.offset)) }
        }
        mutating func variable() throws -> Int {
            var value = 0
            for shift in stride(from: 0, through: 28, by: 7) {
                let byte = try number(1)
                value |= (byte & 127) << shift
                if byte & 128 != 0 { return value }
            }
            throw Failure.invalid
        }
        mutating func string(_ count: Int) throws -> String {
            let range = try take(count)
            return String(decoding: data[range], as: UTF8.self)
        }
    }
    private enum Value { case ref(Int), bytes(Range<Int>), int(Int), ignored }
    private struct Object { let cls: Int; let range: Range<Int> }

    static func read(_ data: Data, chinese: [String: String]) -> [ArchivedMenuShortcut]? {
        guard data.count <= 8_388_608 else { return nil }
        if data.starts(with: "NIBArchive".utf8) { return try? decode(data, chinese: chinese) }
        if data.starts(with: "bplist00".utf8) { return readKeyedPropertyList(data, chinese: chinese) }
        return nil
    }

    // Convert the property-list representation of UID references without unarchiving any classes.
    private static func readKeyedPropertyList(_ data: Data, chinese: [String:String]) -> [ArchivedMenuShortcut]? {
        guard let root = try? PropertyListSerialization.propertyList(from:data,options:[],format:nil) as? [String:Any],
              root["$archiver"] as? String == "NSKeyedArchiver", let list = root["$objects"] as? [Any],
              list.count < 100_000,
              let xml = try? PropertyListSerialization.data(fromPropertyList:list,format:.xml,options:0),
              xml.count <= 24_000_000 else { return nil }
        // Foundation reconstitutes CF$UID dictionaries as opaque UID objects even from XML.
        let refs = String(decoding:xml,as:UTF8.self).replacingOccurrences(of:"<key>CF$UID</key>",with:"<key>XToolsArchiveRef</key>")
        guard let objects = try? PropertyListSerialization.propertyList(from:Data(refs.utf8),options:[],format:nil) as? [Any] else { return nil }
        func ref(_ object: Any?) -> Any? {
            guard let id = (object as? [String:Any])?["XToolsArchiveRef"] as? Int, objects.indices.contains(id) else { return nil }
            return objects[id]
        }
        func text(_ value: Any?) -> String? {
            if let value = ref(value) as? String, value != "$null" { return value }
            if let dict = ref(value) as? [String:Any] {
                if let key = ref(dict["NSKey"]) as? String, let label = chinese[key] { return label }
                return (dict["NSString"] ?? ref(dict["NSDev"])) as? String
            }
            return nil
        }
        var result: [ArchivedMenuShortcut] = []
        for case let item as [String:Any] in objects {
            guard let cls = ref(item["$class"]) as? [String:Any],
                  let hierarchy = cls["$classes"] as? [String],
                  hierarchy.contains("NSMenuItem") || hierarchy.contains("NSClassSwapper"),
                  let key = text(item["NSKeyEquiv"]), key.count == 1,
                  let title = text(item["NSTitle"]), !title.isEmpty else { continue }
            let parent = (ref(item["NSMenu"]) as? [String:Any]).flatMap { text($0["NSTitle"]) }
            result.append(.init(title:title,originalTitle:title,parentTitle:parent,key:key,flags:(item["NSKeyEquivModMask"] as? NSNumber)?.uintValue ?? 0))
        }
        return result
    }

    private static func decode(_ data: Data, chinese: [String: String]) throws -> [ArchivedMenuShortcut] {
        var header = Reader(data: data, at: 10)
        guard try header.number(4) == 1 else { throw Failure.invalid }
        _ = try header.number(4)
        func table(_ header: inout Reader, limit: Int) throws -> (Int, Reader) {
            let count = try header.number(4), offset = try header.number(4)
            guard offset >= 50, offset <= data.count, count <= min(limit, data.count - offset) else { throw Failure.invalid }
            return (count, Reader(data: data, at: offset))
        }
        var (objectCount, or) = try table(&header, limit: 100_000)
        var (keyCount, kr) = try table(&header, limit: 16_384)
        var (valueCount, vr) = try table(&header, limit: 300_000)
        var (classCount, cr) = try table(&header, limit: 8192)
        var classes: [String] = []
        for _ in 0..<classCount {
            let length = try cr.variable(), extra = try cr.variable()
            _ = try cr.take(extra * 4)
            classes.append(try cr.string(length).trimmingCharacters(in: CharacterSet(charactersIn: "\0")))
        }
        var keys: [String] = []
        for _ in 0..<keyCount {
            let n = try kr.variable()
            keys.append(try kr.string(n))
        }
        var objects: [Object] = []
        for _ in 0..<objectCount {
            let cls = try or.variable(), start = try or.variable(), count = try or.variable()
            guard cls < classCount, start <= valueCount, count <= valueCount - start else { throw Failure.invalid }
            objects.append(Object(cls: cls, range: start..<(start + count)))
        }
        var values: [(key: String, value: Value)] = []
        for _ in 0..<valueCount {
            let key = try vr.variable(), type = try vr.number(1)
            guard key < keyCount else { throw Failure.invalid }
            let value: Value
            switch type {
            case 0...2: value = .int(try vr.number(1 << type))
            case 3, 7: _ = try vr.take(8); value = .ignored
            case 6: _ = try vr.take(4); value = .ignored
            case 4, 5, 9: value = .ignored
            case 8:
                let n = try vr.variable()
                value = .bytes(try vr.take(n))
            case 10: value = .ref(try vr.number(4))
            default: throw Failure.invalid
            }
            values.append((keys[key], value))
        }
        func field(_ obj: Object, _ name: String) -> Value? {
            values[obj.range].first { $0.key == name }?.value
        }
        func target(_ obj: Object, _ name: String) -> Object? {
            guard case .ref(let id) = field(obj, name), objects.indices.contains(id) else { return nil }
            return objects[id]
        }
        func bytes(_ obj: Object) -> String? {
            guard case .bytes(let range) = field(obj, "NS.bytes"), range.count <= 16_384 else { return nil }
            return String(data: data[range], encoding: .utf8)
        }
        func title(_ obj: Object) -> (String, String)? {
            guard let value = target(obj, "NSTitle"), let original = bytes(value), !original.isEmpty else { return nil }
            let translation = target(value, "NSKey").flatMap(bytes).flatMap { chinese[$0] }
            return (translation ?? original, original)
        }

        var matches: [ArchivedMenuShortcut] = []
        for obj in objects {
            guard classes[obj.cls] == "NSMenuItem" || classes[obj.cls] == "NSClassSwapper",
                  let keyObj = target(obj, "NSKeyEquiv"), let key = bytes(keyObj), key.count == 1,
                  let (label, original) = title(obj) else { continue }
            let flags: UInt
            if case .int(let flagsValue) = field(obj, "NSKeyEquivModMask") { flags = UInt(flagsValue) }
            else { flags = 0 } // NSKeyEquivModMask is omitted for zero in compiled archives.
            matches.append(ArchivedMenuShortcut(title: label, originalTitle: original,
                parentTitle: target(obj, "NSMenu").flatMap(title)?.0, key: key, flags: flags))
        }
        return matches
    }
}
