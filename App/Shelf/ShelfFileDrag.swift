import Foundation

enum ShelfDragError: LocalizedError, Equatable {
    case noValidItems
    case leaseBudgetExceeded(currentBytes: Int, maxBytes: Int)
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case .noValidItems:
            return "所选项均已失效，无法拖出。"
        case .leaseBudgetExceeded(let current, let maxBytes):
            return "交付暂存副本已达上限（\(current / (1024 * 1024))/\(maxBytes / (1024 * 1024)) MiB），请逐件另存或等待旧副本过期。"
        case .copyFailed(let detail):
            return "创建交付副本失败：\(detail)"
        }
    }
}

struct ShelfDeliveryLease: Identifiable, Equatable, Sendable {
    let id: UUID
    let directory: URL
    let urls: [URL]
    let leasedCopyURLs: [URL]
    let leasedBytes: Int
    let createdAt: TimeInterval
    let expiresAt: TimeInterval
}

@MainActor
final class ShelfFileDrag {
    nonisolated static let maxActiveLeaseBytes = 256 * 1024 * 1024
    nonisolated static let defaultLeaseTTL: TimeInterval = 3600

    let leaseRoot: URL
    let maxLeaseBytes: Int
    let leaseTTL: TimeInterval
    private let now: () -> TimeInterval
    private var expiry: Task<Void, Never>?
    private var acceptedIDs = Set<UUID>()
    private(set) var activeLeases: [UUID: ShelfDeliveryLease] = [:]

    var totalLeasedBytes: Int {
        activeLeases.values.reduce(0) { $0 + $1.leasedBytes }
    }

    init(
        leaseRoot: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtools-shelf-leases-\(UUID().uuidString)", isDirectory: true),
        maxLeaseBytes: Int = ShelfFileDrag.maxActiveLeaseBytes,
        leaseTTL: TimeInterval = ShelfFileDrag.defaultLeaseTTL,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.leaseRoot = leaseRoot
        self.maxLeaseBytes = maxLeaseBytes
        self.leaseTTL = leaseTTL
        self.now = now
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        expiry = nil
        guard let nearest = activeLeases.values.map(\.expiresAt).min() else { return }
        let delay = max(0.2, nearest - now())
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.pruneExpired()
        }
    }

    func pruneExpired() {
        let current = now()
        let expired = activeLeases.values.filter { $0.expiresAt <= current }
        for lease in expired {
            acceptedIDs.remove(lease.id)
            activeLeases.removeValue(forKey: lease.id)
            try? FileManager.default.removeItem(at: lease.directory)
        }
        scheduleExpiry()
    }

    func begin(items: [ShelfItem]) throws -> ShelfDeliveryLease {
        pruneExpired()
        guard !items.isEmpty, !items.contains(where: { !$0.isCurrent || $0.isInvalid }) else { throw ShelfDragError.noValidItems }

        let neededBytes = items.reduce(0) { $0 + $1.captureBytes }
        guard totalLeasedBytes + neededBytes <= maxLeaseBytes else {
            throw ShelfDragError.leaseBudgetExceeded(currentBytes: totalLeasedBytes, maxBytes: maxLeaseBytes)
        }

        let leaseID = UUID()
        let leaseDir = leaseRoot.appendingPathComponent(leaseID.uuidString, isDirectory: true)
        var deliveryURLs: [URL] = []
        var copyURLs: [URL] = []

        do {
            if neededBytes > 0 {
                try FileManager.default.createDirectory(at: leaseDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            if neededBytes > 0 { try TemporaryMedia.track(leaseRoot) }
            for item in items {
                switch item.source {
                case .capture(_, let srcURL, _):
                    let dst = leaseDir.appendingPathComponent(item.displayName, isDirectory: false)
                    try FileManager.default.copyItem(at: srcURL, to: dst)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dst.path)
                    deliveryURLs.append(dst)
                    copyURLs.append(dst)
                case .finder(let identity):
                    deliveryURLs.append(identity.url)
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: leaseDir)
            throw ShelfDragError.copyFailed(error.localizedDescription)
        }

        let ts = now()
        let lease = ShelfDeliveryLease(
            id: leaseID,
            directory: leaseDir,
            urls: deliveryURLs,
            leasedCopyURLs: copyURLs,
            leasedBytes: neededBytes,
            createdAt: ts,
            expiresAt: ts + leaseTTL
        )
        activeLeases[leaseID] = lease
        scheduleExpiry()
        return lease
    }

    func complete(leaseID: UUID, accepted: Bool) {
        if accepted, activeLeases[leaseID] != nil { acceptedIDs.insert(leaseID) }
        if !accepted {
            if let lease = activeLeases.removeValue(forKey: leaseID) {
                try? FileManager.default.removeItem(at: lease.directory)
            }
        }
        pruneExpired()
    }

    func shutdown() {
        expiry?.cancel()
        expiry = nil
        for lease in activeLeases.values where !acceptedIDs.contains(lease.id) {
            try? FileManager.default.removeItem(at: lease.directory)
        }
        if acceptedIDs.isEmpty { try? FileManager.default.removeItem(at: leaseRoot) }
        acceptedIDs.removeAll()
        activeLeases.removeAll()
    }

    func cleanupAllLeases() {
        acceptedIDs.removeAll()
        expiry?.cancel()
        expiry = nil
        for lease in activeLeases.values {
            try? FileManager.default.removeItem(at: lease.directory)
        }
        activeLeases.removeAll()
        try? FileManager.default.removeItem(at: leaseRoot)
    }
}
