import AppKit
import Foundation

enum OnlineUpdatePhase: Equatable, Sendable {
    case idle
    case checking
    case unavailable
    case upToDate(version: String)
    case updateAvailable(version: String, build: Int)
    case downloading(version: String)
    case readyToInstall(version: String, build: Int, blockingReasons: [String])
    case installing(version: String)
    case offline(String)
    case failed(String)

    var hasNewVersion: Bool {
        switch self {
        case .updateAvailable, .downloading, .readyToInstall, .installing: true
        case .idle, .checking, .unavailable, .upToDate, .offline, .failed: false
        }
    }

    var label: String {
        switch self {
        case .idle: return "就绪"
        case .unavailable: return "源码构建 · 未配置可用的更新渠道"
        case .checking: return "正在检查更新…"
        case .upToDate(let v): return "当前已是最新版本（v\(v)）"
        case .updateAvailable(let v, let b): return "发现新版本 v\(v)（#\(b)）"
        case .downloading(let v): return "正在下载并校验 v\(v)…"
        case .readyToInstall(let v, _, let reasons):
            if reasons.isEmpty {
                return "v\(v) 已下载并校验通过，空闲后自动安装重启"
            }
            return "v\(v) 已下载，等待当前操作/会话结束后安装（\(reasons.joined(separator: "、"))）"
        case .installing(let v): return "正在安装 v\(v) 并重新打开…"
        case .offline(let msg): return "当前离线：\(msg)"
        case .failed(let msg): return "检查或校验失败：\(msg)"
        }
    }
}

struct OnlineUpdateCheckResult: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case upToDate
        case available(version: String, build: Int)
        case offline(String)
        case failed(String)
    }
    let kind: Kind
}

struct PreparedSourceUpdate {
    let apply: () async throws -> Void
    let discard: () -> Void
}

struct SourceUpdateDriver {
    let check: () async -> OnlineUpdateCheckResult
    let prepare: (String, @escaping @MainActor @Sendable (String) -> Void) async throws -> PreparedSourceUpdate
}

@MainActor
final class OnlineUpdateController: ObservableObject {
    nonisolated static let autoCheckKey = "onlineUpdate.automaticChecks"
    nonisolated static let autoUpdateKey = "onlineUpdate.automaticallyUpdate"

    @Published private(set) var phase: OnlineUpdatePhase = .idle
    @Published private(set) var sourceProgress: String?
    @Published private(set) var sourceIssue: String?
    @Published private(set) var sourceInstalled = false
    private let source: SourceUpdateDriver?
    private var prepared: PreparedSourceUpdate?
    private var downloadTask: Task<Void, Never>?
    private var scheduledCheck: Task<Void, Never>?
    var isSourceChannel: Bool { source != nil }
    var isApplying: Bool { if case .installing = phase { return true }; return false }
    var checkingDisabled: Bool { !canCheck || activeCheckTask != nil || downloadTask != nil || stagedBuild != nil || isApplying }
    @Published var automaticChecksEnabled: Bool {
        didSet { defaults.set(automaticChecksEnabled, forKey: Self.autoCheckKey); scheduleCheck() }
    }
    @Published var automaticallyUpdatesEnabled: Bool {
        didSet { defaults.set(automaticallyUpdatesEnabled, forKey: Self.autoUpdateKey) }
    }

    let currentVersion: String
    let currentBuild: Int
    let installPath: String
    let feedURL: String?
    let canCheck: Bool
    @Published private(set) var lastChecked: Date?

    private let defaults: UserDefaults
    private let readiness: UpdateReadiness
    private let checkHandler: () async -> OnlineUpdateCheckResult
    private var started = false
    private var activeCheckTask: Task<Void, Never>?
    private var stagedBuild: Int?
    private var stagedVersion: String?
    private var immediateInstallBlock: (() -> Void)?
    private var installedBuilds: Set<Int> = []
    private var idlePollTimer: Timer?

    init(
        defaults: UserDefaults = .standard,
        currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.40",
        currentBuild: Int = Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "42") ?? 42,
        installPath: String = Bundle.main.bundlePath,
        feedURL: String? = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
        readiness: UpdateReadiness? = nil,
        source: SourceUpdateDriver? = nil,
        checkHandler: (() async -> OnlineUpdateCheckResult)? = nil
    ) {
        self.defaults = defaults
        self.currentVersion = currentVersion
        self.currentBuild = currentBuild
        self.installPath = installPath
        self.feedURL = feedURL
        self.readiness = readiness ?? UpdateReadiness { UpdateActivityState() }
        self.automaticChecksEnabled = (defaults.object(forKey: Self.autoCheckKey) as? Bool) ?? true
        self.automaticallyUpdatesEnabled = (defaults.object(forKey: Self.autoUpdateKey) as? Bool) ?? true
        let url = feedURL.flatMap(URL.init(string:)).flatMap { candidate in
            candidate.scheme == "https" && candidate.host != nil ? candidate : nil
        }
        self.source = source
        self.canCheck = source != nil || checkHandler != nil || url != nil
        self.checkHandler = checkHandler ?? source?.check ?? {
            guard let url else { return OnlineUpdateCheckResult(kind: .failed("未配置更新渠道")) }
            return await ReleaseFeed.check(url)
        }
        if !canCheck { phase = .unavailable }
    }

    func start() {
        guard !started else { return }
        started = true
        if canCheck, feedURL != nil || isSourceChannel, automaticChecksEnabled { checkNow() }
        scheduleCheck()
    }

    private func scheduleCheck() {
        scheduledCheck?.cancel()
        scheduledCheck = nil
        guard started, isSourceChannel, automaticChecksEnabled else { return }
        scheduledCheck = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(6 * 3600), tolerance: .seconds(300)) } catch { return }
                self?.checkNow()
            }
        }
    }

    func checkNow() {
        guard canCheck else { phase = .unavailable; return }
        guard !checkingDisabled else { return }
        sourceIssue = nil
        phase = .checking
        let handler = checkHandler
        let currentVer = currentVersion
        let currentBld = currentBuild
        activeCheckTask = Task { @MainActor [weak self] in
            defer { self?.activeCheckTask = nil }
            let result = await handler()
            guard let self, !Task.isCancelled, self.stagedBuild == nil else { return }
            switch result.kind {
            case .upToDate:
                self.lastChecked = Date()
                self.phase = .upToDate(version: currentVer)
            case .available(let ver, let bld):
                self.lastChecked = Date()
                if bld <= currentBld {
                    self.phase = .upToDate(version: currentVer)
                } else {
                    self.phase = .updateAvailable(version: ver, build: bld)
                }
            case .offline(let msg):
                self.phase = .offline(msg)
            case .failed(let msg):
                self.phase = .failed(msg)
            }
        }
    }

    func updateFromSource() {
        guard let source, case .updateAvailable(let version, let build) = phase,
              build > currentBuild, downloadTask == nil else { return }
        let reasons = readiness.currentBlockingReasons(excludingWorkbenchFocus: true)
        guard reasons.isEmpty else {
            sourceIssue = "请先结束以下操作，再重试。\(reasons.joined(separator: "、"))"
            return
        }
        sourceIssue = nil
        sourceProgress = "正在准备更新…"
        phase = .downloading(version: version)
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.downloadTask = nil; self.sourceProgress = nil }
            do {
                let payload = try await source.prepare(version) { [weak self] message in self?.sourceProgress = message }
                guard !Task.isCancelled else { payload.discard(); return }
                self.prepared = payload
                self.stageInstall(version: version, build: build) { [weak self] in
                    guard let self else { return }
                    self.prepared = nil
                    Task { @MainActor in
                        do {
                            try await payload.apply()
                            self.sourceInstalled = true
                        } catch {
                            payload.discard()
                            self.installedBuilds.remove(build)
                            self.phase = .updateAvailable(version: version, build: build)
                            self.sourceIssue = error.localizedDescription
                        }
                    }
                }
                _ = self.installNow(forceIgnoreSessions: true)
            } catch {
                guard !Task.isCancelled else { return }
                self.sourceIssue = error.localizedDescription
                self.phase = .updateAvailable(version: version, build: build)
            }
        }
    }

    func mayTerminateForInstallation() -> Bool {
        guard isApplying else { return true }
        return readiness.currentBlockingReasons(excludingWorkbenchFocus: true).isEmpty
    }

    /// Invoked from SPUUpdaterDelegate.updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)
    func stageInstall(version: String, build: Int, immediateBlock: @escaping () -> Void) {
        guard build > currentBuild, !installedBuilds.contains(build) else { return }
        stagedVersion = version
        stagedBuild = build
        immediateInstallBlock = immediateBlock
        readiness.reset()
        let reasons = readiness.currentBlockingReasons()
        phase = .readyToInstall(version: version, build: build, blockingReasons: reasons)

        idlePollTimer?.invalidate()
        idlePollTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                _ = self?.pollAutoInstallIfReady()
            }
        }
    }

    @discardableResult
    func pollAutoInstallIfReady() -> Bool {
        guard automaticallyUpdatesEnabled,
              let build = stagedBuild,
              let version = stagedVersion,
              let block = immediateInstallBlock else {
            return false
        }
        guard readiness.evaluateReadyForAutoInstall() else {
            phase = .readyToInstall(version: version, build: build, blockingReasons: readiness.currentBlockingReasons())
            return false
        }
        return executeStagedInstall(build: build, version: version, block: block)
    }

    @discardableResult
    func installNow(forceIgnoreSessions: Bool = false) -> Bool {
        guard let build = stagedBuild,
              let version = stagedVersion,
              let block = immediateInstallBlock else {
            return false
        }
        do {
            // The install button itself focuses the workbench. Never override an active session.
            let reasons = readiness.currentBlockingReasons(excludingWorkbenchFocus: forceIgnoreSessions)
            if !reasons.isEmpty {
                phase = .readyToInstall(version: version, build: build, blockingReasons: reasons)
                return false
            }
        }
        return executeStagedInstall(build: build, version: version, block: block)
    }

    private func executeStagedInstall(build: Int, version: String, block: () -> Void) -> Bool {
        guard !installedBuilds.contains(build) else { return false }
        installedBuilds.insert(build)
        immediateInstallBlock = nil
        stagedBuild = nil
        stagedVersion = nil
        idlePollTimer?.invalidate()
        idlePollTimer = nil
        phase = .installing(version: version)
        block()
        return true
    }

    func stop() {
        started = false
        scheduledCheck?.cancel()
        downloadTask?.cancel()
        prepared?.discard()
        prepared = nil
        immediateInstallBlock = nil
        stagedBuild = nil
        stagedVersion = nil
        activeCheckTask?.cancel()
        activeCheckTask = nil
        idlePollTimer?.invalidate()
        idlePollTimer = nil
    }
}

// Metadata only. Installation continues to require a separately verified, staged update.
enum ReleaseFeed {
    static func check(_ url: URL) async -> OnlineUpdateCheckResult {
        do {
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url?.scheme == "https", http.url?.host == url.host else {
                return .init(kind: .failed("无法获取指定渠道的版本信息"))
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 1_048_576 else { return .init(kind: .failed("更新索引过大")) }
                data.append(byte)
            }
            return parse(data)
        } catch let error as URLError where [.notConnectedToInternet, .timedOut, .networkConnectionLost].contains(error.code) {
            return .init(kind: .offline("请检查网络后重试"))
        } catch {
            return .init(kind: .failed("读取更新索引失败"))
        }
    }

    static func parse(_ data: Data) -> OnlineUpdateCheckResult {
        guard let xml = String(data: data, encoding: .utf8), !xml.contains("<!DOCTYPE"),
              let document = try? XMLDocument(xmlString: xml, options: [.nodeLoadExternalEntitiesNever]),
              let items = try? document.nodes(forXPath: "/rss/channel/item") as? [XMLElement],
              !items.isEmpty else { return .init(kind: .failed("无法识别更新索引")) }
        var newest: (String, Int)?
        for item in items {
            let fields = item.children ?? []
            guard let raw = fields.first(where: { $0.localName == "version" })?.stringValue,
                  let build = Int(raw), build > 0,
                  let version = fields.first(where: { $0.localName == "shortVersionString" })?.stringValue,
                  version.range(of: #"^[0-9]+(\.[0-9]+){1,3}$"#, options: .regularExpression) != nil,
                  let attachment = item.elements(forName: "enclosure").first,
                  let address = attachment.attribute(forName: "url")?.stringValue,
                  URL(string: address)?.scheme == "https" else {
                return .init(kind: .failed("渠道缺少有效版本或附件"))
            }
            if build > (newest?.1 ?? 0) { newest = (version, build) }
        }
        guard let newest else { return .init(kind: .failed("无可用版本信息")) }
        return .init(kind: .available(version: newest.0, build: newest.1))
    }
}
