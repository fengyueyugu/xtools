import AppKit
import Carbon
import Foundation

struct FrontAppCacheKey: Hashable, Sendable {
    let pid: pid_t
    let bundleID: String
    let bundleURL: URL
    let keyboardLayoutID: String
    let trusted: Bool
}

struct FrontAppShortcutSnapshot {
    let app: ShortcutRunningApp
    let report: ShortcutReport
    let capturedAt: TimeInterval
}

@MainActor
final class FrontAppShortcutModel: ObservableObject {
    @Published private(set) var targetApp: ShortcutRunningApp?
    @Published private(set) var report: ShortcutReport?
    @Published private(set) var isLoading = false
    @Published private(set) var lastUpdatedAt: TimeInterval?
    @Published var query: String = ""

    private var cache: [FrontAppCacheKey: FrontAppShortcutSnapshot] = [:]
    private var activeRequestID: UUID?
    private var activeTask: Task<Void, Never>?
    private let cacheTTL: TimeInterval
    private let now: () -> TimeInterval
    private let keyboardLayoutIDProvider: () -> String
    private let trustedProvider: () -> Bool
    private let scanner: (ShortcutRunningApp, ShortcutKeyMap, Bool) async -> ShortcutReport

    var filteredMatches: [FrontAppShortcutMatch] {
        guard let report, let app = targetApp else { return [] }
        return FrontAppShortcutSearch.match(query, in: report, ownerID: app.id)
    }

    init(
        cacheTTL: TimeInterval = 30.0,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        keyboardLayoutIDProvider: @escaping () -> String = { FrontAppShortcutModel.currentKeyboardLayoutID() },
        trustedProvider: @escaping () -> Bool = { AXIsProcessTrusted() },
        scanner: @escaping (ShortcutRunningApp, ShortcutKeyMap, Bool) async -> ShortcutReport = { app, map, trusted in
            await Task.detached(priority: .userInitiated) {
                FrontAppShortcutScan.scan(app, map: map, trusted: trusted)
            }.value
        }
    ) {
        self.cacheTTL = cacheTTL
        self.now = now
        self.keyboardLayoutIDProvider = keyboardLayoutIDProvider
        self.trustedProvider = trustedProvider
        self.scanner = scanner
    }

    nonisolated static func currentKeyboardLayoutID() -> String {
        guard let input = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(input, kTISPropertyInputSourceID) else {
            return "unknown"
        }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }

    func open(for app: ShortcutRunningApp) {
        cancelInFlight()
        targetApp = app
        query = ""

        let key = makeCacheKey(for: app)
        let current = now()
        cache = cache.filter { current - $0.value.capturedAt <= cacheTTL && $0.key.trusted == key.trusted }
        if let cached = cache[key] {
            report = cached.report
            lastUpdatedAt = cached.capturedAt
            isLoading = false
            return
        }
        startScan(for: app, key: key)
    }

    func refresh() {
        guard let app = targetApp else { return }
        cancelInFlight()
        let key = makeCacheKey(for: app)
        cache.removeValue(forKey: key)
        startScan(for: app, key: key)
    }

    func close() {
        cancelInFlight()
        targetApp = nil
        report = nil
        lastUpdatedAt = nil
        query = ""
    }

    func invalidate(pid: pid_t? = nil, bundleID: String? = nil) {
        if let pid {
            cache = cache.filter { $0.key.pid != pid }
        } else if let bundleID {
            cache = cache.filter { $0.key.bundleID != bundleID }
        } else {
            cache.removeAll()
        }
    }

    private func makeCacheKey(for app: ShortcutRunningApp) -> FrontAppCacheKey {
        FrontAppCacheKey(
            pid: app.pid,
            bundleID: app.id,
            bundleURL: app.url.standardizedFileURL,
            keyboardLayoutID: keyboardLayoutIDProvider(),
            trusted: trustedProvider()
        )
    }

    private func cancelInFlight() {
        activeRequestID = nil
        activeTask?.cancel()
        activeTask = nil
        isLoading = false
    }

    private func startScan(for app: ShortcutRunningApp, key: FrontAppCacheKey) {
        report = nil
        lastUpdatedAt = nil
        let reqID = UUID()
        activeRequestID = reqID
        isLoading = true
        let map = ShortcutKeyMap()
        let trusted = key.trusted
        let scanner = self.scanner

        activeTask = Task { @MainActor [weak self] in
            let scanned = await scanner(app, map, trusted)
            guard let self, !Task.isCancelled, self.activeRequestID == reqID,
                  self.targetApp?.pid == app.pid, self.targetApp?.id == app.id else {
                return
            }
            let ts = self.now()
            self.cache[key] = FrontAppShortcutSnapshot(app: app, report: scanned, capturedAt: ts)
            if self.cache.count > 6, let oldest = self.cache.min(by: { $0.value.capturedAt < $1.value.capturedAt })?.key {
                self.cache.removeValue(forKey: oldest)
            }
            self.report = scanned
            self.lastUpdatedAt = ts
            self.isLoading = false
        }
    }
}
