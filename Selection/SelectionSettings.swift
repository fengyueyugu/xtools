import SwiftUI

enum SelectionAction: Int, CaseIterable, Identifiable {
    case copy, dictionary, uppercase, lowercase
    var id: Self { self }
    var title: String {
        switch self {
        case .copy: "复制"
        case .dictionary: "查词典"
        case .uppercase: "复制为大写"
        case .lowercase: "复制为小写"
        }
    }
    var symbol: String {
        switch self {
        case .copy: "doc.on.doc"
        case .dictionary: "book"
        case .uppercase: "textformat.size.larger"
        case .lowercase: "textformat.size.smaller"
        }
    }
}

struct SelectionStyle: Equatable {
    let verification: Bool
    let compact: Bool
    let actions: [SelectionAction]
    init(_ prefs: UserDefaults = .standard, verification: Bool = false, copyOnly: Bool = false) {
        self.verification = verification
        compact = !verification && prefs.bool(forKey: "selection.iconsOnly")
        actions = verification || copyOnly ? [.copy] : SelectionAction.allCases.filter { $0 == .copy || prefs.bool(forKey: "selection.action.\($0.rawValue)") }
    }
}

struct SelectionSettingsView: View {
    var lastResult: String? = nil
    @AppStorage("selection.iconsOnly") var compact = false
    @AppStorage("selection.direction") var direction = "any"
    @AppStorage("selection.duration") var duration = 8
    @AppStorage("selection.action.1") var dictionary = false
    @AppStorage("selection.action.2") var uppercase = false
    @AppStorage("selection.action.3") var lowercase = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SelectionPracticeView()
            Picker("浮层外观", selection: $compact) {
                Text("图标和文字").tag(false); Text("仅图标").tag(true)
            }.pickerStyle(.segmented)
            Picker("触发方式", selection: $direction) {
                Text("任意选区").tag("any"); Text("向右划选").tag("right"); Text("向左划选").tag("left")
            }
            Picker("停留时间", selection: $duration) {
                ForEach([3, 5, 8, 12], id: \.self) { Text("\($0) 秒").tag($0) }
            }
            Divider()
            AppSelectionRulesView()
            Divider()
            Text("附加操作").font(.headline)
            Toggle("用系统词典查询", isOn: $dictionary)
            Toggle("复制为大写", isOn: $uppercase)
            Toggle("复制为小写", isOn: $lowercase)
            Divider()
            if let lastResult {
                LabeledContent("最近划词结果", value: lastResult).font(.callout)
            }
            SelectionCompatibilityView()
        }
    }
}

/// Local, per-application controls. No text or document names enter this store.
final class SelectionRules: ObservableObject {
    static let shared = SelectionRules()
    static let changed = Notification.Name("XTools.SelectionRules.changed")
    private static let optionKey = "selection.optionApps"
    private static let pauseKey = "selection.pauseUntil"
    private let defaults: UserDefaults
    private let now: () -> Date
    @Published private(set) var optionApps: Set<String>
    @Published private(set) var deadlines: [String: Date]
    private var expiry: DispatchWorkItem?

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        self.optionApps = Set(defaults.stringArray(forKey: Self.optionKey) ?? [])
        let saved = defaults.dictionary(forKey: Self.pauseKey) as? [String: Date] ?? [:]
        self.deadlines = saved.filter { $0.value > now() }
        scheduleExpiry()
    }

    var apps: [String] { optionApps.union(deadlines.keys.filter { paused($0) }).sorted() }

    func paused(_ app: String) -> Bool { deadlines[app].map { $0 > now() } ?? false }

    func allows(_ app: String?, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let app else { return true }
        return !paused(app) && (!optionApps.contains(app) || modifiers.contains(.option))
    }

    func pause(_ app: String) {
        deadlines[app] = now().addingTimeInterval(3600)
        save()
    }

    func update(_ app: String, option: Bool) {
        if option { optionApps.insert(app) } else { optionApps.remove(app) }
        save()
    }

    func reset(_ app: String) {
        deadlines[app] = nil
        optionApps.remove(app)
        save()
    }

    private func save() {
        deadlines = deadlines.filter { $0.value > now() }
        defaults.set(deadlines, forKey: Self.pauseKey)
        defaults.set(optionApps.sorted(), forKey: Self.optionKey)
        scheduleExpiry()
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        expiry = nil
        guard let deadline = deadlines.values.min() else { return }
        let item = DispatchWorkItem { [weak self] in self?.save() }
        expiry = item
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(0.1, deadline.timeIntervalSince(now())), execute: item)
    }
}

private struct AppSelectionRulesView: View {
    @ObservedObject private var rules = SelectionRules.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("按应用控制").font(.headline)
            Text("在划词浮层的“…”中可以暂停当前应用一小时，或仅在按住 ⌥ 时显示。")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(rules.apps, id: \.self) { app in
                HStack {
                    Text(app).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if rules.paused(app), let until = rules.deadlines[app] {
                        Text("暂停至 " + until.formatted(date: .omitted, time: .shortened))
                    } else { Text("仅按住 ⌥") }
                    Button("恢复默认") { rules.reset(app) }
                }.font(.callout)
            }
        }
    }
}
