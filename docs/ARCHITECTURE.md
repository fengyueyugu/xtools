# XTools Architecture

XTools 是一套本地优先的原生 macOS 效率工具箱（Swift + AppKit + SwiftUI + Rust + C/Objective-C），围绕**低依赖、原生性能、跨版本兼容与最小权限隔离**设计。

## 1. 分层目录总览

```text
xtools/
├── Core/                         # 跨模块基础层（零业务依赖）
│   ├── Compatibility/            # macOS 13–27 SDK/OS 垫片与编译期能力注册表
│   │   ├── XToolsCapabilities.swift
│   │   ├── AppKitCompatibility.swift
│   │   ├── SwiftUICompatibility.swift
│   │   └── ScreenCaptureCompatibility.swift
│   └── DesignSystem/             # 色彩、玻璃/毛玻璃降级材质、工作台组件与品牌图标
│       ├── AppearancePreference.swift
│       ├── Brand.swift
│       ├── GlassAppearance.swift
│       └── WorkbenchStyle.swift
├── App/                          # 宿主应用层（按领域分包）
│   ├── Shell/                    # 入口、AppDelegate、工作台主壳、全局快捷命令与鼠标晃动菜单
│   ├── MenuBar/                  # 状态栏图标、刘海区溢出检测与 macOS 27 系统双箭头接管
│   ├── Shelf/                    # 持久化暂存架与原生 AppKit 多文件拖拽
│   ├── Plugins/                  # 本地网页插件运行时（WKWebView 沙箱、存储、提醒与音频）
│   ├── Updates/                  # 在线源码更新控制器、Sigstore 验签桥接与空闲更新守卫
│   ├── Configuration/            # 可携带配置导出、差异预览与可回滚事务化导入
│   ├── Settings/                 # 权限身份校验、OCR 设置与手势绑定视图
│   └── Tests/                    # 宿主与集成测试套件
├── Screenshots/                  # 区域/窗口/滚动截图、标注编辑器、短录屏与离线 Vision OCR
├── WindowGather/                 # 多显示器窗口汇聚、工作区模板、恢复撤销与重开自动归组
├── Gestures/                     # 触控板多指手势（Rust 识别核心 + C MultitouchSupport 采集进程）
├── Selection/                    # 全局划词复制（AX 文本提取 + 兼容策略 + 悬浮动作条）
├── Shortcuts/                    # 全局/应用快捷键索引、Electron 菜单扫描与前台应用速查
├── Finder/                       # FinderSync 右键扩展（XToolsFinder.appex）与文件传输宿主
├── Fans/                         # AppleSMC 温度/转速遥测与签名隔离的限时散热助手/服务
├── Power/                        # 出行休眠体检、阻止休眠扫描、服务器常驻与内建屏防偷窥黑屏
└── Scripts/                      # 统一构建配置、源码清单、安装器、签名连续性与验收脚本
```

## 2. 多版本 macOS / SDK 兼容架构

XTools 支持 **macOS 13.0 (Ventura) – macOS 27** 运行，并可在 **macOS 13 / 14 / 15 / 26 / 27 SDK** 上无警告编译：

```mermaid
flowchart LR
    A["Scripts/build-config.sh"] -->|"探测 SDK / 部署目标 / Rust"| B["编译期宏 (-D XTOOLS_SDK_MACOS_*)"]
    A -->|"探测或参数裁剪"| C["模块开关 (-D XTOOLS_DISABLE_*)"]
    B --> D["Core/Compatibility/*"]
    C --> D
    D --> E["App + 各功能模块"]
    E -->|"运行时 #available + 能力查询"| F["原生新特性 / 平滑降级回退"]
```

### 兼容分层原则

1. **构建期探测（`Scripts/build-config.sh`）**：
   - 自动读取 `xcrun --show-sdk-version --sdk macosx`，生成 `XTOOLS_SDK_EXPLICIT` 与 `XTOOLS_SDK_MACOS_{14,15,26,27}` 编译宏。
   - 自动检测部署目标（默认 `13.0`），确保不超过当前安装 SDK 版本。
   - 自动探测 Rust 1.85+ 工具链：未安装时默认自动降级禁用 `Gestures`（不阻断构建），也可通过 `--without-gestures` / `--without-fans` / `--without-finder` 显式裁剪或通过 `--strict` 强制检查。
2. **统一垫片层（`Core/Compatibility/`）**：
   - **视觉与 AppKit（`AppKitCompatibility.swift`、`GlassAppearance.swift`）**：macOS 26+ 使用原生 Liquid Glass（`.glassEffect`、`NSGlassEffectView`、`.glass` 按钮），旧系统或低版本 SDK 自动回退为 `NSVisualEffectView(.popover)` / `.regularMaterial` / `.bordered`。
   - **菜单栏与 WebKit（`AppKitCompatibility.swift`、`UserPluginWeb.swift`）**：macOS 27 专属 API（`preferredImageVisibility`、地理定位权限拒绝代理、系统双箭头接管）在旧 SDK 下条件屏蔽，低版本使用独立顶部备用入口。
   - **截屏与视频导出（`ScreenCaptureCompatibility.swift`、`ShortRecordingOutput.swift`）**：macOS 14+ 使用 `SCScreenshotManager.captureImage`，macOS 13 回退至 `SCStream` 单帧抓取；macOS 15+ 使用新异步 `AVAssetExportSession.export(to:as:)`，旧系统回退至 legacy export。
   - **SwiftUI 兼容（`SwiftUICompatibility.swift`）**：封装 `xtoolsOnChange`、`XToolsEmptyStateView`、`xtoolsFocusEffectDisabled`、`xtoolsOnVerticalArrows` / `xtoolsOnSpaceKey`，让 macOS 13 与 14+ 保持一致交互。
3. **运行时可观测性（`XToolsCapabilities`）**：
   - 在「通用设置 → 系统兼容与构建能力」面板实时呈现当前 macOS 版本、编译 SDK、最低部署目标与各模块启用/降级状态。
   - 被构建期禁用的模块在对应页面展示清晰说明与重编译启用提示，避免空壳按钮或运行时崩溃。

## 3. 进程边界与安全模型

| 组件 | 产物路径 | 语言/运行时 | 权限与隔离方式 |
| --- | --- | --- | --- |
| 主应用 | `XTools.app/Contents/MacOS/XTools` | Swift / AppKit / SwiftUI | 常规用户权限；按需申请辅助功能与屏幕录制 |
| 触控板采集助手 | `Contents/Helpers/XToolsTouch` | Rust (`staticlib`) + C | 独立子进程，通过原子管道向主进程上报手势事件 |
| Finder 扩展 | `Contents/PlugIns/XToolsFinder.appex` | Swift (`FinderSync`) | 沙箱扩展进程，通过自定义 URL Scheme 与宿主协作 |
| 风扇控制助手/服务 | `Contents/Helpers/XToolsFan{,Service}` | ObjC/C + Swift | 构建期将 SHA-256 封入 `Info.plist`，XPC 核对调用方 CDHash 与热安全上限 |
| 用户插件页面 | 运行时加载于 `WKWebView` | HTML/JS/CSS | 插件独立存储目录、显式能力声明、宿主托管提醒与音频播放 |

## 4. 构建、测试与发布流水线

- **统一源清单（`Scripts/sources.sh`）**：收敛 `Core/`、`App/` 及所有业务模块的 Swift 源发现逻辑，消除 `build.sh`、`test.sh` 与体验/回归脚本间的清单漂移。
- **确定性门禁（`./test.sh`）**：包含 Rust fmt/test/clippy、**5 档模拟 SDK（13/14/15/26/27）+ 全裁剪组合**的 `-warnings-as-errors` 类型检查以及全部模块单元测试。
- **源码发布（`.github/workflows/source-release.yml`）**：自动打包带 `SOURCE_VERSION` 的离线源码包与升级助手，通过 GitHub Sigstore Provenance 签名后发布。
