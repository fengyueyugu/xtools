import CoreGraphics
import Foundation
import ScreenCaptureKit

enum ShortRecordingRegionError: LocalizedError, Equatable {
    case crossDisplayOrOutOfBounds
    case regionTooSmall(width: Int, height: Int)
    case displayTopologyChanged

    var errorDescription: String? {
        switch self {
        case .crossDisplayOrOutOfBounds:
            return "短录屏仅支持单个显示器内的完整选区，请重新框选。"
        case .regionTooSmall(let w, let h):
            return "录制选区过小（\(w) × \(h) 像素），请放大至至少 16 × 16 像素。"
        case .displayTopologyChanged:
            return "显示器配置已变化，请重新框选录制区域。"
        }
    }
}

struct ShortRecordingRegionSpec: Equatable, Sendable {
    let display: CaptureDisplay
    let selectionAppKitRect: CGRect
    let sourceRect: CGRect
    let outputWidth: Int
    let outputHeight: Int
    let maxFPS: Int
    let queueDepth: Int
    let capturesAudio: Bool

    @MainActor
    func makeStreamConfiguration() -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = outputWidth
        config.height = outputHeight
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(maxFPS))
        config.queueDepth = queueDepth
        config.capturesAudio = capturesAudio
        config.showsCursor = true
        return config
    }
}

enum ShortRecordingRegion {
    static let maxWidth = 1920
    static let maxHeight = 1080
    static let minPixelSide = 16
    static let maxFPS = 30
    static let defaultQueueDepth = 3

    static func resolve(
        _ rect: CGRect,
        displays: [CaptureDisplay]
    ) throws -> ShortRecordingRegionSpec {
        let normalized = rect.standardized
        let containing = displays.filter { $0.frame.contains(normalized) }
        guard containing.count == 1, let display = containing.first else {
            throw ShortRecordingRegionError.crossDisplayOrOutOfBounds
        }

        // Convert AppKit bottom-left selection to ScreenCaptureKit display-local top-left logical points
        let sourceRect = CGRect(
            x: normalized.minX - display.frame.minX,
            y: display.frame.maxY - normalized.maxY,
            width: normalized.width,
            height: normalized.height
        )

        let rawW = Double(normalized.width * display.scale)
        let rawH = Double(normalized.height * display.scale)
        let scaleFactor = min(1.0, min(Double(maxWidth) / max(1.0, rawW), Double(maxHeight) / max(1.0, rawH)))
        let evenW = Int(floor((rawW * scaleFactor) / 2.0)) * 2
        let evenH = Int(floor((rawH * scaleFactor) / 2.0)) * 2

        guard evenW >= minPixelSide, evenH >= minPixelSide else {
            throw ShortRecordingRegionError.regionTooSmall(width: evenW, height: evenH)
        }

        return ShortRecordingRegionSpec(
            display: display,
            selectionAppKitRect: normalized,
            sourceRect: sourceRect,
            outputWidth: evenW,
            outputHeight: evenH,
            maxFPS: maxFPS,
            queueDepth: defaultQueueDepth,
            capturesAudio: false
        )
    }

    static func verifyTopology(
        spec: ShortRecordingRegionSpec,
        currentDisplays: [CaptureDisplay]
    ) throws {
        guard currentDisplays.contains(where: { $0 == spec.display }) else {
            throw ShortRecordingRegionError.displayTopologyChanged
        }
    }
}
