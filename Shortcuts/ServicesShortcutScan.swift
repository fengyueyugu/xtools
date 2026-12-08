import Foundation

/// Services are provided by one bundle, but invoked in a compatible foreground app.
enum ServicesShortcutScan {
    typealias Row = [String: Any]
    private static let locales = ["zh-Hans", "zh_CN", "zh-CN", "zh", "default", "English", "en"]

    static func localized(_ raw: Any?, defaultFirst: Bool = false) -> String? {
        if let value = raw as? String { return value }
        guard let localized = raw as? [String: String] else { return nil }
        if defaultFirst, let value = localized["default"] { return value }
        return locales.lazy.compactMap { localized[$0] }.first
    }

    static func chord(_ raw: String, layout: ShortcutKeyMap) -> ShortcutChord? {
        // A one-character NSServices declaration implies Command; capital letters add Shift.
        if raw.count == 1 { return layout.chord(raw, modifiers: .command) }
        return layout.equivalent(raw)
    }

    private struct ServiceID: Hashable {
        let provider: String
        let message: String
        let title: String
    }

    static func scan(apps: [ShortcutInstalledApp], layout: ShortcutKeyMap, report: inout ShortcutReport,
                     registeredProvidersOnly: Bool = false) {
        let registry = ShortcutResource.preference("NSServices", domain: "com.apple.ServicesMenu.Services") as? Row
        let preferences = ShortcutResource.preference("NSServicesStatus", domain: "pbs") as? [String: Row] ?? [:]
        scan(apps: apps, layout: layout, report: &report, registeredProvidersOnly: registeredProvidersOnly,
             registered: registry?["CFVendedServices"] as? [Row] ?? [], preferences: preferences)
    }

    static func scan(apps: [ShortcutInstalledApp], layout: ShortcutKeyMap, report: inout ShortcutReport,
                     registeredProvidersOnly: Bool, registered: [Row], preferences: [String: Row]) {
        let byID = Dictionary(apps.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var visited = Set<ServiceID>()

        func read(_ row: Row, bundle: String?, fallbackName: String, registered: Bool) {
            guard let original = localized(row["NSMenuItem"], defaultFirst: true), !original.isEmpty,
                  let message = row["NSMessage"] as? String else { return }
            let display = localized(row["NSMenuItem"]) ?? original
            let provider = bundle ?? (row["NSBundlePath"] as? String) ?? original
            let id = ServiceID(provider: provider, message: message, title: original)
            guard visited.insert(id).inserted else { return }

            let prefix = bundle ?? "(null)"
            let override = preferences["\(prefix) - \(original) - \(message)"]
                ?? preferences["\(prefix) - \(display) - \(message)"]
            if let modes = override?["presentation_modes"] as? [String: Bool],
               !modes.isEmpty, !modes.values.contains(true) { return }
            let assigned = override?["key_equivalent"] as? String
            guard let spec = assigned ?? localized(row["NSKeyEquivalent"]), !spec.isEmpty,
                  let shortcut = chord(spec, layout: layout) else { return }

            let name = bundle.flatMap { byID[$0] } ?? fallbackName
            let action = ShortcutResource.label(display).replacingOccurrences(of: "%WebSearchProvider@", with: "默认搜索引擎")
            let source = assigned != nil ? "用户服务快捷键" : (registered ? "系统服务索引 · 声明的快捷键" : "应用 NSServices 声明")
            report.facts.insert(ShortcutFact(chord: shortcut, scope: .services, owner: provider, name: name,
                                             action: action, source: source, path: "服务菜单 · 取决于前台应用与选区类型"))
            if let bundle, byID[bundle] != nil { report.note(bundle, "服务菜单快捷键") }
        }

        for row in registered {
            guard !Task.isCancelled else { return }
            if registeredProvidersOnly {
                guard let provider = row["NSBundleIdentifier"] as? String, byID[provider] != nil else { continue }
            }
            let fallback = (row["NSBundlePath"] as? String).map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "系统服务"
            read(row, bundle: row["NSBundleIdentifier"] as? String, fallbackName: fallback, registered: true)
        }
        for app in apps {
            guard !Task.isCancelled else { return }
            for row in app.info["NSServices"] as? [Row] ?? [] {
                read(row, bundle: app.id, fallbackName: app.name, registered: false)
            }
        }
    }
}
