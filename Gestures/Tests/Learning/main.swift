import AppKit
import SwiftUI

private final class Route: ObservableObject {
    @Published var pending: GestureAdoptionRequest?
    @Published var editing = false
}

private struct Host: View {
    @ObservedObject var route: Route
    let preview: GesturePreview
    let store: GestureBindingStore

    var body: some View {
        if route.editing {
            GestureBindingsView(adoption: $route.pending, store: store).padding()
        } else {
            GestureTestView(model: preview)
        }
    }
}

private func recorder(in view: NSView) -> ChordRecorderButton? {
    if let button = view as? ChordRecorderButton { return button }
    return view.subviews.lazy.compactMap { recorder(in: $0) }.first
}

@MainActor private func lessonPicker(in view: NSView) -> NSPopUpButton? {
    if let menu = view as? NSPopUpButton, menu.accessibilityLabel() == "学习手势" { return menu }
    return view.subviews.lazy.compactMap { lessonPicker(in: $0) }.first
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let suite = "local.xtools.tests.gesture-learning." + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    let store = GestureBindingStore(defaults: prefs)
    let route = Route()
    let preview = GesturePreview()
    preview.target = GestureScope.allApps.identifier
    preview.onAdopt = { request in
        route.pending = request
        route.editing = true
    }

    let window = NSWindow(contentRect: .init(x: -9500, y: -9500, width: 680, height: 520),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = NSHostingView(rootView: Host(route: route, preview: preview, store: store))
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.orderBack(nil)

    func finish(_ code: Int32, _ message: String) -> Never {
        print(message)
        window.orderOut(nil)
        prefs.removePersistentDomain(forName: suite)
        exit(code)
    }

    Task { @MainActor in
        let menuDeadline = Date().addingTimeInterval(1)
        while let content = window.contentView, lessonPicker(in: content) == nil, Date() < menuDeadline {
            content.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        guard let content = window.contentView, let picker = lessonPicker(in: content),
              picker.itemArray.map(\.title) == ["自由测试"] + TrackpadGesture.selectable.map(\.label) else {
            finish(1, "FAIL: the learning menu does not expose all 25 selectable gestures")
        }
        let choices = TrackpadGesture.selectable.map(Optional.some) + [nil, TrackpadGesture.fourDoubleTap]
        for choice in choices {
            let tag = (choice ?? .none).rawValue
            guard let item = picker.menu?.item(withTag: tag), item.isEnabled else {
                finish(1, "FAIL: unavailable native menu item with tag \(tag)")
            }
            picker.select(item)
            guard picker.sendAction(picker.action, to: picker.target), preview.lesson?.target == choice else {
                finish(1, "FAIL: native menu selection did not start the requested lesson")
            }
        }
        let deadline = Date().addingTimeInterval(GestureLesson.demonstrationDuration + 2)
        while preview.lesson?.phase == .demonstrating && Date() < deadline {
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        guard preview.lesson?.phase == .practicing, preview.lesson?.streak == 0 else {
            finish(1, "FAIL: the visible SwiftUI demonstration did not advance to practice")
        }
        let trace = (try? String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)) ?? ""
        let frames = trace.split(separator: "\n").compactMap { line -> (TrackpadGesture, Double, Double, Int)? in
            let fields = line.split(separator: " ")
            guard fields.count >= 6, fields[0] == "F", let raw = Int(fields[2]),
                  let gesture = TrackpadGesture(rawValue: raw), let stamp = Double(fields[3]),
                  let began = Double(fields[4]), let progress = Int(fields[5]) else { return nil }
            return (gesture, stamp, began, progress)
        }
        guard let first = frames.first else { finish(1, "FAIL: missing native decoder trace") }
        let start = ProcessInfo.processInfo.systemUptime
        for trial in 1...3 {
            let offset = start + Double(trial) - first.1
            for (gesture, stamp, began, progress) in frames {
                preview.update(gesture, progress: progress, stamp: stamp + offset, interval: 0.5, began: began + offset)
            }
            guard preview.lesson?.streak == trial else { finish(1, "FAIL: decoded trace counted incorrectly") }
        }
        let original = store.bindings
        preview.adopt()
        let sheetDeadline = Date().addingTimeInterval(2)
        while Date() < sheetDeadline {
            if let content = window.attachedSheet?.contentView {
                content.layoutSubtreeIfNeeded()
                if let button = recorder(in: content), button.value == GestureShortcutPreset.closeWindow.chord,
                   route.pending == nil, store.bindings == original {
                    finish(0, "Native menu has 25 working choices; demonstration → three captured-trace replays → existing ⌘W editor sheet passed")
                }
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        finish(1, "FAIL: adoption did not open the existing ⌘W rule in a native editor sheet")
    }
    app.run()
}
