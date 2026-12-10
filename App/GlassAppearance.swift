import AppKit
import SwiftUI

enum WorkbenchColors {
    static func accent(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 1.0, green: 0.69, blue: 0.51) : Color(red: 0.63, green: 0.22, blue: 0.12)
    }

    static func controlTint(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.56, green: 0.25, blue: 0.16) : accent(for: scheme)
    }
}

struct WorkbenchSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    var radius: CGFloat = 16
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .background {
                if opaque {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                } else if #available(macOS 26.0, *) {
                    shape.fill(.clear).glassEffect(.regular.tint(tint), in: shape)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                } else {
                    shape.fill(.regularMaterial)
                }
            }
            .overlay {
                shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.27 : 0.10))
                    .allowsHitTesting(false)
            }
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
        if #available(macOS 26.0, *), !opaque {
            if prominent { content.buttonStyle(.glassProminent) }
            else { content.buttonStyle(.glass) }
        } else if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

extension View {
    func workbenchGlassButton(prominent: Bool = false) -> some View {
        modifier(GlassButtonTreatment(prominent: prominent))
    }
}

struct WorkbenchBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if opaque {
            Color(nsColor: .windowBackgroundColor)
        } else {
            ZStack {
                WindowVibrancy()
                LinearGradient(colors: wash, startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }

    private var wash: [Color] {
        if scheme == .dark {
            return [Color(red: 0.18, green: 0.15, blue: 0.14).opacity(0.70),
                    Color(red: 0.10, green: 0.14, blue: 0.17).opacity(0.60), .clear]
        }
        return [Color(red: 0.96, green: 0.87, blue: 0.80).opacity(0.56),
                Color(red: 0.88, green: 0.94, blue: 0.96).opacity(0.52), .clear]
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
    window.titlebarAppearsTransparent = true
    window.titlebarSeparatorStyle = .none
    window.isOpaque = false
    window.backgroundColor = .clear
}
