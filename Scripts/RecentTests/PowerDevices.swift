import Foundation

extension RecentTests {
    static func powerDevices() async {
        var level: Float = 0.07
        var writes = 0
        var allowed = false
        var rejectWrite = false
        let screen = DisplayBlackoutController(displays: { [111] }, read: { _, out in
            out.pointee = level
            return 0
        }, write: { _, value in
            writes += 1
            if rejectWrite { return -1 }
            level = value
            return 0
        }, monitor: { allowed })
        check(!screen.activate() && !screen.isBlackedOut && writes == 0, "no backlight change without a wake listener")
        screen.restore()
        allowed = true
        rejectWrite = true
        check(!screen.activate() && !screen.isBlackedOut, "failed brightness change is not reported as blackout")
        rejectWrite = false
        screen.restore()
        level = 0.07
        check(screen.activate() && level == 0, "successful blackout")
        check(!screen.handleKeyEvent(keyCode: 53, sourcePID: 999, timestamp: 1), "ignore injected key")
        for t in [1.1, 1.2, 1.3] { _ = screen.handleKeyEvent(keyCode: 53, sourcePID: 0, timestamp: t) }
        check(!screen.isBlackedOut && level == 0.07, "restore exact initial brightness after three Esc presses")
        _ = screen.activate()
        rejectWrite = true
        screen.restore()
        rejectWrite = false
        screen.restore()
        check(level == 0.07, "failed restore retains original level for retry")

        var pending: CheckedContinuation<Bool, Never>?
        let lease = ClamshellLeaseController { _ in
            await withCheckedContinuation { pending = $0 }
        }
        let enable = Task { await lease.enable() }
        while pending == nil { await Task.yield() }
        lease.disable()
        pending?.resume(returning: true)
        let result = await enable.value
        check(!result && !lease.isActive, "a cancelled authorization cannot start a new lease")
        lease.disable()
    }
}
