import Foundation

extension FirstInstallTests {
    static func sourceUpdates() async throws {
        precondition(GitHubSourceUpdate.buildNumber("0.2.1") == 20001)
        precondition(GitHubSourceUpdate.buildNumber("0.2.02") == nil)
        precondition(GitHubSourceUpdate.buildNumber("0.1.70") == nil)
        var state = UpdateActivityState()
        var preparations = 0, installs = 0
        var allowPreparation = false
        let driver = SourceUpdateDriver(check: { .init(kind: .available(version: "0.2.1", build: 20001)) },
            prepare: { _, progress in
                preparations += 1
                if !allowPreparation { throw GitHubSourceUpdate.Failure("签名无效") }
                progress("准备中")
                try await Task.sleep(for: .milliseconds(50))
                return PreparedSourceUpdate(apply: { installs += 1 }, discard: {})
            })
        let suite = "xtools.source.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let updater = OnlineUpdateController(defaults: defaults, currentVersion: "0.1.70", currentBuild: 72,
                                              readiness: UpdateReadiness { state }, source: driver)
        defer { updater.stop(); defaults.removePersistentDomain(forName: suite) }
        updater.start()
        try await Task.sleep(for: .milliseconds(50))
        precondition(updater.phase.hasNewVersion && updater.isSourceChannel)
        state.shortRecordingActiveOrReview = true
        updater.updateFromSource()
        precondition(preparations == 0 && updater.sourceIssue != nil)
        state.shortRecordingActiveOrReview = false
        updater.updateFromSource()
        try await Task.sleep(for: .milliseconds(50))
        precondition(preparations == 1 && installs == 0 && updater.sourceIssue == "签名无效")
        allowPreparation = true
        updater.updateFromSource()
        updater.updateFromSource()
        state.shelfItemCount = 2
        try await Task.sleep(for: .milliseconds(150))
        precondition(preparations == 2 && installs == 0 && !updater.installNow(forceIgnoreSessions: true))
        state.shelfItemCount = 0
        precondition(updater.installNow(forceIgnoreSessions: true))
        try await Task.sleep(for: .milliseconds(50))
        precondition(installs == 1 && updater.sourceInstalled)
        let same = OnlineUpdateController(defaults: defaults, currentVersion: "0.2.1", currentBuild: 20001, source: driver)
        same.checkNow()
        try await Task.sleep(for: .milliseconds(50))
        precondition(!same.phase.hasNewVersion)
        same.stop()
        print("PASS source NEW badge, recheck, signature failure, busy holds before and after build, no duplicate install")
    }
}
