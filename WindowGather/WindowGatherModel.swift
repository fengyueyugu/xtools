import AppKit
import ApplicationServices
import CoreGraphics

extension WindowAppIdentity {
    init?(_ app: NSRunningApplication) {
        self.init(bundleID: app.bundleIdentifier, executableName: app.executableURL?.lastPathComponent)
    }
}

enum WindowGatherGeometry {
    static func primaryDisplayHeight(screens: [CGRect]) -> CGFloat {
        screens.first(where: { $0.origin == .zero })?.height ?? screens.first?.height ?? 0
    }

    static func appKitToAX(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func axToAppKit(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func centeredWindowOrigin(windowSize: CGSize, visibleFrame: CGRect) -> CGPoint {
        let clampedWidth = min(windowSize.width, visibleFrame.width)
        let clampedHeight = min(windowSize.height, visibleFrame.height)
        let x = visibleFrame.midX - clampedWidth / 2
        let y = visibleFrame.midY - clampedHeight / 2
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    static func defaultStageFrame(visibleAppKitFrame: CGRect) -> CGRect {
        // visibleFrame already accounts for the menu bar, camera housing and Dock.
        // The switcher is an overlay and must not reserve a second strip of space.
        visibleAppKitFrame
    }

    static func clampStageFrame(_ frame: CGRect, within visibleAppKitFrame: CGRect) -> CGRect {
        let minWidth = min(420, visibleAppKitFrame.width)
        let minHeight = min(300, visibleAppKitFrame.height)
        let width = max(minWidth, min(frame.width, visibleAppKitFrame.width))
        let height = max(minHeight, min(frame.height, visibleAppKitFrame.height))
        let x = min(max(frame.minX, visibleAppKitFrame.minX), visibleAppKitFrame.maxX - width)
        let y = min(max(frame.minY, visibleAppKitFrame.minY), visibleAppKitFrame.maxY - height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }

    static func switcherBarFrame(visibleAppKitFrame: CGRect, barSize: CGSize, topMargin: CGFloat = 8) -> CGRect {
        let width = min(barSize.width, max(160, visibleAppKitFrame.width - 20))
        let height = barSize.height
        let x = visibleAppKitFrame.midX - width / 2
        let y = max(visibleAppKitFrame.minY + 4, visibleAppKitFrame.maxY - height - topMargin)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
    }

    static func matchingDisplayIndex(forAXRect rect: CGRect, displayAXBounds: [CGRect]) -> Int? {
        guard !displayAXBounds.isEmpty else { return nil }
        var bestIndex: Int?
        var bestArea: CGFloat = 0
        for (index, bounds) in displayAXBounds.enumerated() {
            let intersection = rect.intersection(bounds)
            if !intersection.isNull {
                let area = intersection.width * intersection.height
                if area > bestArea {
                    bestArea = area
                    bestIndex = index
                }
            }
        }
        if let bestIndex { return bestIndex }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return displayAXBounds.enumerated().min { a, b in
            let da = hypot(center.x - a.element.midX, center.y - a.element.midY)
            let db = hypot(center.x - b.element.midX, center.y - b.element.midY)
            return da < db
        }?.offset
    }
}

struct GatherableApp: Identifiable {
    let pid: pid_t
    let name: String
    let icon: NSImage
    let windowCount: Int
    let displayNames: [String]

    var id: pid_t { pid }
}

struct TargetWindowCandidate: Identifiable, Equatable {
    let id: String
    let pid: pid_t
    let windowNumber: Int
    let appName: String
    let windowTitle: String
    let axFrame: CGRect
    let appKitFrame: CGRect

    var sizeLabel: String { "\(Int(axFrame.width.rounded())) × \(Int(axFrame.height.rounded()))" }
}

enum WindowGatherAX {
    struct ServerWindow: Sendable {
        let id: CGWindowID
        let frame: CGRect
        let onScreen: Bool
    }

    private typealias WindowIDFunction = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let windowIDFunction = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: WindowIDFunction.self) }

    static func windowID(of window: AXUIElement, candidates: [ServerWindow] = []) -> CGWindowID? {
        var id: CGWindowID = 0
        if windowIDFunction?(window, &id) == .success, id != 0 { return id }
        guard let frame = frame(of: window) else { return nil }
        let matches = candidates.filter {
            abs($0.frame.minX - frame.minX) <= 2 && abs($0.frame.minY - frame.minY) <= 2
                && abs($0.frame.width - frame.width) <= 2 && abs($0.frame.height - frame.height) <= 2
        }
        // A geometry match must identify just one window belonging to the same app.
        return matches.count == 1 ? matches.first?.id : nil
    }

    static func serverWindows(for pids: Set<pid_t>) -> [pid_t: [ServerWindow]] {
        let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var result: [pid_t: [ServerWindow]] = [:]
        for entry in info {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  entry[kCGWindowLayer as String] as? Int == 0,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let raw = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: raw), !rect.isEmpty else { continue }
            result[pid, default: []].append(ServerWindow(
                id: id, frame: rect, onScreen: entry[kCGWindowIsOnscreen as String] as? Bool == true
            ))
        }
        return result
    }

    static func windows(for pid: pid_t) -> [AXUIElement] {
        primaryCandidates(for: pid).windows
    }

    static func focusedOrMainWindow(for pid: pid_t) -> AXUIElement? {
        let (_, focused, main) = primaryCandidates(for: pid)
        return focused ?? main
    }

    private static func primaryCandidates(for pid: pid_t) -> (windows: [AXUIElement], focused: AXUIElement?, main: AXUIElement?) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.6)
        func windowAttribute(_ name: String) -> AXUIElement? {
            var raw: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, name as CFString, &raw) == .success,
                  let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            return unsafeBitCast(raw, to: AXUIElement.self)
        }
        var raw: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw)
        var list = raw as? [AXUIElement] ?? []
        let focused = windowAttribute(kAXFocusedWindowAttribute)
        let main = windowAttribute(kAXMainWindowAttribute)
        for window in [focused, main].compactMap({ $0 }) where !list.contains(where: { CFEqual($0, window) }) {
            list.append(window)
        }
        let eligible = list.filter { window in
            AXUIElementSetMessagingTimeout(window, 0.6)
            var rawRole: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &rawRole)
            if let role = rawRole as? String, role != kAXWindowRole { return false }
            var rawSubrole: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &rawSubrole)
            if let subrole = rawSubrole as? String,
               ["AXSystemDialog", "AXFloatingWindow", "AXUnknown"].contains(subrole) { return false }
            if let size = size(of: window) { return size.width > 0 && size.height > 0 }
            return windowID(of: window) != nil
        }
        return (eligible, focused, main)
    }

    static func primaryWindow(for pid: pid_t, preferredTitle: String? = nil, preferredID: CGWindowID? = nil,
                              candidates: [ServerWindow] = [], sourceBounds: CGRect? = nil) -> AXUIElement? {
        let (all, focused, main) = primaryCandidates(for: pid)
        if let preferredID, let matched = all.first(where: { windowID(of: $0, candidates: candidates) == preferredID }) {
            return matched
        }
        if let preferredTitle, !preferredTitle.isEmpty,
           let matched = all.first(where: { title(of: $0) == preferredTitle }) {
            return matched
        }
        let sourceOrder = candidates.filter { entry in
            entry.onScreen && (sourceBounds?.contains(CGPoint(x: entry.frame.midX, y: entry.frame.midY)) ?? true)
        }
        for candidate in sourceOrder {
            if let window = all.first(where: { windowID(of: $0, candidates: candidates) == candidate.id }) { return window }
        }
        return [focused, main].compactMap { $0 }.first { window in all.contains { CFEqual($0, window) } } ?? all.first
    }

    static func title(of window: AXUIElement) -> String {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &raw) == .success,
              let value = raw as? String else { return "" }
        return value
    }

    static func position(of window: AXUIElement) -> CGPoint? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &raw) == .success,
              let value = raw, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(unsafeBitCast(value, to: AXValue.self), .cgPoint, &point) ? point : nil
    }

    static func size(of window: AXUIElement) -> CGSize? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &raw) == .success,
              let value = raw, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(unsafeBitCast(value, to: AXValue.self), .cgSize, &size) ? size : nil
    }

    static func frame(of window: AXUIElement) -> CGRect? {
        guard let origin = position(of: window), let size = size(of: window) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func isMinimized(_ window: AXUIElement) -> Bool {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &raw) == .success,
              let value = raw as? Bool else { return false }
        return value
    }

    static func isFullscreen(_ window: AXUIElement) -> Bool {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &raw) == .success,
              let value = raw as? Bool else { return false }
        return value
    }

    static func prepare(_ window: AXUIElement) {
        if isMinimized(window) {
            AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        if isFullscreen(window) {
            AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
        }
    }

    static func matches(_ actual: CGRect, intended: CGRect) -> Bool {
        abs(actual.minX - intended.minX) <= 4 && abs(actual.minY - intended.minY) <= 4
            && abs(actual.width - intended.width) <= 8 && abs(actual.height - intended.height) <= 8
    }

    // AppKit can animate AX position and size separately. Writing both at
    // once interrupts the first animation and gives us a stale undo frame.
    @discardableResult
    static func placeFrame(_ target: CGRect, on window: AXUIElement, prepareWindow: Bool = true) async -> Bool {
        guard !target.isEmpty, !Task.isCancelled else { return false }
        if prepareWindow { prepare(window) }
        let id = windowID(of: window)
        // An AX read can report the requested end point while WindowServer
        // still interpolates a previous frame. Inspect only this window.
        func measured() -> CGRect? {
            if let id, let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
               let row = info.first(where: { $0[kCGWindowNumber as String] as? CGWindowID == id }),
               let values = row[kCGWindowBounds as String] as? NSDictionary,
               let bounds = CGRect(dictionaryRepresentation: values), !bounds.isEmpty { return bounds }
            return frame(of: window)
        }
        guard let original = measured() else { return false }
        if original == target { return true }
        var wrote = false
        let shrink = original.width > target.width || original.height > target.height
        for resizing in (shrink ? [true, false, true, false] : [false, true, false, true]) {
            guard !Task.isCancelled, let current = measured() else { return wrote }
            if current == target { break }
            var origin = target.origin, size = target.size
            let value: AXValue?
            let attribute: String
            if resizing {
                if current.size == size { continue }
                value = AXValueCreate(.cgSize, &size)
                attribute = kAXSizeAttribute
            } else {
                if current.origin == origin { continue }
                value = AXValueCreate(.cgPoint, &origin)
                attribute = kAXPositionAttribute
            }
            guard let value, AXUIElementSetAttributeValue(window, attribute as CFString, value) == .success else { continue }
            wrote = true
            var last: CGRect?
            var stable = 0
            for _ in 0..<21 {
                do { try await Task.sleep(for: .milliseconds(32)) } catch { return wrote }
                guard let actual = measured() else { return wrote }
                stable = last == actual ? stable + 1 : 0
                let reached = resizing ? actual.size == size : actual.origin == origin
                if (reached && stable >= 2) || stable >= 9 { break }
                last = actual
            }
        }
        return wrote
    }

    static func raise(_ window: AXUIElement) {
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    static func orderFront(_ window: AXUIElement) {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    static func bringApplicationToFront(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
}
