import AppKit

func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); exit(1) }
}

func point(_ leg: Int, distance: CGFloat = 80) -> CGPoint {
    CGPoint(x: -1300 + (leg.isMultiple(of: 2) ? 0 : distance), y: -320)
}

func hits(_ points: [CGPoint], step: TimeInterval) -> [Int] {
    var gesture = PointerShakeGesture()
    return points.indices.filter {
        gesture.observe(.mouseMoved, at: points[$0], time: Double($0) * step, buttons: 0)
    }
}

let strokes = (0...36).map { point($0) }
check(hits(strokes, step: 0.12) == [12], "only the sixth round trip fires, once per continuous shake")
check(hits((0...12).map { point($0, distance: 24) }, step: 0.2) == [12], "24 point strokes")
check(hits((0...36).map { point($0, distance: 23) }, step: 0.1).isEmpty, "micro movements")
check(hits(strokes, step: 0.42).isEmpty, "movement with pauses")
check(hits((0...500).map { CGPoint(x: 3 * $0, y: $0 % 9) }, step: 0.01).isEmpty, "ordinary transit")

// Timestamps are seconds since boot. Rounding a nominal 60 Hz interval
// down by a fraction of a millisecond must not discard each turning point.
var shortStrokes = PointerShakeGesture()
let shortHits = (0...74).filter { i in
    let t = Double(i) / 60
    let angle = t * 2 * .pi / 0.208
    let point = CGPoint(x: 15 * cos(angle), y: 3.6 * sin(2 * angle + 1.526))
    return shortStrokes.observe(.mouseMoved, at: point, time: 576340 + t, buttons: 0)
}
check(shortHits.count == 1, "short, fast strokes on a 60 Hz event stream")

for angle: Double in [0, 0.6, .pi / 2, 2.5] {
    for samples in [8, 24, 120] {
        let path = (0...(12 * samples)).map { i -> CGPoint in
            let t = Double(i) * .pi / Double(samples)
            let x = 48 * cos(t), y = 13 * sin(2 * t + 0.8) + t * 0.3
            return CGPoint(x: -250 + x * cos(angle) - y * sin(angle), y: 1420 + x * sin(angle) + y * cos(angle))
        }
        let step = 0.2 / Double(samples)
        check(hits(Array(path.prefix(10 * samples + 1)), step: step).isEmpty, "five freehand trips")
        check(hits(path, step: step).count == 1, "six freehand trips at different angles and sampling rates")
        check(hits(path, step: 0.45 / Double(samples)).isEmpty, "slow movement must age out")
    }
}
let circle = (0...320).map { i -> CGPoint in
    let t = Double(i) * .pi / 16
    return CGPoint(x: 80 * cos(t), y: 80 * sin(t))
}
check(hits(circle, step: 0.01).isEmpty, "circles")

for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                 .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                                 .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .mouseMoved] {
    for buttons in type == .mouseMoved ? [1, 2, 4, 8, 16] : [0] {
        var detector = PointerShakeGesture()
        for i in 0...16 {
            let hit = detector.observe(i == 10 ? type : .mouseMoved, at: point(i), time: Double(i) / 10,
                                       buttons: i == 10 ? buttons : 0)
            check(!hit, "interrupt and discard partial motion on \(type) / \(buttons)")
        }
    }
}

var detector = PointerShakeGesture()
for start in [0.0, 2.0] {
    for i in 0...12 {
        let hit = detector.observe(.mouseMoved, at: point(i), time: start + Double(i) * 0.1, buttons: 0)
        check(hit == (i == 12), "new gesture after a pause")
    }
}
print("PASS: six full trips, all directions, idle reset, no drag, click, jitter, circle or repeat triggers")

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let controller = PointerShakeMenu()
    var calls: [XToolsCommandKind] = []
    controller.onCommand = { calls.append($0.kind) }
    let menu = controller.makeMenu(reviewing: false)
    let commands: [XToolsCommandKind] = [.captureArea, .toggleRecording, .scrollCapture, .recognizeRegion,
                                        .openShelf, .showFrontAppShortcuts, .quickActions]
    let rows = menu.items.filter { !$0.isSeparatorItem }
    check(rows.count == commands.count && rows.allSatisfy { $0.image != nil && $0.isEnabled }, "compact native menu with icons")
    #if XTOOLS_SDK_MACOS_27 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.4))
    if #available(macOS 27.0, *) {
        check(rows.allSatisfy { $0.preferredImageVisibility == .visible }, "show the icons with macOS 27 menu defaults")
    }
    #endif
    check(rows[0].title == "框选截图" && rows[1].title == "录制视频", "capture and recording come first")
    let frame = CGRect(x: -1730, y: -790, width: 1440, height: 770)
    for x in [frame.minX, frame.midX, frame.maxX] {
        for y in [frame.minY - 40, frame.midY, frame.maxY + 24] {
            let pointer = CGPoint(x: x, y: y)
            let anchor = PointerShakeMenu.anchor(near: pointer, size: menu.size, in: frame)
            let rect = CGRect(x: anchor.x, y: anchor.y - menu.size.height, width: menu.size.width, height: menu.size.height)
            check(frame.contains(rect), "all items stay on the pointer display, including above the Dock")
            check(!rect.contains(pointer), "no item directly under the shaking pointer")
        }
    }
    check(calls.isEmpty, "opening a menu cannot run an action")
    for row in rows { menu.performActionForItem(at: menu.index(of: row)) }
    check(calls == commands, "one correct dispatch per menu item")
    controller.canPresent = { false }
    menu.performActionForItem(at: 0)
    check(calls == commands, "a now busy screen must reject a stale menu action")
    check(controller.makeMenu(reviewing: true).items[1].title == "继续剪辑", "recording draft is preserved")
}
print("PASS: native menu layout and action routing")
