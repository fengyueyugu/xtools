import AppKit
import ApplicationServices

@MainActor final class MenuBarOverflowMonitor {
    private struct Press {
        let display: MenuBarDisplay
        let point: CGPoint
        let button: CGRect
        let timestamp: CGEventTimestamp
        var dragged = false

        func staysNear(_ point: CGPoint) -> Bool {
            button.insetBy(dx: -2, dy: -2).contains(point) &&
                hypot(point.x - self.point.x, point.y - self.point.y) < 8
        }
    }

    private static let modifiers: CGEventFlags = [.maskControl, .maskCommand, .maskAlternate, .maskShift]
    private let preferences: MenuBarPreferences
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var press: Press?
    private var generation = 0
    var onClick: ((MenuBarDisplay, CGRect) -> Void)?

    init(preferences: MenuBarPreferences) { self.preferences = preferences }

    func update() {
        guard #available(macOS 27.0, *), AXIsProcessTrusted(),
              preferences.displays.contains(where: { preferences.settings(for: $0.id).replacesSystemOverflow }) else {
            stop()
            return
        }
        if let tap, CFMachPortIsValid(tap), CGEvent.tapIsEnabled(tap: tap) { return }
        stop()
        SystemMenuBarOverflow.prepareLabels()
        let events: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        let mask = events.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<MenuBarOverflowMonitor>.fromOpaque(context).takeUnretainedValue()
                // The event source is attached to the main run loop below.
                let consumed = MainActor.assumeIsolated { monitor.handle(type, event) }
                return consumed ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(nil, port, 0) else { return }
        self.tap = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        preferences.updateSystemOverflowInput(active: true)
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        press = nil
        generation &+= 1
        preferences.updateSystemOverflowInput(active: false)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .leftMouseDown:
            generation &+= 1
            press = nil
            let point = event.location
            guard event.flags.intersection(Self.modifiers).isEmpty,
                  let display = preferences.displays.first(where: { $0.statusArea.contains(point) }),
                  preferences.settings(for: display.id).replacesSystemOverflow,
                  let agent = NSRunningApplication.runningApplications(withBundleIdentifier: MenuBarItems.agentBundleID).first,
                  let rect = MenuBarItems.overflowHit(at: point, on: display, agent: agent.processIdentifier) else { return false }
            press = Press(display: display, point: point, button: rect, timestamp: event.timestamp)
            // The system can expand on mouse-down. Consume this event before
            // MenuBarAgent sees it and pair it with the corresponding release.
            return true
        case .leftMouseDragged:
            guard let current = press else { return false }
            if !current.staysNear(event.location) { press?.dragged = true }
            return true
        case .leftMouseUp:
            guard let current = press else { return false }
            press = nil
            if !current.dragged, current.staysNear(event.location),
               event.flags.intersection(Self.modifiers).isEmpty,
               event.timestamp >= current.timestamp, event.timestamp - current.timestamp < 1_250_000_000 {
                let request = generation
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == request, AXIsProcessTrusted(),
                          self.preferences.displays.contains(current.display),
                          self.preferences.settings(for: current.display.id).replacesSystemOverflow else { return }
                    self.onClick?(current.display, current.button)
                }
            }
            return true
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            press = nil
            generation &+= 1
            let disabledTap = tap
            DispatchQueue.main.async { [weak self] in
                guard let self, let disabledTap, self.tap === disabledTap else { return }
                self.stop()
            }
            return false
        default:
            return false
        }
    }
}
