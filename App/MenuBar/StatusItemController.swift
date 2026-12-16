import AppKit

/// One native item for both actions. Its registration is independent of AX and icon count.
@MainActor final class XToolsStatusItem: NSObject {
    private let preferences: MenuBarPreferences
    private var item: NSStatusItem?
    private var recovery: Task<Void, Never>?
    private var visibility: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private weak var layoutWindow: NSWindow?
    private var layoutObservers: [NSObjectProtocol] = []
    private var layoutCheck: Task<Void, Never>?
    private var overflowTab: StatusOverflowTab?
    private var overflowDisplay: MenuBarDisplay?
    private var entryMonitor: Task<Void, Never>?
    private var capturing = false
    private var attachmentChecked = false
    private static let entryName = "XTools.Primary"
    var overflowClicked: ((NSWindow, Bool) -> Void)?
    private var recording = false
    private var showDot = false
    var clicked: ((NSStatusBarButton) -> Void)?

    init(_ preferences: MenuBarPreferences) {
        self.preferences = preferences
        super.init()
    }

    func start() {
        guard item == nil else { return }
        preferences.restoreEntry = { [weak self] in
            guard let self else { return }
            self.assess()
            if self.preferences.presence == .hidden || self.preferences.presence == .unconfirmed {
                self.replace(requested: true)
            }
        }
        preferences.refreshEntry = { [weak self] in self?.refresh() }
        preferences.onGlyphChange = { [weak self] in self?.render() }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                     NSWorkspace.didLaunchApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                if note.name == NSWorkspace.didLaunchApplicationNotification {
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          let id = app.bundleIdentifier, MenuBarItems.systemHosts.contains(id) else { return }
                }
                Task { @MainActor in self?.refresh(afterHostChange: true) }
            })
        }
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.scheduleAssessment() }
            })
        }
        replace(requested: false)
    }

    // AppKit posts resize notifications while lazily creating NSStatusItem.button.
    // Reading the button again inside that notification can detach it from its window.
    private func observeLayout(of window: NSWindow?) {
        guard window !== layoutWindow || (window == nil && !layoutObservers.isEmpty) else { return }
        let center = NotificationCenter.default
        for token in layoutObservers { center.removeObserver(token) }
        layoutObservers.removeAll()
        layoutWindow = window
        guard let window else { return }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
            layoutObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleAssessment() }
            })
        }
    }

    func stop() {
        for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        observers.removeAll()
        observeLayout(of: nil)
        layoutCheck?.cancel()
        entryMonitor?.cancel()
        entryMonitor = nil
        overflowDisplay = nil
        overflowTab?.close()
        overflowTab = nil
        recovery?.cancel()
        visibility = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    private func replace(requested: Bool, retry: Bool = true) {
        recovery?.cancel()
        visibility = nil
        observeLayout(of: nil)
        if let item { NSStatusBar.system.removeStatusItem(item) }
        let next = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        attachmentChecked = false
        next.autosaveName = Self.entryName
        item = next
        if requested { next.isVisible = true }
        visibility = next.observe(\.isVisible, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.assess() }
        }
        render()
        verifyAttachment(retry: retry)
    }

    func setRecording(_ active: Bool, showIndicator: Bool) {
        recording = active
        showDot = active && showIndicator
        render()
    }

    func setCapturing(_ value: Bool) {
        capturing = value
        assess()
    }

    private func scheduleAssessment() {
        layoutCheck?.cancel()
        layoutCheck = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            self?.assess()
        }
    }

    private func render() {
        guard let item, let button = item.button else { return }
        let chevrons = preferences.showChevrons
        button.image = Self.icon(chevrons: chevrons)
        button.imagePosition = showDot ? .imageLeading : .imageOnly
        item.length = showDot ? NSStatusItem.variableLength : NSStatusItem.squareLength
        button.attributedTitle = showDot ? NSAttributedString(string: "●", attributes: [.foregroundColor: NSColor.systemRed])
                                         : NSAttributedString(string: "")
        button.toolTip = recording ? "XTools · 正在录制，右键停止" : "XTools · 点击打开\(MenuBarLabels.feature) · 右键打开工具菜单"
        button.setAccessibilityLabel(recording ? "XTools 正在录制视频" : "XTools · \(MenuBarLabels.feature)")
        button.target = self
        button.action = #selector(press(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.isEnabled = true
        button.needsDisplay = true
        assess()
    }

    @objc private func press(_ sender: NSStatusBarButton) { clicked?(sender) }

    func refresh(afterHostChange: Bool = false) {
        guard let item else { return }
        if item.button?.image == nil || item.button?.target !== self || afterHostChange { render() }
        assess()
        if afterHostChange || item.button == nil || item.button?.window == nil { verifyAttachment(retry: true) }
    }

    private func verifyAttachment(retry: Bool) {
        recovery?.cancel()
        recovery = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard let self, let item = self.item else { return }
            // A nil button or detached status bar is different from intentional hiding or lack of space.
            if retry && item.isVisible && (item.button == nil || item.statusBar == nil) {
                self.replace(requested: false, retry: false)
            } else {
                self.attachmentChecked = true
                if item.button?.image == nil { self.render() }
                self.assess()
            }
        }
    }

    // On macOS 26 Control Center may host the entire item. The local AppKit
    // button can then have no window or zero bounds even after attachment.
    private func hostedFrame() -> CGRect? {
        guard CGPreflightScreenCaptureAccess(),
              let rows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return nil }
        let level = Int(CGWindowLevelForKey(.statusWindow))
        for row in rows {
            guard row[kCGWindowLayer as String] as? Int == level,
                  row[kCGWindowName as String] as? String == Self.entryName,
                  let raw = row[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: raw as CFDictionary),
                  let frame = StatusOverflowLayout.appKitFrame(bounds, displays: preferences.displays) else { continue }
            return frame
        }
        return nil
    }

    private func assess() {
        guard let item else { return }
        let button = item.button
        observeLayout(of: button?.window)
        var frame = button.flatMap { button in
            button.window.map { $0.convertToScreen(button.convert(button.bounds, to: nil)) }
        }
        if item.isVisible && attachmentChecked && ((frame?.width ?? 0) <= 1 || (frame?.height ?? 0) <= 1) {
            frame = hostedFrame()
        }
        let state = Self.presence(visible: item.isVisible, frame: frame, displays: preferences.displays)
        preferences.updatePresence(state)
        let screen = StatusOverflowLayout.display(for: frame, on: preferences.displays, presence: state,
            enabled: preferences.showOverflowTab, capturing: capturing || recording, settled: attachmentChecked)
        updateOverflow(on: screen)
    }

    private func updateOverflow(on screen: MenuBarDisplay?) {
        guard overflowDisplay != screen else { return }
        entryMonitor?.cancel()
        entryMonitor = nil
        overflowDisplay = screen
        preferences.updateNativeEntry(.unknown)
        if overflowTab?.isVisible == true { overflowTab?.orderOut(nil) }
        guard let screen else { return }
        guard #available(macOS 27.0, *) else {
            showOverflowTab(on: screen)
            return
        }

        // A hosted status item may have no local window and no layout
        // notifications. Probe only while a fallback could actually be needed.
        entryMonitor = Task { [weak self] in
            var check = NativeEntryCheck()
            while !Task.isCancelled {
                let pid = NSRunningApplication.runningApplications(withBundleIdentifier: MenuBarItems.agentBundleID)
                    .first(where: { !$0.isTerminated })?.processIdentifier
                let probe = Task.detached(priority: .utility) {
                    MenuBarItems.nativeEntry(on: screen, agent: pid)
                }
                let result = await withTaskCancellationHandler(operation: { await probe.value },
                                                               onCancel: { probe.cancel() })
                guard !Task.isCancelled, self?.overflowDisplay == screen else { return }
                check.accept(result)
                self?.applyNativeEntry(check, on: screen)
                let delay = check.confirmingAbsence ? 350 : check.needsTab ? 1500 : 3500
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            }
        }
    }

    private func applyNativeEntry(_ check: NativeEntryCheck, on screen: MenuBarDisplay) {
        preferences.updateNativeEntry(check.entry)
        if check.needsTab {
            if overflowTab?.isVisible != true { showOverflowTab(on: screen) }
        } else if overflowTab?.isVisible == true {
            overflowTab?.orderOut(nil)
        }
    }

    private func showOverflowTab(on screen: MenuBarDisplay) {
        if overflowTab == nil {
            let tab = StatusOverflowTab(preferences: preferences)
            tab.onClick = { [weak self] window, menu in self?.overflowClicked?(window, menu) }
            overflowTab = tab
        }
        overflowTab?.show(on: screen, image: Self.icon(chevrons: true))
    }

    static func presence(visible: Bool, frame: CGRect?, displays: [MenuBarDisplay]) -> StatusItemPresence {
        guard visible else { return .hidden }
        guard let frame, frame.width > 1, frame.height > 1 else { return .unconfirmed }
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        guard let screen = displays.first(where: { $0.frame.contains(middle) }) else { return .obscured }
        if let safe = screen.rightOfNotch, frame.minX < safe.minX - 1 { return .obscured }
        if frame.maxX > screen.frame.maxX + 1 || frame.minX < screen.frame.minX - 1 { return .obscured }
        return .registered
    }

    private static let standard = drawIcon(chevrons: false)
    private static let compact = drawIcon(chevrons: true)
    static func icon(chevrons: Bool) -> NSImage { chevrons ? compact : standard }

    // Supply materialized 1×/2× template pixels even when the menu bar is hosted in another process.
    private static func drawIcon(chevrons: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size)
        for factor in [1, 2] {
            let pixels = 18 * factor
            guard let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            ctx.scaleBy(x: CGFloat(factor), y: CGFloat(factor))
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 1))
            ctx.setLineWidth(chevrons ? 2.3 : 3)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for (x, y, dx, dy) in [(2.0, 2.0, 1.0, 1.0), (16, 2, -1, 1), (2, 16, 1, -1), (16, 16, -1, -1)] {
                ctx.move(to: CGPoint(x: x + dx * 4, y: y))
                ctx.addLine(to: CGPoint(x: x, y: y))
                ctx.addLine(to: CGPoint(x: x, y: y + dy * 4))
            }
            ctx.strokePath()
            if chevrons {
                ctx.setLineWidth(1.75)
                for x in [5.5, 9.8] {
                    ctx.move(to: CGPoint(x: x + 2.9, y: 6))
                    ctx.addLine(to: CGPoint(x: x, y: 9))
                    ctx.addLine(to: CGPoint(x: x + 2.9, y: 12))
                }
                ctx.strokePath()
            }
            if let bitmap = ctx.makeImage() {
                let rep = NSBitmapImageRep(cgImage: bitmap)
                rep.size = size
                image.addRepresentation(rep)
            }
        }
        guard !image.representations.isEmpty else { return Brand.mark(size: 17, template: true) }
        image.isTemplate = true
        return image
    }
}
