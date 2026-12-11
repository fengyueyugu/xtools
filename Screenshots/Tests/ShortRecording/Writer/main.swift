import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func makeSampleBuffer(width: Int, height: Int, ptsSeconds: Double) -> CMSampleBuffer {
    var pixelBuffer: CVPixelBuffer?
    let attrs: [String: Any] = [
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
    ]
    CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBuffer)
    let pb = pixelBuffer!
    CVPixelBufferLockBaseAddress(pb, [])
    if let base = CVPixelBufferGetBaseAddress(pb) {
        memset(base, Int32(Int(ptsSeconds * 20) % 200), CVPixelBufferGetBytesPerRow(pb) * height)
    }
    CVPixelBufferUnlockBaseAddress(pb, [])

    var formatDesc: CMFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &formatDesc)

    var timing = CMSampleTimingInfo(
        duration: CMTime(value: 1, timescale: 10),
        presentationTimeStamp: CMTime(seconds: ptsSeconds, preferredTimescale: 600),
        decodeTimeStamp: .invalid
    )
    var sampleBuffer: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(
        allocator: kCFAllocatorDefault,
        imageBuffer: pb,
        formatDescription: formatDesc!,
        sampleTiming: &timing,
        sampleBufferOut: &sampleBuffer
    )
    return sampleBuffer!
}

func runWriterTests() {
    let sem = DispatchSemaphore(value: 0)
    Task {
        // 1. Synthesize 10-second video (10 fps = 101 frames from 0.0s to 10.0s)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-rv02-\(UUID().uuidString)", isDirectory: true)
        let writer = try! ShortRecordingWriter(width: 320, height: 180, sessionDirectory: dir)
        for i in 0...100 {
            let buf = makeSampleBuffer(width: 320, height: 180, ptsSeconds: Double(i) * 0.1)
            var attempts = 0
            while !writer.append(buf) && attempts < 50 {
                try? await Task.sleep(nanoseconds: 5_000_000)
                attempts += 1
            }
        }
        // Reject non-monotonic PTS
        let staleBuf = makeSampleBuffer(width: 320, height: 180, ptsSeconds: 5.0)
        expect(!writer.append(staleBuf), "non-monotonic PTS must be rejected")

        let outputURL = try! await writer.finish()
        let asset = AVURLAsset(url: outputURL)
        let videoTracks = try! await asset.loadTracks(withMediaType: .video)
        let audioTracks = try! await asset.loadTracks(withMediaType: .audio)
        expect(videoTracks.count == 1 && audioTracks.isEmpty, "output must have video track only")
        let dur = CMTimeGetSeconds(try! await asset.load(.duration))
        expect(abs(dur - 10.0) <= 0.25, "10s video duration error <= 0.25s, got \(dur)")

        // Extract first & last frames
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        let firstFrame = try! await gen.image(at: .zero).image
        let lastFrame = try! await gen.image(at: CMTime(seconds: max(0, dur - 0.1), preferredTimescale: 600)).image
        expect(firstFrame.width == 320 && lastFrame.width == 320, "first and last frames extractable")
        try? FileManager.default.removeItem(at: dir)

        // 2. Zero-frame finish throws & cleans up
        let zeroDir = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-rv02-zero-\(UUID().uuidString)", isDirectory: true)
        let zeroWriter = try! ShortRecordingWriter(width: 320, height: 180, sessionDirectory: zeroDir)
        do {
            _ = try await zeroWriter.finish()
            expect(false, "zero frames must throw")
        } catch let err as ShortRecordingWriterError {
            expect(err == .noFramesWritten, "expected noFramesWritten")
        } catch {
            expect(false, "unexpected error: \(error)")
        }
        expect(!FileManager.default.fileExists(atPath: zeroDir.path), "zero-frame dir cleaned up")

        // 3. Cancel removes partial output
        let cancelDir = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-rv02-cancel-\(UUID().uuidString)", isDirectory: true)
        let cancelWriter = try! ShortRecordingWriter(width: 320, height: 180, sessionDirectory: cancelDir)
        _ = cancelWriter.append(makeSampleBuffer(width: 320, height: 180, ptsSeconds: 0.0))
        cancelWriter.cancel()
        expect(!FileManager.default.fileExists(atPath: cancelDir.path), "cancelled dir cleaned up")

        print("RV-02 Writer passed: 10s H.264 MP4 video-only, monotonic PTS, <=0.25s duration, first/last frames, zero-frame & cancel cleanup.")
        sem.signal()
    }
    sem.wait()
}

runWriterTests()
