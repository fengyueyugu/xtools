import AVFoundation
import Foundation

enum ShortRecordingOutputError: LocalizedError, Equatable {
    case invalidRange(String)
    case exportFailed(String)
    case durationMismatch

    var errorDescription: String? {
        switch self {
        case .invalidRange(let detail): return "裁剪范围无效：\(detail)"
        case .exportFailed(let detail): return "视频导出失败：\(detail)"
        case .durationMismatch: return "导出片段时长与目标范围偏差过大。"
        }
    }
}

enum ShortRecordingOutput {
    static let minimumTrimDuration: TimeInterval = 0.3

    static func validateTrimRange(_ range: ClosedRange<TimeInterval>, totalDuration: TimeInterval) throws {
        guard totalDuration.isFinite, totalDuration > 0 else {
            throw ShortRecordingOutputError.invalidRange("源视频时长无效。")
        }
        guard range.lowerBound >= 0, range.upperBound <= totalDuration + 0.05 else {
            throw ShortRecordingOutputError.invalidRange("起止时间超出源视频范围。")
        }
        guard range.upperBound - range.lowerBound >= minimumTrimDuration else {
            throw ShortRecordingOutputError.invalidRange("裁剪片段最短为 0.3 秒。")
        }
    }

    static func exportTrimmed(
        _ sourceURL: URL,
        range: ClosedRange<TimeInterval>,
        to destinationURL: URL
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        let durationTime = try await asset.load(.duration)
        let totalDuration = CMTimeGetSeconds(durationTime)
        try validateTrimRange(range, totalDuration: totalDuration)

        let clampedEnd = min(range.upperBound, totalDuration)
        let start = CMTime(seconds: range.lowerBound, preferredTimescale: 600)
        let duration = CMTime(seconds: clampedEnd - range.lowerBound, preferredTimescale: 600)

        let composition = AVMutableComposition()
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let sourceVideo = videoTracks.first,
              let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ShortRecordingOutputError.exportFailed("源视频缺少有效视频轨道。")
        }
        try compVideo.insertTimeRange(CMTimeRange(start: start, duration: duration), of: sourceVideo, at: .zero)

        let destDir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let tempURL = destDir.appendingPathComponent(".xtools-trim-\(UUID().uuidString).mp4", isDirectory: false)
        try? FileManager.default.removeItem(at: tempURL)

        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw ShortRecordingOutputError.exportFailed("无法初始化视频导出会话。")
        }
        exporter.shouldOptimizeForNetworkUse = true

        #if XTOOLS_SDK_MACOS_15 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.0))
        if #available(macOS 15.0, *) {
            do {
                try await exporter.export(to: tempURL, as: .mp4)
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw ShortRecordingOutputError.exportFailed(error.localizedDescription)
            }
        } else {
            try await Self.legacyExport(exporter, to: tempURL)
        }
        #else
        try await Self.legacyExport(exporter, to: tempURL)
        #endif

        let exportedAsset = AVURLAsset(url: tempURL)
        let exportedDuration = CMTimeGetSeconds(try await exportedAsset.load(.duration))
        let expected = clampedEnd - range.lowerBound
        guard abs(exportedDuration - expected) <= 0.35 else {
            try? FileManager.default.removeItem(at: tempURL)
            throw ShortRecordingOutputError.durationMismatch
        }

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
        }
        return destinationURL
    }

    @available(macOS, deprecated: 15.0)
    private static func legacyExport(_ exporter: AVAssetExportSession, to tempURL: URL) async throws {
        exporter.outputURL = tempURL
        exporter.outputFileType = .mp4
        await exporter.export()
        guard exporter.status == .completed else {
            try? FileManager.default.removeItem(at: tempURL)
            throw ShortRecordingOutputError.exportFailed(exporter.error?.localizedDescription ?? "导出未完成")
        }
    }
}

final class RecordingFileLease {
    static let defaultTTL: TimeInterval = 3600

    let id = UUID()
    let directory: URL
    let url: URL
    let createdAt: TimeInterval
    let expiresAt: TimeInterval

    init(
        sourceURL: URL,
        suggestedName: String = "XTools-Recording.mp4",
        leaseRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-rec-leases", isDirectory: true),
        ttl: TimeInterval = RecordingFileLease.defaultTTL,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) throws {
        let dir = leaseRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let dest = dir.appendingPathComponent(suggestedName, isDirectory: false)
        do {
            try TemporaryMedia.track(dir)
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        self.directory = dir
        self.url = dest
        self.createdAt = now
        self.expiresAt = now + ttl
    }

    func finish(accepted: Bool) {
        if !accepted {
            try? FileManager.default.removeItem(at: directory)
        } else {
            let dir = directory
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, expiresAt - createdAt)) {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    func cleanupNow() {
        try? FileManager.default.removeItem(at: directory)
    }
}
