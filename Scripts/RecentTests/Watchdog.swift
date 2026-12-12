import Foundation

extension RecentTests {
    // No authorization or power changes. Both the lock and all pmset calls point
    // into a unique test folder, and the runner is an ordinary unprivileged shell.
    static func watchdog() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("xtools.watch.\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let pm = root.appendingPathComponent("fake-power")
        let state = root.appendingPathComponent("state")
        let lease = root.appendingPathComponent("user's lease $one")
        let lock = root.appendingPathComponent("lock")
        let mock = """
        #!/bin/sh
        if [ "$1" = -g ]; then echo " SleepDisabled $(cat state)"; exit 0; fi
        [ "$1" = -a ] && [ "$2" = disablesleep ] || exit 1
        if [ -f fail ] && [ "$3" = 1 ]; then exit 1; fi
        if [ "$3" = 0 ] && [ -s retries ]; then
            n=$(cat retries)
            if [ "$n" -gt 0 ]; then echo $((n-1)) > retries; exit 1; fi
        fi
        echo "$3" > state
        """
        try mock.write(to: pm, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: pm.path)
        let wait = root.appendingPathComponent("short-wait")
        try "#!/bin/sh\n/bin/sleep 0.04\n".write(to: wait, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wait.path)
        func run() throws -> Bool {
            let command = ClamshellLeaseController.watchdogCommand(pid: getpid(), lease: lease.path, token: UUID().uuidString)
                .replacingOccurrences(of: "/bin/sleep ", with: "./short-wait ")
                .replacingOccurrences(of: "/usr/bin/pmset", with: "./fake-power")
                .replacingOccurrences(of: "/private/var/run/local.xtools.clamshell.lock", with: "./lock")
            precondition(!command.contains("pmset") && !command.contains("/var/run/") && command.contains("./fake-power"))
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            proc.currentDirectoryURL = root
            proc.arguments = ["-c", command]
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        }
        func read() throws -> String {
            try String(contentsOf: state, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try Data().write(to: lease)
        try Data("1".utf8).write(to: state)
        check(try !run() && read() == "1", "do not take over a pre-existing setting")
        try Data("0".utf8).write(to: state)
        let failure = root.appendingPathComponent("fail")
        try Data().write(to: failure)
        check(try !run() && read() == "0", "writing the setting must succeed before reporting success")
        try fm.removeItem(at: failure)
        check(try run() && read() == "1", "guard acknowledged startup")
        check(try !run() && read() == "1", "two leases cannot own the same system change")
        try Data("4".utf8).write(to: root.appendingPathComponent("retries"))
        try fm.removeItem(at: lease)
        for _ in 0..<50 where fm.fileExists(atPath: lock.path) {
            try await Task.sleep(for: .milliseconds(100))
        }
        check(try read() == "0" && !fm.fileExists(atPath: lock.path), "lease release restores simulated setting")
        check(try !run() && read() == "0", "withdrawn lease cannot enable sleep override")
    }
}
