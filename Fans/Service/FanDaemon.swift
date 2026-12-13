import Foundation

@main struct FanDaemon {
    static func main() {
        guard geteuid() == 0, getppid() == 1, let policy = FanAccess(CommandLine.arguments) else {
            exit(EX_NOPERM)
        }
        signal(SIGTERM, SIG_IGN)
        let server = FanServer(access: policy)
        let listener = NSXPCListener(machServiceName: fanServiceLabel)
        let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        stop.setEventHandler {
            listener.invalidate()
            server.shutDown()
        }
        stop.activate()
        server.activate(listener)
        withExtendedLifetime(stop) { dispatchMain() }
    }
}
