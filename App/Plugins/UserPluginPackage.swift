import CryptoKit
import Darwin
import Foundation

struct PluginFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct PluginManifest: Decodable, Equatable, Sendable {
    struct Sidebar: Decodable, Equatable, Sendable { let icon: String }
    let schemaVersion: Int
    let apiVersion: Int
    let id: String
    let name: String
    let version: String
    let sidebar: Sidebar
    let entry: String
    let capabilities: [String]

    static func validID(_ id: String) -> Bool {
        id.utf8.count <= 64 && matches(id, #"[a-z][a-z0-9-]*(?:\.[a-z][a-z0-9-]*)+"#)
    }

    static func matches(_ value: String, _ pattern: String) -> Bool {
        value.range(of: "\\A(?:" + pattern + ")\\z", options: .regularExpression) != nil
    }

    static func plainText(_ string: String, limit: Int) -> Bool {
        !string.isEmpty && string.unicodeScalars.count <= limit
            && string.trimmingCharacters(in: .whitespacesAndNewlines) == string
            && !string.unicodeScalars.contains {
                [.control, .format, .surrogate, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
            }
    }

    func validate(for expectedID: String) throws {
        guard schemaVersion == 1, apiVersion == 1, id == expectedID, Self.validID(id),
            Self.plainText(name, limit: 24), entry == "index.html",
            Self.matches(version, #"(?:0|[1-9][0-9]{0,4})(?:\.(?:0|[1-9][0-9]{0,4})){2}"#),
            Self.matches(sidebar.icon, #"[a-z0-9.]{1,64}"#),
            Set(capabilities).count == capabilities.count,
            Set(capabilities).isSubset(of: ["storage.local", "notifications.weekly"])
        else {
            throw PluginFailure("插件清单的版本、标识、入口或能力无效。")
        }
    }
}

struct PluginListing: Identifiable, Equatable, Sendable {
    let manifest: PluginManifest
    let digest: String
    let enabled: Bool
    var id: String { manifest.id }
}

struct PluginPackage: Decodable, Sendable {
    let manifest: PluginManifest
    let files: [String: Data]

    static let types = [
        "html": "text/html", "js": "text/javascript", "css": "text/css", "json": "application/json",
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp",
        "gif": "image/gif", "woff": "font/woff", "woff2": "font/woff2",
    ]
    static let limit = 8 * 1024 * 1024

    static func decode(_ data: Data, id: String) throws -> Self {
        guard data.count <= limit * 2 else { throw PluginFailure("插件记录过大。") }
        let package = try JSONDecoder().decode(Self.self, from: data)
        try package.manifest.validate(for: id)
        guard package.files.count < 128, let page = package.files["index.html"],
            let html = String(data: page, encoding: .utf8),
            !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw PluginFailure("插件入口为空或文件数超限。")
        }
        var seen: Set<String> = ["manifest.json"]
        var size = 0
        for (name, bytes) in package.files {
            size += bytes.count
            let ext = (name as NSString).pathExtension
            guard size <= limit, name.utf8.count <= 160, seen.insert(name.lowercased()).inserted,
                PluginManifest.matches(name, #"[a-zA-Z0-9_][a-zA-Z0-9._-]*(?:/[a-zA-Z0-9_][a-zA-Z0-9._-]*)*"#),
                types[ext] != nil, ext != "html" || name == package.manifest.entry,
                !["js", "css", "json"].contains(ext) || String(data: bytes, encoding: .utf8) != nil
            else {
                throw PluginFailure("插件资源目录、大小、编码或类型不受支持。")
            }
        }
        return package
    }
}

struct PluginPaths: Sendable {
    let root: URL
    static let standard = PluginPaths(root: URL.applicationSupportDirectory.appending(path: "XTools"))
    var plugins: URL { root.appending(path: "Plugins") }
    var state: URL { root.appending(path: "PluginState") }
    func record(_ id: String) -> URL { plugins.appending(path: id + ".json") }
    func stateFile(_ id: String, _ key: String) -> URL { state.appending(path: id + "." + key) }

    func prepare() throws {
        for dir in [root, plugins, state] {
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
            guard attrs[.type] as? FileAttributeType == .typeDirectory,
                (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
            else {
                throw PluginFailure("插件目录不能指向链接或其他用户的目录。")
            }
        }
    }

    // Share the CLI's lock only during mutations. Never block AppKit behind a concurrent install.
    func lockInstallation() throws -> FileHandle {
        let fd = open(state.appending(path: "install.lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw PluginFailure("插件目录无法写入。") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw PluginFailure("有插件正在安装，请稍后重试。")
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    // Read the opened descriptor, never a validated path reopened later.
    static func read(_ url: URL, limit: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw PluginFailure("无法打开插件文件。") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
            info.st_size >= 0, info.st_size <= limit
        else { throw PluginFailure("插件文件类型或大小异常。") }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count == info.st_size else { throw PluginFailure("插件文件正在更改，请稍后重试。") }
        return data
    }

    func load(_ id: String, expectedDigest: String? = nil) throws -> (PluginPackage, String) {
        guard PluginManifest.validID(id) else { throw PluginFailure("无效的插件标识。") }
        let data = try Self.read(record(id), limit: PluginPackage.limit * 2)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard expectedDigest == nil || digest == expectedDigest else { throw PluginFailure("插件版本已变化，请刷新。") }
        return (try PluginPackage.decode(data, id: id), digest)
    }
}
