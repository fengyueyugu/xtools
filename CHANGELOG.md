# Changelog

All notable changes to XTools are documented in this file.

## [0.4.1] - 2026-12-16

### Added
- **Multi-version macOS & SDK Compatibility (macOS 13.0 – macOS 27)**:
  - Lowered minimum deployment target from macOS 14.0 to **macOS 13.0 (Ventura)** across the main app, Finder extension, and native helpers.
  - Added unified build/environment detector (`Scripts/build-config.sh`) and centralized Swift source manifest (`Scripts/sources.sh`) supporting **macOS 13 / 14 / 15 / 26 / 27 SDKs** via explicit compile-time capability flags (`XTOOLS_SDK_MACOS_*`).
  - Added build-time optional module pruning & automatic graceful degradation (`--min-macos`, `--without-gestures`, `--without-fans`, `--without-finder`, `--strict`). Machines without Rust 1.85+ automatically build XTools with Trackpad Gestures cleanly disabled instead of failing compilation.
  - Added `Core/Compatibility/` (`XToolsCapabilities`, `XToolsAppKitCompat`, `SwiftUICompatibility`, `XToolsScreenCaptureCompat`), including a ScreenCaptureKit `SCStream` single-frame screenshot fallback for macOS 13 and native fallbacks for Liquid Glass (`NSVisualEffectView` / `.regularMaterial`), `ContentUnavailableView`, `.onChange`, `.onKeyPress`, `NSCursor.FrameResizePosition`, and `NSMenuItem.sectionHeader`.
  - Added a **系统兼容与构建能力** diagnostic card in Settings showing runtime macOS version, build SDK, deployment target, and active/degraded modules.
- **Open-Source Community Infrastructure**:
  - Added MIT `LICENSE`, `CONTRIBUTING.md`, `SECURITY.md`, `CHANGELOG.md`, `docs/ARCHITECTURE.md`, `.editorconfig`, GitHub Issue/PR templates, and `.github/workflows/ci.yml`.
  - Added automated 5-tier simulated SDK (13/14/15/26/27) + feature-pruning compile matrix checks into `./test.sh`.

### Changed
- **Layered Architecture & Code Organization**:
  - Introduced `Core/Compatibility/` and `Core/DesignSystem/` for cross-module infrastructure and design tokens.
  - Reorganized 45 flat files under `App/` into domain packages: `App/Shell/`, `App/MenuBar/`, `App/Shelf/`, `App/Plugins/`, `App/Updates/`, `App/Configuration/`, and `App/Settings/`.
  - Decomposed the largest multi-responsibility files (`App/Shell/main.swift`, `WindowGather/WindowGatherController.swift`, `Screenshots/AreaCaptureEditor.swift`, `Selection/SelectionCopyController.swift`, `Screenshots/ScreenshotTool.swift`) into focused, maintainable extensions and view files.
  - Updated `Scripts/install.sh`, `Scripts/SourceUpdate/package.py`, and `Scripts/SourceUpdate/XTools-Upgrade.command` to support macOS 13+ and optional Finder extension builds.

## [0.3.3] - 2026-12-15
- Added custom local audio ringtones (MP3/M4A/WAV/AIFF/CAF) with native background playback for user reminder plugins.

## [0.3.2] - 2026-12-15
- Fixed online updater version parsing to support cross-major upgrades and `.0` patch releases (e.g., `0.4.0`, `1.0.0`).

## [0.3.1] - 2026-12-15
- Added local user web plugins (AI prompt generator, hot installation, management UI) and empty-hand pointer shake quick menu.

## [0.2.28] - 2026-12-14
- Fixed titlebar glass continuity in gesture test and Finder transfer result windows (PR #1).
