import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// ScreenCaptureKit single-frame snapshot bridge.
/// - On macOS 14+ (compiled with macOS 14+ SDK): uses `SCScreenshotManager.captureImage`.
/// - On macOS 13 (or compiled with macOS 13 SDK): captures a single valid frame via `SCStream`
///   so `SCContentFilter` window exclusions continue to work without deprecated CG APIs.
enum XToolsScreenCaptureCompat {
    enum FallbackError: Error {
        case frameUnavailable
    }

    static func captureImage(
        contentFilter: SCContentFilter,
        configuration: SCStreamConfiguration
    ) async throws -> CGImage {
        #if XTOOLS_SDK_MACOS_14 || (!XTOOLS_SDK_EXPLICIT && compiler(>=5.9))
        if #available(macOS 14.0, *) {
            return try await SCScreenshotManager.captureImage(
                contentFilter: contentFilter,
                configuration: configuration
            )
        }
        #endif
        return try await captureSingleFrameViaStream(
            contentFilter: contentFilter,
            configuration: configuration
        )
    }

    private static func captureSingleFrameViaStream(
        contentFilter: SCContentFilter,
        configuration: SCStreamConfiguration
    ) async throws -> CGImage {
        let streamConfig = configuration
        streamConfig.queueDepth = 3
        streamConfig.pixelFormat = kCVPixelFormatType_32BGRA

        let receiver = SingleFrameReceiver()
        let queue = DispatchQueue(label: "local.xtools.compat.single-frame", qos: .userInteractive)
        let stream = SCStream(filter: contentFilter, configuration: streamConfig, delegate: receiver)
        try stream.addStreamOutput(receiver, type: .screen, sampleHandlerQueue: queue)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receiver.install(continuation: continuation, stream: stream)
                Task {
                    do {
                        try await stream.startCapture()
                    } catch {
                        receiver.fail(with: error)
                    }
                }
                queue.asyncAfter(deadline: .now() + 3.0) {
                    receiver.fail(with: FallbackError.frameUnavailable)
                }
            }
        } onCancel: {
            receiver.fail(with: CancellationError())
        }
    }
}

private final class SingleFrameReceiver: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<CGImage, Error>?
    private var stream: SCStream?
    private var finished = false
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    func install(continuation: CheckedContinuation<CGImage, Error>, stream: SCStream) {
        lock.lock()
        defer { lock.unlock() }
        if finished {
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        self.stream = stream
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer) else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let rawStatus = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: rawStatus),
           status != .complete {
            return
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvImageBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        succeed(with: cgImage)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        fail(with: error)
    }

    private func succeed(with image: CGImage) {
        let (cont, activeStream) = claimCompletion()
        cont?.resume(returning: image)
        if let activeStream {
            Task { try? await activeStream.stopCapture() }
        }
    }

    func fail(with error: Error) {
        let (cont, activeStream) = claimCompletion()
        cont?.resume(throwing: error)
        if let activeStream {
            Task { try? await activeStream.stopCapture() }
        }
    }

    private func claimCompletion() -> (CheckedContinuation<CGImage, Error>?, SCStream?) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return (nil, nil) }
        finished = true
        let cont = continuation
        let activeStream = stream
        continuation = nil
        stream = nil
        return (cont, activeStream)
    }
}
