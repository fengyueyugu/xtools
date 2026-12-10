import AppKit
import ApplicationServices

@MainActor final class MenuBarOverflowMonitor {
    private struct Press {
        let display: MenuBarDisplay
        let point: CGPoint
        let button: CGRect
        let timestamp: TimeInterval
        let agent: pid_t
    }

    private let preferences: MenuBarPreferences
    private var mouseMonitor: Any?
    private var press: Press?
    private var generation = 0
    var onChange: ((MenuBarDisplay, MenuBarItems.OverflowHit) -> Void)?

    init(preferences: MenuBarPreferences) { self.preferences = preferences }

    func update() {
        guard #available(macOS 27.0, *), AXIsProcessTrusted(),
              preferences.displays.contains(where: { preferences.settings(for: $0.id).followsSystemOverflow }) else {
            stop()
            return
        }
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            self?.handle(event)
        }
    }

    func stop() {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        press = nil
        generation &+= 1
    }

    private func handle(_ event: NSEvent) {
        guard let point = event.cgEvent?.location,
              event.modifierFlags.intersection([.control, .command, .option, .shift]).isEmpty else {
            press = nil
            return
        }
        if event.type == .leftMouseDown {
            generation &+= 1
            press = nil
            guard let display = preferences.displays.first(where: { $0.statusArea.contains(point) }),
                  preferences.settings(for: display.id).followsSystemOverflow,
                  let agent = NSRunningApplication.runningApplications(withBundleIdentifier: MenuBarItems.agentBundleID).first,
                  let hit = MenuBarItems.overflowHit(at: point, on: display, agent: agent.processIdentifier) else { return }
            press = Press(display: display, point: point, button: hit.frame, timestamp: event.timestamp, agent: agent.processIdentifier)
        } else if event.type == .leftMouseUp {
            defer { press = nil }
            guard let press, (0..<1.25).contains(event.timestamp - press.timestamp),
                  press.button.insetBy(dx: -2, dy: -2).contains(point),
                  hypot(point.x - press.point.x, point.y - press.point.y) < 8 else { return }
            let request = generation
            // The system can change the button label on mouse-down or mouse-up.
            // Read the resulting layout after the click while leaving the event to macOS.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) { [weak self] in
                guard let self, self.generation == request, AXIsProcessTrusted(),
                      self.preferences.settings(for: press.display.id).followsSystemOverflow,
                      self.preferences.displays.contains(press.display),
                      let button = MenuBarItems.overflowButton(on: press.display, agent: press.agent) else { return }
                self.onChange?(press.display, button)
            }
        }
    }
}
