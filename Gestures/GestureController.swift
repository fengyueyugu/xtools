import AppKit
import ApplicationServices
import Combine
import SwiftUI

/// All public methods are called on the app's main thread.
final class GestureController: NSObject, NSWindowDelegate {
    private typealias Mode = GestureCaptureMode

    private(set) var status = "已关闭" {
        didSet { if status != oldValue { onStatusChange?(status) } }
    }
    var onStatusChange: ((String) -> Void)?
    var onActionOutcome: ((String) -> Void)?
    var onToolCommand: ((XToolsCommand, String) -> Void)?
    var onAdopt: ((GestureAdoptionRequest) -> Void)?

    private var enabled = false
    private var sleeping = false
    private var inactiveSession = false
    private var generation = 0
    private var mode: Mode?
    private var process: Process?
    private var parentInput: FileHandle?
    private var outputSource: DispatchSourceRead?
    private var buffer = Data()
    private var retry: DispatchWorkItem?
    private var failures = 0
    private var tapInterval = 0.5

    private let actions = GestureActions()
    private var activeMask: UInt32 = 0
    private var rulesToken: AnyCancellable?
    private var preview: GesturePreview?
    private var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var appObservers: [NSObjectProtocol] = []
    private var lastExternalBundle: String?
    private var activeSince = ProcessInfo.processInfo.systemUptime

    override init() {
        super.init()
        rulesToken = GestureBindingStore.shared.$bindings.dropFirst().sink { [weak self] _ in
            self?.activeSince = ProcessInfo.processInfo.systemUptime
            self?.actions.invalidate()
            DispatchQueue.main.async { self?.configure() }
        }
        actions.onOutcome = { [weak self] in self?.onActionOutcome?($0) }
        actions.onToolCommand = { [weak self] cmd, desc in self?.onToolCommand?(cmd, desc) }
        observe(NSWorkspace.willSleepNotification) { $0.sleeping = true; $0.configure() }
        observe(NSWorkspace.didWakeNotification) { $0.sleeping = false; $0.configure() }
        observe(NSWorkspace.sessionDidResignActiveNotification) { $0.inactiveSession = true; $0.configure() }
        observe(NSWorkspace.sessionDidBecomeActiveNotification) { $0.inactiveSession = false; $0.configure() }
        lastExternalBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        observe(NSWorkspace.didActivateApplicationNotification) {
            if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() {
                $0.lastExternalBundle = front.bundleIdentifier
            }
            $0.activeSince = ProcessInfo.processInfo.systemUptime
            $0.actions.invalidate()
            $0.refreshTestFocus()
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            appObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in self?.refreshTestFocus()
            })
        }
    }

    private func observe(_ name: Notification.Name, _ handle: @escaping (GestureController) -> Void) {
        let token = NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
            [weak self] _ in
            if let self { handle(self) }
        }
        observers.append(token)
    }

    deinit {
        for token in appObservers { NotificationCenter.default.removeObserver(token) }
        for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        retry?.cancel()
        outputSource?.cancel()
        try? parentInput?.close()
        actions.invalidate()
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        failures = 0
        configure()
    }

    func stop() {
        enabled = false
        window?.close()
        shutdownCapture()
        status = "已关闭"
    }

    @MainActor func showTestWindow() {
        if let window {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
            XToolsAppKitCompat.activateApp()
            return
        }
        let model = GesturePreview(preferredBundle: lastExternalBundle)
        model.togglePause = { [weak self, weak model] in
            model?.paused.toggle()
            self?.configure()
        }
        model.onAdopt = { [weak self] request in
            guard let self, let onAdopt = self.onAdopt else { return }
            self.window?.close()
            onAdopt(request)
        }
        preview = model
        let newWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 690, height: 565),
                                 styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        newWindow.title = "XTools · 手势测试"
        configureGlassWindow(newWindow)
        newWindow.contentView = NSHostingView(rootView: GestureTestView(model: model))
        newWindow.contentMinSize = NSSize(width: 570, height: 495)
        newWindow.isReleasedWhenClosed = false
        newWindow.delegate = self
        window = newWindow
        newWindow.center()
        newWindow.makeKeyAndOrderFront(nil)
        XToolsAppKitCompat.activateApp()
        refreshTestFocus()
    }

    var testing: Bool { context.testHasFocus }

    private var context: GestureContext {
        GestureContext(appActive: NSApp.isActive, windowVisible: window?.isVisible == true,
                       windowKey: window?.isKeyWindow == true, miniaturized: window?.isMiniaturized == true)
    }

    private func refreshTestFocus() {
        guard window != nil else { return }
        configure()
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshTestFocus() }
    func windowDidResignKey(_ notification: Notification) { refreshTestFocus() }
    func windowDidMiniaturize(_ notification: Notification) { refreshTestFocus() }
    func windowDidDeminiaturize(_ notification: Notification) { refreshTestFocus() }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        window = nil
        preview = nil
        configure()
    }

    private func shutdownCapture() {
        generation &+= 1
        retry?.cancel()
        retry = nil
        actions.invalidate()
        outputSource?.cancel()
        outputSource = nil
        try? parentInput?.close()
        parentInput = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        mode = nil
        buffer.removeAll()
        preview?.points = []
        if preview?.lesson?.phase != .passed { preview?.startLesson(nil) }
        preview?.cancelHint()
    }

    private func configure() {
        let desired = context.mode(enabled: enabled, suspended: sleeping || inactiveSession,
                                   testPaused: preview?.paused == true)
        let mask = desired == .preview ? TrackpadGesture.previewMask : GestureBindingStore.shared.extraMask
        if let desired, mode == desired, activeMask == mask, process?.isRunning == true { return }
        activeMask = mask
        shutdownCapture()
        guard let desired else {
            if sleeping || inactiveSession { status = "会话已暂停" }
            else if context.testHasFocus { status = "测试已暂停" }
            else { status = "已关闭" }
            preview?.status = status
            return
        }
        start(desired)
    }

    private func start(_ desired: Mode) {
        let expected = generation
        let task = Process()
        task.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/XToolsTouch")
        tapInterval = min(1.2, max(0.2, NSEvent.doubleClickInterval))
        task.arguments = (desired == .preview ? ["--preview"] : []) + ["--interval", String(tapInterval), "--patterns", String(activeMask)]
        let input = Pipe(), output = Pipe()
        task.standardInput = input
        task.standardOutput = output
        task.terminationHandler = { [weak self] child in
            DispatchQueue.main.async {
                guard let self, self.generation == expected else { return }
                self.exited(code: child.terminationStatus, signalled: child.terminationReason == .uncaughtSignal)
            }
        }
        do { try task.run() } catch {
            status = "触控板组件启动失败"
            preview?.status = status
            return
        }
        process = task
        if desired == .actions { activeSince = ProcessInfo.processInfo.systemUptime }
        mode = desired
        parentInput = input.fileHandleForWriting
        status = "正在连接触控板"
        preview?.status = status

        let handle = output.fileHandleForReading
        let fd = handle.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setCancelHandler { try? handle.close() }
        source.setEventHandler { [weak self] in
            guard let self, self.generation == expected else { return }
            self.readFrames(fd)
        }
        outputSource = source
        source.resume()
    }

    private func exited(code: Int32, signalled: Bool) {
        shutdownCapture()
        if !signalled && code == 69 {
            status = "当前系统的触控板接口不可用"
        } else if !signalled && code == 75 {
            scheduleRetry(after: 0.4)
            return
        } else if failures < 2 {
            failures += 1
            scheduleRetry(after: Double(failures))
            return
        } else {
            status = "触控板连接中断，可重新启用"
        }
        preview?.status = status
    }

    private func scheduleRetry(after delay: Double) {
        let expected = generation
        status = "正在重新连接触控板"
        preview?.status = status
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == expected else { return }
            self.configure()
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func readFrames(_ fd: Int32) {
        var bytes = [UInt8](repeating: 0, count: 4096)
        let n = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        if n == 0 { outputSource?.cancel(); return }
        guard n > 0 else { return }
        buffer.append(contentsOf: bytes.prefix(n))
        while let end = buffer.firstIndex(of: 10) {
            let line = String(decoding: buffer[..<end], as: UTF8.self)
            buffer.removeSubrange(...end)
            consume(line)
        }
        if buffer.count > 4096 { buffer.removeAll() }
    }

    private func consume(_ line: String) {
        if line == "ready" || line == "waiting" {
            if line == "waiting" { status = "等待触控板连接" }
            else if mode == .preview { status = "手势测试中" }
            else { status = AXIsProcessTrusted() ? "已启用" : "需要辅助功能权限" }
            preview?.status = line == "ready" ? "等待触点" : status
            return
        }
        let fields = line.split(separator: " ")
        guard fields.count >= 6, fields[0] == "F",
              let device = Int(fields[1]), let kind = Int(fields[2]),
              let gesture = TrackpadGesture(rawValue: kind), let stamp = Double(fields[3]),
              let began = Double(fields[4]), let progress = Int(fields[5]) else { return }
        if mode == .preview, let preview {
            var points: [CGPoint] = []
            for i in stride(from: 6, to: fields.count - 1, by: 2) {
                if let x = Double(fields[i]), let y = Double(fields[i+1]) {
                    points.append(CGPoint(x: x, y: y))
                }
            }
            preview.points = points
            preview.update(gesture, progress: progress, stamp: stamp, interval: tapInterval, began: began)
        } else if mode == .actions, !context.testHasFocus, began >= activeSince + 0.12, stamp >= activeSince, gesture != .none {
            let permission = AXIsProcessTrusted()
            status = permission ? "已启用" : "需要辅助功能权限"
            actions.submit(gesture, device: device, timestamp: stamp, interval: tapInterval)
        }
    }
}
