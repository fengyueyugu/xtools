# XTools 用户插件开发说明 · v1

适用于能在「通用设置」找到「用户插件开发说明」的 macOS 版 XTools。此文档分支提供开发工具和示例，不发布主程序。旧版 XTools 不认识插件包。需要本机文件操作权限和 Python 3.9 或更新版本。

要做的事很简单。为一个用户提供一个独立的网页工具，交付完整页面、源码和一个可重新安装的 `.xtplugin` 包。安装后，XTools 从清单创建「用户自定义 → 插件名称」和 ⌘K 搜索入口。插件未打开时不会运行网页。侧栏默认展示最近安装或更新的 3 项，最多置顶 2 项。全部插件可在「通用设置 → 插件管理」查看和管理，侧栏分组标题旁也有管理入口。

- [灵感配色](examples/palette/) 用纯前端代码实现锁定色块和随机换色，不需要宿主权限。
- [上课铃](examples/class-bell/) 演示每周提醒、自定义 MP3 铃声、试听、用户确认和提醒清除。
- [打包工具](xtplugin.py) 只使用 Python 标准库。优先使用提示词给出的本机配套版本。

## 1. 给 Codex、Antigravity 等本机 Agent 的任务

1. 先读用户原始需求。确认哪些功能可以由页面本地完成，哪些需要下文定义的宿主能力。对暂不支持的需求直接说明限制。不要修改 XTools 源码、应用包、系统设置或其他插件。
2. 使用提示词中指定的独立源码目录和输出目录。选择唯一、稳定的 ID 和简短菜单名，不直接沿用示例 ID。新建时如遇同名目录，检查归属，保留用户已有内容。
3. 实现可用的页面和实际交互，处理输入错误、数据为空和权限被拒绝。保持本地可用，适配浅色、深色和窄窗口。不要在包内放密钥、个人资料、原始需求、第三方远程脚本或用户的其他文件。
4. 在浏览器或 WebKit 中试用主要交互。测试时可以替代宿主接口，成品不能把模拟结果当真实响应。用下面的命令打包、安装和核对回执。不要把需用户操作的授权步骤伪报为已通过。
5. 向用户报告插件名、源码路径、包路径、注册状态、交互测试结果和仍需用户确认的权限。未经要求不要发布到远端。

## 2. 最短开发路径

使用清单和页面文件组成一个平坦或分目录的静态网站。构建前端框架项目时，只把运行所需的静态产物放进待打包目录，保留项目源码供后续修改。不要把依赖目录或整个工作区交给打包命令。

```text
my-tool/
  manifest.json
  index.html
  style.css
  app.js
```

下面是一份完整清单。保留所有字段，不加自定义字段。

```json
{
  "schemaVersion": 1,
  "apiVersion": 1,
  "id": "my.study-clock",
  "version": "1.0.0",
  "name": "学习时钟",
  "sidebar": { "icon": "clock" },
  "entry": "index.html",
  "capabilities": []
}
```

| 字段 | v1 约定 |
| --- | --- |
| schemaVersion、apiVersion | 均为整数 1 |
| id | 小写 ASCII，至少两段，以点分隔，每段以字母开头，可包含数字和短横线，总长不超过 64 字节。升级保持不变 |
| version | 三段十进制版本，每段 0–99999，不能有多余的前导零 |
| name | 1–24 个可见字符，建议 2–8 个汉字，避免与内置工具重名 |
| sidebar.icon | SF Symbols 名称，如 `clock`、`bell`。仅小写字母、数字和点，最长 64 字节。未知图标回退为拼图 |
| entry | 包根目录下的 `index.html` |
| capabilities | 去重数组，仅可选 `storage.local` 和 `notifications.weekly`。普通页面请用空数组 |

页面入口可以这样写。

```html
<!doctype html>
<html lang="zh-CN"><head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <link rel="stylesheet" href="style.css">
  <title>学习时钟</title>
</head><body>
  <button id="show">查看时间</button><output id="time"></output>
  <script src="app.js"></script>
</body></html>
```

在 `app.js` 绑定事件，创建对应的 `style.css`。

```javascript
document.getElementById("show").addEventListener("click", () => {
  document.getElementById("time").textContent = new Date().toLocaleTimeString("zh-CN")
})
```

### 运行环境

- 每次进入时创建独立的 WKWebView。页面内容由插件作者控制，XTools 保留原生侧栏、身份栏、权限确认和窗口操作。不要依赖网页一直存活、定时器在后台继续执行、Cookie 或 localStorage 持久化。
- 引用包内相对路径，使用普通外部 JS，框架项目可构建成一个本地 IIFE 入口。不要用内联脚本、内联事件属性、eval、CDN、远程资源、子框架、外部导航、动态路由、开发服务器或给资源 URL 加查询串。读取静态数据可在构建时打进 JS。页面内切换用自己的状态管理。
- 资源路径每段以英文字母、数字或下划线开头，后续可加点和短横线。用斜线分隔，总长最多 160 字节。拒绝符号链接、路径越界、大小写冲突、加密包、其他 HTML 入口和可执行文件。
- 除入口与清单外，文件扩展名限 `js css json png jpg jpeg webp gif woff woff2`，使用小写。文本采用 UTF-8。含清单最多 128 个文件，解包合计不超过 8 MiB，清单不超过 16 KiB。
- 宿主限制联网、弹窗、网页文件选择和媒体权限，未提供网络、Shell、Node、任意文件读写、截图、录屏、辅助功能或全局键盘接口。提醒类插件如需自定义铃声，使用下文 `notifications.weekly` 提供的宿主受控音频接口，不要用 `<input type="file">` 或网页 `<audio>`。只安装可信来源的私人插件。网页限制不能替代完整的系统安全隔离。

## 3. 调用宿主

仅当清单中声明能力时才提供消息接口。每次只能发送 `v`、`method` 和 `params` 三个字段，不得传插件身份。仅接受当前插件主页面的请求。单次 JSON 含封装不超过 16 KiB，单页每秒最多 40 次。按钮触发异步操作时要防止重复提交，并处理 Promise 拒绝。

```javascript
async function call(method, params = {}) {
  const host = window.webkit?.messageHandlers?.xtools
  if (!host) throw new Error("请在 XTools 中打开，并检查插件能力声明")
  return host.postMessage({ v: 1, method, params })
}
```

### storage.local

按插件 ID 隔离本机字符串存储。键名使用 1–64 个英文字母、数字、点、下划线或短横线。全部键值 JSON 编码后上限为 256 KiB。用户卸载会删除数据，请勿存放凭证。代码示例均在异步函数内执行。

```javascript
await call("storage.set", { key: "theme", value: "dark" })
const value = await call("storage.get", { key: "theme" }) // 不存在时为 null
await call("storage.remove", { key: "theme" })
```

### notifications.weekly

仅针对个人每周重复提醒。打开页面时先读取，用户点击保存后再提交。XTools 展示原生确认框，必要时申请系统通知权限。不要自动提交或模拟用户同意。

```javascript
async function saveSchedule(bellSoundId = null) {
  const { count } = await call("weekly.replace", {
    zone: "Asia/Shanghai",
    rules: [
      { id: "start", days: [1,2,3,4,5], at: "08:00", title: "第一节上课", sound: bellSoundId },
      { id: "end", days: [1,2,3,4,5], at: "08:45", title: "第一节下课" }
    ]
  })
  return count
}
```

- `weekly.list` 的参数为空对象，返回 `{ zone, rules, draft }`。rules 是上次确认保存的计划，draft 是停用后保留的草稿。读取不会弹系统权限框。
- `weekly.replace` 替换本插件整份计划。清空请显式提交 `{ zone: "Asia/Shanghai", rules: [] }`。返回的 count 是每周展开次数。
- v1 固定上海时间。规则 ID 在本计划内唯一，1–24 个小写字母、数字或短横线。days 为不重复的整数数组，1 代表周一，7 代表周日。at 使用 24 小时 HH:mm。标题用 1–40 个可见字符。每插件最多 48 次每周提醒。
- 规则可选字段 `sound`：省略或传 `null` 时使用系统默认提示音，关页后由 macOS 本地通知触发；传入本插件已导入的音频 ID（形如 `snd-xxxxxxxxxxxx`）时，到点由 XTools 宿主在后台原生播放该音频并弹出带「停止铃声」按钮的浮层（不叠加系统提示音）。
- 宿主受控自定义铃声接口（同属 `notifications.weekly` 能力，不暴露任何本机文件路径）：
  - `weekly.sound.pick`（参数 `{}`）：由宿主弹出原生文件选择框导入本地音频（支持 `mp3 / m4a / wav / aiff / caf`，单文件 ≤ 10 MiB、时长 ≤ 10 分钟；每插件最多 8 个、总计 ≤ 32 MiB）。用户取消返回 `null`，成功返回 `{ id, name, duration, bytes }`。
  - `weekly.sound.list`（参数 `{}`）：返回本插件已导入音频数组。
  - `weekly.sound.preview`（参数 `{ id }`）：原生试听音频，关闭或切换插件页面时自动停播。
  - `weekly.sound.stop`（参数 `{}`）：立即停止本插件当前试听或响铃。
  - `weekly.sound.remove`（参数 `{ id }`）：删除未在当前生效计划中使用的音频。
- 系统默认提示音受专注、投屏、声音设置和休眠影响；自定义 MP3 铃声不受投屏暂停通知影响，但需要 XTools 保持后台运行且 Mac 未睡眠。停用时撤销定时并保留音频与草稿，重新启用后需再次确认；卸载会一并清理音频文件。不要承诺休眠后准点有声，也不要给同一事件叠加网页音频。

## 4. 自动打包与安装

优先执行生成提示词附带的完整命令。下面的示例假设应用安装在用户的 Applications 目录，待打包目录为当前目录下的 `my-tool`。

```sh
TOOL="$HOME/Applications/XTools.app/Contents/Resources/PluginKit/xtplugin.py"
OUT="$HOME/XTools-Plugins"
/usr/bin/python3 -I -B "$TOOL" pack ./my-tool --output-dir "$OUT" --install
/usr/bin/python3 -I -B "$TOOL" status my.study-clock
```

`pack` 会校验、打包并回读 ZIP，生成 `<id>-<version>.xtplugin`。输出位置不要放在待打包目录中。省略 `--install` 只打包。安装使用独立的本机快照，改源码不会自动改动已安装版本。

```sh
/usr/bin/python3 -I -B "$TOOL" install "$OUT/my.study-clock-1.0.0.xtplugin"
```

工具向标准输出写一条 JSON，出错时以非零状态退出并说明原因。不要手工修改安装目录、收据文件或应用包。

| status | 含义和处理 |
| --- | --- |
| packed | 成品已生成，尚未要求安装 |
| installed | 安装记录已经写入，未拿到当前运行实例的注册回执。检查 XTools 是否已运行且支持 v1，随后用 status 查询 |
| registered | 当前运行实例已确认该记录的摘要，菜单已注册。还需要核对页面交互和所需授权 |
| disabled | 用户已停用。保留该选择，需要时让用户在「通用设置 → 插件管理」中启用 |

应用内工具默认等待 10 秒，必要时在后台启动 XTools。运行中的宿主自动刷新，无需重启。禁止强制退出。使用独立下载的工具时，先打开兼容的 XTools。无界面测试可用 `--wait 0` 跳过等待和启动。

同一份包可重复安装。同一 ID 有不同内容时，先核对确实是用户要求更新的同一插件，然后提高版本号，在安装命令末尾加 `--upgrade`。更新不能改变能力列表。不同项目必须换用新的 ID，不要通过卸载别人已有的插件来解决冲突。

## 5. 验收

- 检查入口、主交互和错误提示。普通页面在宿主外可以测试布局，只有 XTools 的真实回执和页面行为能证明宿主集成。
- 确认「用户自定义」下有指定名称，⌘K 可搜索。从插件切回内置工具再进入，已保存的数据应仍可读。
- 对提醒类插件，核对授权取消、无权限、计划变更与清除。未进行实际通知测试时，向用户说明具体未验证的范围。
- 源码与成品保存在用户指定的位置。无需改写仓库、推送源码或重新构建 XTools。
