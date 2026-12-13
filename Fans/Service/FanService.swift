import Foundation
import SystemConfiguration

/// launchd supplies the administrator-approved parameters from a root-owned plist.
/// The client cannot change the allowed user, signed build or authentication mode.
struct FanAccess {
    let user: uid_t
    let requirement: String
    let mode: String

    init?(_ args: [String]) {
        guard args.count == 4, let uid = uid_t(args[1]), uid >= 500, uid <= Int32.max,
              String(uid) == args[1], args[2].utf8.count == 40,
              args[2].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              args[3] == "touchID" || args[3] == "remembered" else { return nil }
        user = uid
        requirement = "cdhash H\"\(args[2])\""
        mode = args[3]
    }

    static func consoleUser() -> uid_t? {
        var uid: uid_t = 0
        return SCDynamicStoreCopyConsoleUser(nil, &uid, nil) == nil ? nil : uid
    }

    func allows(peer: uid_t, console: uid_t?) -> Bool {
        peer == user && console == user
    }

    func arguments(mode: String, index: Int32, rpm: Int32, seconds: Int32, keeper: pid_t, caller: pid_t) -> [String]? {
        guard mode == self.mode, (-1..<8).contains(index), caller > 1 else { return nil }
        if seconds == 0 {
            return rpm == 0 && keeper == 0 ? ["auto", String(index)] : nil
        }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard [60, 300, 600, 1800].contains(seconds), (0...20000).contains(rpm), keeper > 1,
              proc_pidinfo(keeper, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_status != SZOMB, info.pbi_uid == user, info.pbi_ruid == user,
              info.pbi_ppid == UInt32(caller) else { return nil }
        return ["boost", String(index), String(rpm), String(seconds), String(keeper)]
    }
}

final class FanServer: NSObject, NSXPCListenerDelegate {
    private let access: FanAccess
    private let consoleUser: () -> uid_t?
    private let worker: FanWorker

    init(access: FanAccess, consoleUser: @escaping () -> uid_t? = FanAccess.consoleUser,
         worker: FanWorker = FanWorker()) {
        self.access = access
        self.consoleUser = consoleUser
        self.worker = worker
    }

    func activate(_ listener: NSXPCListener) {
        listener.setConnectionCodeSigningRequirement(access.requirement)
        listener.delegate = self
        listener.activate()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let peer = connection.effectiveUserIdentifier
        guard access.allows(peer: peer, console: consoleUser()) else { return false }
        let session = FanSession(access: access, worker: worker, consoleUser: consoleUser,
                                 caller: connection.processIdentifier, peer: peer)
        connection.setCodeSigningRequirement(access.requirement)
        connection.exportedInterface = NSXPCInterface(with: FanServiceProtocol.self)
        connection.exportedObject = session
        connection.interruptionHandler = { session.cancel() }
        connection.invalidationHandler = { session.cancel() }
        connection.activate()
        return true
    }

    func shutDown() { worker.shutDown() }
}

private final class FanSession: NSObject, FanServiceProtocol {
    private let access: FanAccess
    private let worker: FanWorker
    private let consoleUser: () -> uid_t?
    private let caller: pid_t
    private let peer: uid_t
    private let id = UUID()

    init(access: FanAccess, worker: FanWorker, consoleUser: @escaping () -> uid_t?, caller: pid_t, peer: uid_t) {
        self.access = access
        self.worker = worker
        self.consoleUser = consoleUser
        self.caller = caller
        self.peer = peer
    }

    func ping(_ reply: @escaping (String) -> Void) {
        reply(access.allows(peer: peer, console: consoleUser()) ? access.mode : "")
    }

    func perform(_ mode: String, index: Int32, rpm: Int32, seconds: Int32, keeper: Int32,
                 reply: @escaping (Int32, String) -> Void) {
        guard access.allows(peer: peer, console: consoleUser()),
              let args = access.arguments(mode: mode, index: index, rpm: rpm,
                                          seconds: seconds, keeper: keeper, caller: caller) else {
            reply(1, "风扇授权方式、当前用户或请求参数不匹配。")
            return
        }
        worker.start(owner: id, arguments: args, reply: reply)
    }

    func cancel() { worker.stop(owner: id) }
}

/// All worker state, signals and waitpid calls are serialized. Only the worker
/// receives SIGTERM, never its watchdog. A PID cannot be reused before waitpid.
final class FanWorker {
    private static let directory = "/Library/PrivilegedHelperTools/" + fanServiceLabel
    private static let executable = directory + "/XToolsFan"
    private let queue = DispatchQueue(label: fanServiceLabel + ".worker")
    private var active: (owner: UUID, pid: pid_t)?
    private var shuttingDown = false
    private let spawn: ([String]) -> FanChild?

    init(spawn: @escaping ([String]) -> FanChild? = FanWorker.spawnProtected) {
        self.spawn = spawn
    }

    private static func protected(_ path: String, type: mode_t) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_uid == 0 && info.st_mode & S_IFMT == type &&
               info.st_mode & 0o022 == 0 && (type != S_IFREG || info.st_nlink == 1)
    }

    private static func spawnProtected(_ arguments: [String]) -> FanChild? {
        guard protected("/Library/PrivilegedHelperTools", type: S_IFDIR),
              protected(directory, type: S_IFDIR), protected(executable, type: S_IFREG) else { return nil }
        return FanChild(path: executable, arguments: arguments)
    }

    func start(owner: UUID, arguments: [String], reply: @escaping (Int32, String) -> Void) {
        queue.async { [self] in
            guard active == nil, !shuttingDown else {
                reply(1, "风扇服务正在忙，请稍后再试。")
                return
            }
            guard let child = spawn(arguments) else {
                reply(1, "无法启动受保护的风扇组件，请重新授权。")
                return
            }
            active = (owner, child.pid)
            DispatchQueue.global(qos: .utility).async { [self] in
                let output = child.output.readDataToEndOfFile()
                queue.async { [self] in
                    let status = child.reap()
                    active = nil
                    reply(status, String(decoding: output, as: UTF8.self))
                    if shuttingDown { exit(0) }
                }
            }
        }
    }

    func stop(owner: UUID) {
        queue.async { [self] in
            if let active, active.owner == owner { kill(active.pid, SIGTERM) }
        }
    }

    func shutDown() {
        queue.async { [self] in
            shuttingDown = true
            guard let active else { exit(0) }
            kill(active.pid, SIGTERM)
        }
    }
}

/// Direct exec with isolated stdio and a fixed environment. The daemon handles
/// SIGTERM with Dispatch, so explicitly reset it in the child.
struct FanChild {
    let pid: pid_t
    let output: FileHandle

    init?(path: String, arguments: [String]) {
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        let pipe = Pipe()
        let fd = pipe.fileHandleForWriting.fileDescriptor
        var defaults = sigset_t(), mask = sigset_t()
        sigemptyset(&defaults)
        sigemptyset(&mask)
        sigaddset(&defaults, SIGTERM)
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        guard posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, fd, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, fd, STDERR_FILENO) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaults) == 0,
              posix_spawnattr_setsigmask(&attributes, &mask) == 0,
              posix_spawnattr_setflags(&attributes, Int16(flags)) == 0
        else { return nil }
        let argv = ([path] + arguments).map { strdup($0) }
        let env = strdup("PATH=/usr/bin:/bin:/usr/sbin:/sbin")
        defer { argv.forEach { free($0) }; free(env) }
        var child: pid_t = 0
        guard env != nil, !argv.contains(nil),
              posix_spawn(&child, path, &actions, &attributes, argv + [nil], [env, nil]) == 0 else { return nil }
        try? pipe.fileHandleForWriting.close()
        pid = child
        output = pipe.fileHandleForReading
    }

    func reap() -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            if errno != EINTR { return 1 }
        }
        // Darwin's WIFEXITED / WEXITSTATUS are function-like C macros.
        guard status & 0x7f == 0 else { return 1 }
        return (status >> 8) & 0xff
    }
}
