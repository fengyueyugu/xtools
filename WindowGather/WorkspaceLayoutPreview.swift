import AppKit
import SwiftUI

/// Uses only window geometry. No window contents or titles are captured.
struct WorkspaceLayoutPreview: View {
    let plan: WorkspaceRestorePlan
    let display: MenuBarDisplay
    let before: [pid_t: CGRect]
    @Environment(\.colorScheme) private var scheme

    private var included: [WorkspaceAppPlanItem] {
        plan.items.filter { $0.selectedPID != nil || $0.shouldLaunch }
    }

    private var pids: [String: pid_t] {
        var ids: [String: pid_t] = [:]
        for (index, item) in included.enumerated() {
            ids[item.id] = item.selectedPID ?? -pid_t(index + 1)
        }
        return ids
    }

    private var resolved: WorkspaceResolvedLayout {
        WorkspaceLayoutMapping.resolve(plan.template, pidsByBundleID: pids, display: display)
    }

    private var targetFrame: CGRect {
        WindowGatherGeometry.appKitToAX(resolved.stageAppKitFrame, primaryHeight: display.frame.maxY + display.bounds.minY)
    }

    var body: some View {
        let layout = resolved
        let targets = layout.mode == .maximized ? [targetFrame] : layout.layout.frames(in: targetFrame)
        let inputs = included.compactMap(\.selectedPID)
        let launched = included.filter(\.shouldLaunch).count
        let outside = before.values.filter { !$0.intersects(display.bounds) }.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                diagram(title: "当前位置", regions: before.keys.sorted().compactMap { pid in
                    guard let rect = before[pid], rect.intersects(display.bounds) else { return nil }
                    let title = included.first { $0.selectedPID == pid }?.entry.displayName ?? ""
                    return (rect.intersection(display.bounds), title)
                }, future: false)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                diagram(title: "确认后", regions: targets.enumerated().map { index, rect in
                    let names = included.filter { item in
                        guard let pid = pids[item.id] else { return false }
                        return layout.mode == .maximized || layout.layout.region(for: pid) == index
                    }.map { $0.entry.displayName }
                    return (rect, names.joined(separator: " · "))
                }, future: true)
            }
            Text("已选 \(inputs.count) 个运行实例 · 计划启动 \(launched) 个应用" +
                 (outside > 0 ? " · \(outside) 个窗口在其他屏幕" : ""))
                .font(.caption).foregroundStyle(.secondary)
            if layout.compressed || targets.contains(where: { $0.width < 480 || $0.height < 320 }) {
                Label("可用空间较小，应用的最小窗口尺寸可能限制平铺。", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(WorkbenchColors.attention(for: scheme))
            }
        }
    }

    private func diagram(title: String, regions: [(CGRect, String)], future: Bool) -> some View {
        let tone: Color = future ? WorkbenchColors.accent(for: scheme) : .secondary
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption.weight(.medium))
            GeometryReader { geo in
                let scale = min(geo.size.width / max(1, display.bounds.width), geo.size.height / max(1, display.bounds.height))
                let size = CGSize(width: display.bounds.width * scale, height: display.bounds.height * scale)
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.035))
                    if regions.isEmpty { Text("未找到可显示窗口").font(.caption2).foregroundStyle(.secondary) }
                    ForEach(regions.indices, id: \.self) { idx in
                        let rect = regions[idx].0
                        let label = regions[idx].1
                        let width = max(1, rect.width * scale - 3), height = max(1, rect.height * scale - 3)
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color(nsColor: .windowBackgroundColor))
                            .overlay { RoundedRectangle(cornerRadius: 5).fill(tone.opacity(label.isEmpty ? 0.02 : 0.13)) }
                            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(tone.opacity(0.44)) }
                            .overlay {
                                if width >= 34 && height >= 16 {
                                    Text(label).font(.caption2.weight(.medium)).foregroundStyle(tone)
                                        .multilineTextAlignment(.center).lineLimit(height > 38 ? 2 : 1).padding(3)
                                }
                            }
                            .frame(width: width, height: height)
                            .position(x: (rect.midX - display.bounds.minX) * scale,
                                      y: (rect.midY - display.bounds.minY) * scale)
                            .help(label)
                    }
                }
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.15)) }
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
            .frame(height: 117)
        }.accessibilityElement(children: .combine)
    }
}
