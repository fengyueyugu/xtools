import Foundation

/// Reuse the bundled package verifier, including its path checks and no-overwrite policy.
enum PluginImport {
    struct Receipt: Decodable, Sendable {
        let id: String
        let name: String
        let status: String
    }

    static func install(
        _ package: URL, kit: URL = PluginPrompt.bundledKit,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) async throws -> Receipt {
        try await Task.detached(priority: .userInitiated) {
            let proc = Process()
            let output = Pipe()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            proc.arguments = ["-I", "-B", kit.appending(path: "xtplugin.py").path, "install", package.path, "--wait", "5"]
            proc.environment = ["HOME": home.path, "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin"]
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = output
            proc.standardError = output
            try proc.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else {
                let reason = String(decoding: data.prefix(480), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                throw PluginFailure(reason.isEmpty ? "无法安装，请检查插件包和本机 Python 3。" : reason)
            }
            return try JSONDecoder().decode(Receipt.self, from: data)
        }.value
    }
}
