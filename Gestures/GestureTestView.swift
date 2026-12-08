import SwiftUI

/// Geometry is independent of touch frames and appearance. Canvas still resolves colours per draw.
private final class GesturePadGeometry: ObservableObject {
    private let lock = NSLock()
    private var previous: CGSize?
    private var outline = Path()
    private var dots = Path()

    func paths(size: CGSize) -> (outline: Path, dots: Path) {
        lock.withLock {
            if previous != size {
                previous = size
                let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
                outline = Path(roundedRect: bounds, cornerRadius: 22)
                dots = Path()
                for x in stride(from: 16.0, to: bounds.width, by: 20) {
                    for y in stride(from: 16.0, to: bounds.height, by: 20) {
                        dots.addEllipse(in: CGRect(x: x, y: y, width: 1.4, height: 1.4))
                    }
                }
            }
            return (outline, dots)
        }
    }
}

struct GestureTrial {
    enum Kind: String, CaseIterable { case doubleTap = "四指双击", swipe = "四指滑动" }
    let kind: Kind
    var completed = 0
    var correct = 0
    var unexpectedDoubleTaps = 0
    var doubles = 0
    var swipes = 0
    var finished: Bool { completed == 20 }

    mutating func observe(_ gesture: TrackpadGesture) {
        guard !finished else { return }
        switch gesture {
        case .fourDoubleTap: doubles += 1
        case .fourLeft, .fourRight, .fourUp, .fourDown: swipes += 1
        default: break
        }
    }

    mutating func advance() {
        guard !finished else { return }
        switch kind {
        case .doubleTap:
            if doubles == 1 && swipes == 0 { correct += 1 }
            unexpectedDoubleTaps += max(0, doubles - 1)
        case .swipe:
            if swipes == 1 && doubles == 0 { correct += 1 }
            unexpectedDoubleTaps += doubles
        }
        completed += 1
        doubles = 0
        swipes = 0
    }
}

final class GesturePreview: ObservableObject {
    @Published var points: [CGPoint] = []
    @Published var last: TrackpadGesture = .none
    @Published var status = "正在连接触控板"
    @Published var paused = false
    @Published var trial: GestureTrial?

    @Published private(set) var progressText = "等待四指轻点"
    var togglePause: (() -> Void)?
    let targets: [(id: String, name: String)]
    @Published var target: String

    init(preferredBundle: String? = nil) {
        var names: [String:String] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier { names[id] = app.localizedName ?? id }
        }
        for rule in GestureBindingStore.shared.bindings {
            if case let .application(id, name) = rule.scope, id != Bundle.main.bundleIdentifier { names[id] = name }
        }
        names["com.apple.finder"] = names["com.apple.finder"] ?? "Finder"
        targets = names.map { (id:$0.key,name:$0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        target = preferredBundle.flatMap { names[$0] == nil ? nil : $0 } ?? "com.apple.finder"
    }

    private var stage = -1
    private var deadline = 0.0
    private var hintTimeout: DispatchWorkItem?

    func update(_ gesture: TrackpadGesture, progress: Int, stamp: Double, interval: Double) {
        if gesture == .fourDoubleTap || [.fourLeft,.fourRight,.fourUp,.fourDown].contains(gesture) {
            trial?.observe(gesture)
        }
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
        guard let match = rules.rule(for: model.last, bundle: model.target) else { return "此应用没有匹配规则" }
        return "命中“" + match.scope.label + "” · " + match.action.label
    }
    @State private var testKind = GestureTrial.Kind.doubleTap
    @StateObject private var geometry = GesturePadGeometry()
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
                guard area.width > 0, area.height > 0 else { return }
                let cached = geometry.paths(size: size)
                context.fill(cached.outline, with: .color(.secondary.opacity(0.06)))
                context.stroke(cached.outline, with: .color(.secondary.opacity(0.25)), lineWidth: 1)
                context.clip(to: cached.outline)
                context.fill(cached.dots, with: .color(.secondary.opacity(0.25)))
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
            Picker("预览目标应用", selection: $model.target) {
                ForEach(model.targets, id: \.id) { target in Text(target.name).tag(target.id) }
            }
            HStack {
                Text(model.last.label).font(.headline)
                Spacer()
                Text(matchingActions).foregroundStyle(.secondary)
            }
            DisclosureGroup("验证 20 组真实手势") {
                VStack(alignment: .leading, spacing: 8) {
                    if let trial = model.trial {
                        if trial.finished {
                            Text("已验证 20 组 · 正确 \(trial.correct)/20 · 多余双击 \(trial.unexpectedDoubleTaps)")
                            Button("清除本轮") { model.trial = nil }
                        } else {
                            Text("第 \(trial.completed + 1)/20 组 · \(trial.kind.rawValue) · 本组识别双击 \(trial.doubles)、滑动 \(trial.swipes)")
                            HStack {
                                Button("记下本组结果") { model.trial?.advance() }.disabled(model.paused)
                                Button("取消本轮") { model.trial = nil }
                            }
                        }
                    } else {
                        HStack {
                            Picker("实测动作", selection: $testKind) {
                                ForEach(GestureTrial.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }
                            Button("开始") { model.trial = GestureTrial(kind: testKind) }.disabled(model.paused)
                        }
                        Text("每组执行一次指定动作，再记录结果；仅在本窗口预览并统计识别。").font(.caption)
                    }
                }.padding(.top, 4)
            }
            Text("轻点或向同一方向滑动后抬起手指，即可查看已绑定的操作。")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(26)
        .frame(minWidth: 535, minHeight: 380)
    }
}
