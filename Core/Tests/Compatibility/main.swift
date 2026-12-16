import AppKit
import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

#if XTOOLS_DISABLE_GESTURES
check(!XToolsCapabilities.isGesturesBuilt, "gestures flag should report disabled")
check(XToolsCapabilities.disabledReason(for: .gestures) != nil, "gestures disabled reason must be present")
#else
check(XToolsCapabilities.isGesturesBuilt, "gestures flag should report enabled by default")
check(XToolsCapabilities.disabledReason(for: .gestures) == nil, "enabled gestures must have no disabled reason")
#endif

#if XTOOLS_DISABLE_FANS
check(!XToolsCapabilities.isFansBuilt, "fans flag should report disabled")
check(XToolsCapabilities.disabledReason(for: .fans) != nil, "fans disabled reason must be present")
#else
check(XToolsCapabilities.isFansBuilt, "fans flag should report enabled by default")
#endif

#if XTOOLS_DISABLE_FINDER
check(!XToolsCapabilities.isFinderBuilt, "finder flag should report disabled")
check(XToolsCapabilities.disabledReason(for: .finder) != nil, "finder disabled reason must be present")
#else
check(XToolsCapabilities.isFinderBuilt, "finder flag should report enabled by default")
#endif

#if XTOOLS_SDK_EXPLICIT && !XTOOLS_SDK_MACOS_26
check(!XToolsCapabilities.supportsLiquidGlass, "Liquid Glass must be disabled when built with < macOS 26 SDK")
#endif

#if XTOOLS_SDK_EXPLICIT && !XTOOLS_SDK_MACOS_27
check(!XToolsCapabilities.supportsNativeMenuBarOverflow, "macOS 27 overflow takeover must be disabled on < macOS 27 SDK")
#endif

let rows = XToolsCapabilities.diagnosticRows
check(rows.count >= 7, "diagnostic rows should expose full capability matrix")
check(!XToolsCapabilities.runtimeOSLabel.isEmpty, "runtime OS label should not be empty")
check(!XToolsCapabilities.compiledSDKLabel.isEmpty, "compiled SDK label should not be empty")

MainActor.assumeIsolated {
    _ = NSApplication.shared
    NSApplication.shared.setActivationPolicy(.prohibited)

    let header = XToolsAppKitCompat.sectionHeader(title: "测试分组")
    check(header.title == "测试分组", "section header preserves title")

    let item = NSMenuItem(title: "动作", action: nil, keyEquivalent: "")
    XToolsAppKitCompat.applyPreferredImageVisibility(to: item)

    let button = NSButton(title: "复制", target: nil, action: nil)
    XToolsAppKitCompat.applySelectionButtonBezel(to: button, reduceTransparency: true)
    check(!button.isBordered, "reduced transparency keeps borderless selection button")

    let surface = XToolsAppKitCompat.makeSurfaceBackdrop(frame: NSRect(x: 0, y: 0, width: 200, height: 100), cornerRadius: 12)
    let content = NSView(frame: surface.bounds)
    XToolsAppKitCompat.attachContent(content, toSurface: surface)
    check(content.superview != nil, "content view must be attached to surface")
}

let cursor = XToolsAppKitCompat.frameResizeCursor(for: .topLeft)
check(cursor.image.size.width > 0, "resize cursor should produce a valid NSCursor")

print("PASS: Core/Compatibility capability flags, SDK guards, and AppKit shims")
