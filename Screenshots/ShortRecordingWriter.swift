import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation

enum ShortRecordingWriterError: LocalizedError, Equatable {
    case noFramesWritten
    case fileSizeLimitExceeded(maxBytes: Int)
    case writerFailed(String)
    case unplayableOutput
    case cancelled

    var errorDescription: String? {
        switch self {
        case .noFramesWritten:
            return "未捕获到有效视频帧，已取消录制。"
        case .fileSizeLimitExceeded(let limit):
            return "录制文件超过大小上限（\(limit / (1024 * 1024)) MiB）。"
        case .writerFailed(let detail):
            return "视频写入失败：\(detail)"
        case .unplayableOutput:
            return "生成的视频文件不可播放。"
        case .cancelled:
            return "录制已取消。"
        }
    }
}

@objc private protocol CompatibleAssetWriterInput {
    @objc(setExpectsMediaDataInRealTime:) optional func xtools_setExpectsMediaDataInRealTime(_ value: Bool)
    @objc(isReadyForMoreMediaData) optional var xtools_isReadyForMoreMediaData: Bool { get }
    @objc(appendSampleBuffer:) optional func xtools_appendSampleBuffer(_ sampleBuffer: CMSampleBuffer) -> Bool
}

@objc private protocol CompatibleAssetWriter {
    @objc(addInput:) optional func xtools_addInput(_ input: AVAssetWriterInput)
    @objc(startWriting) optional func xtools_startWriting() -> Bool
}

final class ShortRecordingWriter: @unchecked Sendable {
    static let maxBitrate = 8_000_000
    static let maxFileBytes = 128 * 1024 * 1024

    let sessionDirectory: URL
    let outputURL: URL
    let width: Int
    let height: Int
    let maxBytesLimit: Int

    private let sampleQueue = DispatchQueue(label: "xtools.shortrecording.writer")
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var finished = false
    private var cancelled = false
    private var firstPTS: CMTime?
    private var lastPTS: CMTime?
    private var appendedFrameCount = 0
    private var droppedFrameCount = 0
    private var fatalError: ShortRecordingWriterError?
    var onFirstFrame: (() -> Void)?

    init(
        width: Int,
        height: Int,
        sessionDirectory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtools-rec-\(UUID().uuidString)", isDirectory: true),
        maxBytesLimit: Int = ShortRecordingWriter.maxFileBytes
    ) throws {
        self.width = width
        self.height = height
        self.sessionDirectory = sessionDirectory
        self.maxBytesLimit = maxBytesLimit
        self.outputURL = sessionDirectory.appendingPathComponent("recording.mp4", isDirectory: false)

        try FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessionDirectory.path)

        let assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Self.maxBitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        (input as AnyObject).xtools_setExpectsMediaDataInRealTime?(true)
        guard assetWriter.canAdd(input) else {
            throw ShortRecordingWriterError.writerFailed("无法添加 H.264 视频轨道。")
        }
        (assetWriter as AnyObject).xtools_addInput?(input)
        self.writer = assetWriter
        self.videoInput = input
    }

    var stats: (appended: Int, dropped: Int) {
        sampleQueue.sync { (appendedFrameCount, droppedFrameCount) }
    }

    @discardableResult
    func append(_ sampleBuffer: CMSampleBuffer) -> Bool {
        sampleQueue.sync {
            guard !finished, !cancelled, fatalError == nil,
                  let writer, let videoInput,
                  CMSampleBufferIsValid(sampleBuffer),
                  CMSampleBufferDataIsReady(sampleBuffer),
                  CMSampleBufferGetImageBuffer(sampleBuffer) != nil else {
                return false
            }

            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            guard pts.isValid, !pts.isIndefinite else { return false }

            if let lastPTS, CMTimeCompare(pts, lastPTS) <= 0 {
                // Reject non-monotonic PTS
                return false
            }

            if !sessionStarted {
                guard ((writer as AnyObject).xtools_startWriting?() ?? false) else {
                    fatalError = .writerFailed(writer.error?.localizedDescription ?? "无法启动写入器")
                    return false
                }
                writer.startSession(atSourceTime: pts)
                sessionStarted = true
                firstPTS = pts
            }

            let compatInput = videoInput as AnyObject
            guard (compatInput.xtools_isReadyForMoreMediaData ?? false) else {
                droppedFrameCount += 1
                return false
            }

            if !(compatInput.xtools_appendSampleBuffer?(sampleBuffer) ?? false) {
                fatalError = .writerFailed(writer.error?.localizedDescription ?? "写入帧失败")
                return false
            }

            lastPTS = pts
            appendedFrameCount += 1
            if appendedFrameCount == 1 { onFirstFrame?() }

            // Periodically check file size limit
            if appendedFrameCount % 15 == 0,
               let attrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path),
               let size = (attrs[.size] as? NSNumber)?.intValue,
               size > maxBytesLimit {
                fatalError = .fileSizeLimitExceeded(maxBytes: maxBytesLimit)
                return false
            }
            return true
        }
    }

    func finish() async throws -> URL {
        let state: (writer: AVAssetWriter?, input: AVAssetWriterInput?, error: ShortRecordingWriterError?, count: Int) = sampleQueue.sync {
            guard !finished else {
                return (nil, nil, cancelled ? .cancelled : fatalError, appendedFrameCount)
            }
            finished = true
            if cancelled {
                return (writer, videoInput, .cancelled, appendedFrameCount)
            }
            if let fatalError {
                return (writer, videoInput, fatalError, appendedFrameCount)
            }
            guard sessionStarted, appendedFrameCount > 0 else {
                return (writer, videoInput, .noFramesWritten, appendedFrameCount)
            }
            return (writer, videoInput, nil, appendedFrameCount)
        }

        if let err = state.error {
            state.writer?.cancelWriting()
            cleanupDirectory()
            throw err
        }

        guard let writer = state.writer, let input = state.input else {
            cleanupDirectory()
            throw ShortRecordingWriterError.noFramesWritten
        }

        input.markAsFinished()
        await withCheckedContinuation { continuation in
            writer.finishWriting {
                continuation.resume()
            }
        }

        guard writer.status == .completed else {
            let detail = writer.error?.localizedDescription ?? "写入收尾失败"
            cleanupDirectory()
            throw ShortRecordingWriterError.writerFailed(detail)
        }

        if let attrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path),
           let size = (attrs[.size] as? NSNumber)?.intValue,
           size > maxBytesLimit {
            cleanupDirectory()
            throw ShortRecordingWriterError.fileSizeLimitExceeded(maxBytes: maxBytesLimit)
        }

        let asset = AVURLAsset(url: outputURL)
        let playable = (try? await asset.load(.isPlayable)) ?? false
        guard playable else {
            cleanupDirectory()
            throw ShortRecordingWriterError.unplayableOutput
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: outputURL.path)
        return outputURL
    }

    func cancel() {
        let w: AVAssetWriter? = sampleQueue.sync {
            cancelled = true
            finished = true
            return writer
        }
        w?.cancelWriting()
        cleanupDirectory()
    }

    private func cleanupDirectory() {
        sampleQueue.sync {
            writer = nil
            videoInput = nil
        }
        try? FileManager.default.removeItem(at: sessionDirectory)
    }
}
