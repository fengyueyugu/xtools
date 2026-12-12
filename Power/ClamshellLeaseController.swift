import Foundation

/// Manages privileged `pmset -a disablesleep 1` using a lease-bound root watchdog.
/// Releasing the lease file (or crashing / SIGKILL of XTools) automatically restores
/// `pmset -a disablesleep 0` within ~2 seconds without requiring a second password prompt.
@MainActor
final class ClamshellLeaseController: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isBusy = false
    @Published private(set) var lastError: String?

    private var leaseFileURL: URL?

    func enable() async -> Bool {
        guard !isActive, !isBusy else { return isActive }
        isBusy = true
        lastError = nil

        let token = UUID().uuidString
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtools-clamshell-\(token).lease", isDirectory: false)
        let pid = ProcessInfo.processInfo.processIdentifier

        do {
            try "active:\(pid)\n".write(to: fileURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            isBusy = false
            lastError = "无法创建合盖租约文件：\(error.localizedDescription)"
            return false
        }

        let escapedPath = fileURL.path.replacingOccurrences(of: "'", with: "'\\''")
        // Enable disablesleep and spawn a detached root watchdog that automatically restores
        // disablesleep=0 as soon as XTools exits OR the lease file is removed.
        let shellCmd = """
        /usr/bin/pmset -a disablesleep 1 && \
        nohup /bin/sh -c 'while /bin/kill -0 \(pid) 2>/dev/null && [ -f "\(escapedPath)" ]; do /bin/sleep 2; done; /usr/bin/pmset -a disablesleep 0; /bin/rm -f "\(escapedPath)"' >/dev/null 2>&1 &
        """

        let ok = await runPrivileged(shellCommand: shellCmd)
        isBusy = false
        if ok {
            leaseFileURL = fileURL
            isActive = true
            lastError = nil
            return true
        } else {
            try? FileManager.default.removeItem(at: fileURL)
            isActive = false
            return false
        }
    }

    /// Releases the lease file; the root watchdog restores `pmset -a disablesleep 0` within 2s without password prompt.
    func disable() {
        if let fileURL = leaseFileURL {
            try? FileManager.default.removeItem(at: fileURL)
            leaseFileURL = nil
        }
        isActive = false
    }

    private func runPrivileged(shellCommand: String) async -> Bool {
        let escaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                proc.arguments = ["-e", script]
                let errPipe = Pipe()
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = errPipe
                do {
                    try proc.run()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    let success = proc.terminationStatus == 0
                    let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    Task { @MainActor in
                        if !success {
                            if let errMsg, errMsg.contains("-128") || errMsg.contains("User canceled") {
                                self.lastError = "已取消管理员授权，未启用合盖不休眠。"
                            } else {
                                self.lastError = errMsg?.isEmpty == false ? errMsg : "管理员授权失败。"
                            }
                        }
                        continuation.resume(returning: success)
                    }
                } catch {
                    Task { @MainActor in
                        self.lastError = error.localizedDescription
                        continuation.resume(returning: false)
                    }
                }
            }
        }
    }
}
