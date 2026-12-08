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
            Text("浮层外观预览").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                ForEach(SelectionAction.allCases.filter {
                    $0 == .copy || ($0 == .dictionary && dictionary) || ($0 == .uppercase && uppercase) || ($0 == .lowercase && lowercase)
                }) { action in
                    if compact { Image(systemName: action.symbol).accessibilityLabel(action.title) }
                    else { Label(action.title, systemImage: action.symbol) }
                }
            }.font(.callout.weight(.medium)).padding(.horizontal, 14).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule()).overlay(Capsule().strokeBorder(.primary.opacity(0.1)))
                .frame(maxWidth: .infinity, minHeight: 78)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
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
