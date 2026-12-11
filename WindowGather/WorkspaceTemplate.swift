import CoreGraphics
import Foundation

enum WorkspaceTemplateError: LocalizedError, Equatable {
    case fileTooLarge(limitBytes: Int)
    case unsupportedSchemaVersion(Int)
    case invalidJSON(String)
    case duplicateTemplateID(UUID)
    case emptyTemplateName
    case duplicateTemplateName(String)
    case emptyApps(String)
    case emptyBundleID(String)
    case duplicateBundleID(template: String, bundleID: String)
    case invalidRegionIndex(template: String, bundleID: String, regionIndex: Int, maxRegions: Int)
    case invalidDividers(template: String, detail: String)
    case invalidNormalizedFrame(template: String)
    case storageFailed(String)

    var errorDescription: String? {
        switch self {
        case .fileTooLarge(let limit):
            return "工作区配置文件超过大小上限（\(limit) 字节）。"
        case .unsupportedSchemaVersion(let version):
            return "不支持的工作区配置版本：v\(version)。"
        case .invalidJSON(let detail):
            return "工作区配置格式无效：\(detail)"
        case .duplicateTemplateID(let id):
            return "存在重复的工作区模板 ID：\(id.uuidString)。"
        case .emptyTemplateName:
            return "工作区模板名称不能为空。"
        case .duplicateTemplateName(let name):
            return "存在重名工作区模板：「\(name)」。"
        case .emptyApps(let name):
            return "工作区「\(name)」至少需要包含一个应用。"
        case .emptyBundleID(let name):
            return "工作区「\(name)」包含无效的应用标识。"
        case .duplicateBundleID(let name, let bundleID):
            return "工作区「\(name)」中应用 \(bundleID) 重复出现。"
        case .invalidRegionIndex(let name, let bundleID, let region, let maxRegions):
            return "工作区「\(name)」中应用 \(bundleID) 的分区索引 \(region) 超出范围（0..<\(maxRegions)）。"
        case .invalidDividers(let name, let detail):
            return "工作区「\(name)」的分隔线无效：\(detail)"
        case .invalidNormalizedFrame(let name):
            return "工作区「\(name)」的归一化区域范围无效。"
        case .storageFailed(let detail):
            return "写入工作区配置失败：\(detail)"
        }
    }
}

struct WorkspaceNormalizedRect: Codable, Equatable, Hashable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ rect: CGRect) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }

    var isValid: Bool {
        x.isFinite && y.isFinite && width.isFinite && height.isFinite && width > 0 && height > 0
            && x >= -0.05 && y >= -0.05 && width <= 1.05 && height <= 1.05
    }
}

enum WorkspaceModeID: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case maximized
    case tiled

    init(_ mode: WindowGatherMode) {
        switch mode {
        case .maximized: self = .maximized
        case .tiled: self = .tiled
        }
    }

    var gatherMode: WindowGatherMode {
        switch self {
        case .maximized: .maximized
        case .tiled: .tiled
        }
    }
}

enum WorkspacePresetID: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case columns
    case threeColumns
    case rows
    case quadrants

    init(_ preset: WindowGatherPreset) {
        switch preset {
        case .columns: self = .columns
        case .threeColumns: self = .threeColumns
        case .rows: self = .rows
        case .quadrants: self = .quadrants
        }
    }

    var gatherPreset: WindowGatherPreset {
        switch self {
        case .columns: .columns
        case .threeColumns: .threeColumns
        case .rows: .rows
        case .quadrants: .quadrants
        }
    }

    var regionCount: Int { gatherPreset.regions.count }
    var expectedColumnDividerCount: Int { gatherPreset.defaultColumnDividers.count }
}

struct WorkspaceLayoutSpec: Codable, Equatable, Hashable, Sendable {
    let mode: WorkspaceModeID
    let preset: WorkspacePresetID
    let columns: [Double]
    let row: Double
    let normalizedFrame: WorkspaceNormalizedRect?

    init(
        mode: WorkspaceModeID,
        preset: WorkspacePresetID,
        columns: [Double],
        row: Double,
        normalizedFrame: WorkspaceNormalizedRect? = nil
    ) {
        self.mode = mode
        self.preset = preset
        self.columns = columns
        self.row = row
        self.normalizedFrame = normalizedFrame
    }
}

struct WorkspaceTemplate: Identifiable, Codable, Equatable, Hashable, Sendable {
    struct AppEntry: Codable, Equatable, Hashable, Sendable {
        let bundleID: String
        let displayName: String
        let regionIndex: Int

        init(bundleID: String, displayName: String, regionIndex: Int) {
            self.bundleID = bundleID
            self.displayName = displayName
            self.regionIndex = regionIndex
        }
    }

    let id: UUID
    let name: String
    let apps: [AppEntry]
    let layout: WorkspaceLayoutSpec
    let preferredDisplayID: String?

    init(
        id: UUID = UUID(),
        name: String,
        apps: [AppEntry],
        layout: WorkspaceLayoutSpec,
        preferredDisplayID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.apps = apps
        self.layout = layout
        self.preferredDisplayID = preferredDisplayID
    }
}

final class WorkspaceTemplateStore {
    static let schemaVersion = 1
    static let maxFileBytes = 1_048_576
    static let fileName = "workspaces-v1.json"

    private struct Envelope: Codable {
        let schemaVersion: Int
        let workspaces: [WorkspaceTemplate]
    }

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent(Self.fileName, isDirectory: false) }

    init(directory: URL = WorkspaceTemplateStore.defaultDirectory()) {
        self.directory = directory
    }

    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("XTools", isDirectory: true)
    }

    static func validate(_ templates: [WorkspaceTemplate]) throws {
        var seenIDs = Set<UUID>()
        var seenNames = Set<String>()
        for template in templates {
            guard seenIDs.insert(template.id).inserted else {
                throw WorkspaceTemplateError.duplicateTemplateID(template.id)
            }
            let trimmedName = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                throw WorkspaceTemplateError.emptyTemplateName
            }
            let normalizedName = trimmedName.lowercased()
            guard seenNames.insert(normalizedName).inserted else {
                throw WorkspaceTemplateError.duplicateTemplateName(trimmedName)
            }
            guard !template.apps.isEmpty else {
                throw WorkspaceTemplateError.emptyApps(trimmedName)
            }
            let maxRegions = template.layout.preset.regionCount
            var seenBundles = Set<String>()
            for entry in template.apps {
                let bid = entry.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !bid.isEmpty else {
                    throw WorkspaceTemplateError.emptyBundleID(trimmedName)
                }
                guard seenBundles.insert(bid).inserted else {
                    throw WorkspaceTemplateError.duplicateBundleID(template: trimmedName, bundleID: bid)
                }
                guard (0..<maxRegions).contains(entry.regionIndex) else {
                    throw WorkspaceTemplateError.invalidRegionIndex(
                        template: trimmedName,
                        bundleID: bid,
                        regionIndex: entry.regionIndex,
                        maxRegions: maxRegions
                    )
                }
            }
            let expectedCols = template.layout.preset.expectedColumnDividerCount
            guard template.layout.columns.count == expectedCols else {
                throw WorkspaceTemplateError.invalidDividers(
                    template: trimmedName,
                    detail: "预期 \(expectedCols) 条列分隔线，实际为 \(template.layout.columns.count)"
                )
            }
            var previous: Double = 0
            for value in template.layout.columns {
                guard value.isFinite, value > previous, value < 1 else {
                    throw WorkspaceTemplateError.invalidDividers(
                        template: trimmedName,
                        detail: "列分隔值必须有限且严格递增于 (0, 1)"
                    )
                }
                previous = value
            }
            guard template.layout.row.isFinite, template.layout.row > 0, template.layout.row < 1 else {
                throw WorkspaceTemplateError.invalidDividers(
                    template: trimmedName,
                    detail: "行分隔值必须有限且位于 (0, 1)"
                )
            }
            if let frame = template.layout.normalizedFrame, !frame.isValid {
                throw WorkspaceTemplateError.invalidNormalizedFrame(template: trimmedName)
            }
        }
    }

    func load() throws -> [WorkspaceTemplate] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            return []
        }
        let attrs = try fm.attributesOfItem(atPath: fileURL.path)
        if let size = (attrs[.size] as? NSNumber)?.intValue, size > Self.maxFileBytes {
            throw WorkspaceTemplateError.fileTooLarge(limitBytes: Self.maxFileBytes)
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw WorkspaceTemplateError.storageFailed(error.localizedDescription)
        }
        guard data.count <= Self.maxFileBytes else {
            throw WorkspaceTemplateError.fileTooLarge(limitBytes: Self.maxFileBytes)
        }
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw WorkspaceTemplateError.invalidJSON(error.localizedDescription)
        }
        guard envelope.schemaVersion == Self.schemaVersion else {
            throw WorkspaceTemplateError.unsupportedSchemaVersion(envelope.schemaVersion)
        }
        try Self.validate(envelope.workspaces)
        return envelope.workspaces
    }

    func replaceAll(_ templates: [WorkspaceTemplate]) throws {
        try Self.validate(templates)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(Envelope(schemaVersion: Self.schemaVersion, workspaces: templates))
        } catch {
            throw WorkspaceTemplateError.storageFailed(error.localizedDescription)
        }
        guard data.count <= Self.maxFileBytes else {
            throw WorkspaceTemplateError.fileTooLarge(limitBytes: Self.maxFileBytes)
        }

        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            do {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            } catch {
                throw WorkspaceTemplateError.storageFailed(error.localizedDescription)
            }
        }

        let tmpURL = directory.appendingPathComponent(".workspaces-v1.\(UUID().uuidString).tmp", isDirectory: false)
        do {
            let fd = open(tmpURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            guard fd >= 0 else {
                throw WorkspaceTemplateError.storageFailed(String(cString: strerror(errno)))
            }
            defer { close(fd) }
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let n = write(fd, base.advanced(by: written), raw.count - written)
                    if n <= 0 {
                        throw WorkspaceTemplateError.storageFailed(String(cString: strerror(errno)))
                    }
                    written += n
                }
            }
            if fsync(fd) != 0 {
                throw WorkspaceTemplateError.storageFailed(String(cString: strerror(errno)))
            }
        } catch {
            try? fm.removeItem(at: tmpURL)
            if let wsErr = error as? WorkspaceTemplateError { throw wsErr }
            throw WorkspaceTemplateError.storageFailed(error.localizedDescription)
        }

        do {
            if rename(tmpURL.path, fileURL.path) != 0 {
                let msg = String(cString: strerror(errno))
                try? fm.removeItem(at: tmpURL)
                throw WorkspaceTemplateError.storageFailed(msg)
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            try? fm.removeItem(at: tmpURL)
            if let wsErr = error as? WorkspaceTemplateError { throw wsErr }
            throw WorkspaceTemplateError.storageFailed(error.localizedDescription)
        }
    }
}
