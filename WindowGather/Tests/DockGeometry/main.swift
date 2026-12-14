import AppKit

let redmi = CGRect(x: 0, y: 0, width: 1920, height: 1080)
let visible = CGRect(x: 0, y: 30, width: 1920, height: 953)
let dock = CGRect(x: 61, y: 979, width: 1798, height: 91)
let expected = CGRect(x: 0, y: 30, width: 1920, height: 949)
let left = CGRect(x: -1512, y: -120, width: 1512, height: 982)
let leftVisible = CGRect(x: -1512, y: -86, width: 1512, height: 948)
let side = CGRect(x: -1502, y: -24, width: 75, height: 790)

func check(_ screen: CGRect, _ current: CGRect, _ detected: CGRect?, _ target: CGRect, _ label: String) {
    let result = WindowDockGeometry.usableFrame(screen: screen, visible: current, dock: detected)
    if result != target {
        print("FAIL \(label): expected \(target), got \(result)")
        exit(1)
    }
}

check(redmi, visible, dock, expected, "Redmi Dock extends 4pt into visibleFrame")
check(redmi, expected, dock, expected, "repeat does not shrink")
check(redmi, visible, nil, visible, "unavailable or auto-hidden Dock")
check(redmi, visible, redmi, visible, "whole-screen Dock layer")
check(redmi, visible, dock.offsetBy(dx: 0, dy: -300), visible, "floating list")
check(redmi, visible, dock.offsetBy(dx: 0, dy: 95), visible, "offscreen list")
check(left, leftVisible, dock, leftVisible, "other display")
check(redmi, visible, side, visible, "other display sidebar")
check(left, leftVisible, side, CGRect(x: -1427, y: -86, width: 1427, height: 948), "left Dock")
let right = CGRect(x: -85, y: -24, width: 75, height: 790)
check(left, leftVisible, right, CGRect(x: -1512, y: -86, width: 1427, height: 948), "right Dock")
let reserved = CGRect(x: -1512, y: -86, width: 1400, height: 948)
check(left, reserved, right, reserved, "larger system inset wins")
let single = CGRect(x: 0, y: 0, width: 1470, height: 956)
let singleVisible = CGRect(x: 0, y: 33, width: 1470, height: 923)
let singleDock = CGRect(x: 100, y: 896, width: 1270, height: 60)
check(single, singleVisible, singleDock, CGRect(x: 0, y: 33, width: 1470, height: 863), "single screen")
print("PASS: bottom, left, right, negative coordinates, single and multiple displays, absolute inset and fallback")

func checkTiling(_ display: MenuBarDisplay, dock: CGRect, target: CGRect) {
    let stage = WindowGatherStage(display: display, dock: dock)
    precondition(stage.usable == target)
    for preset in WindowGatherPreset.allCases {
        var layout = WindowGatherLayout()
        layout.choose(preset, members: [1, 2, 3, 4])
        let slots = layout.frames(in: stage.usable)
        precondition(slots.reduce(CGRect.null) { $0.union($1) } == target)
        precondition(slots.allSatisfy { target.contains($0) && !$0.intersects(dock) })
    }
    let spilled = CGRect(x: target.maxX - 300, y: target.maxY - 400, width: 307, height: 403)
    let adjusted = stage.contained(spilled)
    precondition(adjusted.size == spilled.size && target.contains(adjusted))
    precondition(stage.contained(display.bounds) == target)
}
let bottomScreen = MenuBarDisplay(id: "main", name: "main", frame: redmi,
    visibleFrame: CGRect(x: 0, y: 97, width: 1920, height: 953), bounds: redmi, barHeight: 30, rightOfNotch: nil)
checkTiling(bottomScreen, dock: dock, target: expected)
let sideScreen = MenuBarDisplay(id: "other", name: "other", frame: CGRect(x: -1512, y: 218, width: 1512, height: 982),
    visibleFrame: CGRect(x: -1512, y: 218, width: 1512, height: 948), bounds: left, barHeight: 34, rightOfNotch: nil)
checkTiling(sideScreen, dock: side, target: CGRect(x: -1427, y: -86, width: 1427, height: 948))
checkTiling(sideScreen, dock: right, target: CGRect(x: -1512, y: -86, width: 1427, height: 948))
print("PASS: all four tiling presets, per-display AX origins and oversized window correction")
