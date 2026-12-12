import AppKit

enum SystemMenuBarOverflow: Equatable {
    case expand, collapse

    private static let labels: [String: Self] = {
        var labels: [String: Self] = [
            "显示隐藏菜单栏项目": .expand, "隐藏菜单栏项目": .collapse,
            "顯示隱藏的選單列項目": .expand, "隱藏選單列項目": .collapse,
            "Show Hidden Menu Bar Items": .expand, "Hide Menu Bar Items": .collapse
        ]
        let resource = URL(fileURLWithPath: "/System/Library/CoreServices/MenuBarAgent.app/Contents/Resources/MenuBarCore.loctable")
        if let data = try? Data(contentsOf: resource),
           let translations = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: [String: String]] {
            for translation in translations.values {
                if let show = translation["menuBar.showOverflowItemsAccessibilityLabel"] { labels[show] = .expand }
                if let hide = translation["menuBar.hideOverflowItemsAccessibilityLabel"] { labels[hide] = .collapse }
            }
        }
        return labels
    }()

    static func prepareLabels() { _ = labels }
    static func action(for label: String) -> Self? { labels[label] }

    static func action(identifier: String?, label: String?) -> Self? {
        switch identifier {
        case "menu-bar-overflow-indicator": return .expand
        case "menu-bar-overflow-indicator-expanded": return .collapse
        default: return label.flatMap { action(for: $0) }
        }
    }
}
