import AppKit
import ImageIO

@_silgen_name("memoryMB") func memoryMB() -> Double

/// A private pasteboard with an AppKit event loop, exercising a new 4K image every turn.
@main @MainActor struct ClipboardFootprint {
    static let board = NSPasteboard.withUniqueName()
    static var lastMiB = 0.0
    static var expected = [UInt8]()

    static func pixel(_ image: CGImage) -> [UInt8] {
        // Compare both representations against the source through the same sRGB raster,
        // without applying AppKit's display-dependent NSColor transformations.
        let sample = try! CaptureRaster.context(width: 1, height: 1)
        sample.draw(image, in: CGRect(x: -44, y: -44, width: image.width, height: image.height))
        return Array(UnsafeBufferPointer(start: sample.data!.assumingMemoryBound(to: UInt8.self), count: 4))
    }

    static func make(_ index: Int) throws -> CGImage {
        let url = URL(fileURLWithPath: "docs/readme/workbench-light.webp")
        let src = CGImageSourceCreateWithURL(url as CFURL, nil)!
        let original = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        let ctx = try CaptureRaster.context(width: 3840, height: 2160)
        ctx.setFillColor(CGColor(gray: 0.89, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 3840, height: 2160))
        for x in stride(from: 0, to: 3840, by: original.width) {
            for y in stride(from: 0, to: 2160, by: original.height) {
                ctx.draw(original, in: CGRect(x: x, y: y, width: original.width, height: original.height))
            }
        }
        ctx.setFillColor(CGColor(srgbRed: Double(index) / 12, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 2, y: 2, width: 100, height: 100))
        return ctx.makeImage()!
    }

    static func step(_ index: Int) {
        if index > 12 {
            for type in [NSPasteboard.PasteboardType.png, .tiff] {
                let data = board.data(forType: type)!
                let source = CGImageSourceCreateWithData(data as CFData, nil)!
                let delivered = CGImageSourceCreateImageAtIndex(source, 0, nil)!
                precondition(delivered.width == 3840 && delivered.height == 2160)
                let actual = pixel(delivered)
                guard actual == expected else {
                    print("FAIL: incorrect final pixel for \(type.rawValue): \(actual), expected \(expected)")
                    exit(1)
                }
                print("Verified \(type.rawValue) \(actual)")
            }
            board.clearContents()
            board.releaseGlobally()
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                print(String(format: "15s after clear %.1f MiB", memoryMB()))
                guard lastMiB > 0 && lastMiB <= 200 else {
                    print("FAIL: target <= 200 MiB at write 12")
                    exit(1)
                }
                print("PASS: 12 changing 4K captures, PNG & TIFF content verified")
                NSApp.terminate(nil)
            }
            return
        }
        autoreleasepool {
            let image = try! make(index)
            let current = pixel(image)
            precondition(expected != current && current[3] == 255)
            expected = current
            let start = ProcessInfo.processInfo.systemUptime
            try! CaptureOutput.copy(image, to: board)
            lastMiB = memoryMB()
            print(String(format: "%02d  %.2f ms  %.2f MiB", index, (ProcessInfo.processInfo.systemUptime - start)*1000, lastMiB))
            fflush(stdout)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { step(index + 1) }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        DispatchQueue.main.async { step(1) }
        app.run()
    }
}
