import AppKit
import AVFoundation
import Foundation
import ScreenCaptureKit

enum ShortRecordingState: Equatable, Sendable {
    case idle
    case selecting
    case preparing
    case recording
    case finalizing
    case review(assetID: UUID, url: URL, duration: TimeInterval)

    var actionTitle: String {
        switch self {
        case .idle: "开始录制"
        case .selecting: "取消框选"
        case .preparing: "取消准备"
        case .recording: "停止录制"
        case .finalizing: "正在生成视频…"
        case .review: "继续剪辑"
        }
    }

    var actionIcon: String {
        switch self {
        case .idle: "record.circle"
        case .selecting, .preparing: "xmark.circle"
        case .recording: "stop.circle.fill"
        case .finalizing: "hourglass"
        case .review: "scissors"
        }
    }

    var isReviewing: Bool {
        if case .review = self { return true }
        return false
    }

    var isBusyOrReview: Bool {
        self != .idle
    }
}

enum ShortRecordingStopReason: Equatable, Sendable {
    case userRequested
    case maxDurationReached
    case interrupted(String)
}

@MainActor
final class ShortRecordingController: ObservableObject {
    nonisolated static let maxDurationSeconds: TimeInterval = 60.0
    nonisolated static let firstFrameTimeoutSeconds: TimeInterval = 2.0

    @Published private(set) var state: ShortRecordingState = .idle
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var statusMessage: String?
    @Published private(set) var activeRegionRect: CGRect?

    struct ReviewDraft: Equatable {
        let assetID: UUID
        let start: Double
        let end: Double
        let position: Double
        let savedURL: URL?
    }
    private(set) var draft: ReviewDraft?
    private(set) var exporting = false

    func saveDraft(_ draft: ReviewDraft) {
        guard case .review(let id, _, _) = state, id == draft.assetID else { return }
        self.draft = draft
    }

    func beginExport(assetID: UUID) -> Bool {
        guard !exporting, case .review(let id, _, _) = state, assetID == id else { return false }
        exporting = true
        return true
    }

    func endExport() { exporting = false }

    private var sessionToken: UUID?
    private var recordingStartClock: TimeInterval?
    private let clock: () -> TimeInterval
    private let durationLoader: (URL) async -> TimeInterval?
    private var tickTimer: Timer?
    private var firstFrameTimeout: Task<Void, Never>?
    private var writer: ShortRecordingWriter?
    private var stream: SCStream?
    private var streamOutput: StreamOutputBridge?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var stopCallback: (() -> Void)?
    private var finalizeHandler: (() async throws -> URL)?

    var onStateChanged: ((ShortRecordingState) -> Void)?

    init(
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        durationLoader: @escaping (URL) async -> TimeInterval? = { url in
            let asset = AVURLAsset(url: url)
            return (try? await asset.load(.duration)).map(CMTimeGetSeconds)
        }
    ) {
        self.clock = clock
        self.durationLoader = durationLoader
    }

    func beginSelecting() {
        guard state == .idle else { return }
        statusMessage = nil
        transition(to: .selecting)
    }

    func cancelSelection() {
        guard state == .selecting || (state == .preparing && sessionToken == nil) else { return }
        transition(to: .idle)
    }

    /// Lightweight deterministic session driver for unit tests & real capture lifecycle
    func beginSession(
        stopStream: @escaping () -> Void,
        finalize: @escaping () async throws -> URL
    ) -> UUID? {
        guard state == .idle || (state == .preparing && sessionToken == nil) else { return nil }
        let token = UUID()
        sessionToken = token
        stopCallback = stopStream
        finalizeHandler = finalize
        elapsedSeconds = 0
        recordingStartClock = nil
        statusMessage = nil
        transition(to: .preparing)
        installInterruptObservers(token: token)
        return token
    }

    func markFirstFrameArrived(token: UUID) {
        guard sessionToken == token, state == .preparing else { return }
        recordingStartClock = clock()
        transition(to: .recording)
    }

    func advanceClock(token: UUID) {
        guard sessionToken == token, state == .recording, let start = recordingStartClock else { return }
        elapsedSeconds = max(0, clock() - start)
        if elapsedSeconds >= Self.maxDurationSeconds {
            stop(reason: .maxDurationReached)
        }
    }

    func stop(reason: ShortRecordingStopReason = .userRequested) {
        guard let token = sessionToken else { return }
        switch state {
        case .selecting, .preparing:
            abortAndCleanup(token: token, message: reasonMessage(reason))
        case .recording:
            if case .interrupted(let msg) = reason {
                abortAndCleanup(token: token, message: msg)
                return
            }
            transition(to: .finalizing)
            removeObservers()
            tickTimer?.invalidate()
            tickTimer = nil
            stopCallback?()
            stopCallback = nil

            let handler = finalizeHandler
            finalizeHandler = nil
            Task { @MainActor [weak self] in
                guard let self, self.sessionToken == token else { return }
                do {
                    guard let handler else { throw ShortRecordingWriterError.noFramesWritten }
                    let url = try await handler()
                    guard self.sessionToken == token else {
                        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                        return
                    }
                    let dur = await self.durationLoader(url) ?? self.elapsedSeconds
                    guard self.sessionToken == token, self.state == .finalizing else { return }
                    self.transition(to: .review(assetID: UUID(), url: url, duration: dur))
                    self.statusMessage = reason == .maxDurationReached ? "已达 60 秒上限，自动停止录制。" : "录制完成，可裁剪或保存。"
                } catch {
                    self.abortAndCleanup(token: token, message: error.localizedDescription)
                }
            }
        case .finalizing, .review, .idle:
            break
        }
    }

    func dismissReview(deleteSource: Bool = true) {
        guard state.isReviewing, !exporting else { return }
        draft = nil
        if case .review(_, let url, _) = state, deleteSource {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        sessionToken = nil
        writer = nil
        recordingStartClock = nil
        elapsedSeconds = 0
        removeObservers()
        transition(to: .idle)
    }

    func startLiveRecording(region: CaptureRegion) async {
        guard state == .idle || state == .selecting else {
            statusMessage = "当前正在录制，请先停止现有录制。"
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            cancelSelection()
            statusMessage = "需要屏幕录制权限才能短录屏。"
            return
        }
        var starting: UUID?
        do {
            transition(to: .preparing)
            let spec = try ShortRecordingRegion.resolve(region.rect, displays: region.displays)
            try ShortRecordingRegion.verifyTopology(spec: spec, currentDisplays: CaptureDisplay.current)
            activeRegionRect = region.rect.standardized
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            guard state == .preparing else { throw CancellationError() }
            try ShortRecordingRegion.verifyTopology(spec: spec, currentDisplays: CaptureDisplay.current)
            guard let scDisplay = content.displays.first(where: { $0.displayID == spec.display.id }) else {
                throw ShortRecordingRegionError.displayTopologyChanged
            }
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let excluded = content.applications.filter { $0.processID == ownPID }
            let filter = SCContentFilter(display: scDisplay, excludingApplications: excluded, exceptingWindows: [])
            let config = spec.makeStreamConfiguration()

            let recWriter = try ShortRecordingWriter(width: spec.outputWidth, height: spec.outputHeight)
            self.writer = recWriter
            try? TemporaryMedia.track(recWriter.sessionDirectory)

            guard let token = beginSession(
                stopStream: { [weak self] in
                    guard self?.state != .finalizing else { return }
                    let activeStream = self?.stream
                    self?.stream = nil
                    self?.streamOutput = nil
                    if let activeStream {
                        Task { try? await activeStream.stopCapture() }
                    }
                },
                finalize: { [weak self] in
                    if let activeStream = self?.stream {
                        self?.stream = nil
                        self?.streamOutput = nil
                        try? await activeStream.stopCapture()
                    }
                    return try await recWriter.finish()
                }
            ) else { return }

            starting = token
            recWriter.onFirstFrame = { [weak self] in
                Task { @MainActor in
                    self?.markFirstFrameArrived(token: token)
                }
            }

            let bridge = StreamOutputBridge(
                onSample: { [weak recWriter] buf in
                    _ = recWriter?.append(buf)
                },
                onError: { [weak self] err in
                    Task { @MainActor in
                        guard self?.sessionToken == token else { return }
                        self?.stop(reason: .interrupted(err.localizedDescription))
                    }
                }
            )
            self.streamOutput = bridge
            let scStream = SCStream(filter: filter, configuration: config, delegate: bridge)
            try scStream.addStreamOutput(bridge, type: .screen, sampleHandlerQueue: DispatchQueue(label: "xtools.shortrec.samples"))
            self.stream = scStream
            firstFrameTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(Self.firstFrameTimeoutSeconds)) } catch { return }
                guard let self, self.sessionToken == token, self.state == .preparing else { return }
                self.abortAndCleanup(token: token, message: "未收到有效录屏画面，请重新框选。")
            }
            try await scStream.startCapture()
            guard sessionToken == token, state == .preparing || state == .recording else {
                try? await scStream.stopCapture()
                return
            }

            tickTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.advanceClock(token: token) }
            }
        } catch {
            guard starting == sessionToken else { return }
            statusMessage = error.localizedDescription
            if let starting {
                abortAndCleanup(token: starting, message: error.localizedDescription)
            } else { cancelSelection() }
        }
    }

    private func abortAndCleanup(token: UUID, message: String?) {
        guard sessionToken == token else { return }
        sessionToken = nil
        removeObservers()
        tickTimer?.invalidate()
        tickTimer = nil
        stopCallback?()
        stopCallback = nil
        finalizeHandler = nil
        writer?.cancel()
        writer = nil
        stream = nil
        streamOutput = nil
        recordingStartClock = nil
        elapsedSeconds = 0
        statusMessage = message
        transition(to: .idle)
    }

    private func installInterruptObservers(token: UUID) {
        removeObservers()
        let ws = NSWorkspace.shared.notificationCenter
        let o1 = ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard self?.sessionToken == token else { return }
                self?.stop(reason: .interrupted("系统进入睡眠，录制已中断并清理。"))
            }
        }
        let o2 = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard self?.sessionToken == token else { return }
                self?.stop(reason: .interrupted("显示器拓扑变化，录制已中断并清理。"))
            }
        }
        observers = [(ws, o1), (NotificationCenter.default, o2)]
    }

    private func removeObservers() {
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    private func transition(to next: ShortRecordingState) {
        if next != .preparing {
            firstFrameTimeout?.cancel()
            firstFrameTimeout = nil
        }
        if case .review = next { writer = nil }
        state = next
        switch next {
        case .preparing, .recording:
            break
        case .idle, .selecting, .finalizing, .review:
            activeRegionRect = nil
        }
        onStateChanged?(next)
    }

    private func reasonMessage(_ reason: ShortRecordingStopReason) -> String? {
        switch reason {
        case .userRequested: return "录制已取消。"
        case .maxDurationReached: return "已达 60 秒上限。"
        case .interrupted(let msg): return msg
        }
    }
}

private final class StreamOutputBridge: NSObject, SCStreamOutput, SCStreamDelegate {
    private let onSample: (CMSampleBuffer) -> Void
    private let onError: (Error) -> Void

    init(onSample: @escaping (CMSampleBuffer) -> Void, onError: @escaping (Error) -> Void) {
        self.onSample = onSample
        self.onError = onError
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        guard CMSampleBufferIsValid(sampleBuffer), CMSampleBufferDataIsReady(sampleBuffer) else { return }
        // Filter out ScreenCaptureKit idle/blank/suspended frames that carry no image buffer.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let rawStatus = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: rawStatus),
           status != .complete {
            return
        }
        guard CMSampleBufferGetImageBuffer(sampleBuffer) != nil else { return }
        onSample(sampleBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError(error)
    }
}
