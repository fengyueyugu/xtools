import Foundation

@main struct ServiceTests {
    static func main() throws {
        precondition(geteuid() >= 500, "Run these tests unprivileged")
        let hash = CommandLine.arguments[1]
        let owner = String(geteuid())
        func access(_ uid: String, _ pin: String, _ mode: String) -> FanAccess? {
            FanAccess(["daemon", uid, pin, mode])
        }
        precondition(FanAccess(["daemon"]) == nil)
        precondition(access(owner, hash, "remembered") != nil)
        precondition(access(owner, hash, "arbitrary") == nil)
        for uid in ["0", "-1", "4294967295", "123;456"] {
            precondition(access(uid, hash, "touchID") == nil)
        }
        for pin in ["", hash + "a", String(hash.dropLast()), hash.uppercased(), String(repeating: "z", count: 40)] {
            precondition(access(owner, pin, "touchID") == nil)
        }
        let policy = access(owner, hash, "touchID")!
        precondition(policy.allows(peer: geteuid(), console: geteuid()))
        precondition(!policy.allows(peer: geteuid(), console: nil))
        precondition(!policy.allows(peer: geteuid(), console: geteuid() + 1))
        precondition(!policy.allows(peer: geteuid() + 1, console: geteuid()))

        // Only real, live child processes of the caller are eligible keepers.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        let pipe = Pipe()
        process.standardInput = pipe
        try process.run()
        let keeper = process.processIdentifier
        func args(_ mode: String = "touchID", _ index: Int32 = -1, _ rpm: Int32 = 0,
                  _ seconds: Int32 = 0, _ pid: Int32 = 0, _ caller: Int32 = getpid()) -> [String]? {
            policy.arguments(mode: mode, index: index, rpm: rpm, seconds: seconds, keeper: pid, caller: caller)
        }
        precondition(args() == ["auto", "-1"])
        precondition(args("remembered") == nil && args("touchID", 0, 20) == nil)
        precondition(args("touchID", 0, 0, 0, keeper) == nil)
        for id: Int32 in [-2, 8, .max] { precondition(args("touchID", id) == nil) }
        for duration: Int32 in [60, 300, 600, 1800] {
            precondition(args("touchID", 7, 20000, duration, keeper) ==
                         ["boost", "7", "20000", String(duration), String(keeper)])
        }
        for duration: Int32 in [-1, 1, 59, 301, 1801, .max] {
            precondition(args("touchID", 0, 0, duration, keeper) == nil)
        }
        for rpm: Int32 in [-1, 20001, .max] {
            precondition(args("touchID", 0, rpm, 60, keeper) == nil)
        }
        precondition(args("touchID", -1, 0, 60, getpid()) == nil)
        precondition(args("touchID", -1, 0, 60, keeper, getppid()) == nil)
        try pipe.fileHandleForWriting.close()
        process.waitUntilExit()
        precondition(args("touchID", -1, 0, 60, keeper) == nil)

        // Exercise real XPC without registering a global service or touching hardware.
        checkXPC(policy, accepted: true)
        checkXPC(access(owner, String(repeating: "0", count: 40), "touchID")!, accepted: false)
        checkXPC(access(String(geteuid() + 1), hash, "touchID")!, accepted: false)
        let child = FanChild(path: "/usr/bin/printenv", arguments: ["PATH"])!
        let path = String(decoding: child.output.readDataToEndOfFile(), as: UTF8.self)
        precondition(path == "/usr/bin:/bin:/usr/sbin:/sbin\n")
        precondition(child.reap() == 0)
        precondition(FanChild(path: "/usr/bin/false", arguments: [])!.reap() == 1)
        checkDisconnect(policy)
        print("Fan service: configuration, caller, live keeper, bounds and XPC signature checks passed")
    }

    static func checkDisconnect(_ policy: FanAccess) {
        let listener = NSXPCListener.anonymous()
        let started = DispatchSemaphore(value: 0)
        var firstPID: pid_t = 0
        let worker = FanWorker { args in
            precondition(args == ["auto", "-1"])
            if firstPID == 0 {
                let child = FanChild(path: "/bin/sleep", arguments: ["12"])!
                firstPID = child.pid
                started.signal()
                return child
            }
            return FanChild(path: "/bin/echo", arguments: args)
        }
        let server = FanServer(access: policy, consoleUser: { geteuid() }, worker: worker)
        server.activate(listener)
        defer {
            listener.invalidate()
            withExtendedLifetime(server) {}
        }
        func connect() -> NSXPCConnection {
            let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
            connection.remoteObjectInterface = NSXPCInterface(with: FanServiceProtocol.self)
            connection.activate()
            return connection
        }
        let first = connect(), other = connect()
        let busy = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        let proxy = first.remoteObjectProxyWithErrorHandler { _ in } as! FanServiceProtocol
        proxy.perform("touchID", index: -1, rpm: 0, seconds: 0, keeper: 0) { _, _ in }
        precondition(started.wait(timeout: .now() + 3) == .success)
        let second = other.remoteObjectProxy as! FanServiceProtocol
        second.perform("touchID", index: -1, rpm: 0, seconds: 0, keeper: 0) { status, _ in
            precondition(status != 0)
            busy.signal()
        }
        precondition(busy.wait(timeout: .now() + 3) == .success)
        other.invalidate()
        precondition(kill(firstPID, 0) == 0)
        first.invalidate()
        let deadline = Date().addingTimeInterval(3)
        while kill(firstPID, 0) == 0 && Date() < deadline { usleep(10_000) }
        precondition(kill(firstPID, 0) != 0 && errno == ESRCH)
        let next = connect()
        let retry = next.remoteObjectProxy as! FanServiceProtocol
        retry.perform("touchID", index: -1, rpm: 0, seconds: 0, keeper: 0) { status, output in
            precondition(status == 0 && output == "auto -1\n")
            finished.signal()
        }
        precondition(finished.wait(timeout: .now() + 3) == .success)
        next.invalidate()
        print("Fan service: child environment, status, concurrent rejection, disconnect recovery and retry passed")
    }

    static func checkXPC(_ policy: FanAccess, accepted: Bool) {
        let listener = NSXPCListener.anonymous()
        let server = FanServer(access: policy, consoleUser: { geteuid() })
        server.activate(listener)
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: FanServiceProtocol.self)
        connection.activate()
        defer {
            connection.invalidate()
            listener.invalidate()
            withExtendedLifetime(server) {}
        }
        let done = DispatchSemaphore(value: 0)
        let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
            precondition(!accepted, "Expected this signed process to be accepted")
            done.signal()
        } as! FanServiceProtocol
        proxy.ping { mode in
            precondition(accepted && mode == "touchID")
            done.signal()
        }
        precondition(done.wait(timeout: .now() + 4) == .success)
        if accepted {
            proxy.perform("remembered", index: -1, rpm: 0, seconds: 0, keeper: 0) { result, _ in
                precondition(result != 0, "Must not allow switching mode via XPC")
                done.signal()
            }
            precondition(done.wait(timeout: .now() + 4) == .success)
        }
    }
}
