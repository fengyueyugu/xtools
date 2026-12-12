import Darwin
import Foundation

/// Only files in XTools-owned, explicitly marked sessions can be reclaimed after a crash.
enum TemporaryMedia {
    private static let marker = ".xtools-media-owner"
    private static let prefixes = ["xtools-shelf-leases-", "xtools-shelf-", "xtools-rec-"]
    private static let grace: TimeInterval = 3600

    static func track(_ directory: URL, pid: pid_t = getpid()) throws {
        let data = Data("XTools.local.v1 \(pid)".utf8)
        try data.write(to: directory.appendingPathComponent(marker), options: .atomic)
    }

    private static func owned(_ url: URL, type: FileAttributeType) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == type, let uid = attrs[.ownerAccountID] as? NSNumber else { return false }
        return uid.uint32Value == getuid()
    }

    @discardableResult
    static func clean(in root: URL, now: Date = Date()) -> TimeInterval? {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var candidates = files.filter { url in
            let name = url.lastPathComponent
            return prefixes.contains { name.hasPrefix($0) && UUID(uuidString: String(name.dropFirst($0.count))) != nil }
        }
        let leases = root.appendingPathComponent("xtools-rec-leases")
        if owned(leases, type: .typeDirectory), let clips = try? fm.contentsOfDirectory(at: leases, includingPropertiesForKeys: nil) {
            candidates += clips.filter { UUID(uuidString: $0.lastPathComponent) != nil }
        }
        var next: TimeInterval?
        for directory in candidates {
            let owner = directory.appendingPathComponent(marker)
            guard owned(directory, type: .typeDirectory), owned(owner, type: .typeRegular),
                  let attrs = try? fm.attributesOfItem(atPath: owner.path),
                  let size = attrs[.size] as? Int, size <= 64,
                  let date = attrs[.modificationDate] as? Date,
                  let key = try? String(contentsOf: owner, encoding: .utf8),
                  let pid = pid_t(key.split(separator: " ").last ?? ""), pid > 0,
                  key == "XTools.local.v1 \(pid)", kill(pid, 0) < 0, errno == ESRCH else { continue }
            let remaining = grace - now.timeIntervalSince(date)
            if remaining <= 0 { try? fm.removeItem(at: directory) }
            else { next = min(remaining, next ?? remaining) }
        }
        return next
    }

    static func afterLaunch() {
        if let delay = clean(in: FileManager.default.temporaryDirectory) {
            DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + delay + 1) { afterLaunch() }
        }
    }
}
