import Foundation

/// Optional subsystems that can be enabled or disabled at build time so XTools
/// builds cleanly on older macOS SDKs or machines without optional toolchains.
enum XToolsOptionalFeature: String, CaseIterable, Identifiable {
    case gestures
    case fans
    case finder

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gestures: return "触控板手势"
        case .fans: return "风扇控制"
        case .finder: return "Finder 扩展"
        }
    }

    var buildHint: String {
        switch self {
        case .gestures: return "安装 Rust 1.85+ 并运行 ./build.sh 重新构建即可启用。"
        case .fans: return "移除 --without-fans 参数并运行 ./build.sh 重新构建即可启用。"
        case .finder: return "移除 --without-finder 参数并运行 ./build.sh 重新构建即可启用。"
        }
    }
}

struct XToolsCapabilityRow: Identifiable {
    let id: String
    let title: String
    let status: String
    let detail: String
    let active: Bool
}

/// Compile-time SDK capability and runtime macOS version matrix.
///
/// When built via `Scripts/build-config.sh`, `XTOOLS_SDK_EXPLICIT` is defined and
/// exact `XTOOLS_SDK_MACOS_*` flags reflect `xcrun --show-sdk-version`.
/// When compiled directly by standalone `swiftc` invocations without `build-config.sh`,
/// Swift compiler version heuristics provide safe defaults.
enum XToolsCapabilities {
    // MARK: - Build-time SDK tier

    static let compiledSDKMajor: Int = {
        #if XTOOLS_SDK_MACOS_27 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.4))
        return 27
        #elseif XTOOLS_SDK_MACOS_26 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.2))
        return 26
        #elseif XTOOLS_SDK_MACOS_15 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.0))
        return 15
        #elseif XTOOLS_SDK_MACOS_14 || (!XTOOLS_SDK_EXPLICIT && compiler(>=5.9))
        return 14
        #else
        return 13
        #endif
    }()

    static var compiledSDKLabel: String {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "XToolsBuildSDK") as? String, !raw.isEmpty {
            return "macOS \(raw) SDK"
        }
        return "macOS \(compiledSDKMajor) SDK"
    }

    static var minimumSystemLabel: String {
        if let raw = Bundle.main.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String, !raw.isEmpty {
            return "macOS \(raw)+"
        }
        return "macOS 13.0+"
    }

    static var runtimeOSVersion: OperatingSystemVersion {
        ProcessInfo.processInfo.operatingSystemVersion
    }

    static var runtimeOSLabel: String {
        let v = runtimeOSVersion
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    // MARK: - Optional feature compilation flags

    static var isGesturesBuilt: Bool {
        #if XTOOLS_DISABLE_GESTURES
        return false
        #else
        return true
        #endif
    }

    static var isFansBuilt: Bool {
        #if XTOOLS_DISABLE_FANS
        return false
        #else
        return true
        #endif
    }

    static var isFinderBuilt: Bool {
        #if XTOOLS_DISABLE_FINDER
        return false
        #else
        return true
        #endif
    }

    static func isBuilt(_ feature: XToolsOptionalFeature) -> Bool {
        switch feature {
        case .gestures: return isGesturesBuilt
        case .fans: return isFansBuilt
        case .finder: return isFinderBuilt
        }
    }

    static func disabledReason(for feature: XToolsOptionalFeature) -> String? {
        guard !isBuilt(feature) else { return nil }
        switch feature {
        case .gestures:
            return "当前构建未包含触控板手势识别器（通常因构建环境缺少 Rust 1.85+ 或使用了 --without-gestures）。"
        case .fans:
            return "当前构建已通过 --without-fans 禁用 SMC 风扇控制组件。"
        case .finder:
            return "当前构建已通过 --without-finder 禁用 Finder 右键扩展组件。"
        }
    }

    // MARK: - Runtime + SDK hybrid capabilities

    static var supportsLiquidGlass: Bool {
        #if XTOOLS_SDK_MACOS_26 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.2))
        if #available(macOS 26.0, *) { return true }
        #endif
        return false
    }

    static var supportsNativeMenuBarOverflow: Bool {
        #if XTOOLS_SDK_MACOS_27 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.4))
        if #available(macOS 27.0, *) { return true }
        #endif
        return false
    }

    static var supportsSCScreenshotManager: Bool {
        #if XTOOLS_SDK_MACOS_14 || (!XTOOLS_SDK_EXPLICIT && compiler(>=5.9))
        if #available(macOS 14.0, *) { return true }
        #endif
        return false
    }

    static var supportsModernVideoExport: Bool {
        #if XTOOLS_SDK_MACOS_15 || (!XTOOLS_SDK_EXPLICIT && compiler(>=6.0))
        if #available(macOS 15.0, *) { return true }
        #endif
        return false
    }

    static var supportsNativeSpaceMove: Bool {
        if #available(macOS 26.4, *) { return true }
        return false
    }

    // MARK: - Human-readable diagnostic matrix (for Settings / About / Diagnostics)

    static var diagnosticRows: [XToolsCapabilityRow] {
        [
            XToolsCapabilityRow(
                id: "runtime",
                title: "运行环境与编译基线",
                status: runtimeOSLabel,
                detail: "编译使用 \(compiledSDKLabel)，最低运行要求 \(minimumSystemLabel)。",
                active: true
            ),
            XToolsCapabilityRow(
                id: "glass",
                title: "Liquid Glass 视觉材质",
                status: supportsLiquidGlass ? "已启用" : "兼容回退",
                detail: supportsLiquidGlass
                    ? "当前系统与 SDK 支持原生 Liquid Glass。"
                    : "已自动回退至原生毛玻璃（NSVisualEffectView / Material），界面功能不受影响。",
                active: supportsLiquidGlass
            ),
            XToolsCapabilityRow(
                id: "capture",
                title: "屏幕捕获引擎",
                status: supportsSCScreenshotManager ? "SCScreenshotManager" : "SCStream 兼容模式",
                detail: supportsSCScreenshotManager
                    ? "使用 macOS 14+ 原生截屏 API。"
                    : "当前在 macOS 13 兼容模式下通过 ScreenCaptureKit 单帧流抓取屏幕。",
                active: true
            ),
            XToolsCapabilityRow(
                id: "menubar",
                title: "系统菜单栏双箭头接管",
                status: supportsNativeMenuBarOverflow ? "原生联动" : "独立备用入口",
                detail: supportsNativeMenuBarOverflow
                    ? "macOS 27 支持探测并接管系统溢出双箭头。"
                    : "在 macOS 26 及更早系统上使用 XTools 菜单栏图标与顶部备用按钮。",
                active: supportsNativeMenuBarOverflow
            ),
            XToolsCapabilityRow(
                id: "gestures",
                title: "触控板手势",
                status: isGesturesBuilt ? "已编入" : "构建期已禁用",
                detail: isGesturesBuilt ? "包含原生 XToolsTouch 识别器。" : (disabledReason(for: .gestures) ?? ""),
                active: isGesturesBuilt
            ),
            XToolsCapabilityRow(
                id: "fans",
                title: "风扇控制",
                status: isFansBuilt ? "已编入" : "构建期已禁用",
                detail: isFansBuilt ? "包含 XToolsFan 与授权服务组件。" : (disabledReason(for: .fans) ?? ""),
                active: isFansBuilt
            ),
            XToolsCapabilityRow(
                id: "finder",
                title: "Finder 扩展",
                status: isFinderBuilt ? "已编入" : "构建期已禁用",
                detail: isFinderBuilt ? "包含 XToolsFinder.appex 扩展。" : (disabledReason(for: .finder) ?? ""),
                active: isFinderBuilt
            ),
        ]
    }
}
