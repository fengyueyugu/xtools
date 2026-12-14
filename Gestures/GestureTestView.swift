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

final class GesturePreview: ObservableObject {
    @Published var points: [CGPoint] = []
    @Published var last: TrackpadGesture = .none
    @Published var status = "正在连接触控板"
    @Published var paused = false
    @Published private(set) var lesson: GestureLesson?
    var onAdopt: ((GestureAdoptionRequest) -> Void)?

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
        targets = [(GestureScope.allApps.identifier, GestureScope.allApps.label),
                   (GestureScope.browsers.identifier, GestureScope.browsers.label)] + names.map { (id:$0.key,name:$0.value) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        target = preferredBundle.flatMap { names[$0] == nil ? nil : $0 } ?? GestureScope.allApps.identifier
    }

    var previewScope: GestureScope {
        if target == GestureScope.allApps.identifier { return .allApps }
        if target == GestureScope.browsers.identifier { return .browsers }
        return .application(id: target, name: targets.first { $0.id == target }?.name ?? target)
    }

    var adoptable: TrackpadGesture? {
        if let lesson { return lesson.phase == .passed ? lesson.target : nil }
        return last.isFinal ? last : nil
    }

    func adopt() {
        guard let adoptable else { return }
        onAdopt?(GestureAdoptionRequest(trigger: adoptable, scope: previewScope))
    }

    func startLesson(_ target: TrackpadGesture?) {
        guard let target, target.isFinal, !paused else { lesson = nil; return }
        last = .none
        lesson = GestureLesson(target: target)
    }

    func finishDemo(_ id: UUID, at stamp: Double = ProcessInfo.processInfo.systemUptime) {
        guard lesson?.id == id, !paused else { return }
        lesson?.beginPractice(at: stamp)
    }

    private var stage = -1
    private var deadline = 0.0
    private var hintTimeout: DispatchWorkItem?

    func update(_ gesture: TrackpadGesture, progress: Int, stamp: Double, interval: Double, began: Double? = nil) {
        if gesture == .firstFourTap { deadline = stamp + interval }
        if gesture.isFinal, lesson?.phase != .demonstrating { last = gesture }
        if gesture != .none, lesson?.phase == .practicing {
            lesson?.observe(gesture, began: began ?? stamp, completedAt: stamp)
        }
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

private struct GestureLessonMenu: NSViewRepresentable {
    let selected: TrackpadGesture?
    let select: (TrackpadGesture?) -> Void
    @Environment(\.isEnabled) private var isEnabled

    final class Coordinator: NSObject {
        var select: (TrackpadGesture?) -> Void
        init(select: @escaping (TrackpadGesture?) -> Void) { self.select = select }

        @objc func choose(_ menu: NSPopUpButton) {
            select(TrackpadGesture(rawValue: menu.selectedTag()).flatMap { $0.isFinal ? $0 : nil })
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(select: select) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let menu = NSPopUpButton(frame: .zero, pullsDown: false)
        menu.setAccessibilityLabel("学习手势")
        menu.addItem(withTitle: "自由测试")
        menu.lastItem?.tag = TrackpadGesture.none.rawValue
        for gesture in TrackpadGesture.selectable {
            menu.addItem(withTitle: gesture.label)
            menu.lastItem?.tag = gesture.rawValue
        }
        menu.target = context.coordinator
        menu.action = #selector(Coordinator.choose(_:))
        return menu
    }

    func updateNSView(_ menu: NSPopUpButton, context: Context) {
        let tag = (selected ?? .none).rawValue
        if menu.selectedTag() != tag { menu.selectItem(withTag: tag) }
        menu.isEnabled = isEnabled
        context.coordinator.select = select
    }
}

struct GestureTestView: View {
    @ObservedObject var model: GesturePreview
    @ObservedObject private var rules = GestureBindingStore.shared
    @StateObject private var geometry = GesturePadGeometry()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let ink = Color(red: 0.02, green: 0.54, blue: 0.46)
    private var match: GestureBinding? {
        guard let gesture = model.adoptable else { return nil }
        return rules.previewRule(for: gesture, scope: model.previewScope)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("手势测试").font(.system(size: 26, weight: .semibold))
                    Text("在此窗口试做手势，或选择示范后跟练。").workbenchSecondaryText()
                }
                Spacer()
                Button(model.paused ? "继续测试" : "暂停测试") { model.togglePause?() }
                    .workbenchGlassButton()
            }
            HStack(spacing: 10) {
                Text("学习手势")
                GestureLessonMenu(selected: model.lesson?.target, select: model.startLesson)
                    .fixedSize().disabled(model.paused)
                if let lesson = model.lesson {
                    Button("重新示范") { model.startLesson(lesson.target) }.disabled(model.paused)
                        .workbenchGlassButton()
                }
            }
            ZStack(alignment: .topLeading) {
                if let lesson = model.lesson, lesson.phase == .demonstrating {
                    if reduceMotion {
                        pad(lesson.target.demoTouches(at:0.59))
                    } else {
                        TimelineView(.animation(minimumInterval: 1.0/30)) { timeline in
                            let t = timeline.date.timeIntervalSince(lesson.demonstrationStart) / GestureLesson.demonstrationDuration
                            pad(lesson.target.demoTouches(at:t))
                        }
                    }
                } else {
                    pad(model.points.map { .init(position:$0, strength:1) })
                }
                if let lesson = model.lesson {
                    Label(lesson.phase == .demonstrating ? "动作示范" : (lesson.phase == .passed ? "练习通过" : "跟练中"),
                          systemImage: lesson.phase == .passed ? "checkmark.circle" : lesson.target.demoSymbol)
                        .font(.caption.weight(.semibold)).padding(8)
                        .modifier(WorkbenchSurface(radius: 17)).padding(10)
                }
            }.frame(minHeight:100,maxHeight:.infinity)
            .accessibilityLabel(model.lesson?.phase == .demonstrating ? "手势示范，" + (model.lesson?.target.instruction ?? "") : "触控板上的实时触点")
            .task(id: model.lesson?.id) {
                guard let lesson = model.lesson, lesson.phase == .demonstrating else { return }
                do { try await Task.sleep(nanoseconds: UInt64(GestureLesson.demonstrationDuration * 1_000_000_000)) }
                catch { return }
                model.finishDemo(lesson.id)
            }
            if let lesson = model.lesson {
                HStack(spacing:8) {
                    ForEach(1...GestureLesson.goal,id:\.self) { step in
                        Image(systemName: step <= lesson.streak ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(step <= lesson.streak ? ink : .secondary).accessibilityHidden(true)
                    }
                    Text(lessonText(lesson)).font(.callout)
                }
                Text(lesson.target.instruction).font(.caption).workbenchSecondaryText()
            } else {
                HStack {
                    Text(model.points.isEmpty ? model.status : "\(model.points.count) 个触点")
                    Spacer()
                    Text("仅预览动作")
                }.font(.callout).workbenchSecondaryText()
            }
            if model.lesson?.target.singleTap != nil || (model.lesson == nil && model.last.singleTap != nil) {
                Text("两次轻点保持相同的手指数，中间完全抬起，在原位置完成第二次轻点。").font(.caption).workbenchSecondaryText()
            } else if model.lesson == nil || model.lesson?.target == .fourDoubleTap {
                Text(model.progressText).font(.caption).workbenchSecondaryText()
            }
            Divider()
            Picker("预览与采用范围", selection: $model.target) {
                ForEach(model.targets, id: \.id) { target in Text(target.name).tag(target.id) }
            }
            HStack(spacing:12) {
                VStack(alignment:.leading,spacing:3) {
                    Text(model.adoptable?.label ?? model.last.label).font(.headline)
                    if let match {
                        Text(match.scope.label + " · " + match.action.label).font(.callout).workbenchSecondaryText()
                    } else if model.adoptable != nil {
                        Text("此范围还没有匹配规则").font(.callout).workbenchSecondaryText()
                    }
                }
                Spacer()
                Button("采用该手势…",action:model.adopt)
                    .workbenchGlassButton(prominent: true)
                    .disabled(model.adoptable == nil || model.onAdopt == nil)
                    .help("为所选范围配置动作")
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .padding(.top, 12)
        .frame(minWidth: 550, minHeight: 425)
        .background { WorkbenchBackdrop().ignoresSafeArea() }
    }

    private func lessonText(_ lesson: GestureLesson) -> String {
        switch lesson.phase {
        case .demonstrating: return "先观察这一次示范。"
        case .passed: return "已连续识别 3 次，可以采用这个手势。"
        case .practicing:
            if let other = lesson.mismatch { return "刚才是「" + other.label + "」，请再试「" + lesson.target.label + "」。" }
            return "请做「" + lesson.target.label + "」 · \(lesson.streak)/3"
        }
    }

    private func pad(_ touches: [TrackpadGesture.DemoTouch]) -> some View {
        Canvas { context, size in
            let area = CGRect(origin:.zero,size:size).insetBy(dx:1,dy:1)
            guard area.width > 0, area.height > 0 else { return }
            let cached = geometry.paths(size:size)
            context.fill(cached.outline, with:.color(.secondary.opacity(0.06)))
            context.stroke(cached.outline,with:.color(.secondary.opacity(0.25)),lineWidth:1)
            context.clip(to:cached.outline)
            context.fill(cached.dots,with:.color(.secondary.opacity(0.25)))
            let map = area.insetBy(dx:19,dy:19)
            for touch in touches where touch.strength > 0 {
                let x = map.minX + touch.position.x * map.width
                let y = map.maxY - touch.position.y * map.height
                context.fill(Path(ellipseIn:CGRect(x:x-17,y:y-17,width:34,height:34)),with:.color(ink.opacity(0.20*touch.strength)))
                context.fill(Path(ellipseIn:CGRect(x:x-8,y:y-8,width:16,height:16)),with:.color(ink.opacity(touch.strength)))
            }
        }
    }
}
