import AppKit
import Foundation

enum OnlineUpdatePhase: Equatable, Sendable {
    case idle
    case checking
    case upToDate(version: String)
    case updateAvailable(version: String, build: Int)
    case downloading(version: String)
    case readyToInstall(version: String, build: Int, blockingReasons: [String])
    case installing(version: String)
    case offline(String)
    case failed(String)

    var label: String {
        switch self {
        case .idle: return "就绪"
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

@MainActor
final class OnlineUpdateController: ObservableObject {
    nonisolated static let autoCheckKey = "onlineUpdate.automaticChecks"
    nonisolated static let autoUpdateKey = "onlineUpdate.automaticallyUpdate"

    @Published private(set) var phase: OnlineUpdatePhase = .idle
    @Published var automaticChecksEnabled: Bool {
        didSet { defaults.set(automaticChecksEnabled, forKey: Self.autoCheckKey) }
    }
    @Published var automaticallyUpdatesEnabled: Bool {
        didSet { defaults.set(automaticallyUpdatesEnabled, forKey: Self.autoUpdateKey) }
    }

    let currentVersion: String
    let currentBuild: Int
    let installPath: String
    let feedURL: String?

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
        self.checkHandler = checkHandler ?? {
            if feedURL == nil {
                return OnlineUpdateCheckResult(kind: .upToDate)
            }
            return OnlineUpdateCheckResult(kind: .upToDate)
        }
    }

    func start() {
        guard !started else { return }
        started = true
    }

    func checkNow() {
        guard activeCheckTask == nil else { return }
        phase = .checking
        let handler = checkHandler
        let currentVer = currentVersion
        let currentBld = currentBuild
        activeCheckTask = Task { @MainActor [weak self] in
            defer { self?.activeCheckTask = nil }
            let result = await handler()
            guard let self else { return }
            switch result.kind {
            case .upToDate:
                self.phase = .upToDate(version: currentVer)
            case .available(let ver, let bld):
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
        if !forceIgnoreSessions {
            let reasons = readiness.currentBlockingReasons()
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
        activeCheckTask?.cancel()
        activeCheckTask = nil
        idlePollTimer?.invalidate()
        idlePollTimer = nil
    }
}
