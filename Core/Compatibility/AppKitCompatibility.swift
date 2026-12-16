import AppKit
import Foundation

/// Centralized AppKit compatibility shims spanning macOS 13–27 SDKs and runtimes.
/// Keeps all `#if XTOOLS_SDK_MACOS_*` compile guards out of feature business logic.
enum XToolsAppKitCompat {
    /// Activates the application on macOS 13 (legacy API) and macOS 14+ (modern API).
    static func activateApp(_ app: NSApplication? = nil) {
        let perform: @MainActor () -> Void = {
            let target = app ?? NSApplication.shared
            #if XTOOLS_SDK_MACOS_14 || (!XTOOLS_SDK_EXPLICIT && compiler(>=5.9))
            if #available(macOS 14.0, *) {
                target.activate()
                return
            }
            #endif
            target.activate(ignoringOtherApps: true)
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated(perform)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated(perform) }
        }
    }

    /// Creates a menu section header on macOS 14+, falling back to a disabled styled title item on macOS 13.
    @MainActor
    static func sectionHeader(title: String) -> NSMenuItem {
        #if XTOOLS_SDK_MACOS_14 || (!XTOOLS_SDK_EXPLICIT && compiler(>=5.9))
        if #available(macOS 14.0, *) {
            return NSMenuItem.sectionHeader(title: title)
        }
        #endif
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        return item
    }

    /// Ensures menu item symbol images remain visible on macOS 27+ while compiling cleanly on older SDKs.
    @MainActor
    static func applyPreferredImageVisibility(to item: NSMenuItem) {
        #if XTOOLS_SDK_MACOS_27 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.4))
        if #available(macOS 27.0, *) {
            item.preferredImageVisibility = .visible
        }
        #endif
    }

    /// Applies `.glass` bezel styling on macOS 26+ SDK/runtime when Reduce Transparency is off,
    /// falling back to borderless styling on older macOS / SDKs.
    @MainActor
    static func applySelectionButtonBezel(to button: NSButton, reduceTransparency: Bool) {
        #if XTOOLS_SDK_MACOS_26 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.2))
        if #available(macOS 26.0, *), !reduceTransparency {
            button.bezelStyle = .glass
            button.isBordered = true
            return
        }
        #endif
        button.isBordered = false
    }

    /// Creates a floating card backdrop surface:
    /// - Reduce Transparency -> opaque `NSBox`
    /// - macOS 26+ SDK & runtime -> `NSGlassEffectView`
    /// - macOS 13–15 (or older SDKs) -> `NSVisualEffectView(.popover)`
    @MainActor
    static func makeSurfaceBackdrop(
        frame: NSRect,
        cornerRadius: CGFloat,
        tintAlpha: CGFloat = 0.32
    ) -> NSView {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let opaque = NSBox(frame: frame)
            opaque.boxType = .custom
            opaque.borderWidth = 0
            opaque.fillColor = .windowBackgroundColor
            opaque.cornerRadius = cornerRadius
            return opaque
        }
        #if XTOOLS_SDK_MACOS_26 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.2))
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.cornerRadius = cornerRadius
            glass.tintColor = NSColor.windowBackgroundColor.withAlphaComponent(tintAlpha)
            return glass
        }
        #endif
        let effect = NSVisualEffectView(frame: frame)
        effect.material = .popover
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.masksToBounds = true
        return effect
    }

    /// Attaches a content container to a surface created by `makeSurfaceBackdrop`.
    @MainActor
    static func attachContent(_ content: NSView, toSurface surface: NSView) {
        #if XTOOLS_SDK_MACOS_26 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.2))
        if #available(macOS 26.0, *), let glass = surface as? NSGlassEffectView {
            glass.contentView = content
            return
        }
        #endif
        surface.addSubview(content)
    }

    /// Diagonal corner resize cursor on macOS 15+ SDK/runtime, falling back to `.crosshair` on older SDKs/OS.
    enum ResizeCorner {
        case topLeft, topRight, bottomLeft, bottomRight
    }

    static func frameResizeCursor(for corner: ResizeCorner) -> NSCursor {
        #if XTOOLS_SDK_MACOS_15 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.0))
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition
            switch corner {
            case .topLeft: position = .topLeft
            case .topRight: position = .topRight
            case .bottomLeft: position = .bottomLeft
            case .bottomRight: position = .bottomRight
            }
            return .frameResize(position: position, directions: .all)
        }
        #endif
        return .crosshair
    }
}
