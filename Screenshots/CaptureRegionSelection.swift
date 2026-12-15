import AppKit
import CoreGraphics
import Foundation

enum CaptureRegionPurpose: Equatable, Sendable {
    case text
    case recording
}

enum CaptureRegionSelectionError: LocalizedError, Equatable {
    case emptySelection
    case displayChanged
    case crossDisplayNotAllowedForRecording

    var errorDescription: String? {
        switch self {
        case .emptySelection:
            return "选区过小，请重新框选。"
        case .displayChanged:
            return "显示器配置已变化，请重新框选。"
        case .crossDisplayNotAllowedForRecording:
            return "短录屏仅支持单个显示器内的选区，请在单块屏幕内重新框选。"
        }
    }
}

enum CaptureRegionSelection {
    static func validate(
        rect: CGRect,
        purpose: CaptureRegionPurpose,
        displays: [CaptureDisplay]
    ) throws -> CaptureRegion {
        let normalized = rect.standardized
        guard normalized.width >= 4, normalized.height >= 4, !displays.isEmpty else {
            throw CaptureRegionSelectionError.emptySelection
        }
        let intersecting = displays.filter { !$0.frame.intersection(normalized).isNull && !$0.frame.intersection(normalized).isEmpty }
        guard !intersecting.isEmpty else {
            throw CaptureRegionSelectionError.displayChanged
        }
        switch purpose {
        case .text:
            return CaptureRegion(rect: normalized, displays: displays)
        case .recording:
            let containing = displays.filter { $0.frame.contains(normalized) }
            guard containing.count == 1 else {
                throw CaptureRegionSelectionError.crossDisplayNotAllowedForRecording
            }
            return CaptureRegion(rect: normalized, displays: displays)
        }
    }

    /// Single-shot token guard guaranteeing at most one resolution per selection session.
    final class SessionGuard {
        let token = UUID()
        private(set) var resolved = false
        private(set) var overlayCleaned = false

        func markOverlayCleaned() {
            overlayCleaned = true
        }

        func consume(token: UUID) -> Bool {
            guard self.token == token, !resolved else { return false }
            resolved = true
            return true
        }
    }

    @MainActor
    static func pick(
        purpose: CaptureRegionPurpose,
        initialSelection: CGRect? = nil,
        initialMessage: String? = nil
    ) async throws -> CaptureRegion {
        let initialDisplays = CaptureDisplay.current
        guard !initialDisplays.isEmpty else {
            throw CaptureRegionSelectionError.displayChanged
        }
        let previousApp = NSWorkspace.shared.frontmostApplication
        var pickedRect: CGRect?
        // The picker may be the only XTools window. Give the keyboard back on
        // cancellation unless the user has already switched to another app.
        defer {
            if pickedRect == nil, let previousApp, !previousApp.isTerminated,
               previousApp.processIdentifier != getpid(), NSApp.isActive,
               NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() {
                previousApp.activate()
            }
        }
        let editor = AreaCaptureEditor(
            initialSelection: initialSelection,
            initialMessage: initialMessage,
            choosesScrollRegion: false,
            onSelectRegion: { rect in pickedRect = rect },
            deliver: { _, _, _ in }
        )
        try await withTaskCancellationHandler {
            try await editor.run()
        } onCancel: {
            Task { @MainActor [weak editor] in editor?.cancel() }
        }
        try Task.checkCancellation()
        let currentDisplays = CaptureDisplay.current
        guard currentDisplays == initialDisplays else {
            throw CaptureRegionSelectionError.displayChanged
        }
        guard let rect = pickedRect else {
            throw CancellationError()
        }
        return try validate(rect: rect, purpose: purpose, displays: currentDisplays)
    }
}
