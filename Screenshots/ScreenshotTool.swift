import AppKit
import SwiftUI
import ImageIO

enum CaptureMode: String, CaseIterable {
    case area = "选区", window = "窗口", display = "主屏幕"
}

struct CaptureOptions {
    var mode: CaptureMode
    var format: String
    var delay: Int
    var sound: Bool
    var shadow: Bool
    var cursor: Bool

    func arguments(to output: URL) -> [String] {
        var args = ["-T", "0", "-t", format]
        switch mode {
        case .area: args += ["-i", "-s"]
        case .window: args += ["-i", "-w"]; if !shadow { args.append("-o") }
        case .display: args.append("-m"); if cursor { args.append("-C") }
        }
        if !sound { args.append("-x") }
        return args + [output.path]
    }
}

enum CaptureOutput {
    static func deliverEdited(_ image: CGImage, format: String, folder: URL, board: NSPasteboard?) throws -> URL? {
        if let board {
            let png = try CaptureRaster.encode(image, format: "png")
            let item = NSPasteboardItem()
            guard item.setData(png, forType: .png) else { throw CocoaError(.fileWriteUnknown) }
            // TIFF and PNG cover native rich-text editors, browsers and messaging clients.
            if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation {
                item.setData(tiff, forType: .tiff)
            }
            board.clearContents()
            guard board.writeObjects([item]) else { throw CocoaError(.fileWriteUnknown) }
            return nil
        }
        let bytes = try CaptureRaster.encode(image, format: format)
        let fm = FileManager.default
        let staging = folder.appendingPathComponent(".xtools-capture-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let payload = staging.appendingPathComponent("image")
        try bytes.write(to: payload, options: .withoutOverwriting)
        let destination = outputURL(folder: folder, ext: format)
        try fm.moveItem(at: payload, to: destination)
        return destination
    }

    private static func outputURL(folder: URL, ext: String) -> URL {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "XTools " + stamp.string(from: Date()) + " " + UUID().uuidString.prefix(6)
        return folder.appendingPathComponent(String(name)).appendingPathExtension(ext)
    }

    static func deliver(_ file: URL, folder: URL, board: NSPasteboard?) throws -> URL? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let board {
            guard let image = NSImage(contentsOf: file), image.isValid else { throw CocoaError(.fileReadCorruptFile) }
            board.clearContents()
            guard board.writeObjects([image]) else { throw CocoaError(.fileWriteUnknown) }
            return nil
        }
        let destination = outputURL(folder: folder, ext: file.pathExtension)
        try FileManager.default.moveItem(at: file, to: destination)
        return destination
    }
}

@MainActor final class ScreenshotTool: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var lastFile: URL?
    @Published private(set) var needsPermission = false
    @Published var mode: CaptureMode { didSet { prefs.set(mode.rawValue, forKey: "capture.mode") } }
    @Published var format: String { didSet { prefs.set(format, forKey: "capture.format") } }
    @Published var delay: Int { didSet { prefs.set(delay, forKey: "capture.delay") } }
    @Published var clipboard: Bool { didSet { prefs.set(clipboard, forKey: "capture.clipboard") } }
    @Published var sound: Bool { didSet { prefs.set(sound, forKey: "capture.sound") } }
    @Published var shadow: Bool { didSet { prefs.set(shadow, forKey: "capture.shadow") } }
    @Published var cursor: Bool { didSet { prefs.set(cursor, forKey: "capture.cursor") } }
    @Published var directory: URL { didSet { prefs.set(directory.path, forKey: "capture.directory") } }

    @Published private(set) var hotKey: ShortcutChord?
    @Published private(set) var hotKeyError = ""
    @Published private(set) var rejectedShortcut: ShortcutChord?
    @Published private(set) var hotKeyIsActive = false
    private let hotKeyRegistration = CaptureHotKey()
    private let prefs: UserDefaults
    private var work: Task<Void, Never>?
    private var process: Process?
    private var areaEditor: AreaCaptureEditor?
    private var requestedScreenAccess = false
    var onNeedsAttention: (() -> Void)?

    init(prefs: UserDefaults = .standard) {
        self.prefs = prefs
        mode = CaptureMode(rawValue: prefs.string(forKey: "capture.mode") ?? "") ?? .area
        let savedFormat = prefs.string(forKey: "capture.format") ?? "png"
        format = ["png", "jpg", "tiff"].contains(savedFormat) ? savedFormat : "png"
        delay = min(10, max(0, prefs.integer(forKey: "capture.delay")))
        clipboard = prefs.bool(forKey: "capture.clipboard")
        sound = prefs.bool(forKey: "capture.sound")
        shadow = (prefs.object(forKey: "capture.shadow") as? Bool) ?? true
        cursor = prefs.bool(forKey: "capture.cursor")
        directory = prefs.string(forKey: "capture.directory").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        hotKeyRegistration.pressed = { [weak self] in self?.capture() }
        if let data = prefs.data(forKey: "capture.shortcut"),
           let saved = try? JSONDecoder().decode(ShortcutChord.self, from: data) {
            hotKey = saved
            setHotKey(saved)
        }
    }

    func setHotKey(_ chord: ShortcutChord?) {
        if let chord, chord == hotKey && hotKeyIsActive { hotKeyError = ""; rejectedShortcut = nil; return }
        do {
            try hotKeyRegistration.replace(with: chord)
            hotKey = chord
            hotKeyIsActive = chord != nil
            hotKeyError = ""
            rejectedShortcut = nil
            if let chord { prefs.set(try JSONEncoder().encode(chord), forKey: "capture.shortcut") }
            else { prefs.removeObject(forKey: "capture.shortcut") }
        } catch { hotKeyError = error.localizedDescription; rejectedShortcut = chord }
    }

    typealias OpenURLs = ([URL], URL, NSWorkspace.OpenConfiguration, (@Sendable (NSRunningApplication?, Error?) -> Void)?) -> Void

    func openDirectory(using open: OpenURLs = NSWorkspace.shared.open(_:withApplicationAt:configuration:completionHandler:)) {
        guard let target = try? verifiedDirectory() else {
            status = "截图目录已移动或不可用，请重新选择保存位置。"
            return
        }
        guard let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") else {
            status = "未找到 Finder。"; return
        }
        status = ""
        open([target], finder, .init()) { [weak self] _, error in
            if let error { Task { @MainActor in self?.status = error.localizedDescription } }
        }
    }

    func verifiedDirectory() throws -> URL {
        // URL resource values can remain cached after a directory is deleted or replaced.
        var isDirectory = ObjCBool(false)
        guard directory.isFileURL, FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return directory
    }

    func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.directoryURL = directory
        picker.prompt = "保存到这里"
        if picker.runModal() == .OK, let url = picker.url { directory = url }
    }

    func cancel() {
        work?.cancel()
        areaEditor?.cancel()
        if process?.isRunning == true { process?.terminate() }
    }

    func refreshScreenPermission() {
        if needsPermission && CGPreflightScreenCaptureAccess() {
            needsPermission = false
            status = "屏幕录制已授权"
        }
    }

    func requestScreenPermission() {
        if CGPreflightScreenCaptureAccess() {
            needsPermission = false
            status = "屏幕录制已授权"
            return
        }
        if requestedScreenAccess {
            openScreenSettings()
        } else {
            requestedScreenAccess = true
            let allowed = CGRequestScreenCaptureAccess()
            needsPermission = !allowed
            status = allowed ? "屏幕录制已授权" : "请在系统设置中允许当前安装的 XTools 录制屏幕。"
        }
    }

    func openScreenSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    func capture() { capture(using: mode) }

    /// Quick action for the workbench. Keep the user's preferred capture mode intact.
    func captureArea() { capture(using: .area) }

    private func capture(using captureMode: CaptureMode) {
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            status = "需要屏幕录制权限才能截图。"
            needsPermission = true
            onNeedsAttention?()
            return
        }
        let options = CaptureOptions(mode: captureMode, format: format, delay: delay, sound: sound, shadow: shadow, cursor: cursor)
        let toBoard = clipboard
        let folder = directory
        let previousApp = NSWorkspace.shared.frontmostApplication
        let hidden = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain && $0.styleMask.contains(.titled) }
        needsPermission = false
        busy = true
        status = options.delay == 0 ? "准备截屏…" : "\(options.delay) 秒后截屏…"
        hidden.forEach { $0.orderOut(nil) }
        work = Task { [self] in
            var returnToPreviousApp = true
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-" + UUID().uuidString, isDirectory: true)
            defer {
                try? FileManager.default.removeItem(at: temporary)
                busy = false
                process = nil
                areaEditor = nil
                work = nil
                for window in hidden.reversed() { window.orderFront(nil) }
                if returnToPreviousApp, previousApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier, NSApp.isActive {
                    previousApp?.activate()
                }
            }
            do {
                try await Task.sleep(nanoseconds: UInt64(options.delay) * 1_000_000_000 + 220_000_000)
                if options.mode == .area {
                    let editor = AreaCaptureEditor { [weak self] image, _, destination in
                        let board: NSPasteboard? = destination == .clipboard ? .general : nil
                        if let file = try CaptureOutput.deliverEdited(image, format: options.format, folder: folder, board: board) {
                            self?.lastFile = file
                            self?.status = "已保存 " + file.lastPathComponent
                        } else { self?.status = "标注截图已复制，可直接粘贴" }
                        if options.sound {
                            let url = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif")
                            NSSound(contentsOf: url, byReference: true)?.play()
                        }
                    }
                    areaEditor = editor
                    try await editor.run()
                    return
                }
                try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                let file = temporary.appendingPathComponent("capture." + options.format)
                let tool = Process()
                tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                tool.arguments = options.arguments(to: file)
                process = tool
                let exitCode: Int32 = try await withCheckedThrowingContinuation { continuation in
                    tool.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                    do { try tool.run() } catch { continuation.resume(throwing: error) }
                }
                try Task.checkCancellation()
                guard FileManager.default.fileExists(atPath: file.path) else {
                    needsPermission = !CGPreflightScreenCaptureAccess()
                    if needsPermission {
                        status = "系统未提供截图，当前屏幕录制权限未通过。"
                    } else {
                        status = options.mode == .display ? "系统未能截取主屏幕。" : "没有生成窗口截图；可能已取消，或窗口不支持截取。"
                    }
                    if hidden.isEmpty && (needsPermission || options.mode == .display) {
                        returnToPreviousApp = false
                        onNeedsAttention?()
                    }
                    return
                }
                guard exitCode == 0 else { status = "系统未能完成截图"; return }
                if let saved = try CaptureOutput.deliver(file, folder: folder, board: toBoard ? .general : nil) {
                    lastFile = saved
                    status = "已保存 " + saved.lastPathComponent
                } else { status = "截图已复制" }
            } catch is CancellationError { status = "已取消截图" }
            catch {
                needsPermission = !CGPreflightScreenCaptureAccess()
                status = needsPermission ? "请在系统设置中允许当前安装的 XTools 录制屏幕。" : error.localizedDescription
                if hidden.isEmpty {
                    returnToPreviousApp = false
                    onNeedsAttention?()
                }
            }
        }
    }
}

struct ScreenshotSettingsView: View {
    @ObservedObject var tool: ScreenshotTool
    var inspect: ((ShortcutChord?) -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Picker("截取范围", selection: $tool.mode) {
                ForEach(CaptureMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 15) {
                GridRow {
                    Text("输出").foregroundStyle(.secondary)
                    if tool.mode == .area {
                        Text("框选后标注，再复制或保存文件。")
                    } else {
                        Picker("输出", selection: $tool.clipboard) {
                            Text("保存文件").tag(false); Text("复制到剪贴板").tag(true)
                        }.labelsHidden().pickerStyle(.segmented)
                    }
                }
                GridRow {
                    Text("保存位置").foregroundStyle(.secondary)
                    HStack {
                        Image(systemName: "folder"); Text(tool.directory.path).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("打开截图目录") { tool.openDirectory() }
                        Button("选择…", action: tool.chooseFolder)
                    }
                }
                if tool.mode == .area || !tool.clipboard {
                    GridRow {
                        Text("文件格式").foregroundStyle(.secondary)
                        Picker("文件格式", selection: $tool.format) {
                            ForEach(["png", "jpg", "tiff"], id: \.self) { Text($0.uppercased()).tag($0) }
                        }.labelsHidden().fixedSize()
                    }
                }
                GridRow {
                    Text("延时").foregroundStyle(.secondary)
                    Picker("延时", selection: $tool.delay) {
                        ForEach([0, 3, 5, 10], id: \.self) { Text($0 == 0 ? "立即" : "\($0) 秒").tag($0) }
                    }.labelsHidden().fixedSize()
                }
            }
            Divider()
            HStack {
                Text("全局截图快捷键")
                Spacer()
                ShortcutRecorder(chord: Binding(get: { tool.hotKey }, set: { tool.setHotKey($0) }))
                if let chord = tool.hotKey, !tool.hotKeyIsActive { Button("重试") { tool.setHotKey(chord) } }
                if tool.hotKey != nil { Button("清除") { tool.setHotKey(nil) } }
            }
            if !tool.hotKeyError.isEmpty {
                HStack {
                    Text(tool.hotKeyError).font(.callout).foregroundStyle(.secondary)
                    if let rejected = tool.rejectedShortcut, let inspect {
                        Button("查询 " + rejected.displayName) { inspect(rejected) }
                    }
                }
            }
            Toggle("播放截图声音", isOn: $tool.sound)
            if tool.mode == .window { Toggle("保留窗口阴影", isOn: $tool.shadow) }
            if tool.mode == .display { Toggle("包含鼠标指针", isOn: $tool.cursor) }
            HStack {
                Button(action: tool.capture) { Label("开始截图", systemImage: "camera") }.buttonStyle(.borderedProminent).disabled(tool.busy)
                if tool.busy { Button("取消", action: tool.cancel) }
                if let file = tool.lastFile { Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
            }
            if !tool.status.isEmpty { Text(tool.status).font(.callout).foregroundStyle(.secondary) }
            if tool.needsPermission {
                HStack {
                    Button("申请屏幕录制权限", action: tool.requestScreenPermission)
                    Button("系统设置", action: tool.openScreenSettings)
                }
            }
        }
    }
}
