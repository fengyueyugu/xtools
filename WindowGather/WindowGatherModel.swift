import AppKit
import ApplicationServices
import CoreGraphics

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

    static func defaultStageFrame(visibleAppKitFrame: CGRect, topInset: CGFloat = 62) -> CGRect {
        let horizontalMargin = max(18, min(44, visibleAppKitFrame.width * 0.04))
        let bottomMargin: CGFloat = 18
        let usableTop = max(visibleAppKitFrame.minY + 240, visibleAppKitFrame.maxY - topInset)
        let width = max(420, min(visibleAppKitFrame.width - horizontalMargin * 2, visibleAppKitFrame.width))
        let height = max(300, min(usableTop - visibleAppKitFrame.minY - bottomMargin, visibleAppKitFrame.height - bottomMargin))
        let x = visibleAppKitFrame.midX - width / 2
        let y = max(visibleAppKitFrame.minY + bottomMargin, usableTop - height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: width.rounded(), height: height.rounded())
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
    private typealias WindowIDFunction = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let windowIDFunction = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: WindowIDFunction.self) }

    static func windowID(of window: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard windowIDFunction?(window, &id) == .success, id != 0 else { return nil }
        return id
    }

    static func windows(for pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success,
              let list = raw as? [AXUIElement] else {
            return []
        }
        return list.filter { window in
            var subroleRaw: CFTypeRef?
            let subrole = (AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subroleRaw) == .success)
                ? (subroleRaw as? String ?? "")
                : ""
            if subrole == "AXSystemDialog" || subrole == "AXFloatingWindow" || subrole == "AXUnknown" {
                return false
            }
            var size = CGSize.zero
            if let currentSize = self.size(of: window) {
                size = currentSize
            }
            return size.width >= 120 && size.height >= 80
        }
    }

    static func primaryWindow(for pid: pid_t, preferredTitle: String? = nil, preferredID: CGWindowID? = nil) -> AXUIElement? {
        let all = windows(for: pid)
        if let preferredID, let matched = all.first(where: { windowID(of: $0) == preferredID }) {
            return matched
        }
        if let preferredTitle, !preferredTitle.isEmpty,
           let matched = all.first(where: { title(of: $0) == preferredTitle }) {
            return matched
        }
        let app = AXUIElementCreateApplication(pid)
        var focusedRaw: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focusedRaw) == .success,
           let focused = focusedRaw, CFGetTypeID(focused) == AXUIElementGetTypeID() {
            let element = unsafeBitCast(focused, to: AXUIElement.self)
            if all.contains(where: { CFEqual($0, element) }) {
                return element
            }
        }
        return all.first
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

    @discardableResult
    static func setFrame(_ frame: CGRect, on window: AXUIElement) -> Bool {
        prepare(window)
        var targetSize = frame.size
        var targetOrigin = frame.origin
        guard let sizeVal = AXValueCreate(.cgSize, &targetSize),
              let posVal = AXValueCreate(.cgPoint, &targetOrigin) else { return false }

        // Pass 1: shrink if needed before moving across displays with different resolutions.
        if let current = size(of: window), current.width > targetSize.width || current.height > targetSize.height {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        }
        let posResult = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        let sizeResult = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        // Pass 2: re-apply origin in case the app adjusted origin after resizing.
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        return posResult == .success || sizeResult == .success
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
