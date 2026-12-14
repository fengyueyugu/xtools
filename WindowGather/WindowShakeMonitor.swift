import AppKit
import ApplicationServices

/// Observe the window being dragged, never the text or the pointer trajectory
/// alone. No event tap, polling when idle or input interception.
@MainActor final class WindowShakeMonitor {
    private struct Drag {
        let window: DragSourceWindow
        let app: NSRunningApplication
        let fromTitle: Bool
        var size: CGSize
        var gesture = WindowShakeGesture()
        var recognized = false
        var moved = false
        var lastSample = -Double.infinity
    }

    private let controller: WindowGatherController
    private let picker = WindowShakePicker()
    private var events: Any?
    private var timer: Timer?
    private var drag: Drag?
    private var presentation: Task<Void, Never>?
    var canPresent: () -> Bool = { true }
    var didMove: (() -> Void)?

    init(controller: WindowGatherController) { self.controller = controller }

    func start() {
        guard events == nil else { return }
        events = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
            [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
    }

    func stop() {
        if let events { NSEvent.removeMonitor(events) }
        events = nil
        cancel()
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        drag = nil
        presentation?.cancel()
        presentation = nil
        picker.close()
    }

    private var allowed: Bool {
        controller.isActive && !controller.isBusy && !controller.isPreviewingStage && canPresent()
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            cancel()
            guard allowed, AXIsProcessTrusted(), let cg = event.cgEvent else { return }
            let point = cg.location
            // The first event can name a title-bar overlay rather than the
            // regular window receiving the drag.
            let ids = [CGEventField.mouseEventWindowUnderMousePointerThatCanHandleThisEvent,
                       .mouseEventWindowUnderMousePointer].compactMap {
                CGWindowID(exactly: cg.getIntegerValueField($0))
            }.filter { $0 != 0 }
            let source = ids.lazy.compactMap { DragSourceWindow.at(point, eventWindow: $0) }.first
                ?? DragSourceWindow.at(point)
            guard let source, source.pid != getpid(),
                  let app = NSRunningApplication(processIdentifier: source.pid),
                  app.activationPolicy == .regular, !app.isTerminated else { return }
            let fromTitle = (4...64).contains(point.y - source.frame.minY) &&
                source.frame.insetBy(dx: 8, dy: 0).contains(point)
            var next = Drag(window: source, app: app, fromTitle: fromTitle, size: source.frame.size)
            _ = next.gesture.observe(origin: source.frame.origin, time: ProcessInfo.processInfo.systemUptime)
            drag = next
            // WindowServer can coalesce the entire drag. Start sampling on
            // press, including when no leftMouseDragged event reaches us.
            let t = Timer(timeInterval: 1.0 / 50, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { timer.invalidate(); return }
                    if NSEvent.pressedMouseButtons & 1 == 0 { self.end() }
                    else { self.sample() }
                }
            }
            timer = t
            RunLoop.main.add(t, forMode: .common)
        case .leftMouseDragged:
            sample()
        case .leftMouseUp:
            if drag != nil { end() }
        default: break
        }
    }

    private func sample() {
        guard var session = drag, !session.recognized else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - session.lastSample >= 0.012 else { return }
        session.lastSample = now
        guard allowed, !session.app.isTerminated, let rect = session.window.currentFrame() else { cancel(); return }
        if abs(rect.width - session.size.width) > 2 || abs(rect.height - session.size.height) > 2 {
            // A tiled window may return to its previous size when pulled
            // by the title bar. Exclude the resize itself from the gesture.
            guard session.fromTitle else { cancel(); return }
            session.size = rect.size
            session.gesture = WindowShakeGesture()
        }
        if !session.moved && rect.origin != session.window.frame.origin {
            session.moved = true
            didMove?()
        }
        session.recognized = session.gesture.observe(origin: rect.origin, time: now)
        drag = session
        if session.recognized { present(session, rect: rect) }
    }

    private func end() {
        timer?.invalidate()
        timer = nil
        guard let session = drag else { return }
        drag = nil
        guard session.moved else { return }
        // The pointer can already have left the window when the final frame
        // arrives. Anchor to the window we tracked, not to the current cursor.
        presentation = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
            guard let self else { return }
            guard self.allowed, AXIsProcessTrusted(), !session.app.isTerminated,
                  let rect = session.window.currentFrame() else { self.picker.close(); return }
            if session.recognized {
                self.picker.reposition(for: rect, count: self.controller.groups.count)
            } else if rect.size == session.size {
                var gesture = session.gesture
                if gesture.observe(origin: rect.origin, time: ProcessInfo.processInfo.systemUptime) {
                    self.present(session, rect: rect)
                }
            }
        }
    }

    private func present(_ session: Drag, rect: CGRect) {
        didMove?()
        let source = session.window
        let app = session.app
        let item = GatheredAppItem(pid: source.pid, name: app.localizedName ?? "应用",
                                   preferredTitle: "", windowID: source.id, identity: WindowAppIdentity(app))
        picker.show(for: rect, groups: controller.groups, title: controller.title(for:)) { [weak self] id in
            guard let self, self.allowed, !app.isTerminated, source.currentFrame() != nil else { return }
            self.controller.moveShakenWindow(item, to: id)
        }
    }
}
