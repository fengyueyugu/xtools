import CoreGraphics
import Foundation
import Vision

struct CaptureTextLine: Equatable, Hashable, Sendable {
    let text: String
    let boundingBox: CGRect
    let confidence: Float

    init(text: String, boundingBox: CGRect, confidence: Float) {
        self.text = text
        self.boundingBox = boundingBox
        self.confidence = confidence
    }
}

enum CaptureTextRecognitionError: LocalizedError, Equatable {
    case invalidImage
    case recognitionFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "无法读取待识别的图像数据。"
        case .recognitionFailed(let detail):
            return "本地文字识别失败：\(detail)"
        }
    }
}

enum CaptureTextRecognition {
    private static let workerQueue = DispatchQueue(
        label: "xtools.ocr.vision.worker",
        qos: .userInitiated,
        attributes: [],
        autoreleaseFrequency: .workItem
    )

    static func sortLines(_ lines: [CaptureTextLine]) -> [CaptureTextLine] {
        // Vision boundingBox uses bottom-left origin (larger maxY is higher on screen).
        lines.sorted { lhs, rhs in
            let sameRowThreshold = max(lhs.boundingBox.height, rhs.boundingBox.height) * 0.5
            let dy = abs(lhs.boundingBox.midY - rhs.boundingBox.midY)
            if dy <= max(0.008, sameRowThreshold) {
                return lhs.boundingBox.minX < rhs.boundingBox.minX
            }
            return lhs.boundingBox.midY > rhs.boundingBox.midY
        }
    }

    static func joinLines(_ lines: [CaptureTextLine]) -> String {
        sortLines(lines).map(\.text).joined(separator: "\n")
    }

    static func recognize(_ image: CGImage) async throws -> [CaptureTextLine] {
        try Task.checkCancellation()
        guard image.width > 0, image.height > 0 else {
            throw CaptureTextRecognitionError.invalidImage
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                workerQueue.async {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    let request = VNRecognizeTextRequest()
                    request.recognitionLevel = .accurate
                    request.usesLanguageCorrection = false

                    let desired = ["zh-Hans", "en-US"]
                    if let supported = try? request.supportedRecognitionLanguages() {
                        let filtered = desired.filter { supported.contains($0) }
                        if !filtered.isEmpty {
                            request.recognitionLanguages = filtered
                        }
                    } else {
                        request.recognitionLanguages = desired
                    }

                    let handler = VNImageRequestHandler(cgImage: image, options: [:])
                    do {
                        try handler.perform([request])
                        if Task.isCancelled {
                            continuation.resume(throwing: CancellationError())
                            return
                        }
                        let observations = request.results ?? []
                        let rawLines: [CaptureTextLine] = observations.compactMap { obs in
                            guard let candidate = obs.topCandidates(1).first else { return nil }
                            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return nil }
                            return CaptureTextLine(
                                text: trimmed,
                                boundingBox: obs.boundingBox,
                                confidence: candidate.confidence
                            )
                        }
                        continuation.resume(returning: sortLines(rawLines))
                    } catch {
                        continuation.resume(throwing: CaptureTextRecognitionError.recognitionFailed(error.localizedDescription))
                    }
                }
            }
        } onCancel: {}
    }
}
