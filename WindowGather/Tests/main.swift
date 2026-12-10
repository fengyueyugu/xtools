import CoreGraphics
import Foundation

private func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("WindowGather test failed: \(message)\n", stderr)
        exit(1)
    }
}

// 3-display layout:
// - Primary (MacBook): (0, 0, 1512, 982)
// - Left external (4K scaled): (-2560, 120, 2560, 1440)
// - Right external (2K): (1512, -100, 1920, 1080)
let primary = CGRect(x: 0, y: 0, width: 1512, height: 982)
let leftExternal = CGRect(x: -2560, y: 120, width: 2560, height: 1440)
let rightExternal = CGRect(x: 1512, y: -100, width: 1920, height: 1080)
let screens = [primary, leftExternal, rightExternal]
let primaryHeight = WindowGatherGeometry.primaryDisplayHeight(screens: screens)
check(primaryHeight == 982, "primary display height must come from origin (0,0) display")

// Round-trip AppKit <-> AX conversion on all 3 displays.
let sampleRects = [
    CGRect(x: 100, y: 80, width: 1200, height: 760),
    CGRect(x: -2400, y: 200, width: 1800, height: 1100),
    CGRect(x: 1600, y: 20, width: 1400, height: 860)
]
for rect in sampleRects {
    let ax = WindowGatherGeometry.appKitToAX(rect, primaryHeight: primaryHeight)
    let back = WindowGatherGeometry.axToAppKit(ax, primaryHeight: primaryHeight)
    check(back == rect, "AppKit <-> AX round-trip mismatch: \(rect) -> \(ax) -> \(back)")
}

// Workbench centering on every display (including external displays with negative origin).
let panelSize = CGSize(width: 1048, height: 710)
let leftVisible = CGRect(x: -2560, y: 120, width: 2560, height: 1415)
let leftOrigin = WindowGatherGeometry.centeredWindowOrigin(windowSize: panelSize, visibleFrame: leftVisible)
check(leftOrigin.x == (-2560 + (2560 - 1048) / 2), "panel must center horizontally on left external display")
check(leftOrigin.y == (120 + (1415 - 710) / 2).rounded(), "panel must center vertically on left external display")

// Default stage frame leaves clearance at top for switcher bar and stays inside visibleFrame.
let builtInVisible = CGRect(x: 0, y: 40, width: 1512, height: 904)
let stage = WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: builtInVisible)
check(builtInVisible.contains(stage), "default stage frame must stay inside visibleFrame")
check(builtInVisible.maxY - stage.maxY >= 60, "default stage frame must leave room for top switcher bar")

// Switcher bar centers at top of target display.
let bar = WindowGatherGeometry.switcherBarFrame(visibleAppKitFrame: builtInVisible, barSize: CGSize(width: 360, height: 48))
check(abs(bar.midX - builtInVisible.midX) <= 1, "switcher bar must be horizontally centered")
check(bar.maxY == builtInVisible.maxY - 8, "switcher bar must sit 8pt below visibleFrame top")
check(bar.minY > stage.maxY, "switcher bar must not overlap default stage frame")

// Clamp stage frame when coming from a larger external display.
let oversized = CGRect(x: -100, y: 0, width: 2200, height: 1300)
let clamped = WindowGatherGeometry.clampStageFrame(oversized, within: builtInVisible)
check(builtInVisible.contains(clamped), "clamped stage frame must fit completely inside target visibleFrame")

// Matching display index for AX rects across 3 monitors.
let axDisplays = screens.map { WindowGatherGeometry.appKitToAX($0, primaryHeight: primaryHeight) }
let onLeftAX = WindowGatherGeometry.appKitToAX(CGRect(x: -2000, y: 300, width: 1000, height: 700), primaryHeight: primaryHeight)
let onRightAX = WindowGatherGeometry.appKitToAX(CGRect(x: 1700, y: 100, width: 900, height: 600), primaryHeight: primaryHeight)
check(WindowGatherGeometry.matchingDisplayIndex(forAXRect: onLeftAX, displayAXBounds: axDisplays) == 1, "must match left external display")
check(WindowGatherGeometry.matchingDisplayIndex(forAXRect: onRightAX, displayAXBounds: axDisplays) == 2, "must match right external display")

print("Window gather geometry, multi-display centering, stage bounds and switcher placement passed")
