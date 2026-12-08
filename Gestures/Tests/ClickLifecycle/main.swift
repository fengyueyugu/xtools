import CoreFoundation
import CoreGraphics
import Foundation

private final class Notifications {
    var userDisabled = 0
    var timedOut = 0
}

// macOS can deliver a tapDisabledByUserInput notification for our own disable
// call, even if the port was re-enabled before the run loop starts. Only count
// those lifecycle events; this probe never reads or changes the mouse event.
private func observeStartup(at location: CGEventTapLocation, disableFirst: Bool) -> Notifications? {
    let events = Notifications()
    let callback: CGEventTapCallBack = { _, type, event, context in
        if let context {
            let events = Unmanaged<Notifications>.fromOpaque(context).takeUnretainedValue()
            switch type {
            case .tapDisabledByUserInput: events.userDisabled += 1
            case .tapDisabledByTimeout: events.timedOut += 1
            default: break
            }
        }
        return Unmanaged.passUnretained(event)
    }
    guard let port = CGEvent.tapCreate(
        tap: location, place: .headInsertEventTap, options: .listenOnly,
        eventsOfInterest: CGEventMask(1) << CGEventType.mouseMoved.rawValue,
        callback: callback, userInfo: Unmanaged.passUnretained(events).toOpaque()
    ) else { return nil }
    defer { CFMachPortInvalidate(port) }
    let worker = CFRunLoopGetCurrent()!
    if disableFirst { CGEvent.tapEnable(tap: port, enable: false) }
    guard let source = ShortcutCaptureTap.attachNewPort(port, to: worker) else {
        fatalError("Quartz did not attach a newly created diagnostic port")
    }
    defer { CFRunLoopRemoveSource(worker, source, .defaultMode) }
    if disableFirst { CGEvent.tapEnable(tap: port, enable: true) }
    CFRunLoopRunInMode(.defaultMode, 0.22, false)
    return events
}

for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
    guard let old = observeStartup(at: location, disableFirst: true),
          let current = observeStartup(at: location, disableFirst: false) else {
        print("Quartz startup probe unavailable at tap point \(location.rawValue)")
        continue
    }
    print("Quartz tap point \(location.rawValue), disabled-by-user notifications: old \(old.userDisabled), production \(current.userDisabled); timeouts: old \(old.timedOut), production \(current.timedOut)")
    precondition(current.userDisabled == 0 && current.timedOut == 0,
                 "Production tap installation generated a disable notification before input")
}
