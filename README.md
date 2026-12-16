<p align="center">
  <img src="docs/readme/app-icon.webp" alt="XTools 取景框图标" width="88" height="88">
</p>

<h1 align="center">XTools</h1>

<p align="center"><strong>原生 macOS 效率工具箱</strong><br>
在菜单栏里截图、录屏和取字，保存项目窗口布局，用触控板执行常用命令。</p>

<p align="center">
  <a href="#安装">从源码安装</a> ·
  <a href="#快速上手">快速上手</a> ·
  <a href="docs/ARCHITECTURE.md">架构设计</a> ·
  <a href="CHANGELOG.md">更新日志</a> ·
  <a href="https://github.com/fengyueyugu/xtools/releases">最新发布版</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/workbench-dark.webp">
  <img src="docs/readme/workbench-light.webp" alt="XTools 工作台，顶部可直接截图、录屏和 OCR，侧栏提供手势、快捷键查询和窗口汇聚等工具">
</picture>

## 快速上手

**从 0.1.x 或 0.2.x 升级**，请保存工作并完全退出旧版。下载最新的 [XTools-Upgrade.zip](https://github.com/fengyueyugu/xtools/releases/latest/download/XTools-Upgrade.zip)，解压后在终端进入解压目录，运行 `bash XTools-Upgrade.command`。0.2.x 的内置更新器只识别 0.2 系列，因此跨版本需要用新版升级助手一次。也可以[从源码安装](#安装)。

**使用 0.3.1**，现在可点击「通用设置」旁的版本号，在线升级到 0.3.2。如果跳过此更新，遇到「版本号格式不受支持」，请使用上面的新版升级助手。

**从 0.3.2 起**，应用内更新支持修订号为零和跨主版本的正式版本号，例如 `0.4.0` 和 `1.0.0`。

右键点击**菜单栏的 XTools 图标**，选择「打开 XTools 工作台」，工作台会在操作所在的屏幕打开。点击红色关闭按钮或按 ⌘W 后，XTools 继续驻留菜单栏，Dock 图标收起。重新打开工作台时 Dock 图标恢复。要完全退出，请在工具菜单选择「退出 XTools」。

工作台顶部可直接截图、录制视频和取字，下方可继续上次任务。示意图为 0.1.55，0.1.67 起首页将「全部工具」收进侧栏。

工作台按 **⌘K** 打开「快捷操作」，搜索动作、用方向键选择、按 Return 执行。点图钉固定常用项，点调节图标直达所属设置。想从其他应用呼出，可在「通用设置」录入独立全局键。默认不占用系统组合键。

**晃动鼠标打开快捷菜单**。松开所有鼠标按键，4 秒内连续往返 6 次，每程至少 24 点。指针旁会出现「框选截图」「录制视频」「滚动长截图」「屏幕取字 · OCR」等操作。点「更多操作…」可继续搜索，按 Esc 或点击菜单外取消。截图、录屏和拖拽期间暂停识别。默认开启，可在「通用设置 → 快捷操作」关闭。

### 截图标注、录屏复现、OCR 取字

从工作台开始截图、屏幕 OCR 或录屏时，主窗口自动隐藏。选区工具栏里，按 Return 复制，⌘S 保存，⌘P 钉图，⌘J 放入暂存架。钉图和入架不会覆盖剪贴板。关闭尚未入架的钉图时，可以选择暂存、直接关闭或取消，已入架的相同版本会直接关闭。

在暂存架中单击选中，空格快速查看，点图钉或右键「钉图」把图片放回桌面。有内容时点红色关闭按钮或按 ⌘W，暂存架会收成当前屏幕右侧的计数图标，点击即可展开。空架时关闭窗口，右侧不留图标。

**暂存架会在重启后恢复。** 主动放入的截图和 OCR 文字保存在本机 `~/Library/Application Support/XTools/Shelf/`，可单独移除或清空。修改钉图后，旧图和对应的文字会失效，请将新版重新放入。Finder 文件只保存引用，移除或清空不会删除原件。原文件丢失或被替换时，引用会标为失效。暂存架最多保留 20 项，截图和文字合计不超过 128 MiB。

- **截图**支持框选、窗口和滚动长图。用箭头、文字和步骤编号说明问题，用实心遮盖处理敏感区域。结果卡可复制、保存、钉图或直接拖出。[查看标注和遮盖示例](docs/acceptance/media/region-editor.webp)
- **录屏**可框选单屏区域，录制最多 60 秒的无声片段。拖动两端裁剪后保存或拖出 MP4。点「稍后剪辑」会在本次运行中保留裁剪范围与播放位置。退出前请先保存需要的片段。
- **屏幕 OCR**可从选区或截图成品提取简体中文和英文。识别在本机完成，结果可以编辑，按 Return 复制并回到原应用。截图结果卡点「取字」可对照成品校对，按 ⌘Return 把 PNG 和文本一起放进暂存架，或从「更多操作」复制图文或 Markdown。按 Esc 取消。

<p align="center">
  <img src="docs/readme/ocr-result.webp" width="540" alt="屏幕 OCR 识别结果，合成工单里的中英文可编辑并复制"><br>
  <sub>用合成工单演示中英文取字。</sub>
</p>

### 保存并恢复项目桌面

「铺满桌面」按所选显示器当前可用区域排布。底部程序坞占用高度，左右程序坞占用宽度，其他显示器不受影响。切换屏幕或桌面时会重新核对边界。分组切换条悬浮在窗口上方。需要留白时可选「自定义区域」。

在「窗口汇聚」选应用和目标桌面，拖动分割线调整平铺比例。把完成的分组存为「开发」或「会议」工作区，下次先预览目标屏和待启动的应用，再确认恢复。显示器变化时会重新预览。恢复后 30 秒内可点「撤销移动」，只还原仍匹配的窗口，不关闭新启动的应用。

**应用重开后自动归组**。退出应用后，XTools 会保留它在切换条中的顺序和分区。重新打开时，首个可确认的普通窗口会回到原显示器和桌面，沿用分组当前的布局。整个分组的应用都退出后，切换条会暂时隐藏。可在「窗口汇聚 → 管理分组」移除「待归组」的应用，或解散分组来取消恢复。

同一应用在多个分组留有记录时，优先回到 XTools 本次运行期间确认它退出的分组。多个实例无法区分时不会自动移动。跨桌面归组需要系统支持移动窗口到目标桌面。

**晃动窗口加入分组**。按住标题栏，让窗口在 2.6 秒内连续往返 3 次，每程至少 24 点。识别后窗口右上角立即显示已有分组，松手后点击目标组。最大化组使用整个汇聚区域，平铺组使用第一分区，沿用原来的分隔比例。只移动拖住的窗口，同一应用进程在切换条上只保留一个入口。没有分组时不弹出选择器，按 Esc 或点击外面即可取消。

**切换办公地点**时，XTools 在本机按连接的显示器组合分别记住分组。拔掉外屏后使用单屏配置，接回原来的显示器后重新关联对应桌面上的窗口。换屏本身不会启动应用或跨桌面搬动窗口。显示器、桌面或应用尚未就绪时，等窗口回到原屏幕后，可在「窗口汇聚」点击「重新关联」。同一套显示器在不同地点使用时共用一份分组。工作区模板可在列表中重命名，绑定的手势和快捷键保留。

**备份分组**时，从「通用设置」导出配置。文件包含当前组合的分组、应用、布局、屏幕名称与桌面序号，不包含窗口标题、进程号或屏幕 UUID。导入时可单独勾选「恢复窗口汇聚分组」。旧版配置只有已保存的模板，不能还原当时的实时分组，空模板列表默认不覆盖本机模板。

<p align="center">
  <img src="docs/readme/workspace-restore.webp" width="690" alt="工作区恢复预览，开发模板显示三列布局、目标屏、应用及启动选项"><br>
  <sub>恢复开发工作区前，可以核对目标显示器和要启动的应用。</sub>
</p>

### 让手势触发常用动作

双指、三指、四指和五指都支持轻点双击。两次轻点间完全抬起，保持相同的手指数和位置。单击与双击同时绑定时，等待系统双击间隔后才执行单击。可选 10 项内置工具动作和 35 种快捷键预设，不会自动为新增手势分配动作。

在「测试手势」看示范、跟练，再把手势设为全局或指定应用的动作。比如在浏览器左右轻点切换标签，或把常用手势绑定到 OCR、重复截图和恢复工作区。

### 用 AI 制作自己的插件

打开「通用设置 → 用户插件开发说明」，写下你想要的功能，选择成品输出位置，点击「生成并复制提示词」。把整段文字交给这台 Mac 上能操作文件的 Codex、Antigravity 等 Agent。XTools 只在本机生成提示词，发送前请检查原始需求和路径中有无敏感信息。

提示词包含[开发说明](docs/plugins/v1/README.md)、[配色工具](docs/plugins/v1/examples/palette/)和[每周提醒](docs/plugins/v1/examples/class-bell/)示例，以及自动打包和安装命令。默认在 `~/XTools-Plugins/` 保留源码与 `.xtplugin` 文件。安装时无需重新编译或重启 XTools。工具返回 `registered` 表示运行中的 XTools 已注册菜单。

「用户自定义」可折叠，侧栏显示最多 3 个插件，支持置顶 2 个。点击分组旁的「…」或进入「通用设置 → 插件管理」，可搜索、打开、置顶、停用、卸载或从文件安装插件。⌘K 可搜索全部已启用的插件。停用保留设置并撤销提醒，卸载会移除本机插件数据，保留导出的成品和源码。

只安装来自可信作者的插件。插件可以自由设计网页和交互，宿主提供按插件隔离的本地存储和需要本人确认的每周提醒（支持系统提示音，或通过宿主选择本地 MP3/M4A/WAV/AIFF/CAF 作为自定义铃声并在后台原生播放）。系统提示音会受通知设置、专注模式、投屏及睡眠状态影响；自定义铃声需保持 XTools 在后台运行且 Mac 未睡眠。

## 更多工具

| 工具 | 用法 |
| --- | --- |
| 快捷键查询与当前应用速查 | 按组合键查系统和应用的已知绑定，或按动作名查当前应用的快捷键。 |
| Finder 扩展与暂存架 | 勾选的模板和操作平铺在 Finder 右键菜单，可新建文件、复制路径或打开终端。截图和附件可先放到暂存架，空格预览，⌘ 点击多选拖出。钉图修订后重新入架即可替换旧版。 |
| 状态栏图标 | 找回被刘海挡住或被挤出菜单栏的图标，也可以查看全部图标。 |
| 划词复制 | 在支持的应用里拖选、双击选词或使用 Shift 加方向键、⌘A 选择文字。继续输入时浮层收起。点「…」可为当前应用暂停一小时，或改为仅按住 ⌥ 时显示。 |
| 配置迁移 | 导出工作区、手势和常用配置。默认文件名按本地时间生成，例如 `xtools-config-20261214131832.json`，旧版 JSON 仍可导入。 |
| 风扇控制 | 查看温度与转速，限时增强散热。可选[每次系统授权、Touch ID 或记住风扇授权](Fans/README.md#风扇授权)，不保存系统密码。 |

## 安装与系统兼容性

**运行支持 macOS 13.0 (Ventura) – macOS 27**，同一套源码可在 **macOS 13 / 14 / 15 / 26 / 27 SDK** 上直接编译，无需升级到最新版 Xcode 即可构建与安装。

| macOS / SDK 版本 | 视觉与系统能力适配行为 |
| --- | --- |
| **macOS 27 (SDK 27)** | 完整支持全部功能，含原生 Liquid Glass、系统菜单栏双箭头联动与 WebKit 27 代理。 |
| **macOS 26 (SDK 26)** | 完整支持原生 Liquid Glass 与桌面跨空间迁移；菜单栏使用 XTools 图标及顶部备用入口。 |
| **macOS 14 – 15 (SDK 14 – 15)** | 自动回退为原生毛玻璃（`NSVisualEffectView` / `.regularMaterial`），保留 `SCScreenshotManager` 截图与全部核心效率工具。 |
| **macOS 13 (SDK 13)** | 自动回退为 `SCStream` 单帧截图、`NSEvent` 键盘导航与原生毛玻璃，其余工具正常运行。 |

- **最新发布版** 推荐 [XTools-Source.zip](https://github.com/fengyueyugu/xtools/releases/latest/download/XTools-Source.zip)，自带版本信息，解压进入 xtools 后运行 `./build.sh && ./Scripts/install.sh`。
- **main 开发版** 包含最新提交，可能领先 Latest。用下方命令完整克隆。已克隆的副本可先运行 `git pull --ff-only`。
- **本机签名** 建议首次构建前运行 `python3 Scripts/local-signing.py setup`。临时签名升级后如未授权，请在「权限与签名」核对应用路径并重新申请。

从源码构建仅需 **Xcode 或 Command Line Tools（macOS 13+ SDK）** 与 **Python 3**；**Rust 1.85+** 为可选依赖（仅「触控板手势」需要，未安装时 `./build.sh` 会自动禁用手势模块并正常构建其余全部工具）。

```sh
git clone --branch main https://github.com/fengyueyugu/xtools.git
cd xtools
./build.sh && ./Scripts/install.sh
```

如需在构建时显式调整最低系统版本或裁剪模块，可传入参数（`./build.sh --help` 查看全部选项）：

```sh
# 无需 Rust 构建（禁用触控板手势）
./build.sh --without-gestures

# 按需裁剪风扇控制或 Finder 扩展，或指定部署目标
./build.sh --min-macos 13.0 --without-fans --without-finder

# 严格模式（缺少可选工具链如 Rust 时直接报错退出）
./build.sh --strict
```

安装完成后可在工作台「通用设置 → 系统兼容与构建能力」查看本机运行系统、编译 SDK 基线与各模块启用/降级状态。

安装器会打开 `~/Applications/XTools.app`。在工作台的「权限与签名」按需授权。

- **状态栏图标** 在工作台点击「状态栏图标」，或右键点击 Dock 中的 XTools 选择同名操作。macOS 27 上，XTools 通过辅助功能检查当前屏幕的系统双箭头。系统双箭头或 XTools 菜单栏图标可用时，顶部备用按钮自动收起。两个入口都不可用时，才显示可横向拖动的备用按钮 «。在侧栏的「状态栏图标」中可关闭备用按钮、设置全局快捷键或选择是否用 XTools 接管系统双箭头。
- **屏幕录制**供截图、短录屏和屏幕 OCR 使用。
- **辅助功能**供手势、窗口汇聚、划词和读取其他应用菜单栏图标使用。图标本身无需该权限。返回 XTools 后自动复查，只有点击申请时才请求授权。
- **Finder 扩展**从「Finder 扩展 → 管理扩展」启用。

<details>
<summary>开发、验证与发布</summary>

- `./test.sh` 运行仓库的自动化门禁，`./Scripts/verify-workflows.sh` 汇总体验回归与八组专项测试，`./build.sh` 生成 `build/XTools.zip`。
- `bash Scripts/FirstInstallTests/VersionLine/run.sh` 验证主线递增、合并提交、归档版本和两种更新器的版本解析。
- `bash App/Tests/UserPlugins/run.sh` 在临时目录验证提示词、打包安装、宿主回执、WebKit、存储、侧栏和提醒逻辑。另用 `bash App/Tests/UserPlugins/workbench.sh` 在图形会话中验收原生设置、管理窗口和插件页面。两组测试均不向系统登记通知。
- `bash App/Tests/PointerShakeMenu/run.sh` 验证晃动次数、拖拽排除、误触保护和快捷菜单动作。`bash WindowGather/Tests/ShakeGesture/run.sh` 和 `bash WindowGather/Tests/FreehandShake/run.sh` 验证原有拖窗手势。
- 在已登录且菜单栏有空位的 Mac 上运行 `./Scripts/verify-status-item.sh`，检查原生图标首次注册、显示器刷新和重新注册。该测试需要系统为对照按钮提供本地窗口。
- `bash App/Tests/ShelfPersistence/run.sh` 使用隔离目录和两个进程，验证暂存架重启恢复、原文件保护和异常写入处理。
- 运行 `bash Scripts/ResourceScenarios/Clipboard/run.sh` 检查 4K 连续复制的内存与像素，运行 `./Scripts/test-experience.sh --measure-shelf` 测暂存架准备开销，运行 `bash Scripts/ExperienceTests/window-smoke.sh` 用独立验收窗口核对恢复、撤销和手动调整保护。最后一项需要辅助功能权限。
- 已有构建包可用 `./Scripts/install.sh --from ./build/XTools.zip` 安装。计划在本机多次升级，可先运行 `python3 Scripts/local-signing.py setup` 建立持久签名。详见 [权限继承验收](docs/acceptance/xtools-0.1.9.md)。
- [架构设计](docs/ARCHITECTURE.md) · [贡献指南](CONTRIBUTING.md) · [安全策略](SECURITY.md) · [更新日志](CHANGELOG.md)
- [发布与在线更新](docs/release/xtools-online-update.md) · [开发计划](docs/plan/xtools-workflows-development-2026-12-11.md) · [功能验收记录](docs/acceptance)

</details>

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。发现兼容问题或有改进建议时，欢迎 [提交 Issue](https://github.com/fengyueyugu/xtools/issues) 或阅读 [CONTRIBUTING.md](CONTRIBUTING.md) 参与贡献。如果 XTools 帮你省下了重复操作，也欢迎给仓库点一颗 Star。
