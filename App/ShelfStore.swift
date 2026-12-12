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
    case staleRevision
    case encodingFailed
    case storageFailed(String)

    var errorDescription: String? {
        switch self {
        case .itemLimitExceeded(let maxItems):
            return "暂存架最多容纳 \(maxItems) 项，请先清理后再添加。"
        case .imageBudgetExceeded(let maxBytes):
            return "暂存架图片总大小超过上限（\(maxBytes / (1024 * 1024)) MiB）。"
        case .nonRegularFile(let name):
            return "「\(name)」不是普通文件（不支持符号链接或目录）。"
        case .emptyOrUnreadable(let detail):
            return "无法读取文件：\(detail)"
        case .staleRevision: return "成品已变化或被移除，请从最新截图重试。"
        case .encodingFailed:
            return "截图 PNG 编码失败。"
        case .storageFailed(let detail):
            return "暂存架写入失败：\(detail)"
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

    struct Version: Equatable, Sendable {
        let seconds: Int
        let nanoseconds: Int
        let size: off_t
        let changedSeconds: Int
        let changedNanoseconds: Int
    }

    func version() -> Version? {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_dev == device, info.st_ino == inode,
              info.st_birthtimespec.tv_sec == birthSec, info.st_birthtimespec.tv_nsec == birthNsec else { return nil }
        return Version(seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec, size: info.st_size,
                       changedSeconds: info.st_ctimespec.tv_sec, changedNanoseconds: info.st_ctimespec.tv_nsec)
    }

    func isStillValid() -> Bool { version() != nil }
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
    var revision: UUID?
    var generatedFile: ShelfFileIdentity?
    var generatedModification: Date?
    var isCurrent: Bool {
        guard !superseded else { return false }
        switch source {
        case .finder(let identity): return identity.isStillValid()
        case .capture(_, let url, let size):
            guard let generatedFile, generatedFile.isStillValid(),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
            return attrs[.modificationDate] as? Date == generatedModification && attrs[.size] as? Int == size
        }
    }
    var superseded = false
    var finderVersion: ShelfFileIdentity.Version?
    var isNote: Bool { captureID != nil && fileURL.pathExtension == "txt" }
    var captureID: UUID? {
        if case .capture(let result, _, _) = source { return result }
        return nil
    }

    var fileURL: URL {
        switch source {
        case .capture(_, let url, _): return url
        case .finder(let identity): return identity.url
        }
    }

    var captureBytes: Int {
        guard !superseded else { return 0 }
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
    @Published private(set) var selection: Set<UUID> = []
    private var pending: [UUID: UUID] = [:]
    private var currentRevisions: [UUID: UUID] = [:]
    private var revisionOrder: [UUID] = []
    var hasPendingWrites: Bool { !pending.isEmpty }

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

    // A pinned edit invalidates both the PNG and any text derived from the previous pixels.
    func invalidateEarlierVersions(of result: CaptureResult) {
        pending.removeValue(forKey: result.id)
        currentRevisions[result.id] = result.revision
        revisionOrder.removeAll { $0 == result.id }
        revisionOrder.append(result.id)
        // Keep a bounded set of recently edited IDs in addition to active shelf entries.
        if revisionOrder.count > 64, let index = revisionOrder.firstIndex(where: { id in
            !items.contains { $0.captureID == id } && pending[id] == nil
        }) {
            currentRevisions.removeValue(forKey: revisionOrder.remove(at: index))
        }
        for i in items.indices where items[i].captureID == result.id && items[i].revision != result.revision {
            if items[i].isCurrent { try? FileManager.default.removeItem(at: items[i].fileURL) }
            items[i].superseded = true
            items[i].isInvalid = true
        }
    }

    private func existing(_ result: CaptureResult) -> ShelfItem? {
        items.first { $0.captureID == result.id && $0.revision == result.revision && !$0.isNote &&
            $0.isCurrent }
    }

    func containsImage(_ result: CaptureResult) -> Bool {
        if existing(result) != nil { return true }
        // A Finder row is stable across in-place edits. Each set of pixels
        // owns a separate pin ID, so closing one cannot discard another.
        return items.contains { item in
            guard case .finder(let identity) = item.source, let version = item.finderVersion,
                  item.revision == result.id, result.revision == result.id else { return false }
            return identity.version() == version
        }
    }

    func imageForPin(id: UUID) async throws -> CaptureResult {
        guard let item = validatedItems(ids: [id]).first, !item.isNote else { throw ShelfError.staleRevision }
        let image = try await CaptureWorker.shared.run {
            guard item.isCurrent,
                  let source = CGImageSourceCreateWithURL(item.fileURL as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0, w <= 36_000_000 / h else { throw ShelfError.emptyOrUnreadable("图片无效或尺寸过大") }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(w, h)]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                else { throw ShelfError.emptyOrUnreadable("无法解码图片") }
            return image
        }
        try Task.checkCancellation()
        guard validatedItems(ids: [id]).first == item else { throw ShelfError.staleRevision }
        guard let revision = item.revision else { throw ShelfError.staleRevision }
        return CaptureResult(id: item.captureID ?? revision, revision: revision, image: image,
                             mode: .area, format: "png", file: nil, displayID: nil)
    }

    // Synchronous path for headless callers. Interactive staging always goes through stage(_:text:).
    @discardableResult
    func addCapture(_ result: CaptureResult) throws -> ShelfItem {
        if let same = existing(result) {
            highlightedID = same.id
            selection = [same.id]
            return same
        }
        let job = try prepare(result, text: nil)
        defer { finish(job) }
        let created = try job.write()
        return try publish(created, job: job)
    }

    @discardableResult
    func stage(_ result: CaptureResult, text: String? = nil) async throws -> ShelfItem {
        if text == nil, let same = existing(result) {
            highlightedID = same.id
            selection = [same.id]
            return same
        }
        let job = try prepare(result, text: text)
        defer { finish(job) }
        let created = try await CaptureWorker.shared.run { try job.write() }
        return try publish(created, job: job)
    }

    private func prepare(_ result: CaptureResult, text: String?) throws -> WriteJob {
        if let authoritative = currentRevisions[result.id], authoritative != result.revision {
            throw ShelfError.staleRevision
        }
        if result.isEdited { invalidateEarlierVersions(of: result) }
        let old = items.filter { $0.captureID == result.id }
        if let text, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ShelfError.emptyOrUnreadable("请先填写文字")
        }
        let count = text == nil ? 1 : 2
        guard items.count - old.count + count <= maxItemsLimit else {
            throw ShelfError.itemLimitExceeded(maxItems: maxItemsLimit)
        }
        let job = WriteJob(result: result, text: text, directory: sessionDirectory,
                           limit: maxImageBytesLimit, old: old)
        pending[result.id] = job.token
        return job
    }

    private func finish(_ job: WriteJob) {
        if pending[job.result.id] == job.token { pending[job.result.id] = nil }
    }

    private func publish(_ created: [ShelfItem], job: WriteJob) throws -> ShelfItem {
        var installed = false
        defer { if !installed { for item in created { try? FileManager.default.removeItem(at: item.fileURL) } } }
        guard pending[job.result.id] == job.token, !Task.isCancelled else { throw ShelfError.staleRevision }
        let prior = items.filter { $0.captureID == job.result.id }
        var next = items.filter { $0.captureID != job.result.id }
        guard next.count + created.count <= maxItemsLimit else { throw ShelfError.itemLimitExceeded(maxItems: maxItemsLimit) }
        let index = items.firstIndex { $0.captureID == job.result.id } ?? next.endIndex
        next.insert(contentsOf: created, at: index)
        guard next.reduce(0, { $0 + $1.captureBytes }) <= maxImageBytesLimit else {
            throw ShelfError.imageBudgetExceeded(maxBytes: maxImageBytesLimit)
        }
        items = next
        installed = true
        highlightedID = created[0].id
        selection = Set(created.map(\.id))
        for old in prior where old.isCurrent { try? FileManager.default.removeItem(at: old.fileURL) }
        return created[0]
    }

    private struct WriteJob: Sendable {
        let token = UUID()
        let result: CaptureResult
        let text: String?
        let directory: URL
        let limit: Int
        let old: [ShelfItem]

        func write() throws -> [ShelfItem] {
            let png = try result.encodedPNG ?? CaptureRaster.encode(result.image, format: "png")
            let note = text.map { Data($0.utf8) }
            guard png.count + (note?.count ?? 0) <= limit else { throw ShelfError.imageBudgetExceeded(maxBytes: limit) }
            let fm = FileManager.default
            var paths: [URL] = []
            do {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else {
                    throw ShelfError.nonRegularFile(directory.lastPathComponent)
                }
                try TemporaryMedia.track(directory)
                func file(_ bytes: Data, _ ext: String) throws -> ShelfItem {
                    let name = "capture-\(token.uuidString.prefix(12)).\(ext)"
                    let url = directory.appendingPathComponent(name)
                    try bytes.write(to: url, options: .withoutOverwriting)
                    paths.append(url)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    let id = old.first { $0.isNote == (ext == "txt") }?.id ?? UUID()
                    return ShelfItem(id: id, displayName: name,
                        source: .capture(resultID: result.id, fileURL: url, byteSize: bytes.count),
                        addedAt: Date(), isInvalid: false, revision: result.revision,
                        generatedFile: try ShelfFileIdentity(regularFileURL: url),
                        generatedModification: try fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
                }
                var created = [try file(png, "png")]
                if let note { created.append(try file(note, "txt")) }
                return created
            } catch {
                for path in paths { try? fm.removeItem(at: path) }
                throw ShelfError.storageFailed(error.localizedDescription)
            }
        }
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
        selection = Set((stagedNew + existingMatches).map(\.id))
        return stagedNew + existingMatches
    }

    func validatedItems(ids: [UUID]? = nil) -> [ShelfItem] {
        let targetIDs = ids.map(Set.init)
        var valid: [ShelfItem] = []

        for idx in items.indices {
            if let targetIDs, !targetIDs.contains(items[idx].id) { continue }
            let ok: Bool
            switch items[idx].source {
            case .capture:
                ok = items[idx].isCurrent
            case .finder(let identity):
                let version = identity.version()
                ok = version != nil
                if items[idx].finderVersion != version {
                    var updated = items[idx]
                    updated.finderVersion = version
                    updated.revision = version == nil ? nil : UUID()
                    items[idx] = updated
                }
            }
            if items[idx].isInvalid == ok { items[idx].isInvalid = !ok }
            if ok {
                valid.append(items[idx])
            }
        }
        return valid
    }

    func remove(ids: Set<UUID>) {
        let removed = items.filter { ids.contains($0.id) }
        for item in removed {
            if let id = item.captureID { pending.removeValue(forKey: id) }
        }
        selection.subtract(ids)
        items.removeAll { ids.contains($0.id) }
        for item in removed {
            if case .capture(_, let url, _) = item.source, item.isCurrent {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func clear() {
        pending.removeAll()
        let all = Set(items.map(\.id))
        remove(ids: all)
    }

    func cleanupSession() {
        clear()
        try? FileManager.default.removeItem(at: sessionDirectory)
    }
}
