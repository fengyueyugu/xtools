import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ShelfError: LocalizedError, Equatable {
    case itemLimitExceeded(maxItems: Int)
    case imageBudgetExceeded(maxBytes: Int)
    case nonRegularFile(String)
    case emptyOrUnreadable(String)
    case encodingFailed
    case storageFailed(String)

    var errorDescription: String? {
        switch self {
        case .itemLimitExceeded(let maxItems):
            return "临时架最多容纳 \(maxItems) 项，请先清理后再添加。"
        case .imageBudgetExceeded(let maxBytes):
            return "临时架图片总大小超过上限（\(maxBytes / (1024 * 1024)) MiB）。"
        case .nonRegularFile(let name):
            return "「\(name)」不是普通文件（不支持符号链接或目录）。"
        case .emptyOrUnreadable(let detail):
            return "无法读取文件：\(detail)"
        case .encodingFailed:
            return "截图 PNG 编码失败。"
        case .storageFailed(let detail):
            return "临时架写入失败：\(detail)"
        }
    }
}

struct ShelfFileIdentity: Equatable, Hashable, Sendable {
    let url: URL
    let device: dev_t
    let inode: ino_t
    let birthSec: Int
    let birthNsec: Int

    init(regularFileURL url: URL) throws {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.contains("\0") else {
            throw ShelfError.nonRegularFile(url.lastPathComponent)
        }
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            throw ShelfError.emptyOrUnreadable(String(cString: strerror(errno)))
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw ShelfError.nonRegularFile(url.lastPathComponent)
        }
        self.url = url.standardizedFileURL
        self.device = info.st_dev
        self.inode = info.st_ino
        self.birthSec = info.st_birthtimespec.tv_sec
        self.birthNsec = info.st_birthtimespec.tv_nsec
    }

    func isStillValid() -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return false }
        return info.st_dev == device
            && info.st_ino == inode
            && info.st_birthtimespec.tv_sec == birthSec
            && info.st_birthtimespec.tv_nsec == birthNsec
    }
}

struct ShelfItem: Identifiable, Equatable, Sendable {
    enum Source: Equatable, Hashable, Sendable {
        case capture(resultID: UUID, fileURL: URL, byteSize: Int)
        case finder(identity: ShelfFileIdentity)
    }

    let id: UUID
    let displayName: String
    let source: Source
    let addedAt: Date
    var isInvalid: Bool

    var fileURL: URL {
        switch source {
        case .capture(_, let url, _): return url
        case .finder(let identity): return identity.url
        }
    }

    var captureBytes: Int {
        switch source {
        case .capture(_, _, let bytes): return bytes
        case .finder: return 0
        }
    }
}

@MainActor
final class ShelfStore: ObservableObject {
    nonisolated static let maxItems = 20
    nonisolated static let maxImageBytes = 128 * 1024 * 1024

    @Published private(set) var items: [ShelfItem] = []
    @Published var highlightedID: UUID?

    let sessionDirectory: URL
    let maxItemsLimit: Int
    let maxImageBytesLimit: Int

    var isEmpty: Bool { items.isEmpty }
    var totalCaptureBytes: Int { items.reduce(0) { $0 + $1.captureBytes } }

    init(
        sessionDirectory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtools-shelf-\(UUID().uuidString)", isDirectory: true),
        maxItems: Int = ShelfStore.maxItems,
        maxImageBytes: Int = ShelfStore.maxImageBytes
    ) {
        self.sessionDirectory = sessionDirectory
        self.maxItemsLimit = maxItems
        self.maxImageBytesLimit = maxImageBytes
    }

    @discardableResult
    func addCapture(_ result: CaptureResult) throws -> ShelfItem {
        if let existing = items.first(where: {
            if case .capture(let rid, _, _) = $0.source { return rid == result.id }
            return false
        }) {
            highlightedID = existing.id
            return existing
        }

        guard items.count + 1 <= maxItemsLimit else {
            throw ShelfError.itemLimitExceeded(maxItems: maxItemsLimit)
        }

        let pngData = try encodePNG(result.image)
        guard totalCaptureBytes + pngData.count <= maxImageBytesLimit else {
            throw ShelfError.imageBudgetExceeded(maxBytes: maxImageBytesLimit)
        }

        try ensureSessionDirectory()
        let itemID = UUID()
        let fileName = "capture-\(itemID.uuidString.prefix(8)).png"
        let dest = sessionDirectory.appendingPathComponent(fileName, isDirectory: false)
        do {
            try pngData.write(to: dest, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
        } catch {
            try? FileManager.default.removeItem(at: dest)
            throw ShelfError.storageFailed(error.localizedDescription)
        }

        let item = ShelfItem(
            id: itemID,
            displayName: fileName,
            source: .capture(resultID: result.id, fileURL: dest, byteSize: pngData.count),
            addedAt: Date(),
            isInvalid: false
        )
        items.append(item)
        highlightedID = item.id
        return item
    }

    @discardableResult
    func addFinderFiles(_ urls: [URL]) throws -> [ShelfItem] {
        // Validate ALL inputs first before mutating items
        var stagedNew: [ShelfItem] = []
        var existingMatches: [ShelfItem] = []
        var seenInBatch = Set<ShelfFileIdentity>()

        for url in urls {
            let identity = try ShelfFileIdentity(regularFileURL: url)
            if let existing = items.first(where: {
                if case .finder(let id) = $0.source { return id == identity }
                return false
            }) {
                existingMatches.append(existing)
                continue
            }
            guard seenInBatch.insert(identity).inserted else { continue }
            stagedNew.append(ShelfItem(
                id: UUID(),
                displayName: identity.url.lastPathComponent,
                source: .finder(identity: identity),
                addedAt: Date(),
                isInvalid: false
            ))
        }

        guard items.count + stagedNew.count <= maxItemsLimit else {
            throw ShelfError.itemLimitExceeded(maxItems: maxItemsLimit)
        }

        items.append(contentsOf: stagedNew)
        if let last = stagedNew.last ?? existingMatches.last {
            highlightedID = last.id
        }
        return stagedNew + existingMatches
    }

    func validatedItems(ids: [UUID]? = nil) -> [ShelfItem] {
        let targetIDs = ids.map(Set.init)
        var valid: [ShelfItem] = []

        for idx in items.indices {
            if let targetIDs, !targetIDs.contains(items[idx].id) { continue }
            let ok: Bool
            switch items[idx].source {
            case .capture(_, let url, _):
                ok = FileManager.default.fileExists(atPath: url.path)
            case .finder(let identity):
                ok = identity.isStillValid()
            }
            items[idx].isInvalid = !ok
            if ok {
                valid.append(items[idx])
            }
        }
        return valid
    }

    func remove(ids: Set<UUID>) {
        let removed = items.filter { ids.contains($0.id) }
        items.removeAll { ids.contains($0.id) }
        for item in removed {
            if case .capture(_, let url, _) = item.source {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func clear() {
        let all = Set(items.map(\.id))
        remove(ids: all)
    }

    func cleanupSession() {
        clear()
        try? FileManager.default.removeItem(at: sessionDirectory)
    }

    private func ensureSessionDirectory() throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: sessionDirectory.path) {
            do {
                try fm.createDirectory(at: sessionDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessionDirectory.path)
            } catch {
                throw ShelfError.storageFailed(error.localizedDescription)
            }
        }
    }

    private func encodePNG(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ShelfError.encodingFailed
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ShelfError.encodingFailed
        }
        return data as Data
    }
}
