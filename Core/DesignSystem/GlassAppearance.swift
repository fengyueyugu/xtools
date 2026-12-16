import AppKit
import SwiftUI

enum WorkbenchColors {
    static func accent(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 1.0, green: 0.69, blue: 0.51) : Color(red: 0.63, green: 0.22, blue: 0.12)
    }

    static func controlTint(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.56, green: 0.25, blue: 0.16) : accent(for: scheme)
    }

    static func action(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.29, green: 0.46, blue: 0.82) : Color(red: 0.18, green: 0.34, blue: 0.72)
    }

    static func success(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.48, green: 0.88, blue: 0.64) : Color(red: 0.08, green: 0.41, blue: 0.25)
    }

    static func attention(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 1, green: 0.77, blue: 0.43) : Color(red: 0.57, green: 0.32, blue: 0.05)
    }

    static func secondaryText(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        let opacity: Double
        if contrast == .increased {
            opacity = scheme == .dark ? 0.90 : 0.86
        } else {
            opacity = scheme == .dark ? 0.78 : 0.72
        }
        return Color(nsColor: .labelColor).opacity(opacity)
    }

    static func tertiaryText(for scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        let opacity: Double
        if contrast == .increased {
            opacity = scheme == .dark ? 0.72 : 0.68
        } else {
            opacity = scheme == .dark ? 0.56 : 0.50
        }
        return Color(nsColor: .labelColor).opacity(opacity)
    }
}

enum WorkbenchSurfaceProminence {
    case standard
    case floating
}

struct WorkbenchSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    var radius: CGFloat = 16
    var tint: Color? = nil
    var prominence: WorkbenchSurfaceProminence = .standard

    private var scrimOpacity: Double {
        switch (prominence, scheme == .dark, contrast == .increased) {
        case (.standard, false, false): 0.44
        case (.standard, true, false): 0.36
        case (.standard, false, true): 0.62
        case (.standard, true, true): 0.54
        case (.floating, false, false): 0.58
        case (.floating, true, false): 0.50
        case (.floating, false, true): 0.74
        case (.floating, true, true): 0.68
        }
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .background {
                if opaque {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                } else {
                    surfaceFill(shape: shape)
                }
            }
            .overlay {
                shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.28 : 0.13))
                    .allowsHitTesting(false)
            }
    }

    @ViewBuilder
    private func surfaceFill(shape: RoundedRectangle) -> some View {
        #if XTOOLS_SDK_MACOS_26 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.2))
        if #available(macOS 26.0, *) {
            ZStack {
                shape.fill(.clear).glassEffect(.regular.tint(tint), in: shape)
                shape.fill(Color(nsColor: .windowBackgroundColor).opacity(scrimOpacity))
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        } else {
            materialFill(shape: shape)
        }
        #else
        materialFill(shape: shape)
        #endif
    }

    private func materialFill(shape: RoundedRectangle) -> some View {
        ZStack {
            shape.fill(.regularMaterial)
            shape.fill(Color(nsColor: .windowBackgroundColor).opacity(scrimOpacity * 0.55))
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct WorkbenchPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background { RoundedRectangle(cornerRadius: 9).fill(.primary.opacity(hovered ? 0.055 : 0)) }
            .onHover { hovered = $0 }
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(reduceMotion || !configuration.isPressed ? 1 : 0.985)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

private struct GlassButtonTreatment: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    let prominent: Bool

    func body(content: Content) -> some View {
        #if XTOOLS_SDK_MACOS_26 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.2))
        if #available(macOS 26.0, *), !opaque {
            if prominent { content.buttonStyle(.glassProminent) }
            else { content.buttonStyle(.glass) }
        } else if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
        #else
        if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
        #endif
    }
}

private struct WorkbenchTextTone: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let tertiary: Bool

    func body(content: Content) -> some View {
        content.foregroundStyle(
            tertiary
                ? WorkbenchColors.tertiaryText(for: scheme, contrast: contrast)
                : WorkbenchColors.secondaryText(for: scheme, contrast: contrast)
        )
    }
}

private struct WorkbenchActionTreatment: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let primary: Bool

    func body(content: Content) -> some View {
        content.workbenchGlassButton(prominent: primary)
            .tint(primary ? WorkbenchColors.action(for: scheme) : Color(nsColor: .labelColor))
    }
}

extension View {
    func workbenchGlassButton(prominent: Bool = false) -> some View {
        modifier(GlassButtonTreatment(prominent: prominent))
    }

    func workbenchActionButton(primary: Bool = false) -> some View {
        modifier(WorkbenchActionTreatment(primary: primary))
    }

    func workbenchSecondaryText() -> some View {
        modifier(WorkbenchTextTone(tertiary: false))
    }

    func workbenchTertiaryText() -> some View {
        modifier(WorkbenchTextTone(tertiary: true))
    }
}

struct WorkbenchBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if opaque {
            Color(nsColor: .windowBackgroundColor)
        } else {
            ZStack {
                WindowVibrancy()
                Color(nsColor: .windowBackgroundColor).opacity(baseVeilOpacity)
                LinearGradient(colors: wash, startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }

    private var baseVeilOpacity: Double {
        if contrast == .increased {
            return scheme == .dark ? 0.50 : 0.56
        }
        return scheme == .dark ? 0.24 : 0.30
    }

    private var wash: [Color] {
        if scheme == .dark {
            return [Color(red: 0.18, green: 0.15, blue: 0.14).opacity(0.68),
                    Color(red: 0.10, green: 0.14, blue: 0.17).opacity(0.58),
                    Color(nsColor: .windowBackgroundColor).opacity(0.36)]
        }
        return [Color(red: 0.96, green: 0.87, blue: 0.80).opacity(0.54),
                Color(red: 0.88, green: 0.94, blue: 0.96).opacity(0.50),
                Color(nsColor: .windowBackgroundColor).opacity(0.40)]
    }
}

private struct WindowVibrancy: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

@MainActor func configureGlassWindow(_ window: NSWindow) {
    if window.styleMask.contains(.titled) {
        window.styleMask.insert(.fullSizeContentView)
    }
    window.titlebarAppearsTransparent = true
    window.titlebarSeparatorStyle = .none
    window.isOpaque = false
    window.backgroundColor = .clear
}
