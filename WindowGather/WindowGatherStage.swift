import AppKit

/// A single screen's usable bounds in global top-left (AX) points.
struct WindowGatherStage: Equatable {
    let screen: CGRect
    let usable: CGRect

    init(display: MenuBarDisplay, dock: CGRect?) {
        screen = display.bounds
        let area = display.visibleFrame
        let visible = CGRect(x: display.bounds.minX + area.minX - display.frame.minX,
                             y: display.bounds.minY + display.frame.maxY - area.maxY,
                             width: area.width, height: area.height)
        usable = WindowDockGeometry.usableFrame(screen: display.bounds, visible: visible, dock: dock)
    }

    @MainActor static func current(on id: String) -> WindowGatherStage? {
        guard let display = NSScreen.screens.lazy.compactMap(MenuBarDisplay.init(screen:)).first(where: { $0.id == id })
        else { return nil }
        return WindowGatherStage(display: display, dock: WindowDockGeometry.dockFrame())
    }

    func frame(for group: WindowGatherGroup, display: MenuBarDisplay) -> CGRect {
        guard let custom = group.customFrame else { return usable }
        let rect = CGRect(x: screen.minX + custom.minX - display.frame.minX,
                          y: screen.minY + display.frame.maxY - custom.maxY,
                          width: custom.width, height: custom.height)
        return WindowGatherGeometry.clampStageFrame(rect, within: usable)
    }

    /// Applications may round a requested size to a text grid or enforce a
    /// minimum size. Correct the resulting origin without growing the window.
    func contained(_ rect: CGRect) -> CGRect {
        let width = min(rect.width, usable.width)
        let height = min(rect.height, usable.height)
        return CGRect(x: min(max(usable.minX, rect.minX), usable.maxX - width),
                      y: min(max(usable.minY, rect.minY), usable.maxY - height),
                      width: width, height: height)
    }

    @discardableResult
    func place(_ target: CGRect, on window: AXUIElement, prepare: Bool = false) async -> Bool {
        let wrote = await WindowGatherAX.placeFrame(target, on: window, prepareWindow: prepare)
        guard wrote, !Task.isCancelled, let actual = WindowGatherAX.frame(of: window),
              screen.intersects(actual), !usable.contains(actual),
              !WindowGatherAX.isFullscreen(window), !WindowGatherAX.isMinimized(window) else { return wrote }
        await WindowGatherAX.placeFrame(contained(actual), on: window, prepareWindow: false)
        return wrote
    }
}
