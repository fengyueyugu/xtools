import AVFoundation
import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers

struct PluginSoundItem: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let ext: String
    let bytes: Int
    let duration: Double

    static let allowedExtensions: Set<String> = ["mp3", "m4a", "wav", "aiff", "caf"]
    static let maxFileSize = 10 * 1024 * 1024
    static let maxTotalSize = 32 * 1024 * 1024
    static let maxCount = 8
    static let maxDuration: Double = 600

    static var allowedContentTypes: [UTType] {
        var types: [UTType] = [.mp3, .mpeg4Audio, .wav, .aiff]
        if let caf = UTType(filenameExtension: "caf") { types.append(caf) }
        return types
    }

    static func validID(_ id: String) -> Bool {
        PluginManifest.matches(id, #"snd-[a-f0-9]{12}"#)
    }

    static func sanitizeName(_ raw: String, fallbackExt: String) -> String {
        let filtered = raw.unicodeScalars.filter {
            ![.control, .format, .surrogate, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        }
        let trimmed = String(String.UnicodeScalarView(filtered)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "铃声." + fallbackExt }
        if trimmed.unicodeScalars.count <= 64 { return trimmed }
        return String(trimmed.unicodeScalars.prefix(64))
    }

    var payload: [String: Any] {
        ["id": id, "name": name, "duration": duration, "bytes": bytes]
    }
}

@MainActor protocol PluginAudioPlayer: AnyObject {
    var isPlaying: Bool { get }
    func validate(fileAt url: URL) throws -> Double
    func play(fileAt url: URL, onFinish: @escaping @MainActor () -> Void) throws
    func stop()
}

@MainActor final class SystemPluginAudioPlayer: NSObject, PluginAudioPlayer, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var finishHandler: (@MainActor () -> Void)?
    var isPlaying: Bool { player?.isPlaying == true }

    nonisolated static func validateDuration(fileAt url: URL) throws -> Double {
        let probe: AVAudioPlayer
        do {
            probe = try AVAudioPlayer(contentsOf: url)
        } catch {
            throw PluginFailure("无法解码该音频文件，请确认文件完整且为常见音频格式。")
        }
        guard probe.prepareToPlay(), probe.duration.isFinite, probe.duration > 0,
            probe.duration <= PluginSoundItem.maxDuration
        else {
            throw PluginFailure("音频时长无效或超过 10 分钟限制。")
        }
        return (probe.duration * 10).rounded() / 10
    }

    func validate(fileAt url: URL) throws -> Double {
        try Self.validateDuration(fileAt: url)
    }

    func play(fileAt url: URL, onFinish: @escaping @MainActor () -> Void) throws {
        stop()
        let next: AVAudioPlayer
        do {
            next = try AVAudioPlayer(contentsOf: url)
        } catch {
            throw PluginFailure("无法加载音频文件。")
        }
        next.delegate = self
        guard next.prepareToPlay(), next.play() else {
            throw PluginFailure("无法播放音频，请检查系统声音输出。")
        }
        player = next
        finishHandler = onFinish
    }

    func stop() {
        let current = player
        player = nil
        finishHandler = nil
        current?.delegate = nil
        current?.stop()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.player === finished else { return }
            let callback = self.finishHandler
            self.player = nil
            self.finishHandler = nil
            callback?()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ failed: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.player === failed else { return }
            let callback = self.finishHandler
            self.player = nil
            self.finishHandler = nil
            callback?()
        }
    }
}

/// Per-plugin isolated audio store under `PluginState/Sounds/<plugin-id>/`. Never exposes host paths to web pages.
@MainActor final class PluginSoundStore {
    let paths: PluginPaths
    private var root: URL { paths.state.appending(path: "Sounds") }

    init(paths: PluginPaths) {
        self.paths = paths
    }

    private func ensurePrivateDirectory(_ dir: URL) throws {
        try paths.prepare()
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
            (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
        else {
            throw PluginFailure("插件音频目录异常。")
        }
    }

    private func pluginDir(_ pluginID: String) throws -> URL {
        guard PluginManifest.validID(pluginID) else { throw PluginFailure("无效的插件标识。") }
        try ensurePrivateDirectory(root)
        let dir = root.appending(path: pluginID)
        try ensurePrivateDirectory(dir)
        return dir
    }

    private func indexFile(_ pluginID: String) -> URL {
        root.appending(path: pluginID).appending(path: "index.json")
    }

    private func backingFile(_ item: PluginSoundItem, pluginID: String) -> URL {
        root.appending(path: pluginID).appending(path: "\(item.id).\(item.ext)")
    }

    func list(_ pluginID: String) -> [PluginSoundItem] {
        guard PluginManifest.validID(pluginID) else { return [] }
        guard let bytes = try? PluginPaths.read(indexFile(pluginID), limit: 64 * 1024),
            let items = try? JSONDecoder().decode([PluginSoundItem].self, from: bytes)
        else { return [] }
        return items.filter { item in
            PluginSoundItem.validID(item.id)
                && PluginSoundItem.allowedExtensions.contains(item.ext)
                && fileURL(for: item, pluginID: pluginID) != nil
        }
    }

    func item(id soundID: String, for pluginID: String) -> PluginSoundItem? {
        guard PluginSoundItem.validID(soundID) else { return nil }
        return list(pluginID).first { $0.id == soundID }
    }

    func fileURL(for item: PluginSoundItem, pluginID: String) -> URL? {
        guard PluginManifest.validID(pluginID), PluginSoundItem.validID(item.id),
            PluginSoundItem.allowedExtensions.contains(item.ext)
        else { return nil }
        let url = backingFile(item, pluginID: pluginID)
        var info = stat()
        guard lstat(url.path, &info) == 0,
            info.st_mode & S_IFMT == S_IFREG,
            info.st_uid == getuid(),
            info.st_size > 0,
            info.st_size <= PluginSoundItem.maxFileSize
        else { return nil }
        return url
    }

    func fileURL(soundID: String, pluginID: String) -> (PluginSoundItem, URL)? {
        guard let sound = item(id: soundID, for: pluginID), let url = fileURL(for: sound, pluginID: pluginID) else {
            return nil
        }
        return (sound, url)
    }

    func importFile(
        from sourceURL: URL, for pluginID: String,
        validator: @escaping (URL) throws -> Double
    ) throws -> PluginSoundItem {
        let ext = sourceURL.pathExtension.lowercased()
        guard PluginSoundItem.allowedExtensions.contains(ext) else {
            throw PluginFailure("仅支持 MP3、M4A、WAV、AIFF 或 CAF 音频文件。")
        }
        let resolved = sourceURL.resolvingSymlinksInPath()
        let data = try Self.readSourceAudio(resolved, limit: PluginSoundItem.maxFileSize)
        guard !data.isEmpty else { throw PluginFailure("音频文件为空。") }

        let dir = try pluginDir(pluginID)
        var existing = list(pluginID)
        guard existing.count < PluginSoundItem.maxCount else {
            throw PluginFailure("单个插件最多保存 \(PluginSoundItem.maxCount) 个自定义铃声，请先删除不需要的音频。")
        }
        let usedBytes = existing.reduce(0) { $0 + $1.bytes }
        guard usedBytes + data.count <= PluginSoundItem.maxTotalSize else {
            throw PluginFailure("插件音频总容量已达 32 MiB 上限，请先删除旧音频。")
        }

        var soundID = ""
        repeat {
            let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)
            soundID = "snd-" + hex
        } while existing.contains(where: { $0.id == soundID })

        let tempURL = dir.appending(path: ".tmp-\(soundID).\(ext)")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try data.write(to: tempURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)

        let duration = try validator(tempURL)
        guard duration.isFinite, duration > 0, duration <= PluginSoundItem.maxDuration else {
            throw PluginFailure("音频时长无效或超过 10 分钟限制。")
        }

        let finalURL = dir.appending(path: "\(soundID).\(ext)")
        try FileManager.default.moveItem(at: tempURL, to: finalURL)

        let entry = PluginSoundItem(
            id: soundID,
            name: PluginSoundItem.sanitizeName(sourceURL.lastPathComponent, fallbackExt: ext),
            ext: ext,
            bytes: data.count,
            duration: duration)
        existing.append(entry)
        try saveIndex(existing, for: pluginID)
        return entry
    }

    func remove(soundID: String, for pluginID: String) throws {
        guard PluginManifest.validID(pluginID), PluginSoundItem.validID(soundID) else {
            throw PluginFailure("无效的铃声标识。")
        }
        var existing = list(pluginID)
        guard let index = existing.firstIndex(where: { $0.id == soundID }) else {
            throw PluginFailure("找不到对应的铃声。")
        }
        let target = existing.remove(at: index)
        try saveIndex(existing, for: pluginID)
        let file = backingFile(target, pluginID: pluginID)
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func eraseAll(for pluginID: String) {
        guard PluginManifest.validID(pluginID) else { return }
        let dir = root.appending(path: pluginID)
        if FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func cleanupOrphans(keeping knownIDs: Set<String>) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where PluginManifest.validID(name) && !knownIDs.contains(name) {
            eraseAll(for: name)
        }
    }

    private func saveIndex(_ items: [PluginSoundItem], for pluginID: String) throws {
        let dir = try pluginDir(pluginID)
        let data = try JSONEncoder().encode(items)
        try data.write(to: dir.appending(path: "index.json"), options: .atomic)
    }

    private static func readSourceAudio(_ url: URL, limit: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw PluginFailure("无法读取所选音频文件。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw PluginFailure("请选择普通的音频文件。")
        }
        guard info.st_size > 0, info.st_size <= limit else {
            throw PluginFailure("音频文件大小需在 10 MiB 以内。")
        }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count == info.st_size else { throw PluginFailure("音频文件正在更改，请重试。") }
        return data
    }
}

/// Compact non-activating floating banner shown while a scheduled custom bell plays so the user can stop it anytime.
@MainActor final class PluginRingPanel {
    private var panel: NSPanel?
    private var stopAction: (() -> Void)?

    func show(pluginName: String, title: String, soundName: String, onStop: @escaping @MainActor () -> Void) {
        guard NSApp.activationPolicy() != .prohibited else { return }
        hide()
        stopAction = onStop
        let width: CGFloat = 336
        let height: CGFloat = 78
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let rect = NSRect(x: frame.maxX - width - 18, y: frame.maxY - height - 18, width: width, height: height)

        let window = NSPanel(
            contentRect: rect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        effect.material = .hudWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.5
        effect.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.4).cgColor

        let icon = NSImageView(frame: NSRect(x: 14, y: 25, width: 28, height: 28))
        icon.image = NSImage(systemSymbolName: "bell.badge.fill", accessibilityDescription: "响铃")
        icon.contentTintColor = .controlAccentColor
        effect.addSubview(icon)

        let titleField = NSTextField(labelWithString: title)
        titleField.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.frame = NSRect(x: 50, y: 42, width: 184, height: 20)
        effect.addSubview(titleField)

        let detailField = NSTextField(labelWithString: "\(pluginName) · \(soundName)")
        detailField.font = .systemFont(ofSize: 11.5)
        detailField.textColor = .secondaryLabelColor
        detailField.lineBreakMode = .byTruncatingMiddle
        detailField.frame = NSRect(x: 50, y: 18, width: 184, height: 18)
        effect.addSubview(detailField)

        let button = NSButton(title: "停止铃声", target: self, action: #selector(handleStop))
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.frame = NSRect(x: width - 94, y: 23, width: 80, height: 32)
        effect.addSubview(button)

        window.contentView = effect
        window.orderFrontRegardless()
        panel = window
    }

    func hide() {
        stopAction = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    @objc private func handleStop() {
        let action = stopAction
        hide()
        action?()
    }
}

/// Host-resident weekly bell scheduler playing custom MP3/audio via AVAudioPlayer while XTools runs in background.
@MainActor final class PluginBellScheduler {
    struct Entry: Equatable {
        let pluginID: String
        let pluginName: String
        let zone: String
        let rule: PluginReminder
        let sound: PluginSoundItem
    }

    struct TriggerEvent: Equatable {
        let pluginID: String
        let pluginName: String
        let ruleID: String
        let title: String
        let sound: PluginSoundItem
        let scheduledAt: Date
    }

    let sounds: PluginSoundStore
    let player: PluginAudioPlayer
    private let ringPanel = PluginRingPanel()
    private var entries: [Entry] = []
    private var timer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    private var firedKeys: [String: Date] = [:]
    private var currentPlayback: (pluginID: String, isPreview: Bool)?
    var now: () -> Date = { Date() }
    var onTrigger: ((TriggerEvent) -> Void)?
    var deliverSilentBanner: ((_ pluginID: String, _ pluginName: String, _ title: String, _ soundName: String) async -> Void)?

    nonisolated static let graceSeconds: TimeInterval = 15

    init(sounds: PluginSoundStore, player: PluginAudioPlayer? = nil) {
        self.sounds = sounds
        self.player = player ?? SystemPluginAudioPlayer()
    }

    func startObserving() {
        guard observers.isEmpty else { return }
        let wake = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reschedule() }
        }
        let clock = NotificationCenter.default.addObserver(
            forName: .NSSystemClockDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reschedule() }
        }
        let tz = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reschedule() }
        }
        observers = [wake, clock, tz]
        reschedule()
    }

    func stopAll() {
        for token in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
        }
        observers.removeAll()
        cancelTimer()
        stop(pluginID: nil, previewOnly: false)
    }

    func sync(plans: [(pluginID: String, pluginName: String, plan: PluginPlan)]) {
        var next: [Entry] = []
        for item in plans {
            let available = Dictionary(uniqueKeysWithValues: sounds.list(item.pluginID).map { ($0.id, $0) })
            for rule in item.plan.customSoundRules {
                guard let soundID = rule.sound, let sound = available[soundID] else { continue }
                next.append(Entry(
                    pluginID: item.pluginID, pluginName: item.pluginName,
                    zone: item.plan.zone, rule: rule, sound: sound))
            }
        }
        entries = next
        if let active = currentPlayback, !active.isPreview, !plans.contains(where: { $0.pluginID == active.pluginID }) {
            stop(pluginID: active.pluginID, previewOnly: false)
        }
        reschedule()
    }

    func preview(soundID: String, pluginID: String) throws {
        guard let (_, url) = sounds.fileURL(soundID: soundID, pluginID: pluginID) else {
            throw PluginFailure("找不到可试听的铃声文件。")
        }
        ringPanel.hide()
        currentPlayback = (pluginID, true)
        do {
            try player.play(fileAt: url) { [weak self] in
                guard let self, self.currentPlayback?.pluginID == pluginID else { return }
                self.currentPlayback = nil
            }
        } catch {
            currentPlayback = nil
            throw error
        }
    }

    func stop(pluginID: String? = nil, previewOnly: Bool = false) {
        if let pluginID, currentPlayback?.pluginID != pluginID { return }
        if previewOnly, currentPlayback?.isPreview != true { return }
        currentPlayback = nil
        player.stop()
        ringPanel.hide()
    }

    /// Pure date solver for testing and scheduling. Never returns occurrences older than `graceSeconds`.
    static func nextOccurrence(
        for rule: PluginReminder, zone: String, after reference: Date,
        graceSeconds: TimeInterval = graceSeconds, skipping skip: (Date) -> Bool = { _ in false }
    ) -> Date? {
        guard let timeZone = TimeZone(identifier: zone),
            let hour = Int(rule.at.prefix(2)), let minute = Int(rule.at.suffix(2))
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let startOfToday = calendar.startOfDay(for: reference)
        let windowStart = reference.addingTimeInterval(-graceSeconds)
        var earliest: Date?
        for offset in -1...8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfToday) else { continue }
            let weekday = calendar.component(.weekday, from: day)
            let isoDay = weekday == 1 ? 7 : weekday - 1
            guard rule.days.contains(isoDay) else { continue }
            var comps = calendar.dateComponents([.year, .month, .day], from: day)
            comps.hour = hour
            comps.minute = minute
            comps.second = 0
            guard let candidate = calendar.date(from: comps), candidate >= windowStart, !skip(candidate) else {
                continue
            }
            if earliest == nil || candidate < earliest! { earliest = candidate }
        }
        return earliest
    }

    private static func fireKey(pluginID: String, ruleID: String, date: Date, zone: String) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone) ?? .current
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return "\(pluginID):\(ruleID):\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0) \(c.hour ?? 0):\(c.minute ?? 0)"
    }

    private func pruneFiredKeys(before cutoff: Date) {
        firedKeys = firedKeys.filter { $0.value >= cutoff }
    }

    @discardableResult
    func tick() -> [TriggerEvent] {
        let current = now()
        pruneFiredKeys(before: current.addingTimeInterval(-600))
        var triggered: [TriggerEvent] = []
        for entry in entries {
            guard let due = Self.nextOccurrence(
                for: entry.rule, zone: entry.zone, after: current, graceSeconds: Self.graceSeconds,
                skipping: { candidate in
                    let key = Self.fireKey(
                        pluginID: entry.pluginID, ruleID: entry.rule.id, date: candidate, zone: entry.zone)
                    return self.firedKeys[key] != nil
                }),
                due <= current
            else { continue }
            let key = Self.fireKey(pluginID: entry.pluginID, ruleID: entry.rule.id, date: due, zone: entry.zone)
            firedKeys[key] = current
            triggered.append(TriggerEvent(
                pluginID: entry.pluginID, pluginName: entry.pluginName,
                ruleID: entry.rule.id, title: entry.rule.title,
                sound: entry.sound, scheduledAt: due))
        }
        if let first = triggered.first {
            fire(first)
        }
        for event in triggered {
            onTrigger?(event)
        }
        reschedule()
        return triggered
    }

    private func fire(_ event: TriggerEvent) {
        if let (_, url) = sounds.fileURL(soundID: event.sound.id, pluginID: event.pluginID) {
            currentPlayback = (event.pluginID, false)
            do {
                try player.play(fileAt: url) { [weak self] in
                    guard let self, self.currentPlayback?.pluginID == event.pluginID else { return }
                    self.currentPlayback = nil
                    self.ringPanel.hide()
                }
                ringPanel.show(
                    pluginName: event.pluginName, title: event.title, soundName: event.sound.name
                ) { [weak self] in
                    self?.stop(pluginID: event.pluginID, previewOnly: false)
                }
            } catch {
                currentPlayback = nil
                ringPanel.hide()
            }
        }
        if let deliverSilentBanner {
            Task { @MainActor in
                await deliverSilentBanner(event.pluginID, event.pluginName, event.title, event.sound.name)
            }
        }
    }

    func nextFireDate() -> Date? {
        let current = now()
        var earliest: Date?
        for entry in entries {
            guard let date = Self.nextOccurrence(
                for: entry.rule, zone: entry.zone, after: current, graceSeconds: Self.graceSeconds,
                skipping: { candidate in
                    let key = Self.fireKey(
                        pluginID: entry.pluginID, ruleID: entry.rule.id, date: candidate, zone: entry.zone)
                    return self.firedKeys[key] != nil
                })
            else { continue }
            if earliest == nil || date < earliest! { earliest = date }
        }
        return earliest
    }

    func reschedule() {
        cancelTimer()
        guard let target = nextFireDate() else { return }
        let delay = max(0.05, target.timeIntervalSince(now()))
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + delay, leeway: .milliseconds(250))
        source.setEventHandler { [weak self] in
            Task { @MainActor in _ = self?.tick() }
        }
        timer = source
        source.resume()
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }
}
