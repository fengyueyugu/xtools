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
    struct Key: Codable, Hashable, Sendable {
        enum Volume: Codable, Hashable, Sendable {
            case uuid(String)
            case device(dev_t)
        }
        let volume: Volume
        let inode: ino_t
        let birthSec: Int
        let birthNsec: Int

        init(_ info: stat, at url: URL) {
            // Device numbers can be reassigned when macOS remounts a volume.
            if let uuid = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString {
                volume = .uuid(uuid)
            } else {
                volume = .device(info.st_dev)
            }
            inode = info.st_ino
            birthSec = info.st_birthtimespec.tv_sec
            birthNsec = info.st_birthtimespec.tv_nsec
        }
    }
    let key: Key

    fileprivate init(url: URL, key: Key) {
        self.url = url
        self.key = key
    }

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
        self.key = Key(info, at: self.url)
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
              Key(info, at: url) == key else { return nil }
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

/// Only completed deliveries enter the index. The index never supplies a path
/// to delete: generated files have local names, Finder paths are references.
private struct ShelfIndex: Codable {
    struct Entry: Codable {
        struct Capture: Codable {
            let resultID: UUID
            let revision: UUID
            let bytes: Int
            let modified: Date
        }

        let id: UUID
        let addedAt: Date
        let key: ShelfFileIdentity.Key
        let path: String
        let capture: Capture?

        init(_ item: ShelfItem) throws {
            id = item.id
            addedAt = item.addedAt
            switch item.source {
            case .finder(let file):
                key = file.key
                path = file.url.path
                capture = nil
            case .capture(let resultID, let url, let bytes):
                guard let file = item.generatedFile, let revision = item.revision,
                      let modified = item.generatedModification else { throw ShelfError.staleRevision }
                key = file.key
                path = url.lastPathComponent
                capture = Capture(resultID: resultID, revision: revision, bytes: bytes, modified: modified)
            }
        }

        func restore(in directory: URL, budget: inout Int) throws -> ShelfItem {
            if let capture {
                guard path.range(of: #"\Acapture-[A-F0-9]{8}-[A-F0-9]{3}\.(png|txt)\z"#,
                                 options: .regularExpression) != nil,
                      capture.bytes > 0, capture.bytes <= budget else { throw CocoaError(.fileReadCorruptFile) }
                budget -= capture.bytes
                let url = directory.appendingPathComponent(path, isDirectory: false)
                return ShelfItem(id: id, displayName: path,
                    source: .capture(resultID: capture.resultID, fileURL: url, byteSize: capture.bytes),
                    addedAt: addedAt, isInvalid: false, revision: capture.revision,
                    generatedFile: ShelfFileIdentity(url: url, key: key), generatedModification: capture.modified)
            }
            guard path.hasPrefix("/"), !path.contains("\0") else { throw CocoaError(.fileReadCorruptFile) }
            let url = URL(fileURLWithPath: path, isDirectory: false)
            return ShelfItem(id: id, displayName: url.lastPathComponent,
                source: .finder(identity: ShelfFileIdentity(url: url, key: key)), addedAt: addedAt, isInvalid: false)
        }
    }

    let version: Int
    let entries: [Entry]
}

private final class ShelfArchive {
    let directory: URL
    private var indexURL: URL { directory.appendingPathComponent("index.json", isDirectory: false) }
    private var lastIndex: Data?
    private(set) var loaded = false
    private let files = FileManager.default

    init(directory: URL) { self.directory = directory }

    private func readIndex() throws -> Data? {
        var info = stat()
        guard lstat(indexURL.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw CocoaError(.fileReadUnknown)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              info.st_size <= 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        return try Data(contentsOf: indexURL)
    }

    func load(maxItems: Int, maxBytes: Int) throws -> [ShelfItem] {
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == getuid() else { throw CocoaError(.fileReadNoPermission) }
        if info.st_mode & 0o777 != 0o700 {
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        guard let data = try readIndex() else { loaded = true; return [] }
        let index = try JSONDecoder().decode(ShelfIndex.self, from: data)
        guard index.version == 1, index.entries.count <= maxItems,
              Set(index.entries.map(\.id)).count == index.entries.count else { throw CocoaError(.fileReadCorruptFile) }
        var budget = maxBytes
        let items = try index.entries.map { try $0.restore(in: directory, budget: &budget) }
        let generated = items.filter { $0.captureID != nil }
        guard Set(generated.map(\.fileURL)).count == generated.count else { throw CocoaError(.fileReadCorruptFile) }
        lastIndex = data
        loaded = true
        return items
    }

    func save(_ items: [ShelfItem]) throws {
        guard loaded else { throw ShelfError.storageFailed("索引无法读取，已保留原文件。") }
        let entries = try items.filter { !$0.superseded }.map(ShelfIndex.Entry.init)
        let data = try JSONEncoder().encode(ShelfIndex(version: 1, entries: entries))
        // Never overwrite a newer snapshot from another instance.
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, try readIndex() == lastIndex else {
            throw ShelfError.storageFailed("暂存架已在其他位置更改，请重新打开 XTools。")
        }
        let temp = directory.appendingPathComponent(".index-" + UUID().uuidString)
        try data.write(to: temp, options: .withoutOverwriting)
        defer { try? files.removeItem(at: temp) }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        guard rename(temp.path, indexURL.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        lastIndex = data
    }
}

@MainActor
final class ShelfStore: ObservableObject {
    nonisolated static let maxItems = 20
    nonisolated static let maxImageBytes = 128 * 1024 * 1024

    @Published private(set) var items: [ShelfItem] = []
    @Published var highlightedID: UUID?
    @Published private(set) var selection: Set<UUID> = []
    @Published private(set) var storageIssue: String?
    private var archive: ShelfArchive?
    private var pending: [UUID: UUID] = [:]
    // A revoked token no longer permits publication, but its encoder must
    // still finish and dispose of the output before quitting or updating.
    private var writing = Set<UUID>()
    private var currentRevisions: [UUID: UUID] = [:]
    private var revisionOrder: [UUID] = []
    var hasPendingWrites: Bool { !writing.isEmpty }
    var updateBlockingCount: Int { writing.count + (archive == nil ? items.count : 0) }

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

    convenience init(persistentDirectory: URL) {
        self.init(sessionDirectory: persistentDirectory)
        let storage = ShelfArchive(directory: persistentDirectory)
        archive = storage
        do {
            items = try storage.load(maxItems: maxItemsLimit, maxBytes: maxImageBytesLimit)
            // Finder references may be on disconnected volumes. Check them on
            // demand when the panel opens, not on every application launch.
            for i in items.indices where items[i].captureID != nil {
                items[i].isInvalid = !items[i].isCurrent
            }
        } catch {
            storageIssue = "无法读取暂存架，原文件已保留。请检查暂存架目录后重新打开 XTools。"
        }
    }

    private func save(_ next: [ShelfItem]) throws {
        guard let archive else { return }
        do {
            try archive.save(next)
            storageIssue = nil
        } catch {
            let failure = (error as? ShelfError) ?? .storageFailed(error.localizedDescription)
            storageIssue = failure.localizedDescription
            throw failure
        }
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
        var retired: [ShelfItem] = []
        for i in items.indices where items[i].captureID == result.id && items[i].revision != result.revision && !items[i].superseded {
            retired.append(items[i])
            items[i].superseded = true
            items[i].isInvalid = true
        }
        guard !retired.isEmpty else { return }
        do { try save(items) } catch { return }
        removeGeneratedFiles(retired)
    }

    private func removeGeneratedFiles(_ rows: [ShelfItem]) {
        for row in rows where row.captureID != nil && row.isCurrent {
            if unlink(row.fileURL.path) != 0 && errno != ENOENT {
                storageIssue = "部分旧文件未能删除，请检查暂存架目录的写入权限。"
            }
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
        if archive?.loaded == false { throw ShelfError.storageFailed(storageIssue ?? "暂存架不可用") }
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
        let job = WriteJob(result: result, text: text, directory: sessionDirectory, temporary: archive == nil,
                           limit: maxImageBytesLimit, old: old)
        pending[result.id] = job.token
        writing.insert(job.token)
        return job
    }

    private func finish(_ job: WriteJob) {
        writing.remove(job.token)
        if pending[job.result.id] == job.token { pending[job.result.id] = nil }
    }

    private func publish(_ created: [ShelfItem], job: WriteJob) throws -> ShelfItem {
        var installed = false
        defer { if !installed { removeGeneratedFiles(created) } }
        guard pending[job.result.id] == job.token, !Task.isCancelled else { throw ShelfError.staleRevision }
        let prior = items.filter { $0.captureID == job.result.id }
        var next = items.filter { $0.captureID != job.result.id }
        guard next.count + created.count <= maxItemsLimit else { throw ShelfError.itemLimitExceeded(maxItems: maxItemsLimit) }
        let index = items.firstIndex { $0.captureID == job.result.id } ?? next.endIndex
        next.insert(contentsOf: created, at: index)
        guard next.reduce(0, { $0 + $1.captureBytes }) <= maxImageBytesLimit else {
            throw ShelfError.imageBudgetExceeded(maxBytes: maxImageBytesLimit)
        }
        try save(next)
        items = next
        installed = true
        highlightedID = created[0].id
        selection = Set(created.map(\.id))
        removeGeneratedFiles(prior)
        return created[0]
    }

    private struct WriteJob: Sendable {
        let token = UUID()
        let result: CaptureResult
        let text: String?
        let directory: URL
        let temporary: Bool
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
                if temporary { try TemporaryMedia.track(directory) }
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

        if !stagedNew.isEmpty {
            let next = items + stagedNew
            try save(next)
            items = next
        }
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
        guard !removed.isEmpty else { return }
        let next = items.filter { !ids.contains($0.id) }
        do { try save(next) } catch { return }
        for item in removed {
            if let id = item.captureID { pending.removeValue(forKey: id) }
        }
        selection.subtract(ids)
        items = next
        removeGeneratedFiles(removed)
    }

    func clear() {
        pending.removeAll()
        let all = Set(items.map(\.id))
        remove(ids: all)
    }

    func cleanupSession() {
        pending.removeAll()
        guard archive == nil else { return }
        clear()
        try? FileManager.default.removeItem(at: sessionDirectory)
    }
}
