import AppKit

@main struct MakeIcon {
    static func main() throws {
        guard CommandLine.arguments.count == 3, let image = NSImage(contentsOfFile: CommandLine.arguments[2]) else {
            throw NSError(domain: "XTools.MakeIcon", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Usage: MakeIcon <destination.iconset> <source.png>"])
        }
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            let logical = NSSize(width: base, height: base)

            for scale in [1, 2] {
                let pixels = base * scale
                guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                      let bitmap = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { throw CocoaError(.coderInvalidValue) }
                bitmap.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
                image.draw(in: NSRect(origin: .zero, size: logical))
                NSGraphicsContext.restoreGraphicsState()

                guard let rendered = bitmap.makeImage() else { throw CocoaError(.coderInvalidValue) }
                let rep = NSBitmapImageRep(cgImage: rendered)
                rep.size = logical
                guard let data = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.coderInvalidValue) }
                let filename = "icon_\(base)x\(base)" + (scale == 2 ? "@2x.png" : ".png")
                try data.write(to: folder.appendingPathComponent(filename), options: .atomic)
            }
        }
    }
}
