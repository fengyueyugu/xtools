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

// The switcher floats over the stage. No second inset for the menu bar or Dock.
let builtInVisible = CGRect(x: 0, y: 40, width: 1512, height: 904)
let stage = WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: builtInVisible)
check(builtInVisible.contains(stage), "default stage frame must stay inside visibleFrame")
check(stage == builtInVisible, "full desktop touches every edge of the available area")
let air = CGRect(x: 0, y: 65, width: 1470, height: 858)
let airAX = WindowGatherGeometry.appKitToAX(WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: air), primaryHeight: 956)
check(airAX == CGRect(x: 0, y: 33, width: 1470, height: 858), "MacBook Air menu bar and Dock accounted for exactly once")
check(WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: leftVisible) == leftVisible, "secondary display keeps origin")

// Switcher bar centers at top of target display.
let bar = WindowGatherGeometry.switcherBarFrame(visibleAppKitFrame: builtInVisible, barSize: CGSize(width: 360, height: 48))
check(abs(bar.midX - builtInVisible.midX) <= 1, "switcher bar must be horizontally centered")
check(bar.maxY == builtInVisible.maxY - 8, "switcher bar must sit 8pt below visibleFrame top")
check(stage.contains(bar), "floating switcher must stay within the stage")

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

let stageAX = WindowGatherGeometry.appKitToAX(CGRect(x: -1260, y: 110, width: 1199, height: 803),
                                             primaryHeight: primaryHeight)
let six: [pid_t] = [201, 202, 203, 204, 205, 206]
let thirdsPreset = WindowGatherPreset.allCases.first { $0.rawValue == "左右三等分" }
check(thirdsPreset != nil, "left-to-right three-column preset is available")
var threeColumns = WindowGatherLayout()
threeColumns.choose(thirdsPreset!, members: six)
let thirdSlots = threeColumns.frames(in: CGRect(x: -420, y: 60, width: 1200, height: 720))
check(thirdSlots == [
    CGRect(x: -420, y: 60, width: 400, height: 720),
    CGRect(x: -20, y: 60, width: 400, height: 720),
    CGRect(x: 380, y: 60, width: 400, height: 720)
], "three columns divide the entire horizontal stage into equal regions")
check(threeColumns.assignments.values.sorted() == [0, 0, 1, 1, 2, 2], "six apps are distributed evenly into three columns")
let threeBounds = CGRect(x: -420, y: 60, width: 1200, height: 720)
threeColumns.setDivider(vertical: true, index: 1, fraction: 0.78, stageSize: threeBounds.size)
check(threeColumns.columnDividers[0] == 1.0 / 3 && threeColumns.frames(in: threeBounds)[2].width == 264,
      "the right divider moves independently")
threeColumns.setDivider(vertical: true, index: 0, fraction: 0.99, stageSize: threeBounds.size)
check(threeColumns.columnDividers[1] == 0.78 && threeColumns.frames(in: threeBounds)[1].width == 220,
      "the left divider respects the middle column's minimum size")
var autoLayout = WindowGatherLayout()
autoLayout.reconcile(six)
autoLayout.choose(.quadrants, members: six)
check(Set(autoLayout.assignments.values) == [0, 1, 2, 3], "changing to four regions spreads six apps across all four")
var adjustedLayout = WindowGatherLayout()
adjustedLayout.reconcile(six)
check(adjustedLayout.assign(201, to: 1), "user can move an app before changing presets")
adjustedLayout.choose(.quadrants, members: six)
check(adjustedLayout.region(for: 201) == 1 && Set(adjustedLayout.assignments.values) == [0, 1, 2, 3],
      "new preset preserves manual moves and distributes automatic assignments")

var layout = WindowGatherLayout()
layout.reconcile([101, 102, 103])
check(layout.region(for: 101) == 0 && layout.region(for: 102) == 1, "default regions balance selected apps")
check(layout.assign(102, to: 0) && !layout.assign(104, to: 1), "only selected apps can be assigned")
layout.setDivider(vertical: true, fraction: 0.31, stageSize: stageAX.size)
check(layout.frames(in: stageAX)[0].width == 372, "divider updates the actual AX frame")
layout.choose(.quadrants, members: [101, 102, 103, 104])
check(layout.columnDividers == [0.5] && layout.rows == 0.5, "new preset begins with equal regions")
check(layout.assign(101, to: 0), "stacking fixture keeps two apps in the first quadrant")
check(layout.assign(104, to: 3) && !layout.assign(104, to: 4), "fourth quadrant accepts only a valid region")
layout.setDivider(vertical: true, fraction: 2, stageSize: stageAX.size)
layout.setDivider(vertical: false, fraction: -1, stageSize: stageAX.size)
layout.setDivider(vertical: false, fraction: .nan, stageSize: stageAX.size)
let parts = layout.frames(in: stageAX)
check(parts.count == 4 && parts[0].minY == stageAX.minY && parts[2].maxY == stageAX.maxY, "quadrants are in reading order")
check(parts.reduce(CGRect.null) { $0.union($1) } == stageAX, "all regions fill the stage")
check(parts.allSatisfy { $0.width >= 219 && $0.height >= 159 }, "divider cannot collapse a region")
for index in parts.indices {
    for other in parts.indices where index != other {
        check(parts[index].intersection(parts[other]).isEmpty, "quadrants must not overlap")
    }
}

func app(_ pid: pid_t) -> GatheredAppItem {
    GatheredAppItem(pid: pid, name: "App \(pid)", preferredTitle: "", windowID: nil)
}
let desktopA = WindowGatherLocation(displayID: "left", spaceID: 11)
let desktopB = WindowGatherLocation(displayID: "left", spaceID: 12)
var groups = WindowGatherGroups()
var first = groups.create(at: desktopA, customFrame: nil, mode: .tiled, layout: layout)
first.replaceApps(with: [app(101), app(102), app(103), app(104)])
first.bringToFront(102)
first.bringToFront(104)
check(first.front(in: 0) == 102 && first.front(in: 3) == 104, "regions remember their own front apps")
check(first.frame(for: 104, in: stageAX) == parts[3], "tiled app fills its assigned quadrant")
first.mode = .maximized
check(first.frame(for: 104, in: stageAX) == stageAX, "maximized mode stacks all windows in the stage")
first.mode = .tiled
check(first.frame(for: 104, in: stageAX) == parts[3], "mode toggle preserves layout and app assignments")
groups.submit(first)

var second = groups.create(at: desktopB, customFrame: nil, mode: .maximized, layout: WindowGatherLayout())
second.replaceApps(with: [app(102), app(105), app(102)])
groups.submit(second)
check(groups.groups.count == 2 && groups.owner(of: 102)?.id == second.id, "moving an app switches exclusive ownership")
check(groups.group(id: first.id)?.apps.map(\.pid) == [101, 103, 104], "first group retains its other apps")
check(groups.group(id: first.id)?.front(in: 0) == 101, "the next app becomes front in the vacated region")
check(groups.group(id: second.id)?.apps.map(\.pid) == [102, 105], "destination deduplicates apps")
groups.removeApp(105)
check(groups.group(id: second.id)?.apps.map(\.pid) == [102], "terminated app leaves its group")
groups.dissolve(second.id)
check(groups.owner(of: 102) == nil && groups.groups.map(\.id) == [first.id], "one-group dissolution removes only its assignments")
groups.removeApp(101)
groups.removeApp(103)
groups.removeApp(104)
check(groups.groups.isEmpty, "last app exit removes the empty group")
groups.submit(first)
groups.submit(second)
groups.dissolveAll()
check(groups.groups.isEmpty && groups.owner(of: 101) == nil, "dissolving all groups releases every assignment")

print("Window gather presets, divider limits, per-region stacking, app transfer, exit and group dissolution passed")
