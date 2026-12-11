<p align="center">
  <img src="docs/readme/app-icon.webp" alt="XTools 取景框图标" width="88" height="88">
</p>

<h1 align="center">XTools</h1>

<p align="center"><strong>原生 macOS 效率工具箱</strong><br>
在菜单栏里截图、录屏和取字，保存项目窗口布局，用触控板执行常用命令。</p>

<p align="center">
  <a href="#安装">从源码安装</a> ·
  <a href="#快速上手">快速上手</a> ·
  <a href="https://github.com/fengyueyugu/xtools/releases">版本发布</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme/workbench-dark.webp">
  <img src="docs/readme/workbench-light.webp" alt="XTools 工作台，顶部可直接截图、录屏和 OCR，侧栏提供手势、快捷键查询和窗口汇聚等工具">
</picture>

## 快速上手

右键点击**菜单栏的 XTools 图标**打开工具菜单，或从 Dock 打开工作台。工作台顶部可以直接框选截图、录制视频或取字。

### 截图标注、录屏复现、OCR 取字

- **截图**支持框选、窗口和滚动长图。用箭头、文字和步骤编号说明问题，用实心遮盖处理敏感区域。结果卡可复制、保存、钉图或直接拖出。[查看标注和遮盖示例](docs/acceptance/media/region-editor.webp)
- **录屏**可框选单屏区域，录制最多 60 秒的无声片段。拖动两端裁剪后保存或拖出 MP4。
- **屏幕 OCR**可从选区或截图成品提取简体中文和英文。识别在本机完成，结果可以编辑，按 Return 复制并回到原应用。

<p align="center">
  <img src="docs/readme/ocr-result.webp" width="540" alt="屏幕 OCR 识别结果，合成工单里的中英文可编辑并复制"><br>
  <sub>用合成工单演示中英文取字。</sub>
</p>

### 保存并恢复项目桌面

在「窗口汇聚」选应用和目标桌面，拖动分割线调整平铺比例。把完成的分组存为「开发」或「会议」工作区，下次先预览目标屏和待启动的应用，再确认恢复。

<p align="center">
  <img src="docs/readme/workspace-restore.webp" width="690" alt="工作区恢复预览，开发模板显示三列布局、目标屏、应用及启动选项"><br>
  <sub>恢复开发工作区前，可以核对目标显示器和要启动的应用。</sub>
</p>

### 让手势触发常用动作

在「测试手势」看示范、跟练，再把手势设为全局或指定应用的动作。比如在浏览器左右轻点切换标签，或把常用手势绑定到 OCR、重复截图和恢复工作区。

## 更多工具

| 工具 | 用法 |
| --- | --- |
| 快捷键查询与当前应用速查 | 按组合键查系统和应用的已知绑定，或按动作名查当前应用的快捷键。 |
| Finder 扩展与临时架 | 右键新建文件、复制路径、在终端或 VS Code 打开。截图和附件可先放到临时架，再一起拖进工单。 |
| 菜单栏图标 | 按显示器展开被刘海或溢出菜单藏起的图标。 |
| 划词复制 | 在支持的应用里选中文字，用浮层复制、查词或转换大小写。 |
| 配置迁移 | 导出工作区、手势和常用配置，换 Mac 时先预览再导入。 |
| 风扇控制 | 在支持的机型上查看温度和转速，按需启用限时散热。 |

## 安装

**运行需要 macOS 14 或更新版本。** 当前 [GitHub Releases](https://github.com/fengyueyugu/xtools/releases) 提供源码。从源码构建需要带 macOS 27 SDK 的 Xcode、Python 3 和 Rust 1.85 或更新版本（含 Cargo、rustfmt 和 clippy）。

```sh
git clone https://github.com/fengyueyugu/xtools.git
cd xtools
./build.sh && ./Scripts/install.sh
```

安装器会打开 `~/Applications/XTools.app`。在工作台的「权限与签名」按需授权。

- **屏幕录制**供截图、短录屏和屏幕 OCR 使用。
- **辅助功能**供手势、窗口汇聚、划词和菜单栏图标等功能使用。
- **Finder 扩展**从「Finder 扩展 → 管理扩展」启用。

<details>
<summary>开发、验证与发布</summary>

- `./test.sh` 运行仓库的自动化门禁，`./build.sh` 生成 `build/XTools.zip`。
- 已有构建包可用 `./Scripts/install.sh --from ./build/XTools.zip` 安装。计划在本机多次升级，可先运行 `python3 Scripts/local-signing.py setup` 建立持久签名。详见 [权限继承验收](docs/acceptance/xtools-0.1.9.md)。
- [发布与在线更新](docs/release/xtools-online-update.md) · [开发计划](docs/plan/xtools-workflows-development-2026-12-11.md) · [功能验收记录](docs/acceptance)

</details>

发现兼容问题时，欢迎 [提交 Issue](https://github.com/fengyueyugu/xtools/issues)，附上 macOS 版本、XTools 版本和复现步骤。如果 XTools 帮你省下了重复操作，也欢迎给仓库点一颗 Star。
