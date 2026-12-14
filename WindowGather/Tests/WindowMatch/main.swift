import AppKit

MainActor.assumeIsolated {
    typealias Window = WindowGatherAX.ServerWindow
    let screen = CGRect(x: 1920, y: 1080, width: 1512, height: 982)
    func display(_ bounds: CGRect, left: CGFloat = 0, right: CGFloat = 0, bottom: CGFloat = 0) -> MenuBarDisplay {
        let frame = WindowGatherGeometry.axToAppKit(bounds, primaryHeight: 1080)
        let visible = CGRect(x: frame.minX + left, y: frame.minY + bottom,
                             width: frame.width - left - right, height: frame.height - 32 - bottom)
        return MenuBarDisplay(id: String(Int(bounds.minX)), name: "Display", frame: frame,
                              visibleFrame: visible, bounds: bounds, barHeight: 32, rightOfNotch: nil)
    }
    let host = display(CGRect(x: 0, y: 0, width: 1920, height: 1080), bottom: 97)
    let laptop = display(screen)
    let original = CGRect(x: 1920, y: 1113, width: 1512, height: 949)
    let hint = WorkspaceLayoutMapping.normalize(original, in: screen)!
    func window(_ id: CGWindowID, width: CGFloat = 1512, height: CGFloat = 868, dx: CGFloat = 0, dy: CGFloat = 0) -> Window {
        Window(id: id, frame: CGRect(x: original.minX + dx, y: original.minY + dy, width: width, height: height),
               onScreen: true)
    }
    var failures = 0
    @MainActor func expect(_ label: String, _ windows: [Window], _ screens: [MenuBarDisplay], _ wanted: CGWindowID?,
                saved: WorkspaceNormalizedRect? = nil) {
        let result = WindowGroupMigration.matchingWindow(windows, hint: saved ?? hint, bounds: screen, displays: screens)
        if result != wanted { print("FAIL: " + label); failures += 1 }
    }
    let wide = window(334)
    let narrow = window(20, width: 1492)
    let pair = [narrow, wide]
    let displays = [host, laptop]
    expect("Dock moved back to another screen", pair, displays, 334)
    expect("candidate order is irrelevant", pair.reversed(), displays, 334)
    expect("same width and height remain ambiguous", pair + [window(335)], displays, nil)
    expect("overlap with an exact candidate is ambiguous", pair + [window(336, height: 949)], displays, nil)
    expect("different new bottom edge cannot corroborate", [wide, window(20, width: 1492, height: 850)], displays, nil)
    expect("offscreen peer cannot corroborate", [wide, Window(id: 20, frame: narrow.frame, onScreen: false)], displays, nil)
    expect("another anchor cannot corroborate", [wide, window(20, width: 1492, dx: 10)], displays, nil)
    expect("no evidence of a bottom Dock", pair, [laptop], nil)
    expect("sidebar reservation cannot explain the bottom", pair, [display(host.bounds, right: 97), laptop], nil)
    expect("shared but implausibly small gap", [window(1, height: 935), window(2, width: 1492, height: 935)], displays, nil)
    expect("current local Dock has a different boundary", pair, [host, display(screen, bottom: 96)], nil)
    expect("top moved", [narrow, window(334, height: 861, dy: 7)], displays, nil)
    expect("width changed", [narrow, window(334, width: 1500)], displays, nil)
    expect("manual resize beyond the Dock", [window(1, height: 710), window(2, width: 1492, height: 710)], displays, nil)
    let interior = WorkspaceLayoutMapping.normalize(window(1, height: 915).frame, in: screen)!
    expect("saved window was not anchored to the edge", pair, displays, nil, saved: interior)
    expect("current Dock on this display", [wide, window(20, width: 1492, height: 800)], [display(screen, bottom: 81)], 334)
    expect("unchanged exact geometry", [window(1, height: 949), narrow], displays, 1)
    expect("ambiguous exact geometry", [window(1, height: 949), window(2, height: 949)], displays, nil)
    if failures > 0 { exit(1) }
    print("PASS: Dock changes, exact anchors, ambiguity and unrelated resizes")
}
