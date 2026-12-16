import AppKit
import SwiftUI

// MARK: - onChange compatibility (macOS 13 & macOS 14+)

private struct CompatOnChangeModifier<Value: Equatable>: ViewModifier {
    let value: Value
    let initial: Bool
    let action: (Value, Value) -> Void
    @State private var previous: Value

    init(value: Value, initial: Bool = false, action: @escaping (Value, Value) -> Void) {
        self.value = value
        self.initial = initial
        self.action = action
        _previous = State(initialValue: value)
    }

    func body(content: Content) -> some View {
        #if XTOOLS_SDK_MACOS_14 || (!XTOOLS_SDK_EXPLICIT && compiler(>=5.9))
        if #available(macOS 14.0, *) {
            content.onChange(of: value, initial: initial) { oldValue, newValue in
                action(oldValue, newValue)
            }
        } else {
            legacyBody(content)
        }
        #else
        legacyBody(content)
        #endif
    }

    @available(macOS, deprecated: 14.0)
    private func legacyBody(_ content: Content) -> some View {
        content
            .onAppear {
                if initial { action(value, value) }
            }
            .onChange(of: value) { newValue in
                let oldValue = previous
                previous = newValue
                action(oldValue, newValue)
            }
    }
}

// MARK: - Focus effect & Key press compatibility (macOS 13 & macOS 14+)

private struct CompatFocusEffectDisabledModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if XTOOLS_SDK_MACOS_14 || (!XTOOLS_SDK_EXPLICIT && compiler(>=5.9))
        if #available(macOS 14.0, *) {
            content.focusEffectDisabled()
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// Bridges local key presses (`upArrow`, `downArrow`, `space`) so views work identically
/// on macOS 14+ (`.onKeyPress`) and macOS 13 (`NSEvent` local monitor).
private struct CompatLocalKeyMonitorModifier: ViewModifier {
    let keyCodes: Set<UInt16>
    let handler: (UInt16) -> Bool
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard keyCodes.contains(event.keyCode) else { return event }
                    return handler(event.keyCode) ? nil : event
                }
            }
            .onDisappear {
                if let monitor {
                    NSEvent.removeMonitor(monitor)
                    self.monitor = nil
                }
            }
    }
}

private struct CompatArrowKeysModifier: ViewModifier {
    let onDown: () -> Void
    let onUp: () -> Void

    func body(content: Content) -> some View {
        #if XTOOLS_SDK_MACOS_14 || (!XTOOLS_SDK_EXPLICIT && compiler(>=5.9))
        if #available(macOS 14.0, *) {
            content
                .onKeyPress(.downArrow) { onDown(); return .handled }
                .onKeyPress(.upArrow) { onUp(); return .handled }
        } else {
            content.modifier(CompatLocalKeyMonitorModifier(keyCodes: [125, 126]) { code in
                if code == 125 { onDown(); return true }
                if code == 126 { onUp(); return true }
                return false
            })
        }
        #else
        content.modifier(CompatLocalKeyMonitorModifier(keyCodes: [125, 126]) { code in
            if code == 125 { onDown(); return true }
            if code == 126 { onUp(); return true }
            return false
        })
        #endif
    }
}

private struct CompatSpaceKeyModifier: ViewModifier {
    let onSpace: () -> Bool

    func body(content: Content) -> some View {
        #if XTOOLS_SDK_MACOS_14 || (!XTOOLS_SDK_EXPLICIT && compiler(>=5.9))
        if #available(macOS 14.0, *) {
            content.onKeyPress(.space) {
                onSpace() ? .handled : .ignored
            }
        } else {
            content.modifier(CompatLocalKeyMonitorModifier(keyCodes: [49]) { _ in
                onSpace()
            })
        }
        #else
        content.modifier(CompatLocalKeyMonitorModifier(keyCodes: [49]) { _ in
            onSpace()
        })
        #endif
    }
}

extension View {
    /// macOS 13–27 compatible `onChange` accepting `(oldValue, newValue)` and optional `initial`.
    func xtoolsOnChange<Value: Equatable>(
        of value: Value,
        initial: Bool = false,
        perform action: @escaping (_ oldValue: Value, _ newValue: Value) -> Void
    ) -> some View {
        modifier(CompatOnChangeModifier(value: value, initial: initial, action: action))
    }

    /// macOS 13–27 compatible `focusEffectDisabled()`.
    func xtoolsFocusEffectDisabled() -> some View {
        modifier(CompatFocusEffectDisabledModifier())
    }

    /// macOS 13–27 compatible Up/Down arrow navigation.
    func xtoolsOnVerticalArrows(down: @escaping () -> Void, up: @escaping () -> Void) -> some View {
        modifier(CompatArrowKeysModifier(onDown: down, onUp: up))
    }

    /// macOS 13–27 compatible Space key action (returns `true` if handled).
    func xtoolsOnSpaceKey(_ action: @escaping () -> Bool) -> some View {
        modifier(CompatSpaceKeyModifier(onSpace: action))
    }
}

// MARK: - Empty state view (macOS 13 fallback for ContentUnavailableView)

struct XToolsEmptyStateView<Actions: View>: View {
    let title: String
    let systemImage: String
    let description: String?
    private let actions: Actions

    init(
        _ title: String,
        systemImage: String,
        description: String? = nil,
        @ViewBuilder actions: () -> Actions
    ) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
        self.actions = actions()
    }

    var body: some View {
        #if XTOOLS_SDK_MACOS_14 || (!XTOOLS_SDK_EXPLICIT && compiler(>=5.9))
        if #available(macOS 14.0, *) {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                if let description { Text(description) }
            } actions: {
                actions
            }
        } else {
            legacyBody
        }
        #else
        legacyBody
        #endif
    }

    private var legacyBody: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 32, weight: .regular))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            if let description {
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }
            actions
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

extension XToolsEmptyStateView where Actions == EmptyView {
    init(_ title: String, systemImage: String, description: String? = nil) {
        self.init(title, systemImage: systemImage, description: description) {
            EmptyView()
        }
    }
}

// MARK: - Disabled feature placeholder view

struct XToolsDisabledFeatureView: View {
    let feature: XToolsOptionalFeature

    var body: some View {
        XToolsEmptyStateView(
            "\(feature.title)在当前构建中已禁用",
            systemImage: "slider.horizontal.3",
            description: (XToolsCapabilities.disabledReason(for: feature) ?? "") + "\n" + feature.buildHint
        )
        .frame(minHeight: 260)
    }
}
