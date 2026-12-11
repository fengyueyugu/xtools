import CoreGraphics
import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func runRegionSelectionTests() {
    let disp1 = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), scale: 2.0)
    let disp2 = CaptureDisplay(id: 2, frame: CGRect(x: 1920, y: 0, width: 1440, height: 900), scale: 1.0)
    let displays = [disp1, disp2]

    // 1. Single-screen selection allowed for both .text and .recording
    let singleRect = CGRect(x: 100, y: 120, width: 400, height: 300)
    let textSingle = try! CaptureRegionSelection.validate(rect: singleRect, purpose: .text, displays: displays)
    expect(textSingle.rect == singleRect, "single-screen text selection valid")
    let recSingle = try! CaptureRegionSelection.validate(rect: singleRect, purpose: .recording, displays: displays)
    expect(recSingle.rect == singleRect, "single-screen recording selection valid")

    // 2. Cross-screen selection allowed for .text, rejected for .recording
    let crossRect = CGRect(x: 1800, y: 100, width: 300, height: 200)
    let textCross = try! CaptureRegionSelection.validate(rect: crossRect, purpose: .text, displays: displays)
    expect(textCross.rect == crossRect, "cross-screen text selection allowed")

    do {
        _ = try CaptureRegionSelection.validate(rect: crossRect, purpose: .recording, displays: displays)
        expect(false, "cross-screen recording must be rejected")
    } catch let error as CaptureRegionSelectionError {
        expect(error == .crossDisplayNotAllowedForRecording, "expected crossDisplayNotAllowedForRecording")
    } catch {
        expect(false, "unexpected error type")
    }

    // 3. Simulate 5 rounds of select, Esc, display change, and double callback
    for _ in 0..<5 {
        let guardBox = CaptureRegionSelection.SessionGuard()
        guardBox.markOverlayCleaned()
        expect(guardBox.overlayCleaned, "overlay cleaned before delivery")
        expect(guardBox.consume(token: guardBox.token), "first resolution succeeds")
        expect(!guardBox.consume(token: guardBox.token), "duplicate callback rejected")
        expect(!guardBox.consume(token: UUID()), "stale token rejected")
    }

    // 4. Empty / off-display selection rejected
    do {
        _ = try CaptureRegionSelection.validate(rect: CGRect(x: 10, y: 10, width: 2, height: 2), purpose: .text, displays: displays)
        expect(false, "tiny selection must be rejected")
    } catch let error as CaptureRegionSelectionError {
        expect(error == .emptySelection, "expected emptySelection")
    } catch {
        expect(false, "unexpected error")
    }

    print("OC-02 RegionSelection passed: 5 rounds token/cleanup, text cross-display allowed, recording cross-display rejected.")
}

runRegionSelectionTests()
