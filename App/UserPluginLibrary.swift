import Combine
import Darwin
import Foundation

/// Only metadata survives a scan. No web processes or package assets are kept for unopened plugins.
@MainActor final class PluginLibrary: ObservableObject {
    struct Catalog: Encodable {
        let pid: Int32
        var active: [String: String] = [:]
        var disabled: [String: String] = [:]
    }
    let paths: PluginPaths
    @Published private(set) var items: [PluginListing] = []
    @Published private(set) var issue: String?
    @Published private(set) var pinned: [String] = []
    static let sidebarLimit = 3
    static let pinLimit = sidebarLimit - 1
    var enabled: [PluginListing] { items.filter(\.enabled) }
    var didChange: (() -> Void)?
    let reminders: PluginReminders
    private var monitor: DispatchSourceFileSystemObject?
    private var scan: Task<Void, Never>?
    private var needsRecovery = true

    init(paths: PluginPaths = .standard, center: PluginNotificationCenter? = nil, audioPlayer: PluginAudioPlayer? = nil) {
        self.paths = paths
        self.reminders = PluginReminders(
            paths: paths, center: center ?? SystemPluginNotifications(), audioPlayer: audioPlayer)
        if let bytes = try? PluginPaths.read(paths.state.appending(path: "pins.json"), limit: 4096),
            let saved = try? JSONDecoder().decode([String].self, from: bytes),
            saved.count <= Self.pinLimit, Set(saved).count == saved.count
        {
            pinned = saved.filter(PluginManifest.validID)
        }
        self.reminders.reportFailure = { [weak self] text in self?.issue = text }
    }

    func sidebarItems(active: PluginListing?) -> [PluginListing] {
        let available = enabled
        let fixed = pinned.compactMap { id in available.first { $0.id == id } }
        let recent = available.filter { !pinned.contains($0.id) }
        var shown = Array((fixed + recent).prefix(Self.sidebarLimit))
        if let active, available.contains(active), !shown.contains(active), !shown.isEmpty {
            shown[shown.count - 1] = active
        }
        return shown
    }

    func search(_ text: String) -> [PluginListing] {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter {
            term.isEmpty || $0.manifest.name.localizedCaseInsensitiveContains(term)
                || $0.id.localizedCaseInsensitiveContains(term)
        }
    }

    private func savePins(_ ids: [String]) throws {
        try JSONEncoder().encode(ids).write(to: paths.state.appending(path: "pins.json"), options: .atomic)
        pinned = ids
    }

    func togglePin(_ item: PluginListing) throws {
        guard enabled.contains(item) else { throw PluginFailure("请先启用插件。") }
        if pinned.contains(item.id) {
            try savePins(pinned.filter { $0 != item.id })
            return
        }
        guard pinned.count < Self.pinLimit else {
            throw PluginFailure("最多置顶 \(Self.pinLimit) 个插件，请先取消一个置顶。")
        }
        try savePins([item.id] + pinned)
    }

    func start() {
        guard monitor == nil else { return }
        do {
            try paths.prepare()
            let fd = open(paths.plugins.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { throw PluginFailure("无法监听插件目录。") }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: .main)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self] in
                guard let self, let monitor = self.monitor else { return }
                if !monitor.data.intersection([.rename, .delete, .revoke]).isEmpty {
                    self.stop()
                    self.start()
                } else {
                    self.reload()
                }
            }
            monitor = source
            needsRecovery = true
            reminders.scheduler.startObserving()
            source.resume()
            reload()
        } catch { issue = "无法打开插件目录。\(error.localizedDescription)" }
    }

    func stop() {
        scan?.cancel()
        scan = nil
        monitor?.cancel()
        monitor = nil
        reminders.scheduler.stopAll()
    }

    func reload() {
        guard monitor != nil else {
            start()
            return
        }
        scan?.cancel()
        scan = Task { [weak self, paths] in
            do {
                try await Task.sleep(for: .milliseconds(90))
                let result = try await Task.detached(priority: .utility) {
                    try Self.inspect(paths)
                }.value
                try Task.checkCancellation()
                self?.apply(result.items, issue: result.issue)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { self?.apply([], issue: error.localizedDescription) }
            }
        }
    }

    nonisolated private static func inspect(_ paths: PluginPaths) throws -> (items: [PluginListing], issue: String?) {
        let names = try FileManager.default.contentsOfDirectory(atPath: paths.plugins.path)
        var result: [(item: PluginListing, date: Date)] = []
        var invalid = 0
        for file in names.sorted() where file.hasSuffix(".json") && !file.hasPrefix(".") {
            let id = String(file.dropLast(5))
            do {
                let (package, digest) = try paths.load(id)
                let disabled = FileManager.default.fileExists(atPath: paths.stateFile(id, "disabled").path)
                let date = try paths.record(id).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                result.append(
                    (PluginListing(manifest: package.manifest, digest: digest, enabled: !disabled), date ?? .distantPast))
            } catch { invalid += 1 }
        }
        result.sort { $0.date == $1.date ? $0.item.id < $1.item.id : $0.date > $1.date }
        return (result.map(\.item), invalid == 0 ? nil : "有 \(invalid) 个插件未通过检查。请用开发工具重新打包并安装。")
    }

    private func apply(_ next: [PluginListing], issue problem: String?, removed: String? = nil) {
        let previous = items
        let changes = next != previous
        if changes { items = next }
        var message = problem
        var receipt = Catalog(pid: getpid())
        for entry in next {
            if entry.enabled { receipt.active[entry.id] = entry.digest } else { receipt.disabled[entry.id] = entry.digest }
        }
        let keep = pinned.filter { receipt.active[$0] != nil }
        if keep != pinned && problem == nil {
            do { try savePins(keep) } catch { message = "无法保存插件置顶顺序。" }
        }
        // Only acknowledge the digest actually accepted by this host.
        do {
            let file = paths.state.appending(path: "catalog.json")
            try JSONEncoder().encode(receipt).write(to: file, options: .atomic)
        } catch {
            message = "无法写入插件安装回执。请检查插件目录。"
        }
        if issue != message { issue = message }
        if needsRecovery && problem == nil {
            needsRecovery = false
            reminders.resumeCleanup(for: next)
        }
        if changes {
            if next.contains(where: { $0.enabled && $0.manifest.capabilities.contains("notifications.weekly") }) {
                reminders.prepareForPresentation()
            }
            for old in previous where old.enabled && receipt.active[old.id] == nil {
                if removed != old.id && old.manifest.capabilities.contains("notifications.weekly") {
                    Task { await reminders.revoke(old.id, erase: false) }
                }
            }
            reminders.syncEnabled(next)
            didChange?()
        }
    }

    func setEnabled(_ enable: Bool, item: PluginListing) throws {
        guard items.contains(item), enable != item.enabled else { return }
        let lock = try paths.lockInstallation()
        defer { try? lock.close() }
        _ = try paths.load(item.id, expectedDigest: item.digest)
        let marker = paths.stateFile(item.id, "disabled")
        if enable {
            try FileManager.default.removeItem(at: marker)
        } else {
            try Data().write(to: marker, options: .atomic)
        }
        scan?.cancel()
        apply(
            items.map {
                $0.id == item.id ? PluginListing(manifest: item.manifest, digest: item.digest, enabled: enable) : $0
            }, issue: issue)
        reload()
    }

    /// Called only after a native confirmation. Never remove the source directory or the exported archive.
    func uninstall(_ item: PluginListing) throws {
        guard items.contains(item) else { return }
        let lock = try paths.lockInstallation()
        defer { try? lock.close() }
        _ = try paths.load(item.id, expectedDigest: item.digest)
        try FileManager.default.removeItem(at: paths.record(item.id))
        scan?.cancel()
        apply(items.filter { $0.id != item.id }, issue: issue, removed: item.id)
        if item.manifest.capabilities.contains("notifications.weekly") {
            Task { await reminders.revoke(item.id, erase: true) }
        } else {
            reminders.sounds.eraseAll(for: item.id)
        }
        reload()
        for key in ["disabled", "storage"] {
            let file = paths.stateFile(item.id, key)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
    }
}
