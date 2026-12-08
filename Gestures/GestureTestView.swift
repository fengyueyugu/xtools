import SwiftUI

final class GesturePreview: ObservableObject {
    @Published var points: [CGPoint] = []
    @Published var last: TrackpadGesture = .none
    @Published var status = "正在连接触控板"
    @Published var paused = false
    @Published private(set) var progressText = "等待四指轻点"
    var togglePause: (() -> Void)?
    private var stage = -1
    private var deadline = 0.0
    private var hintTimeout: DispatchWorkItem?

    func update(_ gesture: TrackpadGesture, progress: Int, stamp: Double, interval: Double) {
        if gesture == .firstFourTap { deadline = stamp + interval }
        else if gesture != .none { last = gesture }
        guard stage != progress || gesture == .firstFourTap else { return }
        stage = progress
        hintTimeout?.cancel()
        switch progress {
        case 0: progressText = "等待四指轻点"
        case 1: progressText = "第一击 · 等待四指落齐"
        case 2: progressText = "第一击 · 已看到四指，等待抬起"
        case 3:
            progressText = "第一击已完成 · 等待第二击"
            let work = DispatchWorkItem { [weak self] in
                self?.progressText = "第一击已完成 · 已超过双击间隔"
            }
            hintTimeout = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime), execute: work)
        case 4: progressText = "第二击 · 等待四指落齐"
        case 5: progressText = "第二击 · 已看到四指，等待抬起"
        case 6: progressText = "第二击已完成 · 双击成立"
        case 7: progressText = "已取消 · 手指移动超过轻点范围"
        case 8: progressText = "已取消 · 出现额外触点"
        case 9: progressText = "已取消 · 四指落下间隔过长"
        case 10: progressText = "已取消 · 手指停留过久"
        case 11: progressText = "未完成 · 四指接触不足"
        case 12: progressText = "已取消 · 触点数据中断"
        case 13: progressText = "第一击已完成 · 已超过双击间隔"
        default: progressText = "等待四指轻点"
        }
    }

    func cancelHint() {
        hintTimeout?.cancel()
        hintTimeout = nil
        progressText = "等待四指轻点"
        stage = -1
        deadline = 0
    }
}

struct GestureTestView: View {
    @ObservedObject var model: GesturePreview
    @ObservedObject private var rules = GestureBindingStore.shared
    private var matchingActions: String {
        guard model.last != .none else { return "" }
        let matches = rules.bindings.filter { $0.trigger == model.last && $0.enabled }
        if matches.isEmpty { return "未绑定动作" }
        return matches.map { $0.scope.label + " · " + $0.action.label }.joined(separator: " / ")
    }
    private let ink = Color(red: 0.02, green: 0.54, blue: 0.46)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("手势测试").font(.system(size: 28, weight: .semibold))
                    Text("此窗口在前台时仅预览，切到其他应用会恢复已启用的手势。").foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.paused ? "继续测试" : "暂停测试") { model.togglePause?() }
            }
            Canvas { context, size in
                let area = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
                let pad = Path(roundedRect: area, cornerRadius: 22)
                context.fill(pad, with: .color(.secondary.opacity(0.06)))
                context.stroke(pad, with: .color(.secondary.opacity(0.25)), lineWidth: 1)
                context.clip(to: pad)
                var grid = Path()
                for x in stride(from: 16.0, to: area.width, by: 20) {
                    for y in stride(from: 16.0, to: area.height, by: 20) {
                        grid.addEllipse(in: CGRect(x: x, y: y, width: 1.4, height: 1.4))
                    }
                }
                context.fill(grid, with: .color(.secondary.opacity(0.25)))
                let map = area.insetBy(dx: 19, dy: 19)
                for point in model.points {
                    let x = map.minX + point.x * map.width
                    let y = map.maxY - point.y * map.height
                    context.fill(Path(ellipseIn: CGRect(x: x-18, y: y-18, width: 36, height: 36)), with: .color(ink.opacity(0.2)))
                    context.fill(Path(ellipseIn: CGRect(x: x-8, y: y-8, width: 16, height: 16)), with: .color(ink))
                }
            }
            .accessibilityLabel("触控板上的实时触点")
            HStack {
                Text(model.points.isEmpty ? model.status : "\(model.points.count) 个触点")
                Spacer()
                Text("仅预览动作")
            }.font(.callout).foregroundStyle(.secondary)
            Text(model.progressText)
                .font(.callout.weight(.medium))
                .accessibilityLabel("四指识别进度，" + model.progressText)
            Divider()
            HStack {
                Text(model.last.label).font(.headline)
                Spacer()
                Text(matchingActions).foregroundStyle(.secondary)
            }
            Text("轻点或向同一方向滑动后抬起手指，即可查看已绑定的操作。")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(26)
        .frame(minWidth: 535, minHeight: 380)
    }
}
