import AppKit
import ImageIO

/// Keep only the compressed representation until a receiving app asks for TIFF.
final class CaptureTransfer: NSObject, NSPasteboardItemDataProvider {
    private let source: Source

    private enum Source {
        case png(Data)
        case file(URL, () -> Bool)
    }

    private init(_ source: Source) { self.source = source }

    static func writePNG(_ png: Data, to board: NSPasteboard, text: String? = nil) throws {
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png),
              item.setDataProvider(CaptureTransfer(.png(png)), forTypes: [.tiff]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if let text, !item.setString(text, forType: .string) { throw CocoaError(.fileWriteUnknown) }
        board.clearContents()
        guard board.writeObjects([item]) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func offer(_ url: URL, on item: NSPasteboardItem, isCurrent: @escaping () -> Bool) {
        let formats: [NSPasteboard.PasteboardType] = url.pathExtension.lowercased() == "png" ? [.png, .tiff] : [.tiff]
        item.setDataProvider(CaptureTransfer(.file(url, isCurrent)), forTypes: formats)
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        autoreleasepool {
            let sourceImage: CGImageSource?
            switch source {
            case .png(let bytes):
                sourceImage = CGImageSourceCreateWithData(bytes as CFData, nil)
            case .file(let url, let isCurrent):
                guard isCurrent() else { return }
                if type == .png {
                    if let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) {
                        item.setData(bytes, forType: type)
                    }
                    return
                }
                sourceImage = CGImageSourceCreateWithURL(url as CFURL, nil)
            }
            guard type == .tiff, let sourceImage,
                  let info = CGImageSourceCopyPropertiesAtIndex(sourceImage, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int,
                  let height = info[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= CaptureRaster.maxPixels / height,
                  let image = CGImageSourceCreateImageAtIndex(sourceImage, 0, nil),
                  let data = try? CaptureRaster.encode(image, format: "tiff") else { return }
            item.setData(data, forType: .tiff)
        }
    }
}
