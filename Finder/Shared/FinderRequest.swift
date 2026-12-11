import Darwin
import Foundation

struct FinderRequest: Codable {
    static let scheme = "xtools-finder"
    static var extensionID: String {
        guard let current = Bundle.main.bundleIdentifier, !current.isEmpty else {
            return "local.xtools.app.finder"
        }
        return current.hasSuffix(".finder") ? current : current + ".finder"
    }
    static let folderName = "XToolsFinderRequests"
    static let lifetime: TimeInterval = 90
    static let maximumSize = 8 * 1024 * 1024
    let command: FinderCommand
    let urls: [URL]
    let created: Date

    enum CodingKeys: String, CodingKey { case command, urls, created }

    init(command: FinderCommand, urls: [URL]) {
        created = Date()
        self.command = command
        self.urls = urls
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let timestamp = try values.decode(Date.self, forKey: .created)
        guard (-1...Self.lifetime).contains(Date().timeIntervalSince(timestamp)) else {
            throw FinderError("操作已过期，请重新从 Finder 发起。")
        }
        created = timestamp
        command = try values.decode(FinderCommand.self, forKey: .command)
        urls = try values.decode([URL].self, forKey: .urls)
        guard !urls.isEmpty, urls.allSatisfy({ $0.isFileURL && $0.path.hasPrefix("/") && !$0.path.contains("\0") && ($0.host == nil || $0.host == "" || $0.host == "localhost") })
        else { throw FinderError("文件选择无效。") }
    }

    func store(in directory: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for old in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) where old.pathExtension == "json" {
            if let date = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date().timeIntervalSince(date) > Self.lifetime { try? fm.removeItem(at: old) }
        }
        let id = UUID().uuidString
        let file = directory.appendingPathComponent(id + ".json")
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.maximumSize else { throw FinderError("所选文件数量超过本次操作容量。") }
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            try? fm.removeItem(at: file)
            throw error
        }
        return URL(string: "\(Self.scheme)://request/\(id)")!
    }

    static func take(_ url: URL, in directory: URL) throws -> FinderRequest? {
        guard url.scheme == scheme, url.host == "request", url.query == nil, url.fragment == nil,
              let id = UUID(uuidString: url.lastPathComponent), url.path == "/" + id.uuidString else { return nil }
        let file = directory.appendingPathComponent(id.uuidString + ".json")
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), (info.st_mode & S_IFMT) == S_IFREG,
              info.st_mode & 0o077 == 0, info.st_nlink == 1, info.st_size <= maximumSize,
              unlink(file.path) == 0 else { throw FinderError("Finder 请求文件校验失败。") }
        return try JSONDecoder().decode(Self.self, from: handle.read(upToCount: maximumSize) ?? Data())
    }
}
