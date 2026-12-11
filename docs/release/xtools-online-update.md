# XTools 在线升级与公开分发手册

## 1. 渠道与 Bundle ID 隔离

| 渠道 | 主程序 Bundle ID | Finder 扩展 Bundle ID | 签名要求 | 更新源 (`SUFeedURL`) |
| --- | --- | --- | --- | --- |
| `stable` | `com.dockerun.xtools` | `com.dockerun.xtools.finder` | Developer ID Application + Hardened Runtime + Apple 公证 | `https://dockerun.com/xtools/releases/stable/appcast.xml` |
| `staging` | `com.dockerun.xtools.staging` | `com.dockerun.xtools.staging.finder` | Developer ID Application + Hardened Runtime + Apple 公证 | `https://dockerun.com/xtools/releases/staging/appcast.xml` |
| `developer` | `com.dockerun.xtools.dev`（兼容 `local.xtools.app`） | `com.dockerun.xtools.dev.finder` | 本机自用或临时签名 | 无（开发占位） |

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
