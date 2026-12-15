# XTools 在线升级与公开分发手册

## 0. GitHub 源码更新

自 0.2.1 起，每次推送到 main，`.github/workflows/source-release.yml` 会按第一父链推进版本号，验证独立源码包和升级助手，生成 GitHub 构建证明，成功后发布并更新 Latest。一次推送多个提交时发布末次提交。`VERSION` 只记录版本系列的起始值，切换系列时更新一次。发布失败时检查 Actions，未发布的同一提交可重跑。

当前 `VERSION` 基线是 `0.3.1`，对应构建号 `30001`。写入基线的提交使用该版本，后续沿 main 第一父链每个提交递增一次，合并提交只计一次。之后依次生成 `0.3.2`、`0.3.3`。切换系列时可直接将基线改为 `0.4.0` 或 `1.0.0`，下一个提交的末段从 0 增至 1。GitHub Release 的离线包由 `SOURCE_VERSION` 和 `SOURCE_REVISION` 锁定精确版本。

从 0.3.2 起，构建脚本、应用和升级助手识别 `M.N.P` 三段十进制正式版本。每段为 0 至 9999，不允许前导零、预发布后缀或附加元数据。源码更新通道最低识别 `0.2.0`。构建号为 `(M × 10000 + N) × 10000 + P`，旧版构建号不变。修订号超出 9999 时停止构建，需显式切换系列。使用 `bash Scripts/FirstInstallTests/VersionLine/run.sh` 验证基线、归档、序号和格式边界。

**旧版用户首次升级**。0.1.x 没有当前更新源，0.2.x 只接受本系列标签。0.3.1 可以直接更新到 0.3.2，但无法识别 0.4.0、1.0.0 等标签。若错过 0.3.2 且内置更新器无法识别最新版，保存工作并完全退出旧版，下载 [最新升级助手](https://github.com/fengyueyugu/xtools/releases/latest/download/XTools-Upgrade.zip)，解压后运行 `bash XTools-Upgrade.command`。

本地源码版从 GitHub Releases 的 XTools-Release.json 发现新版本，点击后验证下载摘要与 Sigstore 证明，限定仓库、工作流、main 引用、源提交与 GitHub 托管构建器。源码包在临时目录编译，复用本机签名。更新备份位于 `~/Library/Application Support/XTools/Rollback/`。见[源码版发行说明](source-release-notes.md)。

以下为独立的正式二进制分发设计，仍需 Apple Developer ID、Apple 公证和发布链路验收。

## 1. 渠道与 Bundle ID 隔离

| 渠道 | 主程序 Bundle ID | Finder 扩展 Bundle ID | 签名要求 | 更新源 (`SUFeedURL`) |
| --- | --- | --- | --- | --- |
| `stable` | `com.dockerun.xtools` | `com.dockerun.xtools.finder` | Developer ID Application + Hardened Runtime + Apple 公证 | `https://dockerun.com/xtools/releases/stable/appcast.xml` |
| `staging` | `com.dockerun.xtools.staging` | `com.dockerun.xtools.staging.finder` | Developer ID Application + Hardened Runtime + Apple 公证 | `https://dockerun.com/xtools/releases/staging/appcast.xml` |
| `developer` | `com.dockerun.xtools.dev`（兼容 `local.xtools.app`） | `com.dockerun.xtools.dev.finder` | 本机自用或临时签名 | GitHub 源码通道（local.xtools.app） |

- **首次切换引导**：已安装旧 `local.xtools.app` 的用户需手动下载安装一次首个带更新器的正式公证包（`com.dockerun.xtools`），并按 macOS 提示重新授予辅助功能、屏幕录制与 Finder 扩展权限；此后正式版升级均以同一 Team 与 Bundle ID 连续继承。

## 2. Sparkle 2 与在线自愈策略

- 锁定 Sparkle `2.10.1`（见 `Scripts/Release/sparkle.lock.json`）。
- 正式包启用 `SURequireSignedFeed=true`、`SUVerifyUpdateBeforeExtraction=true`、`SUEnableAutomaticChecks=true`、`SUAutomaticallyUpdate=true`、`SUScheduledCheckInterval=86400`。
- **在线自愈**：不设置 `SUSignedFeedFailureExpirationInterval=0`，保留 Sparkle 2 默认 20 天（`1728000` 秒）有限过期窗口，防止 EdDSA 私钥损坏或轮换异常导致存量客户端永久锁死。

## 3. 签名、风扇校验与公证顺序

1. 先以 `Scripts/Release/probe-host.sh` 只读探针核实 `ubuntu@dockerun.com` 站点与 443 路由；
2. 由内到外签 Sparkle 嵌套组件、`XToolsTouch`、`XToolsFan`；
3. **签完 `XToolsFan` 后立即重新计算 `shasum -a 256` 并回写 `XToolsFanSHA256` 到主应用 `Info.plist`**；
4. 签 `XToolsFinder.appex` 与主应用 `XTools.app`；
5. 提交 `notarytool` 公证 → `stapler staple` → 重新打包 ZIP → `verify-public-artifact.sh` 验签、校验 `XToolsFanSHA256` 与 `signing-continuity.py`。

## 4. 原子发布与撤回流程

- 发布端默认 `--dry-run`，批准后执行 `Scripts/Release/publish.sh --out <dir> --host ubuntu@dockerun.com --publish`；
- 远端 `activate-remote.sh` 持发布锁先落位 `XTools-<build>.zip`，再保留 `history/stable/appcast.prev.xml` 并原子切换 `public/stable/appcast.xml`；
- **撤回**：将 `history/stable/appcast.prev.xml` 原子覆写回 `public/stable/appcast.xml`（保留已上传 ZIP 供核查；已装缺陷版本的客户端通过更高构建号修复包升级，不自动降级）。
