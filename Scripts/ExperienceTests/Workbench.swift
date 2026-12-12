import AppKit
import SwiftUI

extension ExperienceTests {
    /// Capture only this fixture's own numbered window. No desktop, clipboard or preferences export.
    static func workbench() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let model = ToolModel()
        let panel = NSWindow(contentRect: NSRect(x: 18, y: 140, width: 1048, height: 710),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.title = "XTools 验收"
        panel.isReleasedWhenClosed = false
        configureGlassWindow(panel)
        panel.contentView = NSHostingView(rootView: ControlCenter(model: model))
        defer { panel.orderOut(nil); panel.close(); model.stop() }
        let configs: [(ToolPage, String, CGFloat, CGFloat, NSAppearance.Name)] = [
            (.overview, "home", 1048, 710, .aqua),
            (.overview, "home-dark", 1048, 710, .darkAqua),
            (.overview, "compact", 808, 568, .aqua),
            (.settings, "settings", 808, 568, .darkAqua),
            (.recording, "recording", 808, 568, .aqua),
            (.ocr, "ocr", 1048, 710, .darkAqua)
        ]
        for (page, name, width, height, theme) in configs {
            model.page = page
            panel.appearance = NSAppearance(named: theme)
            panel.setContentSize(NSSize(width: width, height: height))
            panel.center()
            panel.orderBack(nil)
            panel.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(380))
            try photograph(panel, as: name)
        }
        print("Native workbench: light, dark, compact, settings, recording and OCR rendered")
    }

    private static func photograph(_ panel: NSWindow, as name: String) throws {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/experience/\(name).png")
        let snap = Process()
        snap.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        snap.arguments = ["-x", "-o", "-l", "\(panel.windowNumber)", url.path]
        try snap.run()
        snap.waitUntilExit()
        guard snap.terminationStatus == 0, let bitmap = NSImage(contentsOf: url), bitmap.size.width > 0 else {
            throw CocoaError(.fileReadUnknown)
        }
    }
}
