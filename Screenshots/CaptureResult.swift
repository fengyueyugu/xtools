import AppKit

struct CaptureResult: Identifiable {
    let id: UUID
    let revision: UUID
    private(set) var encodedPNG: Data?
    private(set) var image: CGImage
    let mode: CaptureMode
    let format: String
    let file: URL?
    let displayID: CGDirectDisplayID?
    private(set) var editDocument: CaptureEditDocument?
    let isEdited: Bool
    var isStagedOnly = false
    private let fileIdentity: FileIdentity?

    init(id: UUID = UUID(), revision: UUID = UUID(), encodedPNG: Data? = nil, image: CGImage, mode: CaptureMode, format: String, file: URL?, displayID: CGDirectDisplayID?,
         editDocument: CaptureEditDocument? = nil, isEdited: Bool = false) {
        self.id = id
        self.revision = revision
        self.encodedPNG = encodedPNG.flatMap { $0.count <= Self.cacheLimit ? $0 : nil }
        self.image = image
        self.mode = mode
        self.format = format
        self.file = file
        self.displayID = displayID
        self.editDocument = editDocument
        self.isEdited = isEdited
        fileIdentity = file.flatMap(FileIdentity.init)
    }

    // Preserve the immutable PNG already created for delivery. Never persist a screenshot for this.
    func compactForRecall() throws -> Self {
        guard let encodedPNG, image.width * image.height >= 1_000_000,
              let source = CGImageSourceCreateWithData(encodedPNG as CFData, nil),
              let lazy = CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCache: false] as CFDictionary),
              lazy.width == image.width, lazy.height == image.height else { return self }
        var result = self
        result.image = lazy
        if let doc = editDocument, doc.marks.isEmpty, !doc.shadow {
            result.editDocument = try CaptureEditDocument(image: lazy, size: doc.size)
        }
        return result
    }

    func preparingTransfer(forStaging: Bool = false) async throws -> Self {
        guard encodedPNG == nil else { return self }
        let bytes = try await CaptureWorker.shared.run { try CaptureRaster.encode(image, format: "png") }
        try Task.checkCancellation()
        var prepared = self
        if forStaging || bytes.count <= Self.cacheLimit { prepared.encodedPNG = bytes }
        return prepared
    }

    private static let cacheLimit = 8 * 1024 * 1024

    func afterStaging() -> Self {
        var result = self
        if (encodedPNG?.count ?? 0) > Self.cacheLimit { result.encodedPNG = nil }
        return result
    }

    var availableFile: URL? {
        guard let file, let fileIdentity, FileIdentity(file) == fileIdentity else { return nil }
        return file
    }

    func saving(to file: URL) -> Self {
        Self(id: id, revision: revision, encodedPNG: encodedPNG, image: image, mode: mode, format: format, file: file, displayID: displayID,
             editDocument: editDocument, isEdited: isEdited)
    }

    private struct FileIdentity: Equatable {
        let volume: NSNumber
        let inode: NSNumber
        let size: NSNumber
        let modified: Date

        init?(_ file: URL) {
            guard let info = try? FileManager.default.attributesOfItem(atPath: file.path),
                  info[.type] as? FileAttributeType == .typeRegular,
                  let volume = info[.systemNumber] as? NSNumber, let inode = info[.systemFileNumber] as? NSNumber,
                  let size = info[.size] as? NSNumber, let modified = info[.modificationDate] as? Date else { return nil }
            self.volume = volume
            self.inode = inode
            self.size = size
            self.modified = modified
        }
    }
}

struct CaptureDragFile {
    private static let retention: TimeInterval = 3_600
    private static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("xtools-screenshot-drags", isDirectory: true)
    }
    let url: URL
    private let directory: URL

    init(result: CaptureResult) throws {
        let fs = FileManager.default
        let parent = Self.root
        try fs.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let properties = try fs.attributesOfItem(atPath: parent.path)
        guard properties[.type] as? FileAttributeType == .typeDirectory else { throw CocoaError(.fileWriteInvalidFileName) }
        Self.removeExpired()
        let dir = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fs.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            // A receiver can read the URL much later. Always offer the capture's own pixels.
            let format = result.file == nil ? "png" : result.format
            let name = result.file?.lastPathComponent ?? "XTools " + String(result.id.uuidString.prefix(8)) + "." + format
            let file = dir.appendingPathComponent(name)
            let cached = format == "png" ? result.encodedPNG : nil
            let bytes = try cached ?? CaptureRaster.encode(result.image, format: format)
            try bytes.write(to: file, options: .withoutOverwriting)
            try fs.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            url = file
            directory = dir
        } catch {
            try? fs.removeItem(at: dir)
            throw error
        }
    }

    func finish(accepted: Bool) {
        if accepted {
            // Web upload targets can read the URL after the drag has ended.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.retention) {
                try? FileManager.default.removeItem(at: directory)
            }
        } else {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func removeExpired() {
        let fs = FileManager.default
        let parent = root
        guard (try? fs.attributesOfItem(atPath: parent.path)[.type] as? FileAttributeType) == .typeDirectory else { return }
        guard let entries = try? fs.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.creationDateKey, .isDirectoryKey]) else { return }
        let cutoff = Date().addingTimeInterval(-retention)
        for entry in entries where UUID(uuidString: entry.lastPathComponent) != nil {
            guard let attrs = try? entry.resourceValues(forKeys: [.creationDateKey, .isDirectoryKey]),
                  attrs.isDirectory == true, let date = attrs.creationDate, date < cutoff else { continue }
            try? fs.removeItem(at: entry)
        }
    }
}
