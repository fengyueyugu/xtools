import AppKit
import CoreGraphics
import Foundation

struct WorkspaceCaptureResult: Equatable {
    struct SkippedApp: Equatable {
        enum Reason: String, Equatable {
            case missingBundleID = "缺少应用标识"
            case duplicateBundleID = "同应用标识已在模板中"
        }

        let pid: pid_t
        let name: String
        let bundleID: String?
        let reason: Reason
    }

    let apps: [WorkspaceTemplate.AppEntry]
    let layout: WorkspaceLayoutSpec
    let preferredDisplayID: String
    let skipped: [SkippedApp]

    func makeTemplate(id: UUID = UUID(), name: String) -> WorkspaceTemplate {
        WorkspaceTemplate(
            id: id,
            name: name,
            apps: apps,
            layout: layout,
            preferredDisplayID: preferredDisplayID
        )
    }
}

struct WorkspaceResolvedLayout: Equatable {
    let mode: WindowGatherMode
    let layout: WindowGatherLayout
    let customAppKitFrame: CGRect?
    let stageAppKitFrame: CGRect
    let compressed: Bool
    let orderedPIDs: [pid_t]
}

enum WorkspaceLayoutMapping {
    static func capture(
        group: WindowGatherGroup,
        display: MenuBarDisplay,
        bundleIDForPID: (pid_t) -> String? = { pid in
            NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        }
    ) -> WorkspaceCaptureResult {
        var entries: [WorkspaceTemplate.AppEntry] = []
        var skipped: [WorkspaceCaptureResult.SkippedApp] = []
        var seenBundles = Set<String>()

        for app in group.apps {
            guard let rawBundle = bundleIDForPID(app.pid)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawBundle.isEmpty else {
                skipped.append(.init(pid: app.pid, name: app.name, bundleID: nil, reason: .missingBundleID))
                continue
            }
            guard seenBundles.insert(rawBundle).inserted else {
                skipped.append(.init(pid: app.pid, name: app.name, bundleID: rawBundle, reason: .duplicateBundleID))
                continue
            }
            let region = group.layout.region(for: app.pid)
            entries.append(.init(bundleID: rawBundle, displayName: app.name, regionIndex: region))
        }

        let normalizedFrame: WorkspaceNormalizedRect? = group.customFrame.flatMap { rect in
            normalize(rect, in: display.visibleFrame)
        }

        let spec = WorkspaceLayoutSpec(
            mode: WorkspaceModeID(group.mode),
            preset: WorkspacePresetID(group.layout.preset),
            columns: group.layout.columnDividers.map { Double($0) },
            row: Double(group.layout.rows),
            normalizedFrame: normalizedFrame
        )
        return WorkspaceCaptureResult(
            apps: entries,
            layout: spec,
            preferredDisplayID: display.id,
            skipped: skipped
        )
    }

    static func resolve(
        _ template: WorkspaceTemplate,
        pidsByBundleID: [String: pid_t],
        display: MenuBarDisplay
    ) -> WorkspaceResolvedLayout {
        var orderedPIDs: [pid_t] = []
        var seenPIDs = Set<pid_t>()
        var targetRegions: [(pid: pid_t, region: Int)] = []

        for entry in template.apps {
            guard let pid = pidsByBundleID[entry.bundleID], seenPIDs.insert(pid).inserted else { continue }
            orderedPIDs.append(pid)
            targetRegions.append((pid: pid, region: entry.regionIndex))
        }

        var compressed = false
        let customAppKitFrame: CGRect?
        let stageAppKitFrame: CGRect
        if let normalized = template.layout.normalizedFrame {
            let raw = denormalize(normalized, in: display.visibleFrame)
            let clamped = WindowGatherGeometry.clampStageFrame(raw, within: display.visibleFrame)
            if abs(raw.width - clamped.width) > 1.0 || abs(raw.height - clamped.height) > 1.0
                || abs(raw.minX - clamped.minX) > 1.0 || abs(raw.minY - clamped.minY) > 1.0 {
                compressed = true
            }
            customAppKitFrame = clamped
            stageAppKitFrame = clamped
        } else {
            customAppKitFrame = nil
            stageAppKitFrame = WindowGatherGeometry.defaultStageFrame(visibleAppKitFrame: display.visibleFrame)
        }

        var layout = WindowGatherLayout()
        let gatherPreset = template.layout.preset.gatherPreset
        layout.choose(gatherPreset, members: orderedPIDs)
        layout.reconcile(orderedPIDs)

        for (index, targetFraction) in template.layout.columns.enumerated() {
            layout.setDivider(vertical: true, index: index, fraction: CGFloat(targetFraction), stageSize: stageAppKitFrame.size)
            if layout.columnDividers.indices.contains(index),
               abs(Double(layout.columnDividers[index]) - targetFraction) > 0.01 {
                compressed = true
            }
        }
        if gatherPreset.hasRowDivider {
            layout.setDivider(vertical: false, index: 0, fraction: CGFloat(template.layout.row), stageSize: stageAppKitFrame.size)
            if abs(Double(layout.rows) - template.layout.row) > 0.01 {
                compressed = true
            }
        }

        for item in targetRegions {
            _ = layout.assign(item.pid, to: item.region)
        }

        return WorkspaceResolvedLayout(
            mode: template.layout.mode.gatherMode,
            layout: layout,
            customAppKitFrame: customAppKitFrame,
            stageAppKitFrame: stageAppKitFrame,
            compressed: compressed,
            orderedPIDs: orderedPIDs
        )
    }

    static func normalize(_ rect: CGRect, in visibleFrame: CGRect) -> WorkspaceNormalizedRect? {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else { return nil }
        let x = Double((rect.minX - visibleFrame.minX) / visibleFrame.width)
        let y = Double((rect.minY - visibleFrame.minY) / visibleFrame.height)
        let w = Double(rect.width / visibleFrame.width)
        let h = Double(rect.height / visibleFrame.height)
        let result = WorkspaceNormalizedRect(x: x, y: y, width: w, height: h)
        return result.isValid ? result : nil
    }

    static func denormalize(_ normalized: WorkspaceNormalizedRect, in visibleFrame: CGRect) -> CGRect {
        CGRect(
            x: visibleFrame.minX + CGFloat(normalized.x) * visibleFrame.width,
            y: visibleFrame.minY + CGFloat(normalized.y) * visibleFrame.height,
            width: CGFloat(normalized.width) * visibleFrame.width,
            height: CGFloat(normalized.height) * visibleFrame.height
        )
    }
}
