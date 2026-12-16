import Darwin
import Foundation

struct MigrationJournalRecord: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Equatable, Sendable {
        case prepared
        case committed
    }

    let id: UUID
    var phase: Phase
    let modules: [MigrationModule]
    let backup: ConfigurationBackupSnapshot
    let createdAt: Date
}

enum MigrationRecoveryOutcome: Equatable, Sendable {
    case none
    case cleanedCommitted
    case rolledBackPrepared(modules: [MigrationModule])
    case rollbackFailed(modules: [MigrationModule], reason: String)
}

@MainActor
final class ConfigurationMigrationTransaction {
    nonisolated static let journalFileName = "configuration-migration-pending-v1.json"

    let directory: URL
    let adapters: ConfigurationAdapters
    private(set) var isApplying = false
    private(set) var blockedByPendingRecovery = false
    private(set) var lastRecoveryError: String?

    var journalURL: URL {
        directory.appendingPathComponent(Self.journalFileName, isDirectory: false)
    }

    init(
        directory: URL = WorkspaceTemplateStore.defaultDirectory(),
        adapters: ConfigurationAdapters
    ) {
        self.directory = directory
        self.adapters = adapters
    }

    @discardableResult
    func recoverBeforeLaunch() -> MigrationRecoveryOutcome {
        let fm = FileManager.default
        guard fm.fileExists(atPath: journalURL.path) else {
            blockedByPendingRecovery = false
            return .none
        }
        guard let data = try? Data(contentsOf: journalURL),
              let record = try? JSONDecoder().decode(MigrationJournalRecord.self, from: data) else {
            blockedByPendingRecovery = true
            lastRecoveryError = "待恢复的迁移日志损坏，请手动检查或重试。"
            return .rollbackFailed(modules: [], reason: lastRecoveryError ?? "")
        }

        switch record.phase {
        case .committed:
            try? fm.removeItem(at: journalURL)
            blockedByPendingRecovery = false
            return .cleanedCommitted
        case .prepared:
            do {
                try adapters.restore(backup: record.backup)
                try fm.removeItem(at: journalURL)
                blockedByPendingRecovery = false
                lastRecoveryError = nil
                return .rolledBackPrepared(modules: record.modules)
            } catch {
                blockedByPendingRecovery = true
                lastRecoveryError = error.localizedDescription
                return .rollbackFailed(modules: record.modules, reason: error.localizedDescription)
            }
        }
    }

    func apply(
        _ config: PortableConfiguration,
        modules: Set<MigrationModule>,
        injectFailureAfter: MigrationModule? = nil,
        simulateCrashBeforeCommit: Bool = false
    ) throws {
        guard !isApplying else {
            throw ConfigurationAdapterError.readbackMismatch("已有配置迁移事务正在进行。")
        }
        guard !blockedByPendingRecovery else {
            throw ConfigurationAdapterError.readbackMismatch("上次迁移尚未恢复完成，请先重试恢复。")
        }
        isApplying = true
        defer { isApplying = false }

        let sortedModules = modules.sorted { $0.rawValue < $1.rawValue }
        let backup = adapters.captureBackup(for: modules)
        var record = MigrationJournalRecord(
            id: UUID(),
            phase: .prepared,
            modules: sortedModules,
            backup: backup,
            createdAt: Date()
        )
        try writeJournalAtomic(record)

        do {
            try adapters.apply(config, modules: modules, injectFailureAfter: injectFailureAfter)
            if simulateCrashBeforeCommit {
                // Leave journal in .prepared state to simulate abnormal process exit mid-transaction
                return
            }
            record.phase = .committed
            try writeJournalAtomic(record)
            try? FileManager.default.removeItem(at: journalURL)
        } catch {
            do {
                try adapters.restore(backup: backup)
                try? FileManager.default.removeItem(at: journalURL)
                blockedByPendingRecovery = false
            } catch let restoreErr {
                blockedByPendingRecovery = true
                lastRecoveryError = restoreErr.localizedDescription
            }
            throw error
        }
    }

    private func writeJournalAtomic(_ record: MigrationJournalRecord) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(record)

        let tmp = directory.appendingPathComponent(".migration-\(UUID().uuidString).tmp", isDirectory: false)
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            throw ConfigurationAdapterError.workspaceSaveFailed(String(cString: strerror(errno)))
        }
        defer { close(fd) }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = write(fd, base.advanced(by: written), raw.count - written)
                if n <= 0 {
                    throw ConfigurationAdapterError.workspaceSaveFailed(String(cString: strerror(errno)))
                }
                written += n
            }
        }
        _ = fsync(fd)
        guard rename(tmp.path, journalURL.path) == 0 else {
            try? fm.removeItem(at: tmp)
            throw ConfigurationAdapterError.workspaceSaveFailed(String(cString: strerror(errno)))
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journalURL.path)
    }
}
