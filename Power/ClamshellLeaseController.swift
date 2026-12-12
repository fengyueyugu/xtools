import Foundation

/// The detached watchdog owns the system change. Only the app removes its user-owned lease.
@MainActor
final class ClamshellLeaseController: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var isBusy = false
    @Published private(set) var lastError: String?

    private var leaseFileURL: URL?
    private static let lockPath = "/private/var/run/local.xtools.clamshell.lock"
    var isRestoring: Bool {
        !isActive && FileManager.default.fileExists(atPath: Self.lockPath)
    }
    var restoreDelayed: Bool { FileManager.default.fileExists(atPath: Self.lockPath + "/retrying") }
    var hasSession: Bool { isBusy || isActive || leaseFileURL != nil || isRestoring }
    private let authorize: ((String) async -> Bool)?

    init(authorize: ((String) async -> Bool)? = nil) {
        self.authorize = authorize
    }

    func enable() async -> Bool {
        guard !isActive, !isBusy else { return isActive }
        guard !isRestoring, leaseFileURL == nil else {
            lastError = "上一次合盖设置尚未恢复，请稍后重试。"
            return false
        }
        isBusy = true
        defer { isBusy = false }
        lastError = nil

        let token = UUID().uuidString
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtools-clamshell-\(token).lease", isDirectory: false)
        let pid = ProcessInfo.processInfo.processIdentifier

        do {
            try "active:\(pid)\n".write(to: fileURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            try? FileManager.default.removeItem(at: fileURL)
            lastError = "无法创建合盖租约文件：\(error.localizedDescription)"
            return false
        }

        leaseFileURL = fileURL
        let command = Self.watchdogCommand(pid: pid, lease: fileURL.path, token: token)
        let ok = await runPrivileged(shellCommand: command)
        guard ok, !Task.isCancelled, leaseFileURL == fileURL,
              FileManager.default.fileExists(atPath: fileURL.path) else {
            disable()
            return false
        }
        isActive = true
        return true
    }

    @discardableResult
    func disable() -> Bool {
        if let fileURL = leaseFileURL {
            do { try FileManager.default.removeItem(at: fileURL) }
            catch let error as CocoaError where error.code == .fileNoSuchFile { }
            catch {
                lastError = "合盖设置尚未撤销，请重试或退出 XTools。"
                return false
            }
            leaseFileURL = nil
        }
        isActive = false
        return true
    }

    // The parent waits for an acknowledgement from the live watchdog. A failed
    // write or a pre-existing SleepDisabled setting never grants ownership.
    static func watchdogCommand(pid: Int32, lease: String, token: String) -> String {
        func quote(_ text: String) -> String {
            "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let worker = """
        umask 022
        lock=\(Self.lockPath)
        /bin/mkdir "$lock" || exit 1
        changed=0
        state() { /usr/bin/pmset -g | /usr/bin/awk '$1=="SleepDisabled" { print $2; exit }'; }
        live() { /bin/kill -0 "$1" 2>/dev/null && [ -f "$2" ]; }
        restore() {
            if [ "$changed" = 1 ]; then
                delay=1
                while [ "$(state)" != 0 ]; do
                    /usr/bin/pmset -a disablesleep 0 && [ "$(state)" = 0 ] && break
                    : > "$lock/retrying"
                    /bin/sleep "$delay"
                    if [ "$delay" -lt 16 ]; then delay=$((delay*2)); fi
                done
            fi
            /bin/rm -f "$lock/$token" "$lock/retrying"
            /bin/rmdir "$lock"
        }
        token=$3
        trap restore EXIT
        trap 'exit 1' INT TERM
        [ "$(state)" = 0 ] && live "$1" "$2" || exit 1
        changed=1
        /usr/bin/pmset -a disablesleep 1 && [ "$(state)" = 1 ] && live "$1" "$2" || exit 1
        : > "$lock/$token" || exit 1
        while live "$1" "$2"; do /bin/sleep 2; done
        """
        return """
        /usr/bin/nohup /bin/sh -c \(quote(worker)) xtools \(pid) \(quote(lease)) \(quote(token)) </dev/null >/dev/null 2>&1 &
        watcher=$!
        n=0
        while [ "$n" -lt 50 ] && /bin/kill -0 "$watcher" 2>/dev/null; do
            [ -f \(quote(Self.lockPath + "/" + token)) ] && exit 0
            n=$((n+1))
            /bin/sleep 0.1
        done
        exit 1
        """
    }

    private func runPrivileged(shellCommand: String) async -> Bool {
        if let authorize { return await authorize(shellCommand) }
        let escaped = shellCommand
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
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
