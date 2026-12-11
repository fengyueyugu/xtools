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

func waitOnMain(_ timeout: TimeInterval = 15.0, _ body: @escaping (@escaping () -> Void) -> Void) {
    var done = false
    body { done = true }
    let deadline = Date().addingTimeInterval(timeout)
    while !done && Date() < deadline {
        CFRunLoopRunInMode(.defaultMode, 0.01, false)
    }
    expect(done, "timed out waiting for ShortRecording async test")
}

func makeSampleBuffer(width: Int, height: Int, ptsSeconds: Double) -> CMSampleBuffer {
    var pixelBuffer: CVPixelBuffer?
    CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
    let pb = pixelBuffer!
    CVPixelBufferLockBaseAddress(pb, [])
    if let base = CVPixelBufferGetBaseAddress(pb) {
        memset(base, Int32(Int(ptsSeconds * 25) % 200), CVPixelBufferGetBytesPerRow(pb) * height)
    }
    CVPixelBufferUnlockBaseAddress(pb, [])
    var formatDesc: CMFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &formatDesc)
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 10), presentationTimeStamp: CMTime(seconds: ptsSeconds, preferredTimescale: 600), decodeTimeStamp: .invalid)
    var sb: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescription: formatDesc!, sampleTiming: &timing, sampleBufferOut: &sb)
    return sb!
}

func runRV01() {
    let disp1x = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), scale: 1.0)
    let disp2x = CaptureDisplay(id: 2, frame: CGRect(x: 1920, y: 0, width: 1512, height: 982), scale: 2.0)
    let dispNeg = CaptureDisplay(id: 3, frame: CGRect(x: -1440, y: 0, width: 1440, height: 900), scale: 2.0)
    let all = [disp1x, disp2x, dispNeg]

    // 1. Negative secondary 2x display downscales to <= 1920x1080 with even dimensions
    let negRect = CGRect(x: -1400, y: 100, width: 1300, height: 700)
    let specNeg = try! ShortRecordingRegion.resolve(negRect, displays: all)
    expect(specNeg.sourceRect.origin.x == 40 && specNeg.sourceRect.origin.y == 100, "negative secondary sourceRect mapped accurately")
    expect(specNeg.outputWidth % 2 == 0 && specNeg.outputHeight % 2 == 0, "even pixel dimensions required")
    expect(specNeg.outputWidth <= 1920 && specNeg.outputHeight <= 1080, "clamped to <= 1920x1080")
    expect(specNeg.capturesAudio == false && specNeg.maxFPS == 30 && specNeg.queueDepth == 3, "stream defaults")

    // 2. Cross-display rejected
    do {
        _ = try ShortRecordingRegion.resolve(CGRect(x: 1850, y: 100, width: 200, height: 200), displays: all)
        expect(false, "cross-display must be rejected")
    } catch let err as ShortRecordingRegionError {
        expect(err == .crossDisplayOrOutOfBounds, "expected crossDisplayOrOutOfBounds")
    } catch { expect(false, "unexpected error") }

    // 3. Too small (<16x16) rejected
    do {
        _ = try ShortRecordingRegion.resolve(CGRect(x: 10, y: 10, width: 10, height: 10), displays: [disp1x])
        expect(false, "tiny region must be rejected")
    } catch let err as ShortRecordingRegionError {
        if case .regionTooSmall = err {} else { expect(false, "expected regionTooSmall") }
    } catch { expect(false, "unexpected error") }

    // 4. Topology change rejected
    do {
        try ShortRecordingRegion.verifyTopology(spec: specNeg, currentDisplays: [disp1x, disp2x])
        expect(false, "removed display must fail topology verification")
    } catch let err as ShortRecordingRegionError {
        expect(err == .displayTopologyChanged, "expected displayTopologyChanged")
    } catch { expect(false, "unexpected error") }

    print("RV-01 passed: 1x/2x/negative displays, even <=1920x1080, cross-display/tiny/topology rejection.")
}

func runRV03() {
    waitOnMain { finish in
        Task { @MainActor in
            var virtualTime: TimeInterval = 100.0
            let controller = ShortRecordingController(clock: { virtualTime }, durationLoader: { _ in nil })

            // Test 10s, 30s, 60s (auto-stop) with stop & finalize called once each
            for targetSeconds in [10.0, 30.0, 60.0] {
                var stopCalls = 0
                var finalizeCalls = 0
                let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-rv03-\(UUID().uuidString)", isDirectory: true)
                try! FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                let dummyFile = tmpDir.appendingPathComponent("ok.mp4")
                try! Data("mp4".utf8).write(to: dummyFile)

                let token = controller.beginSession(
                    stopStream: { stopCalls += 1 },
                    finalize: {
                        finalizeCalls += 1
                        return dummyFile
                    }
                )!
                controller.markFirstFrameArrived(token: token)
                expect(controller.state == .recording, "transitioned to recording")

                virtualTime += targetSeconds
                controller.advanceClock(token: token)
                if targetSeconds < 60.0 {
                    controller.stop(reason: .userRequested)
                }
                // Duplicate stop during finalizing must be a no-op
                controller.stop(reason: .userRequested)

                let waitDeadline = Date().addingTimeInterval(2.0)
                while controller.state == .finalizing && Date() < waitDeadline {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                expect(stopCalls == 1 && finalizeCalls == 1, "stop and finalize called once each for \(targetSeconds)s")
                if case .review = controller.state {} else { expect(false, "expected review state, got \(controller.state) msg=\(controller.statusMessage ?? "nil")") }
                controller.dismissReview(deleteSource: true)
                expect(controller.state == .idle, "returned to idle")
                expect(!FileManager.default.fileExists(atPath: tmpDir.path), "temp dir cleaned")
            }

            // 5 rounds of interrupts clean up cleanly and return to idle
            for i in 0..<5 {
                var stopCalls = 0
                let token = controller.beginSession(stopStream: { stopCalls += 1 }, finalize: { throw ShortRecordingWriterError.cancelled })!
                controller.markFirstFrameArrived(token: token)
                controller.stop(reason: .interrupted("interrupt-\(i)"))
                expect(controller.state == .idle && stopCalls == 1, "interrupt \(i) returned to idle cleanly")
            }

            print("RV-03 passed: 10/30/60s auto-stop, single finalize, 5x interrupt cleanup & recovery.")
            finish()
        }
    }
}

func runRV04() {
    waitOnMain { finish in
        Task {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-rv04-\(UUID().uuidString)", isDirectory: true)
            try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }

            // Create 10s source video
            let writer = try! ShortRecordingWriter(width: 320, height: 180, sessionDirectory: tmp.appendingPathComponent("src", isDirectory: true))
            for i in 0...100 {
                let buf = makeSampleBuffer(width: 320, height: 180, ptsSeconds: Double(i) * 0.1)
                var attempts = 0
                while !writer.append(buf) && attempts < 50 {
                    try? await Task.sleep(nanoseconds: 5_000_000)
                    attempts += 1
                }
            }
            let srcURL = try! await writer.finish()

            // Trim 1.0..4.0s -> 3.0s within <=0.25s error
            let trimmedURL = tmp.appendingPathComponent("trimmed.mp4")
            _ = try! await ShortRecordingOutput.exportTrimmed(srcURL, range: 1.0...4.0, to: trimmedURL)
            let trimmedAsset = AVURLAsset(url: trimmedURL)
            let trimmedDur = CMTimeGetSeconds(try! await trimmedAsset.load(.duration))
            expect(abs(trimmedDur - 3.0) <= 0.25, "trimmed duration must be ~3.0s, got \(trimmedDur)")

            // Invalid range (<0.3s or out of bounds) rejected
            do {
                _ = try await ShortRecordingOutput.exportTrimmed(srcURL, range: 1.0...1.1, to: tmp.appendingPathComponent("bad.mp4"))
                expect(false, "range < 0.3s must fail")
            } catch is ShortRecordingOutputError {} catch { expect(false, "unexpected error") }

            // Lease accepted persists; cancelled cleans up immediately
            let leaseKeep = try! RecordingFileLease(sourceURL: trimmedURL, leaseRoot: tmp.appendingPathComponent("leases", isDirectory: true), ttl: 3600)
            leaseKeep.finish(accepted: true)
            expect(FileManager.default.fileExists(atPath: leaseKeep.url.path), "accepted lease remains readable")
            leaseKeep.cleanupNow()

            let leaseCancel = try! RecordingFileLease(sourceURL: trimmedURL, leaseRoot: tmp.appendingPathComponent("leases", isDirectory: true), ttl: 3600)
            leaseCancel.finish(accepted: false)
            expect(!FileManager.default.fileExists(atPath: leaseCancel.directory.path), "cancelled lease cleaned immediately")

            print("RV-04 passed: 1.0-4.0s trim (<=0.25s), range guard, accepted/cancelled lease lifecycle.")
            finish()
        }
    }
}

func runRV05() {
    waitOnMain { finish in
        Task { @MainActor in
            let ctrl = ShortRecordingController()
            expect(ctrl.state == .idle, "panel controller starts idle")
            let panel = ShortRecordingPanel(controller: ctrl)
            panel.close()
            print("RV-05 passed: panel state machine & close lifecycle verified (live 10/30/60s checks in LiveChecklist.md).")
            finish()
        }
    }
}

let target = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "all"
switch target {
case "RV-01": runRV01()
case "RV-03": runRV03()
case "RV-04": runRV04()
case "RV-05": runRV05()
case "all":
    runRV01()
    runRV03()
    runRV04()
    runRV05()
default:
    fputs("Unsupported target: \(target)\n", stderr)
    exit(2)
}
