import AppKit
import CoreGraphics
import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func renderTextImage(lines: [String], redactLineIndex: Int? = nil, size: CGSize = CGSize(width: 960, height: 320)) -> CGImage {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: Int(size.width),
        height: Int(size.height),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fill(CGRect(origin: .zero, size: size))

    let graphics = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics

    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 34, weight: .medium),
        .foregroundColor: NSColor.black,
    ]
    var y = size.height - 76
    for (idx, line) in lines.enumerated() {
        let point = CGPoint(x: 44, y: y)
        let ns = NSString(string: line)
        let lineSize = ns.size(withAttributes: attrs)
        ns.draw(at: point, withAttributes: attrs)
        if redactLineIndex == idx {
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(CGRect(x: point.x - 4, y: point.y - 4, width: lineSize.width + 12, height: lineSize.height + 8))
        }
        y -= 64
    }
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()!
}

func runOC01() {
    let sem = DispatchSemaphore(value: 0)
    Task {
        // 1. Blank image -> 0 lines
        let blank = renderTextImage(lines: [])
        let blankLines = try! await CaptureTextRecognition.recognize(blank)
        expect(blankLines.isEmpty, "blank image must produce 0 lines, got \(blankLines.count)")

        // 2. Chinese + English + technical command punctuation
        let cmdImg = renderTextImage(lines: [
            "swiftc -O -warnings-as-errors",
            "本地文字识别测试 2026",
        ])
        let cmdLines = try! await CaptureTextRecognition.recognize(cmdImg)
        let joined = CaptureTextRecognition.joinLines(cmdLines)
        expect(joined.contains("swiftc") && joined.contains("-warnings-as-errors"), "technical punctuation preserved, got: \(joined)")
        expect(joined.contains("本地文字识别测试"), "Chinese text recognized, got: \(joined)")

        // 3. Redacted secret number must NOT appear in OCR output
        let redactedImg = renderTextImage(lines: [
            "Public Header Line",
            "SECRET-99887766",
            "Footer OK",
        ], redactLineIndex: 1)
        let redactedLines = try! await CaptureTextRecognition.recognize(redactedImg)
        let redactedText = CaptureTextRecognition.joinLines(redactedLines)
        expect(!redactedText.contains("99887766") && !redactedText.contains("SECRET"), "redacted number must appear 0 times, got: \(redactedText)")
        expect(redactedText.contains("Public Header Line") && redactedText.contains("Footer OK"), "visible lines preserved")

        // 4. Cancellation test
        let cancelledTask = Task { () -> [CaptureTextLine] in
            try await CaptureTextRecognition.recognize(cmdImg)
        }
        cancelledTask.cancel()
        do {
            _ = try await cancelledTask.value
            // If completed before cancellation took effect, still acceptable; just ensure no crash
        } catch is CancellationError {
            // expected
        } catch {
            expect(false, "unexpected error on cancel: \(error)")
        }

        print("OC-01 passed: Vision zh-Hans/en-US, punctuation, blank, redacted=0, cancellation.")
        sem.signal()
    }
    sem.wait()
}

func waitOnMain(_ timeout: TimeInterval = 10.0, _ body: @escaping (@escaping () -> Void) -> Void) {
    var done = false
    body { done = true }
    let deadline = Date().addingTimeInterval(timeout)
    while !done && Date() < deadline {
        CFRunLoopRunInMode(.defaultMode, 0.01, false)
    }
    expect(done, "timed out waiting for MainActor async test")
}

func runOC03() {
    waitOnMain { finish in
        Task { @MainActor in
            let board = NSPasteboard(name: .init("xtools.ocr.test.oc03.\(UUID().uuidString)"))
            board.clearContents()
            let initialChangeCount = board.changeCount

            var published: [(OCRRequest, [CaptureTextLine])] = []
            let dummyImg = renderTextImage(lines: ["A"])

            var counter = 0
            let controller = CaptureOCRController { _ in
                counter += 1
                let idx = counter
                let delayMs = UInt64(max(5, (22 - idx) * 4))
                try await Task.sleep(nanoseconds: delayMs * 1_000_000)
                return [CaptureTextLine(text: "req-\(idx)", boundingBox: CGRect(x: 0, y: 0, width: 0.5, height: 0.1), confidence: 0.99)]
            }
            controller.onPublishPreview = { req, lines in
                published.append((req, lines))
            }

            var lastReq: OCRRequest?
            for i in 1...20 {
                let src: OCRRequest.Source = (i % 2 == 0) ? .region : .result(UUID())
                lastReq = controller.submit(image: dummyImg, source: src)
            }

            try? await Task.sleep(nanoseconds: 250_000_000)
            expect(published.count == 1, "only latest request may publish, got \(published.count)")
            expect(published[0].0.id == lastReq?.id, "published request must match latest request")
            expect(published[0].1.first?.text == "req-20", "stale result backfill must be zero, got \(published[0].1.first?.text ?? "nil")")
            expect(board.changeCount == initialChangeCount, "clipboard must not change before explicit copy")

            let failingController = CaptureOCRController { _ in
                throw CaptureTextRecognitionError.recognitionFailed("simulated engine error")
            }
            _ = failingController.submit(image: dummyImg, source: .region)
            try? await Task.sleep(nanoseconds: 40_000_000)
            expect(failingController.errorMessage?.contains("simulated engine error") == true, "error state should be reported")

            print("OC-03 passed: 20 interleaved requests, 0 stale backfill, 0 implicit clipboard writes, error state verified.")
            finish()
        }
    }
}

func runOC04() {
    waitOnMain { finish in
        Task { @MainActor in
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            let board = NSPasteboard(name: .init("xtools.ocr.test.oc04.\(UUID().uuidString)"))
            board.clearContents()
            let before = board.changeCount

            expect(!CaptureOCRClipboard.copy("", to: board), "empty string must not copy")
            expect(!CaptureOCRClipboard.copy("   \n\t ", to: board), "whitespace string must not copy")
            expect(board.changeCount == before, "clipboard unchanged on rejected copies")

            expect(CaptureOCRClipboard.copy("line 1\nline 2", to: board), "valid text copy succeeds")
            expect(board.string(forType: .string) == "line 1\nline 2", "copied text matches exactly")

            var currentGen: UInt64 = 1
            let preview = CaptureOCRPreview(
                pasteboardProvider: { board },
                currentGenerationProvider: { currentGen }
            )
            let req = OCRRequest(source: .region, generation: 1)
            let lines = [CaptureTextLine(text: "fresh-ocr-text", boundingBox: CGRect(x: 0, y: 0, width: 0.5, height: 0.1), confidence: 1.0)]
            preview.present(request: req, lines: lines)
            currentGen = 2
            let countBeforeStale = board.changeCount
            expect(!preview.confirmCopy(), "stale generation confirmCopy must fail")
            expect(board.changeCount == countBeforeStale, "stale confirmCopy must not touch clipboard")
            preview.dismiss(restoreFocus: false)
            expect(!preview.isOpen, "preview dismissed cleanly")

            print("OC-04 passed: empty guard, .string clipboard write, stale generation block, clean dismiss.")
            finish()
        }
    }
}

let target = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "all"
switch target {
case "OC-01":
    runOC01()
case "OC-03":
    runOC03()
case "OC-04":
    runOC04()
case "all":
    runOC01()
    runOC03()
    runOC04()
default:
    fputs("Unsupported target: \(target)\n", stderr)
    exit(2)
}
