#!/bin/bash
# Single source of truth for macOS SDK detection, deployment target selection,
# Swift/Clang compatibility flags, and optional subsystem capability flags.
#
# Usage (sourced by build.sh, test.sh, and module scripts):
#   source Scripts/build-config.sh
#   xtools_configure_build "$@"
#
# Supported flags / environment overrides:
#   --min-macos <13.0|14.0|...>   (env: XTOOLS_MIN_MACOS, default: 13.0)
#   --with-gestures               (require Rust >= 1.85 and build XToolsTouch)
#   --without-gestures            (disable Trackpad Gestures module; no Rust required)
#   --with-fans / --without-fans  (toggle SMC Fan Control helper & service)
#   --with-finder / --without-finder (toggle FinderSync extension)
#   --strict                      (fail instead of auto-degrading missing optional tools)
#   --summary                     (print resolved compatibility & feature matrix)
#
# Testing override:
#   XTOOLS_SIMULATE_SDK_MAJOR=<13|14|15|26|27>  Simulate compiling against an older SDK.

xtools_semver_ge() {
    local lhs="$1" rhs="$2"
    local l1 l2 l3 r1 r2 r3
    IFS='.' read -r l1 l2 l3 <<< "${lhs%%-*}"
    IFS='.' read -r r1 r2 r3 <<< "${rhs%%-*}"
    l1=${l1:-0}; l2=${l2:-0}; l3=${l3:-0}
    r1=${r1:-0}; r2=${r2:-0}; r3=${r3:-0}
    if (( l1 != r1 )); then (( l1 > r1 )); return; fi
    if (( l2 != r2 )); then (( l2 > r2 )); return; fi
    (( l3 >= r3 ))
}

xtools_detect_rust() {
    if ! command -v "${CARGO:-cargo}" >/dev/null 2>&1; then
        export PATH="$PATH:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin"
    fi
    if ! command -v "${CARGO:-cargo}" >/dev/null 2>&1 && test -x "$HOME/Library/Caches/XToolsBuild/rust/bin/cargo"; then
        export PATH="$HOME/Library/Caches/XToolsBuild/rust/bin:$PATH"
    fi
    XTOOLS_RUST_VERSION=""
    XTOOLS_RUST_OK=0
    if command -v "${CARGO:-cargo}" >/dev/null 2>&1 && command -v rustc >/dev/null 2>&1; then
        XTOOLS_RUST_VERSION=$(rustc --version 2>/dev/null | awk '{print $2}' || true)
        if [[ -n "$XTOOLS_RUST_VERSION" ]] && xtools_semver_ge "$XTOOLS_RUST_VERSION" "1.85.0"; then
            XTOOLS_RUST_OK=1
        fi
    fi
    export XTOOLS_RUST_VERSION XTOOLS_RUST_OK
}

xtools_configure_build() {
    local req_min="${XTOOLS_MIN_MACOS:-13.0}"
    local gestures_mode="${XTOOLS_GESTURES_MODE:-auto}" # auto | on | off
    local fans_mode="${XTOOLS_FANS_MODE:-on}"           # on | off
    local finder_mode="${XTOOLS_FINDER_MODE:-on}"       # on | off
    local strict="${XTOOLS_STRICT_BUILD:-0}"
    local show_summary=0

    XTOOLS_REMAINING_ARGS=()
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --min-macos)
                [[ $# -ge 2 ]] || { echo "缺少参数：--min-macos <版本>" >&2; return 2; }
                req_min="$2"; shift 2 ;;
            --with-gestures) gestures_mode="on"; shift ;;
            --without-gestures) gestures_mode="off"; shift ;;
            --with-fans) fans_mode="on"; shift ;;
            --without-fans) fans_mode="off"; shift ;;
            --with-finder) finder_mode="on"; shift ;;
            --without-finder) finder_mode="off"; shift ;;
            --strict) strict=1; shift ;;
            --summary) show_summary=1; shift ;;
            *) XTOOLS_REMAINING_ARGS+=("$1"); shift ;;
        esac
    done

    # 1. Detect active macOS SDK version (allow simulation for matrix verification).
    local real_sdk
    real_sdk=$(xcrun --show-sdk-version --sdk macosx 2>/dev/null || echo "14.0")
    local effective_sdk="$real_sdk"
    if [[ -n "${XTOOLS_SIMULATE_SDK_MAJOR:-}" ]]; then
        effective_sdk="${XTOOLS_SIMULATE_SDK_MAJOR}.0"
    fi
    local sdk_major="${effective_sdk%%.*}"
    [[ "$sdk_major" =~ ^[0-9]+$ ]] || sdk_major=14

    if (( sdk_major < 13 )); then
        echo "错误：当前 macOS SDK ($effective_sdk) 低于最低要求 macOS 13.0 SDK。" >&2
        return 1
    fi

    # Validate & clamp deployment target: >= 13.0 and <= effective SDK major.
    if ! [[ "$req_min" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
        echo "错误：无效的 --min-macos 版本号：$req_min" >&2
        return 2
    fi
    local min_major="${req_min%%.*}"
    if (( min_major < 13 )); then
        echo "警告：XTools 最低运行系统为 macOS 13.0，已自动提升部署目标 $req_min -> 13.0。" >&2
        req_min="13.0"
        min_major=13
    fi
    if (( min_major > sdk_major )); then
        echo "警告：部署目标 ($req_min) 高于当前 SDK ($effective_sdk)，已自动调整为 ${sdk_major}.0。" >&2
        req_min="${sdk_major}.0"
    fi
    [[ "$req_min" == *.* ]] || req_min="${req_min}.0"

    export XTOOLS_SDK_VERSION="$effective_sdk"
    export XTOOLS_REAL_SDK_VERSION="$real_sdk"
    export XTOOLS_SDK_MAJOR="$sdk_major"
    export XTOOLS_MIN_MACOS="$req_min"
    export MACOSX_DEPLOYMENT_TARGET="$req_min"
    export XTOOLS_ARCH="${XTOOLS_ARCH:-$(uname -m)}"
    export XTOOLS_TARGET="${XTOOLS_ARCH}-apple-macos${req_min}"
    export XTOOLS_CLANG_MIN_FLAG="-mmacosx-version-min=${req_min}"

    # 2. Detect optional toolchain dependencies & resolve feature flags.
    xtools_detect_rust
    XTOOLS_ENABLE_GESTURES=1
    XTOOLS_GESTURES_REASON=""
    if [[ "$gestures_mode" == "off" ]]; then
        XTOOLS_ENABLE_GESTURES=0
        XTOOLS_GESTURES_REASON="构建参数 --without-gestures 已显式禁用"
    elif [[ "$XTOOLS_RUST_OK" != "1" ]]; then
        if [[ "$gestures_mode" == "on" || "$strict" == "1" ]]; then
            echo "错误：构建触控板手势识别器需要 Rust 1.85+ 与 Cargo（当前：${XTOOLS_RUST_VERSION:-未安装}）。" >&2
            echo "提示：安装 Rust 1.85+，或使用 ./build.sh --without-gestures 跳过手势模块构建。" >&2
            return 1
        fi
        XTOOLS_ENABLE_GESTURES=0
        if [[ -n "$XTOOLS_RUST_VERSION" ]]; then
            XTOOLS_GESTURES_REASON="本机 Rust 版本为 ${XTOOLS_RUST_VERSION}（需要 >= 1.85），已自动禁用触控板手势模块"
        else
            XTOOLS_GESTURES_REASON="未检测到 Rust/Cargo 工具链，已自动禁用触控板手势模块"
        fi
    fi

    XTOOLS_ENABLE_FANS=1
    XTOOLS_FANS_REASON=""
    if [[ "$fans_mode" == "off" ]]; then
        XTOOLS_ENABLE_FANS=0
        XTOOLS_FANS_REASON="构建参数 --without-fans 已显式禁用"
    fi

    XTOOLS_ENABLE_FINDER=1
    XTOOLS_FINDER_REASON=""
    if [[ "$finder_mode" == "off" ]]; then
        XTOOLS_ENABLE_FINDER=0
        XTOOLS_FINDER_REASON="构建参数 --without-finder 已显式禁用"
    fi

    export XTOOLS_ENABLE_GESTURES XTOOLS_GESTURES_REASON
    export XTOOLS_ENABLE_FANS XTOOLS_FANS_REASON
    export XTOOLS_ENABLE_FINDER XTOOLS_FINDER_REASON

    # 3. Compose Swift conditional compilation flags.
    XTOOLS_SWIFT_COMPAT_FLAGS=("-D" "XTOOLS_SDK_EXPLICIT")
    if (( sdk_major >= 14 )); then XTOOLS_SWIFT_COMPAT_FLAGS+=("-D" "XTOOLS_SDK_MACOS_14"); fi
    if (( sdk_major >= 15 )); then XTOOLS_SWIFT_COMPAT_FLAGS+=("-D" "XTOOLS_SDK_MACOS_15"); fi
    if (( sdk_major >= 26 )); then XTOOLS_SWIFT_COMPAT_FLAGS+=("-D" "XTOOLS_SDK_MACOS_26"); fi
    if (( sdk_major >= 27 )); then XTOOLS_SWIFT_COMPAT_FLAGS+=("-D" "XTOOLS_SDK_MACOS_27"); fi

    if [[ "$XTOOLS_ENABLE_GESTURES" == "0" ]]; then XTOOLS_SWIFT_COMPAT_FLAGS+=("-D" "XTOOLS_DISABLE_GESTURES"); fi
    if [[ "$XTOOLS_ENABLE_FANS" == "0" ]]; then XTOOLS_SWIFT_COMPAT_FLAGS+=("-D" "XTOOLS_DISABLE_FANS"); fi
    if [[ "$XTOOLS_ENABLE_FINDER" == "0" ]]; then XTOOLS_SWIFT_COMPAT_FLAGS+=("-D" "XTOOLS_DISABLE_FINDER"); fi

    if [[ "$show_summary" == "1" ]]; then
        xtools_print_build_plan
    fi
}

xtools_print_build_plan() {
    local glass="禁用（需 macOS 26+ SDK，自动回退至原生毛玻璃材质）"
    (( XTOOLS_SDK_MAJOR >= 26 )) && glass="启用（macOS 26+ 运行时生效，低版本系统自动回退）"
    local overflow="禁用（需 macOS 27+ SDK，低版本使用独立备用入口）"
    (( XTOOLS_SDK_MAJOR >= 27 )) && overflow="启用（macOS 27+ 运行时生效）"
    local sc_shot="SCStream 单帧兼容回退（macOS 13 SDK）"
    (( XTOOLS_SDK_MAJOR >= 14 )) && sc_shot="SCScreenshotManager（macOS 14+）+ SCStream 兼容回退（macOS 13）"

    printf '环境与兼容配置：\n'
    printf '  - 目标架构与最低系统：%s（macOS %s+）\n' "$XTOOLS_TARGET" "$XTOOLS_MIN_MACOS"
    printf '  - 当前 macOS SDK：%s（真实 SDK：%s）\n' "$XTOOLS_SDK_VERSION" "$XTOOLS_REAL_SDK_VERSION"
    printf '  - 视觉材质 (Liquid Glass)：%s\n' "$glass"
    printf '  - 菜单栏原生双箭头接管：%s\n' "$overflow"
    printf '  - 区域截屏引擎：%s\n' "$sc_shot"
    printf '  - 触控板手势模块：%s%s\n' \
        "$([[ "$XTOOLS_ENABLE_GESTURES" == "1" ]] && echo "启用（Rust ${XTOOLS_RUST_VERSION}）" || echo "已禁用")" \
        "${XTOOLS_GESTURES_REASON:+ — $XTOOLS_GESTURES_REASON}"
    printf '  - 风扇控制模块：%s%s\n' \
        "$([[ "$XTOOLS_ENABLE_FANS" == "1" ]] && echo "启用" || echo "已禁用")" \
        "${XTOOLS_FANS_REASON:+ — $XTOOLS_FANS_REASON}"
    printf '  - Finder 扩展模块：%s%s\n' \
        "$([[ "$XTOOLS_ENABLE_FINDER" == "1" ]] && echo "启用" || echo "已禁用")" \
        "${XTOOLS_FINDER_REASON:+ — $XTOOLS_FINDER_REASON}"
}
