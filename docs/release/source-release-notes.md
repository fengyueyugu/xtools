### 0.2.6 改进

- Finder 扩展将已勾选的模板和操作平铺到右键菜单。状态栏 « 面板优先显示全部图标，合并系统与应用提供的项目，并在点击时重新定位。
- 窗口汇聚使用完整可用桌面。补充双指、三指和五指轻点双击、内置工具动作和快捷键预设。
- 截图、屏幕 OCR 和录屏会隐藏工作台。截图工具栏增加钉图与暂存架，支持收起到屏幕侧边、空格预览、再次钉图和关闭前暂存。

### 更新方式

- **已经安装 0.2.1 或更高版本**，点击「通用设置」旁的版本号，检查更新并点击「在线更新」。保存手头的工作后，XTools 会验证来源，在本机编译并重新启动。
- **从 0.1.x 升级**，先退出旧版。下载本页的 [XTools-Upgrade.zip](https://github.com/fengyueyugu/xtools/releases/latest/download/XTools-Upgrade.zip)，解压后从终端进入解压目录，执行 `bash XTools-Upgrade.command`。助手会显示已安装版本和可用新版。旧版没有更新源，需要这一次手动引导。
- **首次安装**，下载 [XTools-Source.zip](https://github.com/fengyueyugu/xtools/releases/latest/download/XTools-Source.zip)，解压后进入 xtools 目录，执行 `./build.sh && ./Scripts/install.sh`。需要 Xcode、Python 3、Rust 1.85+。建议先执行 `python3 Scripts/local-signing.py setup` 保持本机签名一致。

这是带 GitHub 构建证明的源码发布。下载与校验需要访问 GitHub、Sigstore。在线更新只支持安装在 `~/Applications/XTools.app` 的本地源码版。无需 GitHub 账号。未提供 Apple 公证的预编译二进制包。

### 自 0.2.1 起

- 修复临时签名升级后同一次运行无法再次申请权限的问题。工作台分开显示两项状态。
- 右键点击 Dock 中的 XTools，选择「状态栏图标」。macOS 27 上可使用系统双箭头，备用按钮仅在入口不可用时出现。可在工作台侧栏的同名页面设置快捷键和备用按钮。
- 相比 0.1.26，已包含工作区、OCR、录屏、暂存架与快捷操作。发行包自带版本信息。
