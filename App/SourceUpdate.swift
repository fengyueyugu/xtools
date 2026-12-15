import AppKit
import Foundation

/// The packaged script is part of the codesigned bundle. It verifies the provenance of
/// downloaded sources before extraction, then builds in a private, disposable directory.
enum GitHubSourceUpdate {
    static let bundleID = "local.xtools.app"
    static var destination: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/XTools.app")
    }

    static var bundled: SourceUpdateDriver? {
        let bundle = Bundle.main
        guard bundle.bundleIdentifier == bundleID,
              bundle.bundleURL.resolvingSymlinksInPath().standardizedFileURL.path == destination.resolvingSymlinksInPath().standardizedFileURL.path,
              bundle.object(forInfoDictionaryKey: "XToolsSourceUpdates") as? Bool == true,
              bundle.object(forInfoDictionaryKey: "SUFeedURL") == nil,
              let script = bundle.url(forResource: "source_update", withExtension: "py") else { return nil }
        return driver(script: script)
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    static func buildNumber(_ version: String) -> Int? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]),
              (0...9999).contains(major), (0...9999).contains(minor), (0...9999).contains(patch),
              major > 0 || minor >= 2,
              version == "\(major).\(minor).\(patch)" else { return nil }
        return (major * 10_000 + minor) * 10_000 + patch
    }

    static func driver(script: URL, requireClosed: Bool = false) -> SourceUpdateDriver {
        SourceUpdateDriver(check: {
            do {
                let version = try await run(script, arguments: ["check"])
                guard let build = buildNumber(version) else { return .init(kind: .failed("发布版本号无效")) }
                return .init(kind: .available(version: version, build: build))
            } catch {
                let message = error.localizedDescription
                return .init(kind: message.contains("网络") ? .offline(message) : .failed(message))
            }
        }, prepare: { version, progress in
            guard buildNumber(version) != nil else { throw Failure("无效版本") }
            if requireClosed, NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .contains(where: { $0.bundleURL?.standardizedFileURL == destination.standardizedFileURL }) {
                throw Failure("请先保存内容并完全退出旧版 XTools，再点击在线更新。")
            }
            let work = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Caches/XTools/SourceUpdates", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            _ = try await run(script, arguments: ["prepare", version, work.path], progress: progress)
            return PreparedSourceUpdate(apply: {
                // In-app updates must launch in a detached POSIX session so terminating the host app
                // does not SIGTERM/SIGPIPE the installer before replacement & relaunch finish.
                _ = try await run(script, arguments: [requireClosed ? "apply-closed" : "apply-detached", version, work.path])
            }, discard: {
                try? FileManager.default.removeItem(at: work)
            })
        })
    }

    private static func run(_ script: URL, arguments: [String],
                            progress: (@MainActor @Sendable (String) -> Void)? = nil) async throws -> String {
        try await Task.detached(priority: .utility) {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-I", "-B", script.path] + arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() }
            catch { throw Failure("未能启动 Python 3，请检查 Xcode 命令行工具。") }
            let handle = pipe.fileHandleForReading
            var pending = Data(), message = ""
            while true {
                let data = handle.availableData
                if data.isEmpty { break }
                pending.append(data)
                while let nl = pending.firstIndex(of: 10) {
                    message = String(decoding: pending[..<nl].prefix(800), as: UTF8.self)
                    pending.removeSubrange(...nl)
                    if !message.hasPrefix("ERROR ") { await progress?(message) }
                }
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw Failure(message.hasPrefix("ERROR ") ? String(message.dropFirst(6)) : "更新未完成，当前安装包未通过检查。")
            }
            return message
        }.value
    }
}
