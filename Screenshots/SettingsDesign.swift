import AppKit
import SwiftUI

// Shared settings primitives for every workbench page.
// Kept dependency-free (SwiftUI only) and beside the capture module so that the
// standalone capture fixtures, which compile `Screenshots/*.swift` without `App/`, keep building.

/// Rounded gradient tile carrying a single SF Symbol. Gives each feature a stable visual identity.
struct SymbolTile: View {
    let symbol: String
    var tint: Color = .accentColor
    var size: CGFloat = 34

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.72)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
            }
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .shadow(color: tint.opacity(0.28), radius: size * 0.12, y: size * 0.05)
            .accessibilityHidden(true)
    }
}

/// Keycap-style badge for showing a bound shortcut, or a quiet placeholder when unbound.
struct ShortcutBadge: View {
    let text: String?
    var placeholder = "未设置快捷键"

    var body: some View {
        if let text, !text.isEmpty {
            Text(text)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(.background.opacity(0.9), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.primary.opacity(0.16))
                }
                .shadow(color: .black.opacity(0.06), radius: 0.5, y: 0.5)
                .accessibilityLabel("快捷键 " + text)
        } else {
            Text(placeholder).font(.caption).foregroundStyle(.tertiary)
        }
    }
}

/// Grouped card used by every settings page. Optional header, then rows separated by inset dividers.
struct SettingsCard<Content: View>: View {
    var title: String? = nil
    var caption: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if title != nil || caption != nil {
                VStack(alignment: .leading, spacing: 2) {
                    if let title {
                        Text(title).font(.system(size: 13, weight: .semibold))
                    }
                    if let caption {
                        Text(caption).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 13).padding(.bottom, 6)
            }
            content
        }
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.78))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.primary.opacity(0.08))
        }
    }
}

/// One label/control line inside a `SettingsCard`.
struct SettingsRow<Control: View>: View {
    let title: String
    var caption: String? = nil
    var symbol: String? = nil
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13))
                if let caption {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .frame(minHeight: 40)
    }
}

struct SettingsDivider: View {
    var body: some View { Divider().padding(.leading, 16) }
}

/// Page hero: identity tile, one-line value proposition, the primary actions and the bound shortcut.
struct SettingsHero<Actions: View, Footer: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let caption: String
    var shortcut: String? = nil
    @ViewBuilder var actions: Actions
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                SymbolTile(symbol: symbol, tint: tint, size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(title).font(.system(size: 17, weight: .semibold))
                        ShortcutBadge(text: shortcut, placeholder: "")
                    }
                    Text(caption).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) { actions }
            footer
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.82))
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [tint.opacity(0.13), tint.opacity(0.02)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(tint.opacity(0.18))
        }
    }
}

extension SettingsHero where Footer == EmptyView {
    init(symbol: String, tint: Color, title: String, caption: String, shortcut: String? = nil,
         @ViewBuilder actions: () -> Actions) {
        self.init(symbol: symbol, tint: tint, title: title, caption: caption, shortcut: shortcut,
                  actions: actions, footer: { EmptyView() })
    }
}

/// Inline status / guidance line with an optional pair of permission buttons.
struct SettingsNotice: View {
    let text: String
    var tone: Color = .secondary
    var symbol = "info.circle"

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
        }
        .font(.callout)
        .foregroundStyle(tone)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// Compact numbered step used for short "how it works" explanations.
struct SettingsStep: View {
    let index: Int
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(index)")
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .background(.primary.opacity(0.07), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
}

enum FeatureTint {
    static let capture = Color(red: 0.20, green: 0.47, blue: 0.96)
    static let recording = Color(red: 0.92, green: 0.26, blue: 0.27)
    static let ocr = Color(red: 0.49, green: 0.36, blue: 0.93)
    static let window = Color(red: 0.15, green: 0.64, blue: 0.60)
    static let input = Color(red: 0.95, green: 0.56, blue: 0.15)
    static let file = Color(red: 0.36, green: 0.55, blue: 0.80)
    static let device = Color(red: 0.45, green: 0.50, blue: 0.56)
}
