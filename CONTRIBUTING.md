# Contributing to XTools

感谢关注并参与 XTools 开源共建！本文说明开发环境、兼容性规范、代码组织与提交流程。

## 开发环境要求

- **操作系统**：macOS 13.0 (Ventura) 或更高版本
- **编译工具链**：Xcode 或 Command Line Tools（支持 macOS 13 / 14 / 15 / 26 / 27 SDK）
- **Python 3**：用于构建打包与校验脚本
- **Rust 1.85+（可选）**：仅在启用「触控板手势」核心（`Gestures/Core`）时需要；未安装时 `./build.sh` 会自动降级禁用手势模块并正常构建其余全部功能。

## 构建与裁剪参数

```sh
# 默认构建（最低支持 macOS 13.0，自动探测 SDK 与工具链）
./build.sh

# 查看当前机器的 SDK、部署目标与功能裁剪矩阵
./build.sh --help

# 显式裁剪可选模块或指定最低系统版本
./build.sh --min-macos 13.0 --without-gestures
./build.sh --without-fans --without-finder

# 严格模式（缺少可选工具链如 Rust 时直接报错，不自动降级）
./build.sh --strict

# 安装到 ~/Applications/XTools.app
./Scripts/install.sh
```

## 测试与门禁

提交 PR 前请确保核心门禁全部通过：

```sh
# 1. 核心门禁（Rust fmt/test/clippy + macOS 13–27 模拟 SDK 编译矩阵 + 模块单测）
./test.sh

# 2. 工作流与体验回归测试
./Scripts/verify-workflows.sh

# 3. 验证构建与离线归档打包
./build.sh
bash Scripts/FirstInstallTests/archive.sh
```

## 兼容性编码铁律

XTools 要求**同一套源码**在 macOS 13–27 SDK 上均可无警告编译通过（`-warnings-as-errors`），并在 macOS 13.0+ 稳定运行：

1. **禁止在业务代码中裸写高版本 SDK 符号**：所有 macOS 14 / 15 / 26 / 27 专属 API（如 Liquid Glass、`NSGlassEffectView`、`SCScreenshotManager`、`NSCursor.FrameResizePosition`、`NSMenuItem.preferredImageVisibility` 等）必须通过 `Core/Compatibility/` 封装，并使用 `XTOOLS_SDK_MACOS_*` 宏与 `#available` 双重守卫。
2. **禁止破坏可选模块裁剪**：新增与 `Gestures`、`Fans`、`Finder` 耦合的入口时，先通过 `XToolsCapabilities.isBuilt(...)` 检查并保证裁剪编译（`--without-gestures --without-fans --without-finder`）无警告通过。
3. **遵循领域目录归属**：跨模块基础设施放 `Core/`，宿主壳层按领域归入 `App/{Shell,MenuBar,Shelf,Plugins,Updates,Configuration,Settings}/`，独立功能放对应顶层模块目录。详见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## 提交与 PR 规范

- 使用 [Conventional Commits](https://www.conventionalcommits.org/)：`feat(scope): ...`、`fix(scope): ...`、`refactor(scope): ...`、`docs(scope): ...`、`test(scope): ...`、`chore(scope): ...`。
- 保持单次 PR 聚焦单一主题；新增能力或修复 Bug 时附带可复现的自动化测试。
- 涉及权限、私有框架或跨模块重构时，请在 PR 描述中明确标注「已验证范围」与「待真机确认项」。
