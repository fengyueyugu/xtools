import AppKit
import CoreGraphics
import Foundation

struct OCRRequest: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case region
        case result(UUID)
    }

    let id: UUID
    let source: Source
    let generation: UInt64

    init(id: UUID = UUID(), source: Source, generation: UInt64) {
        self.id = id
        self.source = source
        self.generation = generation
    }
}

enum CaptureOCROutcome: Equatable, Sendable {
    case recognized(request: OCRRequest, lines: [CaptureTextLine])
    case empty(request: OCRRequest)
    case failed(request: OCRRequest, message: String)
}

@MainActor
final class CaptureOCRController: ObservableObject {
    @Published private(set) var isRecognizing = false
    @Published private(set) var activeRequest: OCRRequest?
    @Published private(set) var lastOutcome: CaptureOCROutcome?
    @Published private(set) var errorMessage: String?

    private var generation: UInt64 = 0
    private var activeTask: Task<Void, Never>?
    private let recognizer: (CGImage) async throws -> [CaptureTextLine]
    var onBeginRecognizing: ((OCRRequest) -> Void)?
    var onPublishPreview: ((OCRRequest, [CaptureTextLine]) -> Void)?
    var onPublishFailure: ((OCRRequest, String) -> Void)?
    var onDismissPreview: (() -> Void)?

    init(recognizer: @escaping (CGImage) async throws -> [CaptureTextLine] = { try await CaptureTextRecognition.recognize($0) }) {
        self.recognizer = recognizer
    }

    @discardableResult
    func submit(image: CGImage, source: OCRRequest.Source) -> OCRRequest {
        activeTask?.cancel()
        onDismissPreview?()
        generation &+= 1
        let req = OCRRequest(source: source, generation: generation)
        activeRequest = req
        lastOutcome = nil
        isRecognizing = true
        errorMessage = nil
        onBeginRecognizing?(req)

        let recognizer = self.recognizer
        activeTask = Task { @MainActor [weak self] in
            do {
                let lines = try await recognizer(image)
                guard let self, !Task.isCancelled, self.generation == req.generation else { return }
                self.isRecognizing = false
                if lines.isEmpty {
                    let msg = "选区内未识别到清晰文字。"
                    self.lastOutcome = .empty(request: req)
                    self.errorMessage = msg
                    self.onPublishFailure?(req, msg)
                } else {
                    self.lastOutcome = .recognized(request: req, lines: lines)
                    self.onPublishPreview?(req, lines)
                }
            } catch is CancellationError {
                guard let self, self.generation == req.generation else { return }
                self.isRecognizing = false
            } catch {
                guard let self, self.generation == req.generation else { return }
                self.isRecognizing = false
                self.lastOutcome = .failed(request: req, message: error.localizedDescription)
                self.errorMessage = error.localizedDescription
                self.onPublishFailure?(req, error.localizedDescription)
            }
        }
        return req
    }

    func cancel() {
        generation &+= 1
        activeTask?.cancel()
        activeTask = nil
        activeRequest = nil
        lastOutcome = nil
        errorMessage = nil
        isRecognizing = false
        onDismissPreview?()
    }

    var currentGeneration: UInt64 { generation }
}
