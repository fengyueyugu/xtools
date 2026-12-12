import AppKit
import SwiftUI
import ImageIO

enum CaptureMode: String, CaseIterable {
    case area = "选区", window = "窗口", display = "主屏幕", scroll = "长截图"

    var usesSelection: Bool { self == .area || self == .scroll }
}

struct CaptureOptions {
    var mode: CaptureMode
    var format: String
    var delay: Int
    var sound: Bool
    var shadow: Bool
    var cursor: Bool

    var waitNanoseconds: UInt64 {
        let delay = UInt64(max(0, min(60, self.delay))) * 1_000_000_000
        // Region captures exclude our process. System screenshots need the menu to disappear.
        return delay + (mode.usesSelection ? 0 : 220_000_000)
    }

    func arguments(to output: URL) -> [String] {
        var args = ["-T", "0", "-t", format]
        switch mode {
        case .area, .scroll: args += ["-i", "-s"]
        case .window: args += ["-i", "-w"]; if !shadow { args.append("-o") }
        case .display: args.append("-m"); if cursor { args.append("-C") }
        }
        if !sound { args.append("-x") }
        return args + [output.path]
    }
}

enum CaptureOutput {
    static func copy(_ image: CGImage, to board: NSPasteboard) throws {
        try CaptureTransfer.writePNG(CaptureRaster.encode(image, format: "png"), to: board)
    }

    static func deliverEdited(_ image: CGImage, format: String, folder: URL, board: NSPasteboard?) throws -> URL? {
        if let board {
            try copy(image, to: board)
            return nil
        }
        return try save(image, format: format, folder: folder)
    }

    static func save(_ image: CGImage, format: String, folder: URL) throws -> URL {
        let bytes = try CaptureRaster.encode(image, format: format)
        return try write(bytes, format: format, folder: folder)
    }

    @MainActor static func deliverAsync(_ image: CGImage, format: String, folder: URL, board: NSPasteboard?,
                                        cachedPNG: Data? = nil) async throws -> (URL?, Data?) {
        let count = board?.changeCount
        let type = board == nil ? format : "png"
        let encoded = try await CaptureWorker.shared.run {
            if type == "png", let cachedPNG { return cachedPNG }
            return try CaptureRaster.encode(image, format: type)
        }
        try Task.checkCancellation()
        if let board {
            guard count == board.changeCount else {
                throw NSError(domain: "XTools.Capture", code: 4,
                    userInfo: [NSLocalizedDescriptionKey: "剪贴板已更改，未覆盖新内容。请重试。"])
            }
            try CaptureTransfer.writePNG(encoded, to: board)
            return (nil, encoded)
        }
        let file = try await CaptureWorker.shared.run { try write(encoded, format: format, folder: folder) }
        return (file, type == "png" ? encoded : nil)
    }

    private static func write(_ bytes: Data, format: String, folder: URL) throws -> URL {
        let fm = FileManager.default
        let staging = folder.appendingPathComponent(".xtools-capture-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let payload = staging.appendingPathComponent("image")
        try bytes.write(to: payload, options: .withoutOverwriting)
        let destination = outputURL(folder: folder, ext: format)
        try Task.checkCancellation()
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

    static func deliver(_ file: URL, folder: URL, board: NSPasteboard?, decoded: CGImage? = nil) throws -> URL? {
        let image = try decoded ?? readImage(file)
        if let board { try copy(image, to: board); return nil }
        return try saveCapturedFile(file, folder: folder)
    }

    static func readImage(_ file: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard width > 0, height > 0, width <= CaptureRaster.maxPixels / height else { throw AreaCaptureError.largeImage }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return image
    }

    static func saveCapturedFile(_ file: URL, folder: URL) throws -> URL {
        let destination = outputURL(folder: folder, ext: file.pathExtension)
        try FileManager.default.moveItem(at: file, to: destination)
        return destination
    }
}

@MainActor final class ScreenshotTool: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var recent: CaptureResult?
    @Published private(set) var lastRegion: CaptureRegion?
    @Published private(set) var pinnedCount = 0
    var ownsBackgroundFocus: Bool { presentation.ownsBackgroundFocus || isOCRPreviewOpen || shortRecordingPanel?.isVisible == true }
    @Published private(set) var needsPermission = false
    @Published var mode: CaptureMode { didSet { prefs.set(mode.rawValue, forKey: "capture.mode") } }
    @Published var format: String { didSet { prefs.set(format, forKey: "capture.format") } }
    @Published var delay: Int { didSet { prefs.set(delay, forKey: "capture.delay") } }
    @Published var clipboard: Bool { didSet { prefs.set(clipboard, forKey: "capture.clipboard") } }
    @Published var sound: Bool { didSet { prefs.set(sound, forKey: "capture.sound") } }
    @Published var shadow: Bool { didSet { prefs.set(shadow, forKey: "capture.shadow") } }
    @Published var cursor: Bool { didSet { prefs.set(cursor, forKey: "capture.cursor") } }
    @Published var directory: URL { didSet { prefs.set(directory.path, forKey: "capture.directory") } }
    @Published var showsResultCard: Bool {
        didSet {
            prefs.set(showsResultCard, forKey: "capture.showResultCard")
            if !showsResultCard { presentation.dismissCard() }
        }
    }

    @Published private(set) var hotKey: ShortcutChord?
    @Published private(set) var hotKeyError = ""
    @Published private(set) var rejectedShortcut: ShortcutChord?
    @Published private(set) var hotKeyIsActive = false
    private let hotKeyRegistration = CaptureHotKey()

    @Published private(set) var recordingHotKey: ShortcutChord?
    @Published private(set) var recordingHotKeyError = ""
    @Published private(set) var rejectedRecordingShortcut: ShortcutChord?
    @Published private(set) var recordingHotKeyIsActive = false
    private let recordingHotKeyRegistration = CaptureHotKey(purpose: .recording)
    private let prefs: UserDefaults
    private let pasteboard: () -> NSPasteboard
    private let snapshot: (CGRect) async throws -> CGImage
    private var work: Task<Void, Never>?
    private var process: Process?
    private var areaEditor: AreaCaptureEditor?
    private var scrolling: ScrollingCaptureSession?
    @Published private(set) var requestedScreenAccess = false
    enum Attention { case capture, recording, recognition }
    var onNeedsAttention: ((Attention) -> Void)?
    var onBeginScreenOperation: (() -> Void)?
    var isOnShelf: ((CaptureResult) -> Bool)?
    var onRevision: ((CaptureResult) -> Void)?
    var onStageCaptureToShelf: ((CaptureResult, String?) async throws -> Void)?
    let ocrController = CaptureOCRController()
    let shortRecording = ShortRecordingController()
    var canUseDirectHotKey: () -> Bool = { true }
    var onRecordingState: ((ShortRecordingState) -> Void)?
    private var shortRecordingPanel: ShortRecordingPanel?
    private var ocrPreview: CaptureOCRPreview?
    var isOCRPreviewOpen: Bool { ocrPreview?.isOpen == true }
    var isRecordingOrReviewing: Bool { shortRecording.state.isBusyOrReview }
    private lazy var presentation = CapturePresentation(
        copy: { [weak self] in try self?.copy($0) },
        copyCard: { [weak self] result in
            guard let self else { throw CancellationError() }
            _ = try await CaptureOutput.deliverAsync(result.image, format: "png", folder: self.directory,
                board: self.pasteboard(), cachedPNG: result.encodedPNG)
            self.status = "已复制截图"
        },
        save: { [weak self] in try await self?.save($0) },
        reveal: { [weak self] in try self?.reveal($0) },
        background: { [weak self] in self?.editBackground(of: $0) },
        pinnedChanged: { [weak self] in self?.pinnedCount = $0 },
        reportError: { [weak self] in self?.status = $0 },
        edit: { [weak self] result, screen in self?.editPin(result, on: screen) },
        recognizeText: { [weak self] in self?.recognizeResult($0) },
        isOnShelf: { [weak self] result in self?.isOnShelf?(result) ?? false },
        stageToShelf: { [weak self] result in
            guard let stage = self?.onStageCaptureToShelf else { throw CancellationError() }
            try await stage(result, nil)
        }
    )

    init(prefs: UserDefaults = .standard, pasteboard: @escaping () -> NSPasteboard = { .general },
         snapshot: @escaping (CGRect) async throws -> CGImage = {
             try await CaptureRaster.capture($0, excludingApp: ProcessInfo.processInfo.processIdentifier)
         }) {
        self.prefs = prefs
        self.pasteboard = pasteboard
        self.snapshot = snapshot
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
        showsResultCard = (prefs.object(forKey: "capture.showResultCard") as? Bool) ?? true
        shortRecording.onStateChanged = { [weak self] state in
            self?.objectWillChange.send()
            self?.onRecordingState?(state)
            if state == .idle { self?.shortRecordingPanel?.close() }
        }
        hotKeyRegistration.pressed = { [weak self] in
            guard let self, self.canUseDirectHotKey() else { return }
            self.capture()
        }
        if let data = prefs.data(forKey: "capture.shortcut"),
           let saved = try? JSONDecoder().decode(ShortcutChord.self, from: data) {
            hotKey = saved
            setHotKey(saved)
        }
        recordingHotKeyRegistration.pressed = { [weak self] in
            guard let self, self.shortRecording.state == .recording || self.canUseDirectHotKey() else { return }
            self.startShortRecording()
        }
        if let data = prefs.data(forKey: "recording.shortcut"),
           let saved = try? JSONDecoder().decode(ShortcutChord.self, from: data) {
            recordingHotKey = saved
            setRecordingHotKey(saved)
        }
        DispatchQueue.global(qos: .utility).async { CaptureDragFile.removeExpired() }
    }

    func setHotKey(_ chord: ShortcutChord?) {
        if let chord, chord == hotKey && hotKeyIsActive { hotKeyError = ""; rejectedShortcut = nil; return }
        if let chord, chord == recordingHotKey {
            hotKeyError = "该快捷键已分配给录制视频，请更换其他组合键。"
            rejectedShortcut = chord
            return
        }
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

    func setRecordingHotKey(_ chord: ShortcutChord?) {
        if let chord, chord == recordingHotKey && recordingHotKeyIsActive {
            recordingHotKeyError = ""
            rejectedRecordingShortcut = nil
            return
        }
        if let chord, chord == hotKey {
            recordingHotKeyError = "该快捷键已分配给全局截图，请更换其他组合键。"
            rejectedRecordingShortcut = chord
            return
        }
        do {
            try recordingHotKeyRegistration.replace(with: chord)
            recordingHotKey = chord
            recordingHotKeyIsActive = chord != nil
            recordingHotKeyError = ""
            rejectedRecordingShortcut = nil
            if let chord { prefs.set(try JSONEncoder().encode(chord), forKey: "recording.shortcut") }
            else { prefs.removeObject(forKey: "recording.shortcut") }
        } catch {
            recordingHotKeyError = error.localizedDescription
            rejectedRecordingShortcut = chord
        }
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
        ocrController.cancel()
        work?.cancel()
        areaEditor?.cancel()
        scrolling?.cancel()
        if process?.isRunning == true { process?.terminate() }
    }

    func refreshScreenPermission(allowed: Bool) {
        if allowed && requestedScreenAccess { requestedScreenAccess = false }
        if needsPermission && allowed {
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
        let allowed = CGRequestScreenCaptureAccess()
        requestedScreenAccess = !allowed
        needsPermission = !allowed
        status = allowed ? "屏幕录制已授权" : "请在系统设置中允许当前安装的 XTools 录制屏幕。"
    }

    func openScreenSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    func showRecentResult() {
        guard !busy, let recent else { return }
        presentation.showCard(for: recent)
    }

    func closePins(asking: Bool = false) { presentation.closePins(asking: asking) }

    func pinImage(_ result: CaptureResult, stillValid: () -> Bool = { true }) async throws {
        let preview = try await CaptureWorker.shared.run { try CaptureRaster.preview(result.image, maxSide: 1920) }
        try Task.checkCancellation()
        guard stillValid() else { throw CancellationError() }
        try presentation.pin(result, preview: preview)
    }

    private func beginScreenOperation() {
        busy = true
        onBeginScreenOperation?()
        ocrController.cancel()
        presentation.suspendForCapture()
    }

    func clearRecent() {
        guard !busy else { return }
        if let recent, ocrController.activeRequest?.source == .result(recent.id) { ocrController.cancel() }
        presentation.dismissCard()
        recent = nil
        lastRegion = nil
        status = "上次截图和选区已清除。钉图、暂存架与已保存文件不会删除。"
    }

    func showSavedCapture() {
        if let recent {
            do { try reveal(recent) }
            catch { status = error.localizedDescription }
        }
    }

    private func reveal(_ result: CaptureResult) throws {
        guard let file = result.availableFile else {
            throw NSError(domain: "XTools.Capture", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "本次截图的保存文件已移动或不可用，可重新保存。"])
        }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    private func copy(_ result: CaptureResult) throws {
        if let png = result.encodedPNG { try CaptureTransfer.writePNG(png, to: pasteboard()) }
        else { try CaptureOutput.copy(result.image, to: pasteboard()) }
        status = "已复制截图"
    }

    private func save(_ result: CaptureResult) async throws {
        let output = try await CaptureOutput.deliverAsync(result.image, format: result.format,
            folder: verifiedDirectory(), board: nil, cachedPNG: result.encodedPNG)
        guard let file = output.0 else { throw CocoaError(.fileWriteUnknown) }
        status = "已保存 " + file.lastPathComponent
        if recent?.revision == result.revision {
            let updated = result.saving(to: file)
            recent = updated
            presentation.updateCard(for: updated)
        }
    }

    private func editBackground(of result: CaptureResult) {
        presentation.showBackground(of: result) { [weak self] image, destination in
            guard let self else { return }
            let folder = try destination == .file ? self.verifiedDirectory() : self.directory
            let (file, _) = try await CaptureOutput.deliverAsync(image, format: result.format,
                folder: folder, board: destination == .clipboard ? self.pasteboard() : nil)
            self.status = file.map { "已保存 " + $0.lastPathComponent } ?? "已复制排版截图"
        }
    }

    private func editPin(_ result: CaptureResult, on target: NSScreen?) {
        guard !busy, let screen = target ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let document: CaptureEditDocument
        do {
            if let saved = result.editDocument { document = saved }
            else {
                let scale = NSScreen.screens.first { CaptureDisplay.id(of: $0) == result.displayID }?.backingScaleFactor
                    ?? screen.backingScaleFactor
                let size = CGSize(width: CGFloat(result.image.width) / scale, height: CGFloat(result.image.height) / scale)
                document = try CaptureEditDocument(image: result.image, size: size)
            }
        } catch { status = error.localizedDescription; return }

        let scale = min(2, min(920, visible.width - 64) / document.size.width,
                        min(620, visible.height - 132) / document.size.height)
        guard scale > 0 else { status = "此显示器的可用空间不足。"; return }
        let displaySize = CGSize(width: document.size.width * scale, height: document.size.height * scale)
        let width = max(displaySize.width + 48, min(524, visible.width - 16))
        let height = displaySize.height + 106
        let frame = CGRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
        let selection = CGRect(x: visible.midX - displaySize.width / 2, y: frame.minY + 59,
                               width: displaySize.width, height: displaySize.height)
        let previous = NSWorkspace.shared.frontmostApplication
        var updated: CaptureResult?
        let editor = AreaCaptureEditor(surfaces: { [(screen, frame)] }, initialSelection: selection,
                                       initialDocument: document, fileFormat: result.format) { [weak self] image, draft, _ in
            guard let self, self.work?.isCancelled == false else { throw CancellationError() }
            let png = try await CaptureWorker.shared.run { try CaptureRaster.encode(image, format: "png") }
            try Task.checkCancellation()
            let next = CaptureResult(id: result.id, encodedPNG: png, image: image, mode: result.mode, format: result.format,
                                     file: nil, displayID: result.displayID, editDocument: draft, isEdited: true)
            try await self.presentation.updatePin(next)
            if self.ocrController.activeRequest?.source == .result(next.id) { self.ocrController.cancel() }
            self.onRevision?(next)
            if self.recent?.id == result.id { self.recent = next }
            updated = next
        }
        busy = true
        status = "正在编辑钉图…"
        ocrController.cancel()
        presentation.suspendForCapture()
        areaEditor = editor
        work = Task { [self] in
            defer {
                areaEditor = nil
                work = nil
                if let previous, previous.processIdentifier != ProcessInfo.processInfo.processIdentifier, NSApp.isActive {
                    previous.activate()
                }
                busy = false
                presentation.resumeAfterCapture(showing: nil, replaced: false, updatedPin: updated)
            }
            do {
                try await editor.run()
                status = "已更新钉图"
            } catch is CancellationError { status = "已取消钉图编辑" }
            catch { status = error.localizedDescription }
        }
    }

    func capture() { capture(using: mode) }

    /// Quick action for the workbench. Keep the user's preferred capture mode intact.
    func captureArea() { capture(using: .area) }
    func captureScrollingArea() { capture(using: .scroll) }

    func startShortRecording() {
        switch shortRecording.state {
        case .idle: break
        case .selecting:
            work?.cancel()
            shortRecording.cancelSelection()
            return
        case .preparing:
            work?.cancel()
            shortRecording.stop()
            shortRecording.cancelSelection()
            return
        case .recording:
            shortRecording.stop()
            return
        case .finalizing: return
        case .review:
            shortRecordingPanel?.show()
            status = "已打开剪辑面板。"
            return
        }
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            status = "需要屏幕录制权限才能录制视频。"
            needsPermission = true
            onNeedsAttention?(.recording)
            return
        }
        needsPermission = false
        beginScreenOperation()
        shortRecording.beginSelecting()
        status = "请框选单屏录制区域…"
        work = Task { [self] in
            defer {
                busy = false
                work = nil
                presentation.resumeAfterCapture(showing: nil, replaced: false)
            }
            do {
                defer { shortRecording.cancelSelection() }
                let region = try await CaptureRegionSelection.pick(purpose: .recording)
                try Task.checkCancellation()
                if shortRecordingPanel == nil { shortRecordingPanel = ShortRecordingPanel(controller: shortRecording) }
                shortRecordingPanel?.show()
                await shortRecording.startLiveRecording(region: region)
            } catch is CancellationError {
                status = "已取消录制视频"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func captureTextArea() {
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            status = "需要屏幕录制权限才能框选取字。"
            needsPermission = true
            onNeedsAttention?(.recognition)
            return
        }
        let previousApp = NSWorkspace.shared.frontmostApplication
        ensureOCRPreviewWired(previousApp: previousApp)
        needsPermission = false
        beginScreenOperation()
        status = "请框选要识别文字的区域…"
        work = Task { [self] in
            defer {
                busy = false
                work = nil
                presentation.resumeAfterCapture(showing: nil, replaced: false)
            }
            do {
                let region = try await CaptureRegionSelection.pick(purpose: .text)
                let image = try await snapshot(region.rect)
                try Task.checkCancellation()
                guard NSApp.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == previousApp?.processIdentifier else {
                    throw CancellationError()
                }
                status = "正在本机识别文字…"
                _ = ocrController.submit(image: image, source: .region)
                let screen = CaptureDisplay.containingMost(of: region.rect, in: region.displays)
                let capture = CaptureResult(image: image, mode: .area, format: "png", file: nil, displayID: screen)
                ocrPreview?.attach(capture, near: NSScreen.screens.first { CaptureDisplay.id(of: $0) == screen })
            } catch is CancellationError {
                status = "已取消框选取字"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func recognizeResult(_ result: CaptureResult) {
        let previousApp = NSWorkspace.shared.frontmostApplication
        ensureOCRPreviewWired(previousApp: previousApp)
        status = "正在识别截图文字…"
        _ = ocrController.submit(image: result.image, source: .result(result.id))
        ocrPreview?.attach(result, near: NSScreen.screens.first { CaptureDisplay.id(of: $0) == result.displayID })
    }

    private func ensureOCRPreviewWired(previousApp: NSRunningApplication?) {
        if ocrPreview == nil {
            ocrPreview = CaptureOCRPreview(
                pasteboardProvider: pasteboard,
                currentGenerationProvider: { [weak self] in self?.ocrController.currentGeneration ?? 0 }
            )
        }
        ocrPreview?.onUserCancel = { [weak self] in
            self?.ocrController.cancel()
            self?.status = "已关闭取字"
        }
        ocrPreview?.onStage = onStageCaptureToShelf
        ocrPreview?.onFinished = { [weak self] in
            self?.ocrController.cancel()
            self?.status = "取字操作已完成"
        }
        ocrPreview?.onRetry = { [weak self] in self?.captureTextArea() }
        ocrController.onBeginRecognizing = { [weak self] req in
            self?.status = "正在本机识别文字…"
            self?.ocrPreview?.presentLoading(request: req, previousApp: previousApp)
        }
        ocrController.onPublishPreview = { [weak self] req, lines in
            self?.status = "已识别 \(lines.count) 行文字"
            self?.ocrPreview?.present(request: req, lines: lines, previousApp: previousApp)
        }
        ocrController.onPublishFailure = { [weak self] req, message in
            self?.status = message
            self?.ocrPreview?.presentFailure(request: req, message: message, previousApp: previousApp)
        }
        ocrController.onDismissPreview = { [weak self] in
            self?.ocrPreview?.dismiss(restoreFocus: false)
        }
    }

    func repeatArea() {
        capture(using: .area, repeating: lastRegion)
    }

    private func capture(using captureMode: CaptureMode, repeating region: CaptureRegion? = nil) {
        guard !busy else { return }
        guard CGPreflightScreenCaptureAccess() else {
            status = "需要屏幕录制权限才能截图。"
            needsPermission = true
            onNeedsAttention?(.capture)
            return
        }
        let options = CaptureOptions(mode: captureMode, format: format, delay: delay, sound: sound, shadow: shadow, cursor: cursor)
        let toBoard = clipboard
        let folder = directory
        let previousApp = NSWorkspace.shared.frontmostApplication
        needsPermission = false
        beginScreenOperation()
        // The host has already hidden its workbench. Restore only the remaining
        // windows this capture temporarily orders out (e.g. gesture practice).
        let hidden = NSApp.windows.filter { $0.isVisible && $0.canBecomeMain && $0.styleMask.contains(.titled) }
        status = options.delay == 0 ? "准备截屏…" : "\(options.delay) 秒后截屏…"
        hidden.forEach { $0.orderOut(nil) }
        work = Task { [self] in
            var returnToPreviousApp = true
            var delivered: CaptureResult?
            var destinationUsed: CaptureDestination?
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-" + UUID().uuidString, isDirectory: true)
            let workspace = NSWorkspace.shared.notificationCenter
            let sleepObserver = workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.cancel() }
            }
            defer {
                workspace.removeObserver(sleepObserver)
                try? FileManager.default.removeItem(at: temporary)
                busy = false
                process = nil
                areaEditor = nil
                scrolling = nil
                work = nil
                for window in hidden.reversed() { window.orderFront(nil) }
                if returnToPreviousApp, previousApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier, NSApp.isActive {
                    previousApp?.activate()
                }
                let direct = destinationUsed == .pin || destinationUsed == .shelf
                presentation.resumeAfterCapture(showing: showsResultCard && !direct ? delivered : nil, replaced: delivered != nil)
            }
            do {
                if options.waitNanoseconds > 0 { try await Task.sleep(nanoseconds: options.waitNanoseconds) }
                try Task.checkCancellation()
                if options.mode.usesSelection {
                    let displays = CaptureDisplay.current
                    let initial = region?.rect(for: displays)
                    let guidance = region != nil && initial == nil ? "显示器布局已变化，请重新框选。" : nil
                    var seed: (CGImage, CaptureRegion)?
                    let deliver: (CGImage, CaptureRegion, CaptureDestination, String, CaptureEditDocument?) async throws -> Void = {
                        [weak self] image, region, destination, format, document in
                        guard let self, self.work?.isCancelled == false else { throw CancellationError() }
                        let screen = CaptureDisplay.containingMost(of: region.rect, in: region.displays)
                        var result = CaptureResult(image: image, mode: captureMode, format: format, file: nil,
                                                   displayID: screen, editDocument: document)
                        result.isStagedOnly = true
                        switch destination {
                        case .pin:
                            try await self.pinImage(result)
                            delivered = result
                        case .shelf:
                            guard let stage = self.onStageCaptureToShelf else { throw CocoaError(.featureUnsupported) }
                            let prepared = try await result.preparingTransfer(forStaging: true)
                            try await stage(prepared, nil)
                            delivered = prepared.afterStaging()
                        case .clipboard, .file:
                            let board = destination == .clipboard ? self.pasteboard() : nil
                            let (file, png) = try await CaptureOutput.deliverAsync(image, format: format, folder: folder, board: board)
                            delivered = CaptureResult(encodedPNG: png, image: image, mode: captureMode, format: format, file: file,
                                                      displayID: screen, editDocument: document)
                        }
                        destinationUsed = destination
                        self.lastRegion = region
                        if options.sound {
                            let url = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif")
                            NSSound(contentsOf: url, byReference: true)?.play()
                        }
                    }
                    let editor = AreaCaptureEditor(initialSelection: initial, initialMessage: guidance,
                                                   choosesScrollRegion: captureMode == .scroll,
                                                   fileFormat: options.format,
                                                   snapshot: snapshot) { [weak self] image, document, destination in
                        guard let editor = self?.areaEditor else { throw CancellationError() }
                        let selection = CaptureRegion(rect: editor.selection, displays: displays)
                        if captureMode == .scroll {
                            guard displays.contains(where: { $0.frame.contains(selection.rect) }) else { throw ScrollAreaError.acrossDisplays }
                            guard image.width >= 32, image.height >= 32 else { throw ScrollAreaError.small }
                            guard image.width <= VerticalCapture.maxPixels / image.height else { throw AreaCaptureError.largeImage }
                            seed = (image, selection)
                        } else { try await deliver(image, selection, destination, editor.fileFormat, document) }
                    }
                    areaEditor = editor
                    try await editor.run()
                    areaEditor = nil
                    if let (first, region) = seed {
                        if previousApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier, NSApp.isActive {
                            previousApp?.activate()
                        }
                        let session = try ScrollingCaptureSession(first: first, region: region, snapshot: snapshot) { image, destination in
                            try await deliver(image, region, destination, options.format, nil)
                        }
                        seed = nil
                        scrolling = session
                        try await session.run()
                    }
                    if let delivered {
                        accept(delivered)
                        if destinationUsed == .pin { status = "已钉图" }
                        if destinationUsed == .shelf { status = "已放入暂存架" }
                    }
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
                        onNeedsAttention?(.capture)
                    }
                    return
                }
                guard exitCode == 0 else { status = "系统未能完成截图"; return }
                let image = try await CaptureWorker.shared.run { try CaptureOutput.readImage(file) }
                try Task.checkCancellation()
                let saved: URL?
                var encoded: Data?
                if toBoard {
                    (saved, encoded) = try await CaptureOutput.deliverAsync(image, format: options.format, folder: folder, board: pasteboard())
                } else {
                    saved = try await CaptureWorker.shared.run { try CaptureOutput.saveCapturedFile(file, folder: folder) }
                }
                let mouse = NSEvent.mouseLocation
                let screen = captureMode == .display ? CGMainDisplayID()
                    : NSScreen.screens.first { $0.frame.contains(mouse) }.flatMap(CaptureDisplay.id(of:))
                let result = CaptureResult(encodedPNG: encoded, image: image, mode: captureMode, format: options.format, file: saved, displayID: screen)
                delivered = result
                accept(result)
            } catch is CancellationError { status = "已取消截图" }
            catch {
                needsPermission = !CGPreflightScreenCaptureAccess()
                status = needsPermission ? "请在系统设置中允许当前安装的 XTools 录制屏幕。" : error.localizedDescription
                if hidden.isEmpty {
                    returnToPreviousApp = false
                    onNeedsAttention?(.capture)
                }
            }
        }
    }

    private func accept(_ result: CaptureResult) {
        recent = (try? result.compactForRecall()) ?? result
        status = result.file.map { "已保存 " + $0.lastPathComponent } ?? "截图已复制"
    }
}

struct ScreenshotSettingsView: View {
    @ObservedObject var tool: ScreenshotTool
    var inspect: ((ShortcutChord?) -> Void)? = nil
    var openShelf: (() -> Void)? = nil
    /// Extra hotkey rows owned by the host (for example "重复上次截图"), rendered inside the shortcut card.
    var extraShortcuts: AnyView? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsHero(symbol: "camera.viewfinder", tint: FeatureTint.capture, title: "屏幕截图",
                         caption: "框选后直接标注，复制、保存、钉在屏幕上或放入暂存架。",
                         shortcut: tool.hotKey?.displayName) {
                Button(action: tool.capture) {
                    Label("开始截图", systemImage: "camera.viewfinder").padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent).tint(FeatureTint.capture).controlSize(.large)
                .disabled(tool.busy)
                Button(action: tool.captureScrollingArea) {
                    Label("滚动长截图", systemImage: "rectangle.expand.vertical")
                }
                .controlSize(.large).disabled(tool.busy)
                if tool.busy { Button("取消", action: tool.cancel).controlSize(.large) }
            } footer: {
                quickLinks
            }

            if tool.needsPermission {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsNotice(text: "截图需要「屏幕录制」权限。", tone: .orange, symbol: "lock.shield")
                    HStack(spacing: 8) {
                        Button("申请屏幕录制权限", action: tool.requestScreenPermission)
                        Button("打开系统设置", action: tool.openScreenSettings)
                    }.controlSize(.small)
                }
            } else if !tool.status.isEmpty {
                SettingsNotice(text: tool.status)
            }

            SettingsCard(title: "快捷键", caption: "在任意应用中直接触发，无需切回 XTools。") {
                SettingsRow(title: "开始截图", symbol: "camera.viewfinder") {
                    HStack(spacing: 6) {
                        ShortcutRecorder(chord: Binding(get: { tool.hotKey }, set: { tool.setHotKey($0) }))
                            .frame(width: 170)
                        if let chord = tool.hotKey, !tool.hotKeyIsActive {
                            Button("重试") { tool.setHotKey(chord) }.controlSize(.small)
                        }
                        if tool.hotKey != nil {
                            Button("清除") { tool.setHotKey(nil) }.controlSize(.small)
                        }
                    }
                }.shortcutDestination("capture.shortcut")
                if !tool.hotKeyError.isEmpty {
                    HStack(spacing: 8) {
                        Text(tool.hotKeyError).font(.caption).foregroundStyle(.orange)
                        if let rejected = tool.rejectedShortcut, let inspect {
                            Button("查看占用 " + rejected.displayName) { inspect(rejected) }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 6)
                }
                if let extraShortcuts {
                    SettingsDivider()
                    extraShortcuts
                }
            }

            SettingsCard(title: "截取方式") {
                SettingsRow(title: "默认范围") {
                    Picker("默认范围", selection: $tool.mode) {
                        ForEach(CaptureMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                SettingsDivider()
                if tool.mode.usesSelection {
                    SettingsRow(title: "完成后",
                                caption: tool.mode == .scroll ? "手动滚动并自动拼接，再复制或保存。" : "进入标注，再选择复制、保存或钉图。") {
                        EmptyView()
                    }
                } else {
                    SettingsRow(title: "完成后") {
                        Picker("完成后", selection: $tool.clipboard) {
                            Text("保存文件").tag(false)
                            Text("复制到剪贴板").tag(true)
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                }
                SettingsDivider()
                SettingsRow(title: "保存位置", caption: tool.directory.path) {
                    HStack(spacing: 6) {
                        Button("打开") { tool.openDirectory() }
                        Button("更改…", action: tool.chooseFolder)
                    }.controlSize(.small)
                }
                if tool.mode.usesSelection || !tool.clipboard {
                    SettingsDivider()
                    SettingsRow(title: "文件格式") {
                        Picker("文件格式", selection: $tool.format) {
                            ForEach(["png", "jpg", "tiff"], id: \.self) { Text($0.uppercased()).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                }
                SettingsDivider()
                SettingsRow(title: "延时") {
                    Picker("延时", selection: $tool.delay) {
                        ForEach([0, 3, 5, 10], id: \.self) { Text($0 == 0 ? "立即" : "\($0) 秒").tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
            }

            if tool.recent != nil || tool.lastRegion != nil {
                SettingsCard(title: "当前会话") {
                    SettingsRow(title: "上次截图与选区", caption: "清除后不影响钉图、暂存架或已保存文件。", symbol: "photo") {
                        Button("清除", action: tool.clearRecent).disabled(tool.busy)
                    }
                }
            }
            SettingsCard(title: "反馈") {
                SettingsRow(title: "截图后显示结果卡", caption: "可拖动缩略图到其他应用，或继续钉图、放入暂存架。") {
                    Toggle("", isOn: $tool.showsResultCard).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                SettingsDivider()
                SettingsRow(title: "播放快门声") {
                    Toggle("", isOn: $tool.sound).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                if tool.mode == .window {
                    SettingsDivider()
                    SettingsRow(title: "保留窗口阴影") {
                        Toggle("", isOn: $tool.shadow).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
                if tool.mode == .display {
                    SettingsDivider()
                    SettingsRow(title: "包含鼠标指针") {
                        Toggle("", isOn: $tool.cursor).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                }
            }
        }
    }

    @ViewBuilder private var quickLinks: some View {
        let hasHistory = tool.lastRegion != nil || tool.recent != nil || tool.pinnedCount > 0
        if hasHistory || openShelf != nil {
            HStack(spacing: 14) {
                if tool.lastRegion != nil {
                    Button(action: tool.repeatArea) { Label("重复上次选区", systemImage: "arrow.counterclockwise") }
                        .disabled(tool.busy)
                }
                if tool.recent != nil {
                    Button(action: tool.showRecentResult) { Label("上次截图", systemImage: "photo") }
                        .disabled(tool.busy)
                }
                if tool.recent?.availableFile != nil {
                    Button(action: tool.showSavedCapture) { Label("在 Finder 中显示", systemImage: "folder") }
                        .disabled(tool.busy)
                }
                if tool.pinnedCount > 0 {
                    Button(action: { tool.closePins(asking: true) }) { Label("关闭 \(tool.pinnedCount) 张钉图", systemImage: "pin.slash") }
                }
                if let openShelf {
                    Button(action: openShelf) { Label("暂存架", systemImage: "tray.full") }
                }
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
    }
}
