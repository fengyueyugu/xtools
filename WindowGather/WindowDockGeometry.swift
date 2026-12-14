import AppKit
import ApplicationServices

enum WindowDockGeometry {
    /// All coordinates are global AX points with a top-left origin.
    static func usableFrame(screen: CGRect, visible: CGRect, dock: CGRect?) -> CGRect {
        guard let dock, !dock.isEmpty, screen.contains(dock), visible.intersects(dock) else { return visible }
        // A floating Dock has a small gap at the edge (10pt on the Redmi).
        // Clamp to the actual edge of the list, never subtract its size from
        // visibleFrame, which usually reserves most or all of the space already.
        let edgeGap: CGFloat = 24
        var usable = visible
        if dock.width > dock.height {
            guard dock.height < screen.height / 2, screen.maxY - dock.maxY <= edgeGap else { return visible }
            usable.size.height = min(visible.maxY, dock.minY.rounded(.down)) - visible.minY
        } else if dock.height > dock.width, dock.width < screen.width / 2 {
            if dock.minX - screen.minX <= edgeGap {
                usable.origin.x = max(visible.minX, dock.maxX.rounded(.up))
                usable.size.width = visible.maxX - usable.minX
            } else if screen.maxX - dock.maxX <= edgeGap {
                usable.size.width = min(visible.maxX, dock.minX.rounded(.down)) - visible.minX
            }
        }
        return usable.isEmpty ? visible : usable
    }

    @MainActor static func dockFrame() -> CGRect? {
        let bundleID = "com.apple.dock"
        guard AXIsProcessTrusted(),
              CFPreferencesCopyAppValue("autohide" as CFString, bundleID as CFString) as? Bool != true,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first(where: { !$0.isTerminated }) else { return nil }
        // The Dock's CG window can cover the whole screen. Only its AXList
        // represents the strip of icons. Never open a permission prompt here.
        let dock = AXUIElementCreateApplication(app.processIdentifier)
        let timeout: Float = 0.08
        var children: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(dock, timeout) == .success,
              AXUIElementCopyAttributeValue(dock, kAXChildrenAttribute as CFString, &children) == .success,
              let nodes = children as? [AXUIElement] else { return nil }
        for node in nodes {
            var role: CFTypeRef?
            guard AXUIElementSetMessagingTimeout(node, timeout) == .success,
                  AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &role) == .success,
                  role as? String == kAXListRole,
                  let frame = WindowGatherAX.frame(of: node), !frame.isEmpty, !frame.isInfinite else { continue }
            return frame
        }
        return nil
    }
}
