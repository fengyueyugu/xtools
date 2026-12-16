import AppKit
import SwiftUI

/// Light / dark theme preference. "跟随系统" keeps the macOS setting.
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    static let storageKey = "appearance.mode"

    var id: Self { self }
    var label: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    static var stored: AppearanceMode {
        AppearanceMode(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .system
    }

    /// Applies to every XTools window and panel, including OCR results, the shelf and the video editor.
    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

struct AppearancePicker: View {
    @AppStorage(AppearanceMode.storageKey) private var raw = AppearanceMode.system.rawValue

    var body: some View {
        Picker("外观", selection: Binding(
            get: { AppearanceMode(rawValue: raw) ?? .system },
            set: { mode in
                raw = mode.rawValue
                mode.apply()
            })) {
            ForEach(AppearanceMode.allCases) { mode in
                Image(systemName: mode.symbol).help(mode.label).tag(mode)
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .controlSize(.small)
        .accessibilityLabel("外观主题")
    }
}
