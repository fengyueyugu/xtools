# XTools 八项功能开发计划

依据 [XTools 新功能调研](../advice/xtools-feature-deep-research-top10-2026-12-11.html)与本次选定的七项功能，并追加面向所有正式用户的在线升级。计划基线为 `14286b35f432`（本地源码 0.1.40，2026-12-11）。查看 [离线计划](xtools-workflows-development-2026-12-11.html) 和 [任务台账](xtools-workflows-development-2026-12-11-task-status.json)。

<!-- TASK_STATUS_START -->
| 工作项 | 优先级 | 状态 | 预计总耗时（AI 工时） | 实际耗时 | 已完成/总任务 | 完成进度 | 验收依据或备注 |
| --- | --- | --- | ---: | ---: | ---: | ---: | --- |
| [项目工作区保存与恢复](#work-ws) | P0 | 已完成 | 3.45 h | 0.10 h | 5 / 5 | 100% | 保存后重启可恢复，验证缺屏和缺应用 |
| [框选取字与截图 OCR](#work-oc) | P0 | 已完成 | 2.55 h | 0.10 h | 4 / 4 | 100% | 核对中英文命令与已遮盖成品的识别结果 |
| [手势与热键直达 XTools 动作](#work-hk) | P1 | 已完成 | 3.35 h | 0.09 h | 5 / 5 | 100% | 同次触发只执行一次，冲突保持原绑定 |
| [当前应用快捷键速查](#work-qs) | P1 | 已完成 | 2.30 h | 0.10 h | 4 / 4 | 100% | 对照实际菜单，覆盖缓存、焦点和权限降级 |
| [截图与文件临时架](#work-sh) | P1 | 已完成 | 2.50 h | 0.10 h | 4 / 4 | 100% | 验证多文件拖出和交付后清理 |
| [配置导出与迁移预览](#work-cf) | P1 | 已完成 | 3.60 h | 0.09 h | 5 / 5 | 100% | 导入可预览，验证失败回滚与重启恢复 |
| [问题复现短录屏](#work-rv) | P2 | 已完成 | 3.75 h | 0.12 h | 5 / 5 | 100% | 实测单屏选区、60 秒上限、裁剪和 MP4 交付 |
| [在线升级与公开分发](#work-up) | P0 | 已完成 | 9.05 h | 1.09 h | 12 / 12 | 100% | 公开版自动更新，连续两次升级核对权限与功能 |
| **合计** | — | 已完成 | **30.55 h** | 1.78 h | **44 / 44** | **100%** | 只汇总末级任务 |
<!-- TASK_STATUS_END -->

预计总量为 **30.55 h AI 工时**，含阅读、编码、定向测试和验证记录。实体触控板、外接屏及目标 macOS 的可用性另行记录。Apple 公证等待、测试设备准备与生产发布确认单独记录。实施前的本次文档编写用时不计入任务实际耗时。

## 实施顺序与依赖

采用**合并发布**节奏：按 P0 → P1 → P2 顺序推进并统一合入，在线升级与公开分发（UP）作为公开包发布门禁随全量能力合并发布。

1. **先交付 P0（15.05 h）**　工作区恢复和 OCR 原计划共 6.00 h，OCR 阶段产出共用框选入口。新增的在线升级与公开分发预计 9.05 h，可独立推进，并作为最终公开包发布门禁。
2. **再交付 P1（11.75 h）**　先完成前台快捷键速查与临时架的各自入口。动作直达接入工作区、取字和速查。配置迁移的基础编解码（`CF-01`）在 `WS-01` 与 `HK-01` 完成后即可并行启动，最终集成（`CF-05`）复用已稳定的数据、热键适配器并覆盖临时架的 Finder 命令。
3. **最后交付 P2（3.75 h）**　短录屏使用 P0 的框选能力。编码夹具可独立实现。

图中标记各功能之间的关键交付关口（细粒度前置如 `CF-01` 依赖 `WS-01`/`HK-01` 见末级任务与 JSON 的 `dependsOn`）。分颜色展示 P0、P1、P2，台账目前各项均为未开始。

```mermaid
flowchart LR
    WS["P0 工作区恢复（WS-05）"]
    OC["P0 框选取字（OC-04）"]
    Region["P0 共用框选（OC-02）"]
    QS["P1 前台快捷键速查（QS-03）"]
    HK["P1 动作直达（HK-04）"]
    SH["P1 截图与文件临时架（SH-03）"]
    CF["P1 配置迁移（CF-05）"]
    RV["P2 短录屏（RV-05）"]
    UP["P0 在线升级（UP-12）"]
    Public["正式渠道合并发布"]
    Region --> OC
    Region --> RV
    OC --> HK
    WS --> HK
    QS --> HK
    WS --> CF
    HK --> CF
    SH -. Finder命令联调 .-> CF
    SH -. 会话态空闲保护 .-> UP
    RV -. 录屏态空闲保护 .-> UP
    CF --> Public
    RV --> Public
    UP --> Public
    classDef p0 fill:#eef2ff,stroke:#4f46e5,color:#26236a;
    classDef p1 fill:#f0f9ff,stroke:#0369a1,color:#0c4a6e;
    classDef p2 fill:#fff7ed,stroke:#c2410c,color:#7c2d12;
    classDef done fill:#ecfdf5,stroke:#10b981,color:#065f46;
    class WS,OC,Region,UP p0
    class QS,HK,SH,CF p1
    class RV p2
```

## 组件与关键调用

复用工作台、授权页、现有窗口摆放、截图结果身份和 Finder 桥接。macOS 最低目标为 14.0，保留现有签名、Bundle ID 和构建入口。相关基线可核对 `build.sh:6,22–30`、`App/Info.plist:4,14–16`、`test.sh:7–31`。

### 组件与结果来源

```mermaid
flowchart LR
    Input["状态栏、手势与热键"] --> Dispatch["内置动作分发"]
    Dispatch --> Work["工作区预览与窗口摆放"]
    Dispatch --> Crop["共用框选"]
    Record["截图菜单的录制入口"] --> Crop
    Dispatch --> Short["前台应用菜单索引"]
    Crop --> OCR["Vision 文字与预览"]
    Crop --> Video["短录屏、裁剪与 MP4"]
    Card["已提交截图成品"] --> OCR
    Card --> Shelf["临时架与文件交付"]
    Finder["Finder 已验证的选中项"] --> Shelf
    Merge["配置迁移事务"] --> Stores["工作区、手势、热键、截图和 Finder 存储"]
    Work --> Stores
```

### 工作区保存后的恢复

```mermaid
sequenceDiagram
    actor U as 用户
    participant W as 工作区控制器
    participant A as 运行应用清单
    participant P as 窗口摆放
    U->>W: 选择模板并预览
    W->>A: 解析 bundle ID 与当前显示器
    A-->>W: 已运行、待启动或缺失
    W-->>U: 显示目标屏与项目状态
    alt 用户确认
        W->>A: 启动已确认缺失且已安装的应用
        W->>W: 核对当前 Space、窗口身份与授权
        W->>P: 放置确认的普通窗口并读回
        P-->>W: 每应用结果与限制
        W-->>U: 发布成功项、失败原因与单项重试
    else 用户取消
        W-->>U: 关闭预览
    end
```

### 配置确认、提交与恢复

```mermaid
sequenceDiagram
    actor U as 用户
    participant V as 迁移预览
    participant J as 本机事务日志
    participant P as 配置存储
    U->>V: 选择配置文件
    V->>P: 读取目标机配置与已注册槽位
    V-->>U: 显示差异、冲突和需重选的资源
    U->>V: 确认所选模块
    V->>J: 持久写入 prepared 与旧值
    V->>P: 应用并逐项回读
    alt 全部成功
        V->>J: 写入 committed 并清理
        V-->>U: 显示已应用配置
    else 失败或中断
        J->>P: 按旧值回读恢复
        J-->>U: 显示回滚或待恢复状态
    end
```

### 短录屏会话状态

```mermaid
stateDiagram-v2
    state "空闲" as Idle
    state "框选" as Selecting
    state "授权与会话准备" as Preparing
    state "录制中" as Recording
    state "写入收尾" as Finalizing
    state "预览与裁剪" as Review
    [*] --> Idle
    Idle --> Selecting : 发起录制
    Selecting --> Preparing : 确认单屏选区
    Selecting --> Idle : Esc 或屏幕变化
    Preparing --> Recording : 首帧写入
    Preparing --> Idle : 超时或权限失败
    Recording --> Finalizing : 停止或 60 秒到期
    Recording --> Idle : 睡眠、拔屏或中断并清理
    Finalizing --> Review : 成品可播放
    Finalizing --> Idle : 写入失败并清理
    Review --> Idle : 关闭并回收会话
```

### 在线升级的渠道与授权

| 场景 | 进入自动升级的方式 | 授权预期 |
| --- | --- | --- |
| 已装可升级的正式版（`com.dockerun.xtools`） | 通过固定 HTTPS 源自动检测并安装。保留实际安装路径 | 同一 macOS 用户、同一正式 Team 与正式 Bundle ID、主包与嵌套组件满足既有签名要求时，验证辅助功能、屏幕录制和 Finder 扩展延续 |
| 现有旧版（`local.xtools.app`）或尚无更新器的版本 | 手动安装一次首个带更新器的正式公证包（`com.dockerun.xtools`） | 因 Bundle ID 从 `local.xtools.app` 一次性切换为正式反向域名且签名身份变更，按系统提示重新授权一次，后续正式版均沿新身份自动继承 |
| 开发版/预发版（`.dev` / `.staging`）或不同 Team | 从正式发布入口安装正式包（与开发/预发版按 Bundle ID 隔离） | 开发、预发与正式版独立记录权限与扩展，互不抢占 |
| 新用户首次安装或换 Mac | 安装公证过的正式包，首次启用所需功能 | 系统权限按用户与设备授权 |
| 系统共享安装目录或受管设备 | 使用原安装路径与系统允许的安装流程 | 目录写入或组织策略可能要求管理员操作。与原有功能权限分开记录 |

正式包使用独立的 Developer ID 发布身份、正式反向域名 Bundle ID（`com.dockerun.xtools` / `com.dockerun.xtools.finder`）和 Sparkle EdDSA 校验，公证完成后再签分发归档。用户侧通过公开 HTTPS 下载，发布侧使用 `ubuntu@dockerun.com` 将归档放入 `~/workspace/xtools/release/public/stable/`。在 `UP-01` 阶段先用只读探针确认现有 OpenResty 的 TCP 443 站点、证书及权限，再固化正式 `SUFeedURL`。 [Sparkle 的自动更新与签名选项](https://sparkle-project.org/documentation/customization/) · [Sparkle 的签名 appcast 与归档](https://sparkle-project.org/documentation/publishing/) · [Apple 指定签名要求](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements) · [Apple 公证与附票据流程](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) · [NGINX 静态位址映射](https://nginx.org/en/docs/http/ngx_http_core_module.html#alias)

当前权限连续性仅有本机自用签名和手工替换的记录。对外承诺以前一次正式包为起点的两轮联网升级结果为准。Apple Silicon、Intel 与所支持 macOS 组合均在各自环境验收。 [Sparkle 2.10.1 官方发布](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1) · [Sparkle 空闲安装回调](https://sparkle-project.org/documentation/api-reference/Protocols/SPUUpdaterDelegate.html) · [Apple Universal 2 构建](https://developer.apple.com/documentation/apple-silicon/building-a-universal-macos-binary)。本地基线见 `docs/acceptance/xtools-0.1.9.md:5–24`。

### 在线升级发布与重启时序

```mermaid
sequenceDiagram
    actor R as 发布端
    participant S as OpenResty
    participant X as XTools
    participant M as macOS
    R->>R: 固定身份签名、公证及 EdDSA 校验
    R->>S: SSH 暂存并核对摘要
    R->>S: 先发布版本包，再切换已签 appcast
    X->>S: HTTPS 检查适用版本
    S-->>X: 已签 appcast 与下载包
    X->>X: 验签并等待工具空闲
    alt 验证通过且系统允许
        X->>M: 用 Sparkle 原地替换与重新打开
        M-->>X: 新版本进程运行
        X->>M: 只读检查授权和实际能力
    else 网络、签名或写权限出错
        X-->>M: 保持可用版本并反馈状态
    end
```

### 在线升级会话状态

```mermaid
stateDiagram-v2
    state "当前版本可用" as Ready
    state "检查签名更新索引" as Check
    state "下载与验签" as Download
    state "等待工具空闲" as Wait
    state "原地安装与重启" as Install
    state "新版本可用并读回权限" as Running
    state "可重试或需系统操作" as Status
    [*] --> Ready
    Ready --> Check : 自动到期或手动检查
    Check --> Download : 有兼容的较新版本
    Check --> Ready : 无适用更新
    Check --> Status : 离线或索引签名失败
    Download --> Wait : 包校验通过
    Download --> Status : 下载或校验失败
    Wait --> Install : 达到空闲阈值
    Install --> Running : 安装并重新打开
    Install --> Status : 系统授权或安装错误
    Status --> Ready : 显示处理状态
    Running --> Ready : 继续使用
```

## 末级任务

以下标记「新增」的目标与套件命令在实施相应任务时创建。验收套件按工作项命名。每个 `run.sh` 仅运行可重复执行的离线/隔离自动化夹具：支持传入任务 ID 运行该组夹具，`all` 运行该套件全部自动化任务，未知 ID 以非零状态退出；涉及真机、实体触控板、双屏、聊天客户端、公证或多架构矩阵的人工核验统一归入对应 `LiveChecklist.md` 与 `docs/acceptance/*.md` 签收，不阻塞自动化 `run.sh all`。生成的测试产物放在 `build/`。独立命令先编译目标 Swift 文件及夹具。

<a id="work-ws"></a>

### 1. 项目工作区保存与恢复

**P0 · 3.45 h · 5 项**

在窗口汇聚中保存当前分组为命名模板。在一个目标显示器的当前桌面恢复普通窗口。能够预览待启动与不可恢复的应用，结果逐项可见。

<a id="ws-01"></a>

#### WS-01 工作区文件与版本校验

**0.55 h** · 可独立启动

- **目标文件**　新增 `WindowGather/WorkspaceTemplate.swift` 的 `WorkspaceTemplate`、`WorkspaceLayoutSpec` 和 `WorkspaceTemplateStore`，新增 `WindowGather/Tests/Workspaces/run.sh` 与 `main.swift`。
- **现状**　现有 `WindowGatherGroup`、`GatheredAppItem` 只记录运行期的 PID、窗口 ID 与位置，重启后无法找回。
- **实施**
  1. 定义 `WorkspaceTemplate(id: UUID, name: String, apps: [AppEntry], layout: WorkspaceLayoutSpec, preferredDisplayID: String?)`。`AppEntry` 保存 `bundleID`、显示名与 `regionIndex`。布局字段保存稳定的 `mode`、`preset`、`columns`、`row` 和可选 `normalizedFrame`。
  2. 定义 `WorkspaceTemplateStore.load() throws -> [WorkspaceTemplate]` 与 `replaceAll(_ templates: [WorkspaceTemplate]) throws`。文件为 `~/Library/Application Support/XTools/workspaces-v1.json`，根对象为 `{schemaVersion:1,workspaces:[…]}`。同目录原子替换，目录权限 `0700`，文件权限 `0600`。
  3. 核对模板 UUID、名称及应用去重、有效区域、有限且有序的分隔值及 1 MiB 文件上限。遇解码错误返回可见错误，旧文件留作修复。
  4. 存储适配器接收初始化参数 `directory: URL`，所有写失败和重启夹具使用独立目录。
- **约束**　稳定模式标识使用 `maximized/tiled`，预设标识用 `columns/threeColumns/rows/quadrants`。持久对象只保存应用标识，当前窗口与桌面身份留在会话。
- **验收**　`bash WindowGather/Tests/Workspaces/run.sh WS-01`。往返后模板相等。旧文件缺失返回空列表，非法区域、重复 ID、浮点溢出和模拟写入失败均得到明确错误。写失败前后旧字节一致。
- **源码依据**　`WindowGather/WindowGatherGroups.swift:119–160` · `WindowGather/WindowGatherController.swift:24–41`

<a id="ws-02"></a>

#### WS-02 分区与自定义范围的保存和还原

**0.60 h** · 前置 [WS-01](#ws-01)

- **目标文件**　修改 `WindowGather/WindowGatherGroups.swift:43–116` 的 `WindowGatherLayout`，新增 `WindowGather/WorkspaceLayoutMapping.swift` 的 `WorkspaceLayoutMapping.capture(group:display:)` 与 `resolve(_:pidsByBundleID:display:)`。
- **现状**　现在的分隔线与应用分配用于单个运行期分组，固定屏幕坐标无法直接用于另一块屏幕。
- **实施**
  1. 从 `NSRunningApplication(processIdentifier:)` 提取 bundle ID。首版每个模板只接受一个应用标识对应一个分区，重复或缺标识在保存预览中列出并跳过。
  2. 以 `NSScreen.visibleFrame` 为参考，归一化 `x=(rect.minX−frame.minX)/frame.width`、`y` 同理，宽高除以参考尺寸。恢复反算后调用 `WindowGatherGeometry.clampStageFrame`。使用现有布局分隔线的约束及 `assign`，显示器缩小时回执标明压缩。
  3. 布局恢复只映射已解析的运行 PID，沿用原始应用顺序作为无手动分配时的顺序。
- **约束**　原有布局编辑仍由 `choose`、`setDivider` 与 `assign` 约束。全范围模板用 `nil` 表达，重启后按当前可用区域计算。
- **验收**　`bash WindowGather/Tests/Workspaces/run.sh WS-02`。覆盖四种预设及 1×、2×、负坐标双屏、缩小单屏夹具。等尺寸重建的范围误差 ≤1 pt，跨尺寸均在可用范围内，同应用只出现一次。
- **源码依据**　`WindowGather/WindowGatherGroups.swift:43–116` · `WindowGather/WindowGatherModel.swift:26–45` · `App/MenuBarPreferences.swift:25–36`

<a id="ws-03"></a>

#### WS-03 恢复预览与应用启动

**0.75 h** · 前置 [WS-01](#ws-01)

- **目标文件**　新增 `WindowGather/WorkspaceRestorePlan.swift` 的 `WorkspaceRestorePlan` 和 `WorkspaceRestorePlanner.preview(_:invocationDisplayID:)`，在 `WindowGather/WindowGatherController.swift:182–246` 接入运行应用与屏幕清单。
- **现状**　汇聚只能从已运行应用选取，现有入口没有待启动、缺失或多进程匹配的预览。
- **实施**
  1. 屏幕选择按用户指定 → 仍连接的模板屏 → 调用时所在屏 → 主屏。模板屏不可用时把实际将使用的屏幕写进预览。选定屏在确认前断开时刷新预览。
  2. 用 bundle ID 匹配运行中的 `.regular` 进程。唯一已运行进程复用，多个候选标记待明确选择，未运行时用 `NSWorkspace.urlForApplication(withBundleIdentifier:)` 确认安装。列出可恢复、待启动、未安装和冲突。
  3. 确认动作才调用 `NSWorkspace.openApplication(at:configuration:)`，使用 `activates=false` 和单次批次 5 秒等待上限。以 completion handler 和单调时钟关闭该批次。超时逐项提示，迟到回调以本次 generation 丢弃。
- **约束**　每次确认重算当前屏幕和进程。恢复器只启动预览中已确认的应用。未恢复的应用进入单项重试。
- **验收**　`bash WindowGather/Tests/Workspaces/run.sh WS-03`。三组夹具验证唯一匹配、缺失、重复 bundle、屏幕拔出与启动超时。预览副作用计数为零，确认时每个可启动 app 至多调用一次。
- **源码依据**　`WindowGather/WindowGatherController.swift:175–232` · `WindowGather/WindowGatherSpaceManager.swift:273–279`

<a id="ws-04"></a>

#### WS-04 恢复普通窗口并回报每个应用

**0.80 h** · 前置 [WS-02](#ws-02)、[WS-03](#ws-03)

- **目标文件**　修改 `WindowGather/WindowGatherController.swift:476–599`，新增 `restoreWorkspace(_ confirmed: WorkspaceRestorePlan) async -> WorkspaceRestoreReceipt`，复用 `WindowGather/WindowGatherPlacement.swift:105–170` 的 `place`。
- **现状**　普通汇聚允许新建桌面、解除窗口全屏与回收别的 Space，恢复模板需要严格匹配预览已确认的窗口。
- **实施**
  1. 在主线程重验辅助功能、使用中的分组状态、显示器与当前 Space。一应用候选取 `WindowGatherAX` 的唯一可验证普通窗口。多个候选优先接受唯一可确认的焦点或主窗口，否则要求用户选或显示跳过。
  2. 用当前 `CGWindowListCopyWindowInfo(.optionOnScreenOnly, …)` 和 AX 读到的窗口身份做交叉检查，并保留实时引用，构造 `WindowGatherPlacement.Prepared(accessible: resolved, offSpace: [])`，对 `place` 增加默认保持原行为的 `.currentDesktopOnly` 策略。该策略逐项拒绝已换桌面/失去身份的窗口，使用公开 AX 设置尺寸、位置并读回。
  3. 将仍有效的已放置项目提交到 `WindowGatherGroups`。区分已放置、实际尺寸受限、无权限、窗口已变化与失败项。长操作按任务 ID 防止重入，重试只包含失败项。
- **约束**　模板恢复首版工作在所选显示器的当前桌面。正常汇聚继续沿用原有 `prepare` 与跨桌面策略。部分成功时保留已恢复窗口，未移动的进程保留现有分组归属。
- **验收**　`bash WindowGather/Tests/Workspaces/run.sh WS-04`。夹具验证超时、移除外接屏、全屏和窗口重选时，非目标窗口移动调用为零。成功项框架按已有 `WindowGatherAX.matches` 判定，受限项有回执。原有汇聚测试通过。
- **源码依据**　`WindowGather/WindowGatherController.swift:496–586` · `WindowGather/WindowGatherPlacement.swift:31–71,105–170` · `WindowGather/WindowGatherModel.swift:223–265`

<a id="ws-05"></a>

#### WS-05 工作区页面与重启回归

**0.75 h** · 前置 [WS-04](#ws-04)

- **目标文件**　修改 `WindowGather/WindowGatherView.swift:504–559` 和 `App/main.swift:104–130`，新增 `WindowGather/WorkspaceRestoreView.swift` 的 `WorkspaceRestoreView`，在 `WindowGatherController` 提供 `showWorkspacePreview(id:)`。
- **现状**　现有分组卡支持编辑与解散，缺少模板保存、列表和恢复结果。快速动作需要可绑定的稳定入口。
- **实施**
  1. 在分组卡增加「保存为工作区」，在窗口汇聚页面放常用模板列表。选中模板后显示屏幕、应用状态和启动选项，确认后显示实际结果。
  2. 删除模板前显示受影响的快捷动作。模板 UUID 查找失败时返回可见结果，由快捷动作设置页引导改绑。
  3. 把重启后恢复、缺屏选择、未安装应用和一个多窗口应用写入 `docs/acceptance/xtools-workspaces.md`，使用无敏感内容的测试窗口。
- **约束**　菜单和内部动作进入同一预览。只有恢复确认会移动或启动明确匹配的应用。取消可以立即返回原桌面操作。
- **验收**　自动化：`bash WindowGather/Tests/Workspaces/run.sh WS-05` 验证视图状态、删除模板影响提示与失效 UUID 引导。人工签收：在 `docs/acceptance/xtools-workspaces.md` 记录真机分别恢复「开发」「会议」各 5 次（覆盖重启、拔屏和缺应用，无无关窗口移动，并标明双屏设备）。
- **源码依据**　`WindowGather/WindowGatherView.swift:504–559` · `App/main.swift:104–130`

<a id="work-oc"></a>

### 2. 框选取字与截图 OCR

**P0 · 2.55 h · 4 项**

从菜单栏框选取字，或在截图结果卡提取当前成品的文字。中英文结果在本机处理，用户预览、编辑和确认复制。

<a id="oc-01"></a>

#### OC-01 本地识别与文本输出模型

**0.55 h** · 可独立启动

- **目标文件**　新增 `Screenshots/CaptureTextRecognition.swift` 的 `CaptureTextRecognition.recognize(_ image: CGImage) async throws -> [CaptureTextLine]`，新增 `Screenshots/Tests/OCR/run.sh` 与 `main.swift`。
- **现状**　当前截图只输出图像，取字原型有 Vision API 可行性，应用没有消费识别结果的入口。
- **实施**
  1. 使用 `VNRecognizeTextRequest` 的 `.accurate`，筛选 `supportedRecognitionLanguages()` 支持的 `zh-Hans`、`en-US`。关闭自动语言纠正以保留技术字符。在有界后台工作队列做 Vision 请求。
  2. 返回候选字符串、原图归一化 boundingBox 和置信度。首版文本按 Vision 行结果呈现，稳定按上到下、同一行左到右整理，保留每条识别行供手工校正。
- **约束**　内存中的 CGImage 才进入引擎，识别不落盘、不发网络请求。剪贴板写入由后续预览负责。
- **验收**　`bash Screenshots/Tests/OCR/run.sh OC-01`。用合成图覆盖中英文、命令标点、空白、已遮盖字样与取消。5 类清晰夹具的可见行逐字相等，空白输出无行，遮盖编号在返回值中出现次数为 0。
- **源码依据**　`Screenshots/CaptureResult.swift:3–24` · `Screenshots/CaptureMarkup.swift:207–238` · `docs/advice/xtools-feature-deep-research-top10-2026-12-11.html:708–713`

<a id="oc-02"></a>

#### OC-02 共用框选与取消契约

**0.70 h** · 可独立启动

- **目标文件**　修改 `Screenshots/AreaCaptureEditor.swift:10–206` 和 `Screenshots/ScreenshotTool.swift:364–454`，新增 `Screenshots/CaptureRegionSelection.swift` 的 `CaptureRegionSelection.pick(purpose:) async throws -> CaptureRegion`。新增 `Screenshots/Tests/OCR/RegionSelection/main.swift` 的范围选择夹具。
- **现状**　编辑器现有回调提交图像文档，滚动区域是布尔切换。OCR 与短录屏需要得到经校验的范围，并能区分是否跨屏。
- **实施**
  1. 让 `AreaCaptureEditor` 增加带默认值的 `.selectRegion` 用途或同一选择驱动的范围回调。确认输出当前 `CaptureRegion(rect:displays:)`，从现有控件复用拖拽、方向键、Escape 和清理。
  2. `CaptureRegionPurpose.text` 允许按现有混合缩放规则截取多屏，`.recording` 要求一个屏完整包含选区。确认为 `CaptureDisplay` 快照并完成 overlay 收尾后才向调用者发送。通过 token 保证一次成功、失败或取消。
  3. 收集外部屏幕重新配置、锁屏和睡眠的现有终止事件。配置已变化时取消并要求重新框选。
- **约束**　维持区域截图、滚动截图、重复区域与钉图编辑的调用方式以及焦点回退。范围请求自身不做截图文件交付。**`Screenshots/*.swift` 全目录不得引入对 `App/` 或其他业务目录的反向依赖**，确保 `test.sh:24` 与本独立编译门禁持续可编译。
- **验收**　`mkdir -p build && xcrun swiftc -swift-version 5 -warnings-as-errors Gestures/ShortcutChord.swift Gestures/ShortcutCaptureSession.swift Screenshots/*.swift Screenshots/Tests/OCR/RegionSelection/main.swift -o build/check-ocr-region && build/check-ocr-region`。模拟框选、Esc、屏幕变更和双回调各 5 轮，结果 1 次/轮、覆盖层均释放。文字跨屏与录屏跨屏分别验证允许并按规则拒绝。运行现有截图套件。
- **源码依据**　`Screenshots/AreaCaptureEditor.swift:121–206` · `Screenshots/ScreenshotTool.swift:364–454` · `Screenshots/CaptureMarkup.swift:296–330`

<a id="oc-03"></a>

#### OC-03 框选与结果卡取字入口

**0.65 h** · 前置 [OC-01](#oc-01)、[OC-02](#oc-02)

- **目标文件**　修改 `Screenshots/ScreenshotTool.swift:123–150,223–249,364–374` 的 `ScreenshotTool` 与 `Screenshots/CapturePresentation.swift:88–122,363–425` 的 `CaptureCardView`，新增 `Screenshots/CaptureOCRController.swift`。
- **现状**　已有截图忙状态和结果卡专用动作。独立运行识别容易在结果卡替换、取消或权限变化后写回旧请求。
- **实施**
  1. 提供 `ScreenshotTool.captureTextArea()`，沿用屏幕录制授权入口。选区确认后用现有 `snapshot` 捕获像素并提交到 OCR 控制器。通过菜单栏「框选取字」调用。
  2. 为结果卡加入「取字」，将闭包绑定到当时的 `CaptureResult.id` 与不可变 `image`。读取已提交的最终像素，保留截图本身的交付习惯。
  3. 所有入口共用 `OCRRequest(id: UUID, source: .region/.result(UUID))`，重新开始或取消时取消旧工作并递增 generation。主线程发布前核对 token。
- **约束**　独立框选取字只做当次识别。读取既有结果卡图片可以在当前会话内完成，屏幕权限预检用于新抓取。
- **验收**　`bash Screenshots/Tests/OCR/run.sh OC-03`。用私有剪贴板及延迟返回夹具连续交错 20 次请求。旧图结果回填为零、显式复制前剪贴板变化为零、选择失败有具体状态。复测原结果卡的复制、保存、拖放。
- **源码依据**　`Screenshots/ScreenshotTool.swift:137–150,223–249,279–292,364–374` · `Screenshots/CapturePresentation.swift:88–122,363–425`

<a id="oc-04"></a>

#### OC-04 可编辑预览、复制和真机验收

**0.65 h** · 前置 [OC-03](#oc-03)

- **目标文件**　新增 `Screenshots/CaptureOCRPreview.swift` 的 `CaptureOCRPreview` 与 `CaptureOCRClipboard.copy(_:to:)`，在 `App/main.swift:104–130,299–309` 接入外部前台状态。
- **现状**　识别结果需要可校对的发布动作，取消或点击到新的应用时不应触发迟到复制。
- **实施**
  1. 预览使用可编辑文本区、文字数和「复制文字」「取消」。默认保留识别行换行。用户确认时仅向当前目标板写 `.string`，为空禁用复制。
  2. Esc、关窗及请求替换立即销毁预览状态，沿用当前截图的前台归还逻辑。全程在主线程核验授权与代次。
  3. 在 `docs/acceptance/xtools-ocr.md` 记录 30 张合成或非私密截图，包括中英报错、命令、长段与已遮盖编号，区分清晰小样与模糊输入。
- **约束**　预览中的手工修改只影响即将复制的文本，不回写截图或原应用。复制失败显示可重试状态。`Screenshots/CaptureOCRPreview.swift` 不得反向依赖 `App/` 类型，前台状态通过回调注入。
- **验收**　自动化：`bash Screenshots/Tests/OCR/run.sh OC-04` 验证预览编辑、Esc/取消、切应用与剪贴板写入门禁（逾时/取消写剪贴板为零）。人工签收：在 `docs/acceptance/xtools-ocr.md` 记录真机框选与结果卡各 10 次、取消及切应用各 5 次、30 张样本核对结果。
- **源码依据**　`Screenshots/ScreenshotTool.swift:336–361,414–454` · `Screenshots/AreaCaptureEditor.swift:173–206` · `App/main.swift:299–309`

<a id="work-hk"></a>

### 3. 手势与热键直达 XTools 动作

**P1 · 3.35 h · 5 项**

让取字、重复截图、选择命名工作区和前台应用键位速查使用同一份内置动作。手势按已有应用范围匹配，热键由用户单独绑定。

<a id="hk-01"></a>

#### HK-01 内置动作契约与手势数据兼容

**0.55 h** · 可独立启动

- **目标文件**　修改 `Gestures/GestureBindings.swift:133–218,247–274` 的 `GestureBindingAction`、`GestureBindingStore`，新增 `App/Tests/ToolCommands/run.sh` 与 `main.swift`。
- **现状**　现有规则可持久化组合键或标签动作，没有可引用具体工作区的动作值。
- **实施**
  1. 定义 `XToolsCommand: Hashable, Codable`，用 `kind` 和可选 `workspaceID` 表达 `.recognizeRegion`、`.repeatCapture`、`.restoreWorkspace(UUID)`、`.showFrontAppShortcuts`。为 `GestureBindingAction` 增加 `.toolCommand(XToolsCommand)`。
  2. 手势存储摘取统一的有效性检查，读取优先级 `.v3`、`.v2`、`.v1`。首次正常保存写 `gestures.bindings.v3`，保留 v1/v2 回退，原默认规则、范围、优先级和 `.ignore` 行为沿用。
  3. 对现有穷尽 `switch` 新增分支。与查询页的区别由动作类型表达，`shortcut(for:)` 对内部动作返回 nil。
- **约束**　编码只接受固定动作和类型化参数。模板引用缺失时运行期报告，旧规则仍能打开修改。
- **验收**　`bash App/Tests/ToolCommands/run.sh HK-01`。旧 v1/v2 样本逐项等值读入。新动作往返，未知 kind、非法 UUID 与重复规则得到明确结果，原样本字节保持一致。
- **源码依据**　`Gestures/GestureBindings.swift:133–218,247–274` · `Shortcuts/ShortcutInspectorView.swift:328–369`

<a id="hk-02"></a>

#### HK-02 手势安全分发与主线程检查

**0.75 h** · 前置 [HK-01](#hk-01)

- **目标文件**　修改 `Gestures/GestureActions.swift:35–135` 的 `submit` 与 `currentIssue`，修改 `Gestures/GestureController.swift:40–59,272–298`，新增 `App/ToolCommandDispatcher.swift` 的 `dispatch(_:context:)`。
- **现状**　当前手势分发依赖 `ShortcutChord`，内部动作需要复用前台检查、测试模式和四指双击配对。
- **实施**
  1. 在现有串行队列复用时间、前台 PID、generation 与四指同窗检查。首击只配对。确认动作时切回主线程，再验证预览模式、前台、系统安全输入与当前 generation，调用内置分发。
  2. 运行时区分输入来源 `.gesture/.hotkey/.menu`，在调用前以当前工具状态返回忙碌、无授权、模板不可用或已交给目标模块。已有组合键继续使用定向事件路径。
  3. 保留 `onActionOutcome` 时代的诊断语义。动作结果由工具确认状态呈现，避免刚发起就报完成。
- **约束**　保持现有手势采集进程和 Rust 状态机。预览、失焦、过期、录键和安全输入期间送达内置动作次数为零。
- **验收**　`bash App/Tests/ToolCommands/run.sh HK-02`。夹具各 10 轮前台正常、测试模式、失焦和安全输入。期望送达 10/0/0/0，四指首击为零，已有组合键复用与排除规则通过 `bash Gestures/Tests/run.sh`。
- **源码依据**　`Gestures/GestureActions.swift:35–135` · `Gestures/GestureController.swift:40–59,272–298` · `Gestures/ShortcutCaptureSession.swift:184–193`

<a id="hk-03"></a>

#### HK-03 注册多动作热键与原绑定回退

**0.80 h** · 前置 [HK-01](#hk-01)

- **目标文件**　新增 `App/ToolCommandHotKeys.swift` 的 `ToolCommandHotKeys.replace(_:) throws`，参考 `Screenshots/CaptureHotKey.swift:5–64` 和 `Gestures/ShortcutChord.swift:96–121`，保存键 `toolCommands.hotkeys.v1`。
- **现状**　现有截图热键是一实例一槽位，直接复制相同 Carbon signature 会干扰多动作与收键。
- **实施**
  1. 使用单个 Carbon handler 和独立 signature `0x58544B59`，按唯一 UInt32 注册 ID 路由。只接受可用 `ShortcutChord` 且包含 Control、Option、Command 之一。拒绝与截图热键或同批键位重复。
  2. 差异注册中保留已有有效槽位，先申请新增槽位，成功后切换映射再撤销废弃槽位。任一注册失败撤销本次新增，旧映射和持久值保持可用。
  3. 按下与抬起都交给 `ShortcutRecorder.handleRegisteredHotKey`。未被录入消费且安全输入关闭的非重复按下才执行。按键释放后允许下次触发。关闭时撤销本工具句柄。
- **约束**　记录放在 `toolCommands.hotkeys.v1`，格式为动作与组合键数组。全局快捷键由用户启用，默认空。已知注册冲突显示占用状态。
- **验收**　`bash App/Tests/ToolCommands/run.sh HK-03`。模拟同批重复、被外部进程占用、替换中途失败、持键重复和录键消费。失败后原注册表和偏好一致，按住只触发一次，退出后临时槽位全部可注册。
- **源码依据**　`Screenshots/CaptureHotKey.swift:5–64` · `Screenshots/ScreenshotTool.swift:174–185` · `Gestures/ShortcutChord.swift:96–121` · `Shortcuts/HotKeyAvailability.swift:7–28`

<a id="hk-04"></a>

#### HK-04 动作选择、热键设置与模块接线

**0.75 h** · 前置 [HK-02](#hk-02)、[HK-03](#hk-03)、[WS-05](#ws-05)、[OC-04](#oc-04)、[QS-03](#qs-03)

- **目标文件**　修改 `App/GestureBindingsView.swift:94–147,174–212`、`App/ToolModel.swift:40–95`、`App/ControlCenter.swift:123–129`，新增 `App/ToolCommandSettingsView.swift`。更新 `Shortcuts/ShortcutInspectorView.swift:328–369` 的 `matches` 与 `Shortcuts/ShortcutEvidence.swift:4` 的 `ShortcutReviewTarget`。
- **现状**　现有编辑器只列组合键和已定义动作，快捷键冲突查询也需要知道新热键的实际来源。
- **实施**
  1. 在手势动作菜单加入「XTools 动作」。选择恢复时绑定具体的 `WorkspaceTemplate.id` 并显示名称。热键管理页用现有 `ShortcutRecorder` 录入和验证，冲突需可返回修改。
  2. `ToolModel` 为四种动作提供各自闭包，向 OCR、重复截图、工作区预览与速查传当前调用上下文。闭包由 App 装配，证据索引增加本机实际注册的 XTools 热键条目，使用 `.toolCommands` 审查目的地和确定的设置入口。
  3. 缺失模板可从禁用理由与模板列表定位。手势编辑器的采纳流程保留 `.toolCommand` 配置值。
- **约束**　复用现有模块入口和授权。重复截图没有上次区域时显示原有提示。模板动作直接打开对应预览。
- **验收**　`bash App/Tests/ToolCommands/run.sh HK-04`。新增、修改、移除绑定后重启回读。4 个内置动作都有稳定名称、授权失败提示和原入口。快捷键冲突可定位到新动作配置。
- **源码依据**　`App/GestureBindingsView.swift:94–147,174–212` · `App/ToolModel.swift:40–95` · `App/ControlCenter.swift:123–129` · `Shortcuts/ShortcutInspectorView.swift:328–369`

<a id="hk-05"></a>

#### HK-05 实体触控板与键盘回归

**0.50 h** · 前置 [HK-04](#hk-04)

- **目标文件**　新增 `App/Tests/ToolCommands/LiveChecklist.md` 与 `docs/acceptance/xtools-tool-commands.md`，核对 `App/main.swift:28–65,299–309` 的调用链。
- **现状**　模拟调用只能验证路由、状态和冲突，用户日常使用还涉及物理触控板、真实焦点与睡醒。
- **实施**
  1. 在 Safari 与另一个常用应用分别做 5 次真实触发。重复截图没有选区、工作区模板缺失、速查没有外部前台、屏幕权限撤回分别走一次失败分支。
  2. 用两个本机测试实例争抢同一组合键。实体触控板测试模式只展示，睡醒后再实测一次，检查失焦不补触发。记录实际 macOS 与机器。
- **约束**　测试只使用合成内容，原有误关窗口和浏览器切标签要通过。
- **验收**　自动化：`bash App/Tests/ToolCommands/run.sh HK-05` 与 `bash Gestures/Tests/run.sh` 跑通离线路由/冲突/安全输入夹具。人工签收：在 `docs/acceptance/xtools-tool-commands.md` 记录实体触控板与键盘 4 项动作各场景 5/5 单次触发、睡醒恢复及系统环境证据。
- **源码依据**　`Gestures/GestureController.swift:40–59,272–298` · `App/main.swift:28–65,299–309`

<a id="work-qs"></a>

### 4. 当前应用快捷键速查

**P1 · 2.30 h · 4 项**

调用时锁定原前台应用，按动作名查键位。展示已读来源与覆盖状态，可把选中组合键交给现有的冲突查询。

<a id="qs-01"></a>

#### QS-01 只读前台应用索引与搜索排序

**0.60 h** · 可独立启动

- **目标文件**　新增 `Shortcuts/FrontAppShortcutScan.swift` 的 `FrontAppShortcutScan.scan(_:map:trusted:) -> ShortcutReport` 和 `FrontAppShortcutSearch.match(_:in:)`，新增 `Shortcuts/Tests/FrontApp/run.sh` 与 `main.swift`。
- **现状**　现有查询由组合键驱动，默认索引所有运行中应用。快速查动作名称只需要读当前应用。
- **实施**
  1. 使用 `AppShortcutScan.inventory(running:[app],scope:.running,…)`、`AppShortcutScan.scan` 与 `LiveShortcutMenus.scan`，只扫捕获时的应用身份。AX 阶段上限 1 秒、1600 节点，超限显示部分覆盖。
  2. 按命令文本与菜单路径做大小写、音调不敏感匹配，优先精确、前缀、包含。保留来源。相同 `owner/chord/action` 的运行中记录压过离线重复条目，来源可核查。
  3. 只展示所选应用的动态、离线和其专属配置。历史与默认值单列参考提示。缺少辅助功能时显示可读离线数据。
- **约束**　保持现有组合键查询与扫描策略。该入口以捕获的 app 为目标，延续 Carbon 只能判断槽位的语义。
- **验收**　`bash Shortcuts/Tests/FrontApp/run.sh QS-01`。双应用夹具及偏好覆盖中，非目标应用记录为零。同一菜单优先展示实时来源，双语部分匹配顺序稳定，无 AX 显示离线与限制。
- **源码依据**　`Shortcuts/ShortcutInspectorView.swift:4–63,328–369` · `Shortcuts/AppShortcutScan.swift:53–95,150–186,195–242` · `Shortcuts/ShortcutIndex.swift:9–44`

<a id="qs-02"></a>

#### QS-02 按需快照、缓存及失焦取消

**0.55 h** · 前置 [QS-01](#qs-01)

- **目标文件**　新增 `Shortcuts/FrontAppShortcutModel.swift` 的 `open(for:)`、`refresh()`、`close()`，在 `App/main.swift:54–62` 的前台通知中接入失效信号。
- **现状**　已有全局索引缓存不能作为准确的前台上下文。频繁打开或切换前台时可能显示旧结果。
- **实施**
  1. 调用前捕获 `ShortcutRunningApp` 的 PID、bundle ID 和 URL。只在打开面板或主动刷新时读取。缓存键包含 PID、bundle ID、URL、键盘布局与 AX 状态，缓存 30 秒。
  2. 打开新的上下文或离开、关闭时取消在途任务。用 UUID + app identity 仲裁回填，只有当前仍有效的请求可以发布。
  3. 优先显示有效缓存与上次读取时间。App 退出、PID 换代、键盘布局或权限变化按键失效。
- **约束**　避免周期性全盘扫描。失焦后同一面板快照可关闭，切换应用后重新调用以新应用为准。
- **验收**　`bash Shortcuts/Tests/FrontApp/run.sh QS-02`。用虚拟时间交错 20 个请求，过期回填为零。重复打开命中缓存，改变键盘布局、撤 AX 和更换进程各导致一次重读。
- **源码依据**　`Shortcuts/ShortcutInspectorView.swift:67–105,110–163,218–267` · `App/main.swift:54–62`

<a id="qs-03"></a>

#### QS-03 快捷键浮层与现有冲突查询衔接

**0.65 h** · 前置 [QS-02](#qs-02)

- **目标文件**　新增 `Shortcuts/FrontAppShortcutPanel.swift` 的 `FrontAppShortcutPanel.show(app:)`，修改 `App/main.swift:104–130`、`App/ToolModel.swift:52–55` 的 `query(_:)` 调用处。
- **现状**　现有页面在工作台前台打开后已失去原应用焦点，需要先取应用，再显示动作名搜索面板。
- **实施**
  1. 菜单栏加入「当前应用快捷键」。显示前取得 `NSWorkspace.shared.frontmostApplication` 并验证为外部应用。若 XTools 刚获得焦点，用其最近的外部应用快照并标记来源，应用已退出时提示重选。
  2. 在 AppKit 面板中提供按命令搜索、上下键移动、Esc 关闭、Return 打开详情。键位条目的「查冲突」调用 `model.query(chord)` 并展示工作台。
  3. 面板明确显示目标应用与证据范围。不主动改变已有键位，关闭时仅在仍持有焦点时恢复原应用。
- **约束**　速查可从菜单使用，动作注册可在 HK-04 接入。辅助功能请求通过原设置入口。没有注册归属证据时保留「归属未知」。
- **验收**　`bash Shortcuts/Tests/FrontApp/run.sh QS-03`。可从实用入口打开、筛选、转冲突页与从键盘关闭。连续切换两个应用 10 轮，应用名称、搜索内容及预填组合键都匹配当前上下文。
- **源码依据**　`App/main.swift:104–130` · `App/ToolModel.swift:52–55` · `App/ControlCenter.swift:123–129` · `Shortcuts/HotKeyAvailability.swift:16–28`

<a id="qs-04"></a>

#### QS-04 真实菜单和键位来源核对

**0.50 h** · 前置 [QS-03](#qs-03)

- **目标文件**　新增 `Shortcuts/Tests/FrontApp/LiveChecklist.md` 与 `docs/acceptance/xtools-front-app-shortcuts.md`，复核 `Shortcuts/ShortcutInspectorView.swift:328–369,381–420`。
- **现状**　合成夹具不能覆盖 Safari、原生菜单和 Electron 的实际可读性。
- **实施**
  1. 用 Safari、VS Code 与 TextEdit 各取 10 项明确带键位的当前菜单命令，逐项记录可读来源。比较同键在不同前台应用里的用途。
  2. 用可控热键占用程序和缺权限环境核对误判。分别实测快速切应用、Esc 回焦、冷读和有缓存再次打开。
- **约束**　动态菜单拿不到时提供当前结果与原因。Carbon 槽位状态继续沿用现有探测。
- **验收**　自动化：`bash Shortcuts/Tests/FrontApp/run.sh QS-04` 验证离线菜单解析与缺权限降级夹具。人工签收：在 `docs/acceptance/xtools-front-app-shortcuts.md` 记录 Safari、VS Code、TextEdit 实测 30/30 核对结果及不可读项证据。
- **源码依据**　`Shortcuts/AppShortcutScan.swift:195–242` · `Shortcuts/HotKeyAvailability.swift:7–28` · `App/ControlCenter.swift:123–129`

<a id="work-sh"></a>

### 5. 截图与文件临时架

**P1 · 2.50 h · 4 项**

通过截图结果卡或 Finder 右键显式加入，支持会话内多选、拖出、删除和清空。

<a id="sh-01"></a>

#### SH-01 会话临时架存储与文件身份

**0.55 h** · 可独立启动

- **目标文件**　新增 `App/ShelfStore.swift` 的 `ShelfStore.addCapture(_:)`、`addFinderFiles(_:)` 与 `validatedItems(ids:)`，新增 `App/Tests/Shelf/run.sh` 与 `main.swift`。
- **现状**　截图拖放单次使用临时文件，Finder 多项选择现有入口直接处理，没有会话级可交付清单。
- **实施**
  1. 用 UUID 标识 `ShelfItem`，按添加顺序保存已提交截图与 Finder 文件两类来源。截图使用 `CaptureResult.image` 编码 PNG，保存在私有会话目录。Finder 只保存 `CutFile` 身份与显示名，使用 `lstat` 限定普通文件。
  2. 上架前检查总项数 20、图片合计 128 MiB。同身份重复添加定位已有项。先校验和写入全部新项，再更新可见列表。失败清理暂存内容。
  3. 确认拖出时重新校验 `device/inode/birth`。替换、删除或设备断开时保留项并显示「已失效」。
- **约束**　只收用户显式选择的图片和文件，会话关闭时清理本架私有副本。Finder 引用指向用户原文件，架内操作只改引用。
- **验收**　`bash App/Tests/Shelf/run.sh SH-01`。夹具验证零字节文件、路径替换、重复、普通文件与符号链接、超限和磁盘错误。失败前后架内容和原文件哈希一致。
- **源码依据**　`Screenshots/CaptureResult.swift:3–24,56–86` · `Finder/Shared/FinderActions.swift:10–36`

<a id="sh-02"></a>

#### SH-02 截图结果卡和 Finder 上架入口

**0.65 h** · 前置 [SH-01](#sh-01)

- **目标文件**　修改 `Finder/Shared/FinderCommand.swift:21–70`、`Finder/Extension/FinderSync.swift:22–73,122–145`、`Finder/Host/FinderIntegration.swift:26–86` 和 `Screenshots/CapturePresentation.swift:88–122,363–425`。
- **现状**　Finder 的已验证宿主桥与截图结果卡是两个独立入口，需要调用同一个暂存架，并避免泛化为新的外部接口。
- **实施**
  1. 定义 `.stageForShelf`，通过现有 Finder「右键操作」设置控制。仅用于选中项菜单，未选择时在扩展侧结束。走现有签名来源、过期、单次请求校验和宿主桥，再由 `FinderIntegration.onStageFiles` 把校验后的选中项交给 `ShelfStore`。
  2. 为截图结果卡加入「放到临时架」，按当前卡片绑定 `CaptureResult`。由应用装配成功和失败回调，初次成功显示临时架位置。
  3. App 在启动时注入两处回调。二次进入只更新同一面板，保持当前 Finder/浏览器前台。
- **约束**　Finder 路径限定现有桥。当前截图卡动作继续传递各自快照，长截图和已遮盖图同样以当前成品为准。
- **验收**　`bash App/Tests/Shelf/run.sh SH-02`。走真实宿主桥 3 种情况：有效请求加一次、重放与伪发送者加零。结果卡切换后快速点击旧卡时使用当次图像，取消无新项。
- **源码依据**　`Finder/Shared/FinderRequest.swift:22–33,59–75` · `Finder/Host/FinderIntegration.swift:26–86` · `Finder/Extension/FinderSync.swift:22–73,122–145` · `Screenshots/CapturePresentation.swift:88–122,363–425`

<a id="sh-03"></a>

#### SH-03 浮动面板、多项拖出与交付寿命

**0.75 h** · 前置 [SH-02](#sh-02)

- **目标文件**　新增 `App/ShelfPanel.swift` 与 `App/ShelfFileDrag.swift` 的 `ShelfPanel.show()`、`ShelfFileDrag.begin(ids:)`，接入 `App/main.swift:104–130` 的菜单和退出流程。
- **现状**　一次拖动带多个文件需要各自有效的 URL。浏览器可能在拖拽结束后继续读取临时文件。
- **实施**
  1. 使用 `NSPanel` 提供多选、取消、删除与清空，从当前工作屏唤起。对普通桌面使用浮层，Space 或显示器变化后重新定位到可用屏。
  2. 每个选中项构造一项 `.fileURL` 拖放表示，操作意图为 `.copy`。私有成品为本次交付创建独立租期副本，成功后沿用 1 小时延迟读取，取消立即回收本次副本。Finder 原文件继续使用有效引用。
  3. 本次运行拥有的有效交付租期副本总额上限为 256 MiB。触及上限时给出当前容量与逐件另存的入口。关闭架时按独立租期处理已交付副本。
- **约束**　接受回调只反映拖放动作完成。Finder/浏览器读取失败由各接收测试验证，结果卡现有拖放寿命照常适用。
- **验收**　`bash App/Tests/Shelf/run.sh SH-03`。私有目录夹具验证 3 件同时交付、取消、清空、延迟读取与过期。取消本次租期后副本为零，成功交付后清空架仍可延迟读取。
- **源码依据**　`Screenshots/CaptureResult.swift:56–107` · `Screenshots/CapturePresentation.swift:469–513` · `App/main.swift:104–130`

<a id="sh-04"></a>

#### SH-04 Finder、浏览器与聊天回归

**0.55 h** · 前置 [SH-03](#sh-03)

- **目标文件**　新增 `App/Tests/Shelf/LiveChecklist.md`、`App/Tests/Shelf/fixtures/upload.html` 与 `docs/acceptance/xtools-shelf.md`。
- **现状**　各接收方对多项拖出与延迟读取的协议使用不同，本地模型测试不能覆盖实际交付。
- **实施**
  1. 用两张已提交截图和一个文本文件，分别拖放到 Finder 测试目录、Chrome 的本地 `<input type=file multiple>`，以及一个真实常用聊天窗口的输入区，验证上传夹具可见文件名与哈希。
  2. 重复取消拖放、源移动、拔屏后打开面板。聊天只核对本地添加附件或预览。不使用真实会话文件。
- **约束**　被验证接收端及版本单独记录，失败时提供逐件拖出路径。
- **验收**　自动化：`bash App/Tests/Shelf/run.sh SH-04` 验证多件交付夹具、哈希比对与延迟读取回收。人工签收：在 `docs/acceptance/xtools-shelf.md` 记录 Finder、Chrome 本地上传页与真实聊天客户端的 1 件/3 件拖放实测结果。
- **源码依据**　`Screenshots/CaptureResult.swift:74–99` · `Finder/Shared/FinderActions.swift:10–36`

<a id="work-cf"></a>

### 6. 配置导出与迁移预览

**P1 · 3.60 h · 5 项**

导出工作区、手势、热键、截图选项和 Finder 菜单配置。目标 Mac 预览冲突，按模块选择并确认，资产位置通过本机重新选择。

<a id="cf-01"></a>

#### CF-01 可携带配置的版本与白名单

**0.60 h** · 前置 [WS-01](#ws-01)、[HK-01](#hk-01)

- **目标文件**　新增 `App/PortableConfiguration.swift` 的 `PortableConfiguration` 与 `PortableConfigurationCodec.decode(_:)`，新增 `App/Tests/ConfigurationMigration/run.sh` 与 `main.swift`。
- **现状**　现在的更新备份保存签名应用包。用户设置保存在多个独立域，跨机使用需要定义可安全迁移的类型。
- **实施**
  1. 定义 `.xtools-config.json` 根对象 `{schemaVersion:1,workspaces,gestures,hotkeys,capture,finder}`。模块缺省表示保留本机值，明确的空数组或禁用值按选中内容应用。手势模块用 `{enabled,bindings}`，热键模块用 `{capture,commands:[{command,chord}]}`，Finder 模块用 `{disabledCommands}`。输入上限 1 MiB。拒绝未支持版本、非法枚举、重复 ID/键位和无法解释的动作 payload。
  2. 从模板导出时去除 `preferredDisplayID`，保留 bundle ID 与归一化布局。只导出 `capture.mode/format/delay/clipboard/sound/shadow/cursor/showResultCard` 对应的定型字段，目录标记为「本机选择」。保留截图与动作热键，Finder 用已知 `FinderCommand.rawValue`。
  3. 分类、输出及错误仅显示设定摘要。图片、文件、剪贴板、原始凭证和授权不进入配置编码。
- **约束**　可携带格式是白名单结构，不读取整个 UserDefaults 域。运行期 PID、设备身份、原路径与暂存文件无导出字段。为保证跨版本迁移兼容（含 `SH-02` 新增 `.stageForShelf` 等命令演进），`finder.disabledCommands` 中未识别的 `FinderCommand.rawValue` 改为**记录告警并忽略**，而非整份拒绝导入；未知 schema、损坏 JSON、超限和重复动作组合键仍严格拒绝。
- **验收**　`bash App/Tests/ConfigurationMigration/run.sh CF-01`。五模块输出匹配白名单。跨机样本不含绝对路径、屏幕 UUID 或授权信息。未知 Finder 命令产生告警并安全忽略，未知 schema、损坏 JSON、超限和重复动作组合键均失败，源文件不被写入。
- **源码依据**　`Scripts/backup-update.sh:5–24` · `Gestures/GestureBindings.swift:193–218` · `Screenshots/ScreenshotTool.swift:108–122,154–169` · `Finder/Shared/FinderMenuPreferences.swift:4–23`

<a id="cf-02"></a>

#### CF-02 迁移预览和热键冲突决议

**0.65 h** · 前置 [CF-01](#cf-01)、[HK-03](#hk-03)

- **目标文件**　新增 `App/ConfigurationMigrationPlan.swift` 的 `ConfigurationMigrationPlanner.preview(_:current:) -> MigrationPreview`，复用 `Shortcuts/HotKeyAvailability.swift:7–28`。
- **现状**　预览需解释工作区引用、当前显示器与文件位置。槽位占用和所有者归属是不同事实。
- **实施**
  1. 校验计划文档与当前模块快照，显示变更旧值及新值摘要。按模块勾选，冲突项列出「保留当前值」「取消这个键位」「选新键位」。同一模板 UUID 以明确选择更新，重复名称不同 UUID 的项目需重命名或保留本机。
  2. 把目标配置中的工作区 UUID 与待导入手势/键位引用同时校验。屏幕显示「当前屏自动选择」或由用户设定。截图目录继续使用本机当前目录，可主动重选。
  3. 一次获取 XTools 内部现有组合键并先判定自身映射，外部槽位经现有短时探测检查。冲突显示已占用或归属未知。预览完成不持久化设置。
- **约束**　保持导入文件、应用所需权限与操作范围独立。预览可反复刷新。应用前重验。
- **验收**　`bash App/Tests/ConfigurationMigration/run.sh CF-02`。使用两个 profile 和一个可控占用者做重复 ID、跨模块引用、冲突、取消、缺目录夹具。预览过程中持久化写入与动作执行为零，错误定位到具体模块。
- **源码依据**　`Shortcuts/HotKeyAvailability.swift:7–28` · `Screenshots/ScreenshotTool.swift:174–185,203–220` · `App/MenuBarPreferences.swift:25–36`

<a id="cf-03"></a>

#### CF-03 配置适配器、回读与热键协调

**0.85 h** · 前置 [CF-01](#cf-01)、[HK-03](#hk-03)

- **目标文件**　新增 `App/ConfigurationAdapters.swift` 的 `ConfigurationAdapters.snapshot()`、`apply(_ plan:) throws` 和模块协议。修改 `App/ToolModel.swift:70–94,125–137`、`Gestures/GestureBindings.swift:256–274`、`Screenshots/ScreenshotTool.swift:147–185`、`Finder/Shared/FinderMenuPreferences.swift:13–24`。
- **现状**　现有设置各自写入并发布。按次序写不同存储，失败时可能留下不同步的运行状态。
- **实施**
  1. 统一快照允许字段与「键缺失」语义，工作区通过 `WorkspaceTemplateStore.replaceAll`，手势经 `GestureBindingStore.replaceAll(validating:)`，截图和 Finder 继续原校验。更新后同步适用偏好域并逐项回读。
  2. 在主线程提交时门控新动作。对 capture 和命令注册表编制合并差异，成功与回滚均核对注册表状态。保留不变槽位，释放自身跨注册表迁移的槽位后申请目标，冲突恢复本地原绑定并显示未恢复的系统槽位。
  3. 回读成功后统一刷新 界面及读取模型。失败恢复旧值含原缺失态，Finder 扩展在下一次生成菜单时刷新域。
- **约束**　提交仅触及所选模块，不写权限或登录项。旧安装可以继续读取 v2 手势配置，v3 的完整配置按本版本读取。
- **验收**　`bash App/Tests/ConfigurationMigration/run.sh CF-03`。隔离 UserDefaults 和伪注册器覆盖同槽位交换、目标已占用、旧键缺失、Finder 保存失败、重试和一轮回读。成功时页面和域一致，失败时所有已写设置恢复。
- **源码依据**　`App/ToolModel.swift:70–94,125–137` · `Screenshots/ScreenshotTool.swift:147–185` · `Gestures/GestureBindings.swift:256–274` · `Finder/Shared/FinderMenuPreferences.swift:13–24` · `Finder/Host/FinderMenuSettingsView.swift:3–33`

<a id="cf-04"></a>

#### CF-04 事务日志和非正常退出恢复

**0.85 h** · 前置 [CF-02](#cf-02)、[CF-03](#cf-03)

- **目标文件**　新增 `App/ConfigurationMigrationTransaction.swift` 的 `ConfigurationMigrationTransaction.apply(_:)`、`recoverBeforeLaunch()`，接入 `App/main.swift` 底部 `MainActor.assumeIsolated` 启动路径。
- **现状**　单步失败可回滚，但进程在多存储写入中途终止时，需要在模型初始化与热键注册前恢复。
- **实施**
  1. 在 `Application Support/XTools` 私有目录创建 `configuration-migration-pending-v1.json`。持久记录已选模块的原值及缺失态，先原子写 `prepared`，再按计划落盘。全部回读通过后写 `committed` 并清理日志。
  2. 若 apply 失败或下次启动发现 `prepared`，读取原值，逐个幂等恢复并回读。日志保留到恢复成功。若发现 `committed` 则完成清理。迁移代码应在普通 `AppDelegate` 创建前运行，诊断入口继续只读。
  3. 一时无法回滚时显示已知受影响模块、错误和重试入口。在恢复成功前关闭此次配置应用入口，避免覆盖恢复记录。
- **约束**　回滚日志本机独占、权限 `0600`，只含允许的本机恢复值。并发导入按同一串行事务协调。
- **验收**　`bash App/Tests/ConfigurationMigration/run.sh CF-04`。对每个模块后注入一次失败和一次进程终止，重启回读导入前状态含缺失键。提交后重启保留新配置。多次启动重跑恢复幂等。退出时无剩余未说明的 pending 文件。
- **源码依据**　`App/main.swift:313–330` · `Scripts/backup-update.sh:11–24` · `Finder/Shared/FinderMenuPreferences.swift:20–24`

<a id="cf-05"></a>

#### CF-05 保存文件、选择性导入与跨机夹具

**0.65 h** · 前置 [CF-04](#cf-04)、[HK-04](#hk-04)

- **目标文件**　修改 `App/ControlCenter.swift:35–50,53–85`，新增 `App/ConfigurationMigrationView.swift` 的 `ConfigurationMigrationView` 与 `docs/acceptance/xtools-configuration-migration.md`。
- **现状**　用户目前没有选择性备份、差异预览、确认和结果回执。
- **实施**
  1. 工作台增加「配置导入与导出」，用系统面板选文件。导入区按模块展示差异、冲突以及待重选目录/屏幕，并明确展示**包含范围**（工作区、手势、热键、截图选项、Finder 菜单，含 `SH-02` 的 `.stageForShelf`）与**不包含项**（菜单栏布局、划词复制、自动更新偏好、本机路径与系统权限）。导出采用原子保存。
  2. 由用户确认后调用事务。成功显示模块结果，失败区分无法解析、冲突、已回滚及需重试。取消返回之前页面，目标配置设置重新读取。
  3. 用两个隔离偏好域模拟目标 Mac，再按已具备的两个设备做一次实测。记录系统授权需在目标设备生效这一环境条件。
- **约束**　只向用户选择的位置保存。兼容无模板、旧 v1/v2 手势、损坏配置和组件未启用。
- **验收**　`bash App/Tests/ConfigurationMigration/run.sh CF-05`。全量往返等值。选择性导入后未选模块值一致。确认前修改本机热键能在提交时检出，取消和回滚的结果可复核。
- **源码依据**　`App/ControlCenter.swift:35–50,53–85` · `App/ToolModel.swift:96–137` · `Screenshots/ScreenshotTool.swift:203–220`

<a id="work-rv"></a>

### 7. 问题复现短录屏

**P2 · 3.75 h · 5 项**

从截图菜单框选单屏区域，录制最多 60 秒无声视频。提供停止、首尾裁剪、保存和拖出 MP4。

<a id="rv-01"></a>

#### RV-01 单屏选区与录制参数

**0.65 h** · 前置 [OC-02](#oc-02)

- **目标文件**　新增 `Screenshots/ShortRecordingRegion.swift` 的 `ShortRecordingRegion.resolve(_:displays:) throws`，新增 `Screenshots/Tests/ShortRecording/run.sh` 与 `main.swift`，沿用 `Screenshots/CaptureMarkup.swift:296–330,530–545`。
- **现状**　现有 ScreenCaptureKit 路径做静态抓帧。录制需要次级屏原点、逻辑坐标与输出像素的稳定映射。
- **实施**
  1. 记录选区和 `CaptureDisplay` 快照。区域完全落在同一显示器后，计算 `x=rect.minX−display.frame.minX`、`y=display.frame.maxY−rect.maxY`，宽高取逻辑点，用于 `sourceRect`。
  2. 令像素宽高 `w/h = rect.width/height × scale`，输出以 `s=min(1,1920/w,1080/h)` 等比缩小并向下取偶数。编码区域小于 16×16 像素时提示放大重选。
  3. 构建 `SCContentFilter` 排除 XTools 自身应用，配置 30 fps 上限、`queueDepth=3`、`capturesAudio=false`。准备阶段再核对屏幕 UUID 与几何。
- **约束**　以 `build.sh` 的 macOS 14 为最低目标。单屏选区遵守现有录制权限。框选跨屏时允许重选。`Screenshots/ShortRecording*.swift` 均不得反向依赖 `App/`，保持 `Screenshots/*.swift` 独立编译边界。
- **验收**　`bash Screenshots/Tests/ShortRecording/run.sh RV-01`。1×、2×、负坐标副屏及拔除屏幕夹具均映射正确。输出尺寸为偶数且 ≤1920×1080，已改变拓扑与跨屏范围被安全拒绝。
- **源码依据**　`Screenshots/CaptureMarkup.swift:296–330,530–545` · `Screenshots/ScreenshotTool.swift:230–255` · `build.sh:25–28`

<a id="rv-02"></a>

#### RV-02 H.264 写入与时钟处理

**0.85 h** · 可独立启动

- **目标文件**　新增 `Screenshots/ShortRecordingWriter.swift` 的 `ShortRecordingWriter.append(_:)`、`finish() async throws -> URL` 与 `cancel()`，新增 `Screenshots/Tests/ShortRecording/Writer/main.swift` 的合成 CMSampleBuffer 夹具。
- **现状**　静态截图结果没有媒体时间轴、串行编码或部分文件回收。
- **实施**
  1. 用 `AVAssetWriter` 写 `.mp4`，`AVAssetWriterInput` 配 H.264、实时模式、8 Mbps 上限。首个可写完整视频帧开始 session，后续仅接受有效递增 PTS，单独记录背压丢帧。
  2. 在串行 sample queue 管理首帧、停止、finalize 与临时目录。首帧请求设置 2 秒等待上限由控制器管理。无有效帧、写入失败或超过 128 MiB 时报告并关闭会话。
  3. 只有在 `finishWriting` 成功且资产可播放后产生结果。取消与写失败移除本次私有目录和未提交成品，队列退场后释放文件。
- **约束**　使用 macOS 14 可用的 `SCStream` 与 AVFoundation 公共接口。媒体文件只进入本机私有路径。
- **验收**　`mkdir -p build && xcrun swiftc -swift-version 5 -warnings-as-errors Screenshots/ShortRecordingWriter.swift Screenshots/Tests/ShortRecording/Writer/main.swift -o build/check-short-recording-writer && build/check-short-recording-writer`。合成 10 秒视频，断言轨道只有视频、PTS 单调、时长误差 ≤0.25 秒、可抽取首尾帧。模拟背压、零帧及 I/O 失败，未完成文件不发布。
- **源码依据**　`Screenshots/ScreenshotTool.swift:53–76` · `Screenshots/CaptureMarkup.swift:530–545` · `build.sh:25–28`

<a id="rv-03"></a>

#### RV-03 录制状态与中断收尾

**0.80 h** · 前置 [RV-01](#rv-01)、[RV-02](#rv-02)

- **目标文件**　新增 `Screenshots/ShortRecordingController.swift` 的 `start(_:) async`、`stop(reason:)` 与状态 `idle/selecting/preparing/recording/finalizing/review`，接入 `Screenshots/ScreenshotTool.swift:223–255,374–422`。
- **现状**　截图任务的 busy 与取消未区分实时录制、结束写文件和系统中断。
- **实施**
  1. 录制独占本工具的捕获会话。授权、已知显示拓扑与 selection token 检查通过后创建 `SCStream`，只注册屏幕输出和委托错误回调。
  2. 第一帧写入时启动单调时钟计时。最多 60 秒发出 stop，同时丢弃超过有效时间轴的帧。手动停止与到期按同一 token 进入 `finalizing`，先停流，再回收回调与计时器，最后结束 writer。
  3. 睡眠、权限撤回、屏幕拔除、退出或错误时终止并清理中间文件。停止期间重复事件无操作。另一个捕获入口显示正在录制并可回到停止控件。
- **约束**　录制指示与停止入口在前台明确可见。异常时显示具体原因，已提交的其他截图不被影响。
- **验收**　`bash Screenshots/Tests/ShortRecording/run.sh RV-03`。虚拟时钟录制 10/30/60 秒，停止和写完各只调用一次。每类中断跑 5 次，残留任务、样本回调与手工临时文件均为零，普通截图可恢复。
- **源码依据**　`Screenshots/ScreenshotTool.swift:223–255,374–422` · `Screenshots/AreaCaptureEditor.swift:173–206` · `Screenshots/CaptureScrolling.swift:118–153`

<a id="rv-04"></a>

#### RV-04 裁剪、保存与文件拖放

**0.80 h** · 前置 [RV-02](#rv-02)

- **目标文件**　新增 `Screenshots/ShortRecordingOutput.swift` 的 `exportTrimmed(_:range:to:) async throws -> URL` 与 `RecordingFileLease`，参考 `Screenshots/CaptureResult.swift:56–107`。
- **现状**　静态结果只交付位图。录制需要独立的预览资产、裁剪范围和文件寿命。
- **实施**
  1. 用 `AVURLAsset.load` 读取已完成文件。裁剪输入满足 `0 ≤ start < end ≤ duration`，最短 0.3 秒。用兼容 MP4 的 AVAssetExportSession 预设重新编码与校验时长，保持 H.264 视频和无音频输出。
  2. 保存走系统保存面板、同目录临时文件和原子提交。拖出生成私有文件 URL，接受后保留一小时。放弃裁剪只清理本次半成品，保留可预览原片。
  3. 预览记录资产 UUID 与取值时长，拖出永远绑定用户看到的已提交片段。
- **约束**　保存目标与中间路径彼此独立。剪切导出失败可以回到选段重试，已存在用户文件沿用系统选择确认。
- **验收**　`bash Screenshots/Tests/ShortRecording/run.sh RV-04`。用 10 秒夹具裁为 1.0–4.0 秒，片段时长误差 ≤0.25 秒。越界、取消、保存失败各有回执。复制或拖放的文件可播放，延迟读取仍存在。
- **源码依据**　`Screenshots/CaptureResult.swift:56–107` · `Screenshots/ScreenshotTool.swift:53–76,279–292` · `build.sh:25–28`

<a id="rv-05"></a>

#### RV-05 录制入口、停止控件及真实录制

**0.65 h** · 前置 [RV-03](#rv-03)、[RV-04](#rv-04)

- **目标文件**　修改 `App/main.swift:104–130,299–309` 的菜单，新增 `Screenshots/ShortRecordingPanel.swift` 的 `ShortRecordingPanel`、`Screenshots/Tests/ShortRecording/LiveChecklist.md` 与 `docs/acceptance/xtools-short-recording.md`。
- **现状**　系统录屏与应用截图路径彼此独立，工单复现需要在结束后立即预览、裁剪和拖出。
- **实施**
  1. 菜单加入「录制区域」，以可读秒数和停止按钮显示录制状态。停止后展示预览、首尾拖动、保存和拖放。关闭预览按当前文件寿命管理。
  2. 在装有对应签名且授权的测试环境录制 10、30、60 秒。核对捕捉范围、光标和屏幕中的应用控件，做一次权限/睡眠中断、一次外接显示器拔出及一次交付失败。
  3. 在浏览器本地上传夹具做原片及裁剪后的交付。使用 `AVURLAsset` 或系统播放工具核对。分别记录最低支持版本与当前版本的运行证据。
- **约束**　首版单屏且无声。复用同一个截图权限入口，验收不自动修改系统权限或覆盖用户安装。
- **验收**　自动化：`bash Screenshots/Tests/ShortRecording/run.sh RV-05` 验证面板状态机、停止/裁剪/拖放交互夹具。人工签收：在 `docs/acceptance/xtools-short-recording.md` 记录稳定环境 10/30/60 秒真机录制（60 秒自动停止且时长在允许误差内）、剪裁和拖放各 5 次及中断恢复。
- **源码依据**　`App/main.swift:104–130,299–309` · `App/Info.plist:13–16` · `test.sh:24–25`

<a id="work-up"></a>

### 8. 在线升级与公开分发

**P0 · 9.05 h · 12 项**

正式版默认自动检查、下载，空闲后由 Sparkle 原地替换并重新打开。发布端通过免密 SSH 将公证包同步到选定目录，OpenResty 提供所有正式用户可用的 HTTPS 下载。正常连续更新验证同一用户的辅助功能、屏幕录制和 Finder 扩展状态。

<a id="up-01"></a>

#### UP-01 公开更新渠道、正式 Bundle ID 与站点探针

**0.50 h** · 可独立启动

- **目标文件**　新增 `Scripts/Release/distribution.json`、`Scripts/Release/probe-host.sh`、`docs/release/xtools-online-update.md` 和 `App/Tests/OnlineUpdate/run.sh`。修改硬编码 `local.xtools.app` 的路径：`App/Info.plist:4,14–16`、`Finder/Extension/Info.plist:3–10`、`Finder/Shared/FinderRequest.swift:6`、`Shortcuts/ShortcutEvidence.swift:42,103`、`Shortcuts/ShortcutInspectorView.swift:334–361`、`Scripts/access-status.sh:5`、`Scripts/install.sh:47`、`Scripts/StopForUpdate.swift:4`、`build.sh:39`，核对 `Scripts/version.sh:5–11`。
- **现状**　现有构建使用本机自用签名和 `local.xtools.app`，版本面板没有联网更新；开发版与正式版若共用同一 Bundle ID，在 LaunchServices、PlugInKit 与 TCC 中无法隔离。
- **实施**
  1. 定义 `developer`、`staging`、`stable` 三种构建配置，分配独立反向域名 Bundle ID 实现系统级隔离：`stable` 使用 `com.dockerun.xtools` / `com.dockerun.xtools.finder` 绑定唯一 Apple Developer ID Application Team，`staging` 使用 `.staging` 后缀，`developer` 使用 `.dev` 后缀（或兼容本机开发配置）。将源码与脚本中的 `local.xtools.app` 改为从 `Bundle.main.bundleIdentifier` 或渠道配置动态读取。
  2. 在固化公开 URL 前，先以只读探针 `Scripts/Release/probe-host.sh` 核对 `ubuntu@dockerun.com` 的远端 home、OpenResty 所属站点、TCP 443 路由与证书有效性，确认无冲突后再固化 `stable` 源 `https://dockerun.com/xtools/releases/stable/appcast.xml` 与归档 `XTools-<CFBundleVersion>.zip`。版本比较以 Git 脚本生成的整数 `CFBundleVersion` 为准，发布门禁必须大于公开源已发布的最高构建号。
  3. 确认发布 Mac 可通过钥匙串安全访问 Developer ID、Apple 公证凭据与单独的 Sparkle EdDSA 签名密钥。规划密钥离线双备份和恢复演练。服务器只接收公开产物。
  4. 文档定义进入自动升级所需的首个公证正式版。从旧 `local.xtools.app` 升级属于一次性身份切换，需手动安装首个正式包并按 macOS 提示重新授权一次，之后正式版间保持同一身份连续继承。
- **约束**　运行期使用公开 HTTPS 源。公开发布设备供应凭据与正式 Team ID 尚待确认。开发、预发与正式版通过独立 Bundle ID 与构建配置彻底隔离。
- **验收**　`bash App/Tests/OnlineUpdate/run.sh UP-01`。配置夹具验证缺 Team、开发签名混入 `stable`、渠道 Bundle ID 冲突、硬编码 `local.xtools.app` 残留、非 HTTPS 地址和非递增构建号均被拒绝。确认同一渠道的打包、索引与客户端版本字段一致。
- **源码依据**　`README.md:65–76` · `App/Info.plist:4,11–16` · `Finder/Extension/Info.plist:3–10` · `Finder/Shared/FinderRequest.swift:6` · `Shortcuts/ShortcutEvidence.swift:42,103` · `Scripts/version.sh:5–11`

<a id="up-02"></a>

#### UP-02 锁定 Sparkle 2 并接入正式构建

**0.75 h** · 前置 [UP-01](#up-01)

- **目标文件**　新增 `Scripts/Release/sparkle.lock.json` 和 `Scripts/Release/materialize-sparkle.sh`，修改 `build.sh:22–30` 和 `App/Info.plist:14–16`。新增 `App/OnlineUpdateController.swift` 的同接口开发占位和正式构建入口。
- **现状**　仓库用 `swiftc` 直接打包，现有清单没有 Sparkle framework 或服务。
- **实施**
  1. 以官方 Sparkle 2.10.1 发布页作为初始验证基线，锁定正式构建实际使用的版本、下载来源与 SHA-256。按 Sparkle 官方集成指引将 `Sparkle.framework` 放到 `Contents/Frameworks`，保留 symlink 结构与声明的 framework 组件。
  2. 正式构建加入 `-F`、Sparkle 链接和 `@executable_path/../Frameworks` rpath。编译条件隔离开发占位和正式控制器，正常开发构建仍能在没有更新依赖的环境运行。
  3. 嵌入 `UP-01` 探针确认后的正式 `SUFeedURL` 与 `SUPublicEDKey`。设 `SUVerifyUpdateBeforeExtraction=true`、`SURequireSignedFeed=true`，**不设置 `SUSignedFeedFailureExpirationInterval=0`**，保留 Sparkle 2 默认 20 天（`1728000` 秒）有限过期窗口，以支持 EdDSA 私钥故障或轮换异常时的在线降级自愈（降级时仍剥离未验证发布说明并校验归档）。
- **约束**　保留现有 macOS 14.0 最低目标。使用经过锁定验证的 Sparkle 正式发行版。应用内仅包含公开校验材料。
- **验收**　`bash App/Tests/OnlineUpdate/run.sh UP-02`。校验正常下载和缓存复用，错误 hash、版本不符和不完整 framework 全部失败；验证 plist 已启用签名 feed 与解压前校验且保留有限过期自愈窗口。未提供 Sparkle 的开发构建通过，正式包从自己的 `Contents/Frameworks` 正常解析依赖。
- **源码依据**　`build.sh:6–12,22–30` · `App/Info.plist:4,14–16`

<a id="up-03"></a>

#### UP-03 Universal 2 公开安装包

**0.85 h** · 前置 [UP-02](#up-02)

- **目标文件**　修改 `build.sh:6,19–30`、`Finder/build.sh:8–15`、`Gestures/build.sh:8–13`、`Fans/build.sh:5–11`。新增 `Scripts/Release/build-universal.sh` 的 `--out` 组装入口。
- **现状**　当前构建和 Finder 扩展以构建机架构为目标，手势 Rust 静态库与风扇 helper 也需要对应切片。
- **实施**
  1. 正式构建分别生成 arm64 与 x86_64 目标，Swift 和 Clang 明确传入 14.0 目标。Rust 用 `aarch64-apple-darwin` 与 `x86_64-apple-darwin` 匹配对应 C helper。用 `lipo -create` 合并主程序、Finder 扩展、`XToolsTouch` 与 `XToolsFan`。
  2. 从同一源码和版本组装单个 `XTools.app`。用 `lipo -archs` 检查 Sparkle framework 及必需子程序的切片。在本地构建阶段写入对应 `XToolsFanSHA256`（正式签名阶段由 `UP-04` 在重签 `XToolsFan` 后重新计算并回写）。
  3. 打包与旧的开发脚本仍以同一 Rust 锁文件和静态资源工作。正式产出放独立目录，保留主包与扩展版本一致。
- **约束**　发布范围为项目支持的 macOS 14+ Intel 与 Apple Silicon 机器。实际支持以各架构的运行验收为准。
- **验收**　`bash App/Tests/OnlineUpdate/run.sh UP-03`。四个自有可执行文件及 Sparkle 运行组件的切片与目标一致。`otool -l` 核对部署目标 `== 14.0`，组装产物中 helper 摘要与主包清单逐字节相同。每个架构都能启动实际应用。
- **源码依据**　`build.sh:6,19–30` · `Finder/build.sh:8–15` · `Gestures/build.sh:8–13` · `Fans/build.sh:5–11` · `Fans/FanController.swift:196–215`

<a id="up-04"></a>

#### UP-04 Developer ID、公证、Hardened Runtime 兼容与签名门禁

**0.85 h** · 前置 [UP-03](#up-03)

- **目标文件**　新增 `Scripts/Release/sign-notarize.sh`、`Scripts/Release/verify-public-artifact.sh`，修改 `Scripts/sign-code.sh:1–5` 的正式签名参数。复用 `Scripts/signing-continuity.py:14–36` 的相继构建比较，核对 `Fans/FanController.swift:218–243`、`Gestures/Capture/main.c:219–224` 与 `WindowGather/WindowGatherSpaceManager.swift:34–94`。
- **现状**　现有签名脚本允许本机或临时身份，且主应用与 `XToolsTouch`/`XToolsFan` 目前未开启 Hardened Runtime。重签 `XToolsFan` 会改变其 SHA-256，若不回写 `Info.plist` 会导致风扇校验直接失败。
- **实施**
  1. 按由内到外的顺序签嵌套组件与主应用，正式签名要求 `Developer ID Application`、Hardened Runtime（`--options runtime`）、安全时间戳。检查 Finder 既有 entitlements 和 Sparkle 的官方嵌套签名规则。**签完最终 `XToolsFan` 后，立即重新计算 `shasum -a 256` 并回写 `XToolsFanSHA256` 到主应用 `Info.plist`，然后再对主应用 `XTools.app` 签名**。
  2. 核验主应用与 helper 开启 Hardened Runtime 后的运行时兼容性：实测 `XToolsTouch` 的 `MultitouchSupport.framework` 动态加载、`WindowGatherSpaceManager` 的 `SkyLight` 私有符号调用、以及 `FanController` 的 `/usr/bin/osascript` 管理员提权弹窗，必要时补齐主应用 entitlements 与 `NSAppleEventsUsageDescription`。
  3. 用 `ditto` 制作提交归档。用钥匙串 profile 执行 `xcrun notarytool submit <zip> --keychain-profile <profile> --wait`，验证 Accepted 后给 `.app` 执行 `xcrun stapler staple`，从已附票据的应用重新打出最终 ZIP。
  4. 解包最终 ZIP 执行 `codesign --verify --deep --strict`、`spctl --assess --type execute`、`xcrun stapler validate`，校验 `XToolsFan` 实际 SHA-256 与主包 `Info.plist` 中 `XToolsFanSHA256` 逐字节一致，并与上一正式包执行 `python3 Scripts/signing-continuity.py <旧.app> <新.app>`。
- **约束**　公开更新路径严格匹配旧包指定要求。首次正式引导（切换 `com.dockerun.xtools`）是单独路径，后续发版流水线使用已知的正式上一版本作为基线。
- **验收**　`bash App/Tests/OnlineUpdate/run.sh UP-04`。构建连续两版后主应用、Finder 扩展与两个 helper 都满足旧指定要求，`XToolsFan` 二进制 SHA-256 与主应用 `Info.plist` 逐字节相等，Hardened Runtime 下的触控板/窗口汇聚跨桌面/风扇控制冒烟通过；错误 Team、临时签名、受损归档、未公证和无票据包均被拒绝。
- **源码依据**　`Scripts/sign-code.sh:1–5` · `Scripts/signing-env.sh:1–7` · `Scripts/signing-continuity.py:14–36` · `Fans/FanController.swift:218–243` · `Gestures/Capture/main.c:219–224` · `WindowGather/WindowGatherSpaceManager.swift:34–94` · `README.md:65–69`

<a id="up-05"></a>

#### UP-05 版本检查、默认自动更新与设置入口

**0.80 h** · 前置 [UP-02](#up-02)

- **目标文件**　扩展 `App/OnlineUpdateController.swift` 的 `start()`、`checkNow()` 和 `phase`。修改 `App/VersionUpdatePanel.swift:24–59,88–104`、`App/ControlCenter.swift:35–50` 和 `App/main.swift:14–28,245–253`。
- **现状**　版本页现有检查只计时再报最新，无法区分线下、检查失败或有新版本。
- **实施**
  1. 在正常 App 生命周期启动一次 `SPUStandardUpdaterController`，用 Sparkle 的手动检查与 delegate 结果驱动版本页。保留当前版本、更新说明与安装路径展示。
  2. 正式默认用 plist 设置 `SUEnableAutomaticChecks=true`、`SUAutomaticallyUpdate=true` 和 `SUScheduledCheckInterval=86400`。运行期仅随用户改动设置更新器偏好。网络错误、校验失败与无适用更新有各自状态。
  3. 公开更新保持一个活跃会话。按系统反馈提示只读磁盘、重复安装副本或需管理员授权的路径。后台请求遵循 ATS，保持系统允许的连接。
- **约束**　自动检查和自动安装对正式渠道所有用户默认可用，用户可以关闭后续自动行为。XTools 不依赖开发机密钥或 SSH。诊断启动仍走原只读分支。
- **验收**　`bash App/Tests/OnlineUpdate/run.sh UP-05`。伪源或适配夹具覆盖启动、手动检查、下载、有最新、无更新、离线及重复点击。只报告实际的版本和状态，关闭自动选项后重新启动仍沿用用户选择。
- **源码依据**　`App/VersionUpdatePanel.swift:24–59,88–104` · `App/main.swift:14–28,245–253,311–324` · `App/ControlCenter.swift:35–50`

<a id="up-06"></a>

#### UP-06 等待工具空闲并安装重启

**0.85 h** · 前置 [UP-05](#up-05)

- **目标文件**　新增 `App/UpdateReadiness.swift` 和 `OnlineUpdateController.stageInstall`。复用 `App/main.swift:245–253`、`Screenshots/ScreenshotTool.swift:100–106`、`WindowGather/WindowGatherController.swift:25–41`、`Finder/Host/FinderIntegration.swift:7–22` 与 `Fans/FanController.swift:30–36,265–274`。
- **现状**　进程内有截图、窗口移动、文件传输与风扇授权会话。直接更新退出可能中断这些操作。
- **实施**
  1. 聚合已存在的忙碌状态、工作台焦点与**有状态用户会话**：除截图操作、窗口移动、Finder 传输、风扇授权、录屏与配置迁移外，**临时架非空（`ShelfStore` 有未清空项）、存在钉图（`screenshots.pinnedCount > 0`）、窗口汇聚分组活跃（`windowGather.isActive`）、OCR 预览打开、录屏预览未关闭**均视为不可静默重启状态。后台检查或下载期间继续让现有工具工作；仅在全部忙碌与有状态会话结束且连续 30 秒空闲后才触发自动安装。
  2. 使用 `SPUUpdaterDelegate.updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)` 保存本轮一次性安装回调。条件满足后在主线程再次检查忙碌、有状态会话、自动设置与会话状态并调用它，由 Sparkle 安装及重启。存在未关闭会话时仅提示「更新已下载，将在退出或关闭当前会话后安装」。重启后被动刷新版本与权限，保持同一安装路径。
  3. 手动「安装并重新打开」也检查忙碌与有状态会话（存在临时架/未保存预览时提示确认）。对框架请求退出复用 AppKit 的既有退出/传输收尾，必要时推迟待处理的框架安装。用户主动退出后的待安装行为按 Sparkle 展示。若系统要求管理员，仅显示框架交互。
  4. 应用内显示「已下载，等待当前操作结束」和可操作的状态。关闭自动安装停止后续自动触发。已验证、安排在退出时安装的当前更新明确提示。
- **约束**　保留 Finder 的 `.terminateLater` 语义。正在录制、写入文件、或存在未清空临时架/钉图/活跃汇聚分组/未关闭预览时只等待不静默重启，安装流程不强杀应用或修改 TCC。
- **验收**　`bash App/Tests/OnlineUpdate/run.sh UP-06`。对截图、窗口汇聚（含活跃分组）、钉图、临时架非空、OCR/录屏预览、Finder 写入、风扇授权和模拟录制/迁移分别验证忙时或有会话态时零次自动触发。最后一项结束并达到空闲阈值后只调用一次回调，正常及手动路径各完成一次重新打开。同一版本目标不重复装。
- **源码依据**　`App/main.swift:245–253` · `Screenshots/ScreenshotTool.swift:100–106,223–228` · `WindowGather/WindowGatherController.swift:25–41` · `Finder/Host/FinderIntegration.swift:7–22` · `Fans/FanController.swift:30–36,265–274`

<a id="up-07"></a>

#### UP-07 OpenResty HTTPS 静态下载位置

**0.65 h** · 前置 [UP-01](#up-01)

- **目标文件**　新增 `Deploy/OpenResty/xtools-release-location.conf.example`，复用 `UP-01` 的 `Scripts/Release/probe-host.sh`。在 `docs/release/xtools-online-update.md` 记录生效站点、绝对目录和回退配置。
- **现状**　`UP-01` 已通过只读探针核实远端站点与 URL 规划，仍需形成最小权限的 OpenResty 静态下载配置并在隔离环境验证。
- **实施**
  1. 基于 `UP-01` 探针确认的 `ubuntu@dockerun.com` 远端 home、OpenResty 所属站点和挂载方式，以 `~/workspace/xtools/release/` 为根，建立 `incoming/`、`history/` 与 `public/stable/` 的发布设计。
  2. 首选在 `dockerun.com` 复用公网 TCP 443。只映射 `/xtools/releases/stable/appcast.xml` 与严格命名的版本 ZIP。关闭目录列表，只接受读请求。appcast 要求重验证，构建号命名的 ZIP 可长期缓存。
  3. OpenResty 由只读路径读取已发布内容。容器部署时只读挂载 `public/`。原生部署时最小化目录穿越权限。实际变更前复核证书、已有路由和配置控制器，先在隔离站点跑 `openresty -t` 或平台等价检测。
- **约束**　既有下载域名以 HTTPS 有效为前提。公开 URL 固化前决定是否需要独立监听端口。正式写入服务器、重载站点需另行授权。
- **验收**　`bash App/Tests/OnlineUpdate/run.sh UP-07`。在隔离 OpenResty 夹具中，appcast GET/HEAD 成功，版本 ZIP 的 Range 返回 206。目录、非选定方法、私有目录和临时文件不可读取。原站点路由抽样正常。
- **源码依据**　`README.md:65–69`

<a id="up-08"></a>

#### UP-08 生成并验证签名 appcast

**0.75 h** · 前置 [UP-04](#up-04)、[UP-05](#up-05)

- **目标文件**　新增 `Scripts/Release/create-appcast.sh` 和 `Scripts/Release/validate-appcast.py`。在 `App/Tests/OnlineUpdate/fixtures/` 放带相继构建号的发布夹具。
- **现状**　公网静态包需要可信的版本索引。客户端要按能运行的版本和真实归档身份决定是否更新。
- **实施**
  1. 用 Sparkle 官方工具先签最终归档，再生成或签 appcast。每项明确 `sparkle:version`、`sparkle:shortVersionString`、`sparkle:minimumSystemVersion=14.0.0`、HTTPS enclosure URL、`length` 和 `sparkle:edSignature`。更新说明可内嵌于已签名 XML。
  2. 验证 enclosure 与相同 `CFBundleVersion`、归档大小、发布路径和出厂清单一致。固定正式源为同域选定路径，严格递增。生成后的 XML 按字节上传，任何调整都重新签名。
  3. 开发或预发测试源单列构建产物，正式发布验证 `SUFeedURL`、公开 key 和环境标签。普通升级使用完整 ZIP。
- **约束**　EdDSA 私钥仅在发布 Mac 安全存储。正式客户端严格验 feed 和归档，发布脚本拒绝外域 URL、未核准预发产物或非单调构建号。
- **验收**　`bash App/Tests/OnlineUpdate/run.sh UP-08`。使用本机测试 key 验证合法 appcast 成功，XML 篡改、ZIP 篡改、未知 key、缺失元数据、错误尺寸、较旧版本和不同最低系统要求按用例拒绝或跳过。
- **源码依据**　`Scripts/version.sh:5–11` · `build.sh:14–18,29–34` · `Scripts/signing-continuity.py:14–36`

<a id="up-09"></a>

#### UP-09 SSH 发布与原子切换索引

**0.85 h** · 前置 [UP-07](#up-07)、[UP-08](#up-08)

- **目标文件**　新增 `Scripts/Release/publish.sh --out <已验证目录> --host ubuntu@dockerun.com --dry-run|--publish` 与远端置换脚本 `Scripts/Release/activate-remote.sh`。在发布说明补上撤回流程。
- **现状**　只同步 ZIP 或先覆盖 appcast 时，用户可能发现一个尚未完整上传的版本。
- **实施**
  1. 批准发布时用批处理 SSH/rsync 将 ZIP、索引和非敏感摘要上传至远端同文件系统的 `incoming/<发布ID>/`。使用已核实的 host key，核对远端 SHA-256 与长度。通过单一发布锁串行提交，已发布同渠道构建号同字节则允许重试，异字节则拒绝。
  2. 先在 `public/stable/` 原子落位版本 ZIP，先验证下载路径的 HTTPS HEAD/Range 按预期响应，再原子替换 appcast。完整保留上一有效签名 appcast 和对应归档供撤回。
  3. 测试中途断开、传完 ZIP 但尚未切索引、并发发布与同号重试。发布失败回到已有 feed。已装缺陷版使用更高构建号修复包，现存旧包保留为经验证的恢复来源。
- **约束**　只有可信发布端能够写 `release/`。用户下载接口只读。私钥和服务器登录凭据按既有系统管理。
- **验收**　`bash App/Tests/OnlineUpdate/run.sh UP-09`。隔离 SSH 目标夹具做 5 类异常和至少两次标准发布。失败时旧 appcast 哈希保持一致，成功时每个实际 `enclosure` 都能完整下载并与摘要相符，旧签名 feed 可原子撤回。
- **源码依据**　`build.sh:31–34` · `Scripts/backup-update.sh:11–25`

<a id="up-10"></a>

#### UP-10 断网、篡改和旧版可用性回归

**0.70 h** · 前置 [UP-06](#up-06)、[UP-09](#up-09)

- **目标文件**　新增 `App/Tests/OnlineUpdate/UpdateScenarios.swift` 与 `App/Tests/OnlineUpdate/fixtures/`。复用 `App/OnlineUpdateController.swift` 及 `Scripts/Release/` 的已验证产物。
- **现状**　真实更新涉及网络错误、过期版本、签名篡改、握手续传和替换前失败。
- **实施**
  1. 用有可信测试 TLS 的隔离源和已签名测试 App，记录已验证归档、下载状态、原安装路径和新进程版本。分别注入 404、下载截断、篡改 appcast/ZIP、错误 Team、低构建号、磁盘写入错误与无写权限。
  2. 验证框架只会对通过校验的合规归档尝试替换。对于需要管理员的 `/Applications` 等位置，通过 Sparkle 发起系统授权选择。未同意时保留可用旧版并提示。
  3. 升级失败回到可用状态，后续干净网络下可手动检查或按框架调度重新下载。掉电导致的完整性证明以隔离测试证据为准，线上异常可用同签名归档或修复版本恢复。
- **约束**　保留系统安装位置的写权限边界。错误日志含阶段、版本和非敏感原因，不导出设备用户数据。
- **验收**　`bash App/Tests/OnlineUpdate/run.sh UP-10`。各异常用例的旧版仍可启动，权限诊断保持原先状态，篡改的内容均未安装。重新放回正常包后同一路径自动完成升级并重启。
- **源码依据**　`Scripts/install.sh:37–62` · `Scripts/access-status.sh:8–18` · `App/main.swift:311–324`

<a id="up-11"></a>

#### UP-11 所有正式用户的权限继承矩阵

**0.85 h** · 前置 [UP-10](#up-10)

- **目标文件**　新增 `App/Tests/OnlineUpdate/LiveChecklist.md`、`docs/acceptance/xtools-online-update.md`。复用 `Scripts/signing-continuity.py`、`Scripts/access-status.sh <实际.app>` 与 `Scripts/verify-permission-upgrades.py` 的观测方法。
- **现状**　已有两次连续通过来自本机自用签名与隔离手工替换，正式 Developer ID 和联网升级组合仍需真实验收。现有脚本固定查看开发机安装路径。
- **实施**
  1. 用同一个正式 Team、相同 Bundle ID 和指定要求，制作并公证三个不同构建的预发测试包 A、B、C。保持实际安装路径不变，A 由用户首次授权，再逐个发布 B 和 C，通过真实 HTTPS 和 Sparkle 完成两次自动更新。
  2. 覆盖 macOS 最低支持版本和当前版本、Apple Silicon 与 Intel 的支持组合、普通用户的 `~/Applications` 与管理员或 IT 管理的 `/Applications`。区分管理员写入交互、macOS 自带提醒和新的系统权限授权。
  3. 每次启动后运行 `Scripts/access-status.sh <实际.app>`、核对主包和 Finder 扩展版本与路径。实做已授权的触控板动作、屏幕录制/截图、Finder 扩展操作、**风扇控制提权与窗口汇聚跨桌面**。对旧 `local.xtools.app` 验证首次切换正式 Bundle ID 后按提示重新授权一次、后续正式版间连续继承。对变更身份、搬迁路径、账号和撤权单列预期及实测结果。
- **约束**　正常正式升级的目标是保留当前用户此前已批准的授权并立即可用。首次安装、Bundle ID/签名切换或系统策略要求时按 macOS 界面取得授权。`0.85 h` 仅计脚本适配与验收清单编写的 AI 工时，外部设备准备与公证等待另计。
- **验收**　自动化：`bash App/Tests/OnlineUpdate/run.sh UP-11` 验证权限诊断脚本与矩阵报告校验工具。人工签收：在 `docs/acceptance/xtools-online-update.md` 为每个声明支持的矩阵组合保留 A→B→C 的版本、实际路径、权限回读与全模块功能证据；同一正式身份的两次正常升级应均为零次重新授权，失败的组合保留真实说明并阻断该组合的正式可用声明。
- **源码依据**　`docs/acceptance/xtools-0.1.9.md:5–24` · `Scripts/verify-permission-upgrades.py:11–13,29–64` · `Scripts/signing-continuity.py:23–36` · `App/main.swift:311–324`

<a id="up-12"></a>

#### UP-12 正式发布、初次引导与撤回演练

**0.65 h** · 前置 [UP-11](#up-11)

- **目标文件**　新增 `Scripts/Release/release.sh` 的 `--dry-run` 与 `--publish`。更新 `docs/release/xtools-online-update.md` 和 `README.md:45–76` 的公开安装、自动更新与支持范围。
- **现状**　当前项目没有基于已公证包的公开上线流程。需要让第一次安装与长期升级有同一稳定入口。
- **实施**
  1. 正式发版前逐项读回 Team、签名指定要求、Universal 2 切片、Apple 公证、测试结果、HTTPS 路由和 appcast 版本。将明确的批准作为写生产服务的入口，以 `--dry-run` 为缺省。
  2. 先在隔离环境演练后，对正式用户开放同一个公证引导 ZIP 和稳定源。已配置的发布命令依次调用构建、签名、公证、签名 appcast 与 SSH 提交。用户侧自动检查及重新打开。旧版无更新器经公开下载页完成一次手动引导。
  3. 上线时从非开发机验 URL、首载及至少一次升级。演练撤回上一份签名 appcast、保留归档，记录开始及结束 UTC、发布构建号与接收端验证。已取得问题版的用户通过新构建号修复。
- **约束**　公开 HTTPS 下载无需 SSH。生产配置、上线和撤回均按授权的发版流程执行，已知无法静默写入的系统安装路径在帮助页展示标准系统步骤。
- **验收**　`bash App/Tests/OnlineUpdate/run.sh UP-12`。正式入口的包和 feed 在外网可读，下载和安装身份与验收基线相符。用普通用户环境核对引导和在线更新，放错版本时能撤回 feed 且客户端不会自动降级。
- **源码依据**　`README.md:45–76` · `Scripts/version.sh:5–11` · `Scripts/backup-update.sh:11–25`

## 合入与验收门禁

### 每项任务关闭前

1. 在临时目录、独立偏好域和合成样本下复现目标行为。有旧入口的回归先在旧实现观察可解释的行为失败，再验证新实现。新模块用能触发同一失败条件的受控夹具验证断言。
2. 执行末级任务的具体验收命令和实际相关的原模块测试。Finder 桥和真机截图可复用以下门禁。实体输入、跨屏、录屏及交付测试依各项夹具表记录环境和结果。

   ```sh
   bash Gestures/Tests/run.sh
   bash Finder/Tests/bridge-smoke.sh
   bash Shortcuts/Tests/run.sh
   bash Screenshots/Tests/Live/run.sh
   ```

3. 合入前执行全量门禁。现有 `test.sh`、`build.sh` 按仓库正常入口运行，新功能夹具再按工作项运行 `all`。结果附实际退出码。

   ```sh
   ./test.sh
   ./build.sh
   bash WindowGather/Tests/Workspaces/run.sh all
   bash Screenshots/Tests/OCR/run.sh all
   bash App/Tests/ToolCommands/run.sh all
   bash Shortcuts/Tests/FrontApp/run.sh all
   bash App/Tests/Shelf/run.sh all
   bash App/Tests/ConfigurationMigration/run.sh all
   bash Screenshots/Tests/ShortRecording/run.sh all
   bash App/Tests/OnlineUpdate/run.sh all
   ```

   各套件的 `all` 仅运行可重复执行的离线/隔离自动化夹具（必须包含已实现的本组专用检查，如 OC-02、RV-02 的独立夹具），不得因缺少真机硬件、外接屏、Intel 机器或公证网络而阻塞常规回归。按分期合入时，运行本期已落地的套件。真机、实体触控板、双屏、聊天工具及多架构公证升级矩阵统一通过对应 `LiveChecklist.md` 与 `docs/acceptance/*.md` 人工签收，记录 macOS 版本、装包标识、外接屏与目标应用版本；遇到权限或设备不足，将条件写入对应任务备注和交接日志。

### 台账对齐规则

- 状态值为 `未开始`、`进行中`、`已完成`、`已废弃`。有阻塞时写具体原因到 `note`。完成率为 `已完成末级任务数 ÷ 计划内末级任务总数`，父项只汇总。废弃项保留在台账和计划总量中，理由记入备注。
- 实际耗时由 `timing.intervals` 的 `endMs − startMs`（UTC epoch 毫秒）逐段求和，再除以 3,600,000，未投入显示 `0.00 h`。同一任务的区间不重叠。父项及总计从叶子重新汇总。
- 完成单个任务时先过验收门禁，再记录 `status`、`timing.intervals` 和 `evidence`。根据台账刷新两份计划的顶部表格，再在下面记录提交、环境和下一任务。完成状态的 HTML 行带绿色状态与背景。
- 预留每个末级任务的提交，可按授权的发布流程推送。若边界变化，同步更新任务描述、前置、验收和三份文件。

## 执行过程设计微调与无缝交接日志

| 日期 | 记录 | 验证与环境 | 下一待办 |
| --- | --- | --- | --- |
| 2026-12-11 | 建立计划和台账。纳入用户选定的七项能力，共 32 个末级任务。 | 核对源码基线、任务依赖和计划文件一致性。功能状态仍为未开始。 | `WS-01` 工作区契约，`OC-01` OCR 引擎及 `OC-02` 共用框选可独立启动。 |
| 2026-12-11 | 追加公开在线升级，新增 12 项。 | 核对本机签名与替换入口，以及 Sparkle、Apple 公证和 OpenResty 文档。服务器站点和正式用户权限继承留在部署验收。 | 启动 UP-01 核实正式签名、构建版本与下载渠道。 |
| 2026-12-11 | 按评审结论修订计划：1) `stable` 切换正式反向域名 `com.dockerun.xtools`（`.dev`/`.staging` 隔离）并动态化源码中 `local.xtools.app`；2) `UP-01` 前置只读站点探针；3) `UP-02` 保留 Sparkle 默认 20 天过期窗口以支持在线自愈；4) `UP-04` 补齐重签 `XToolsFan` 后回写 `XToolsFanSHA256` 及 Hardened Runtime 全模块兼容冒烟；5) `UP-06` 将临时架/钉图/活跃汇聚/未关闭预览纳入空闲重启保护；6) `CF-01` 宽容忽略未知 Finder 命令，`CF-05` 显式标明导入导出边界；7) `OC`/`RV` 禁止 `Screenshots/*.swift` 反向依赖 `App/`；8) `UP-03` 部署目标改为 `== 14.0`；9) 明确合并发布节奏与 `run.sh all`（自动化）和 `LiveChecklist.md`（人工真机）分离。 | 核对全部源码引用与三份计划文件（MD/JSON/HTML）一致性。功能状态仍为未开始。 | 启动 `UP-01`（渠道配置、Bundle ID 动态化与站点探针）或并行启动 `WS-01`、`OC-01`、`OC-02`。 |
| 2026-12-11 | 完成 WS-01 工作区模板存储、校验与测试套件 | bash WindowGather/Tests/Workspaces/run.sh WS-01 通过（exit 0） | 继续 WS-02 分区与自定义范围的保存和还原 |
| 2026-12-11 | 完成 WS-02 分区与自定义范围的保存和还原 | bash WindowGather/Tests/Workspaces/run.sh WS-02 通过（exit 0） | 继续 WS-03 恢复预览与应用启动 |
| 2026-12-11 | 完成 WS-03 恢复预览与应用启动 | bash WindowGather/Tests/Workspaces/run.sh WS-03 通过（exit 0） | 继续 WS-04 恢复普通窗口并回报每个应用 |
| 2026-12-11 | 完成工作项 1（WS-01~WS-05）：工作区模板存储、归一化布局还原、恢复预览与启动、currentDesktopOnly 恢复回执、工作区页面与菜单接入 | bash WindowGather/Tests/Workspaces/run.sh all + WindowGather/Tests/main.swift + 全仓 swiftc -typecheck 全部通过 | 进入工作项 2：OC-01 本地识别与文本输出模型、OC-02 共用框选 |
| 2026-12-11 | 完成工作项 2/3/4（OC-01~04、QS-01~04、SH-01~04）：Vision OCR 与共用框选、前台应用快捷键速查浮层、截图与 Finder 临时架及多文件租期交付 | OCR/FrontApp/Shelf 自动化套件与全仓 swiftc -typecheck 全部通过 | 进入工作项 5：HK-01~HK-05 手势与热键直达 XTools 动作 |
| 2026-12-11 | 完成工作项 5/6（HK-01~05、CF-01~05）：手势/热键直达内置动作、Carbon 差异热键注册与冲突回滚、可携带配置白名单、迁移预览、跨注册表回滚与启动前崩溃恢复事务 | App/Tests/ToolCommands/run.sh all + App/Tests/ConfigurationMigration/run.sh all + 全仓 swiftc -typecheck 全部通过 | 进入工作项 7：RV-01~RV-05 问题复现短录屏 |
| 2026-12-11 | 完成工作项 7（RV-01~RV-05）：单屏录制参数、H.264 写入器、60 秒自动停止与中断收尾控制器、裁剪与租期交付、录制面板与菜单接入 | bash Screenshots/Tests/ShortRecording/run.sh all + 全仓 swiftc -typecheck 全部通过 | 完成工作项 8（UP-01~UP-12）在线升级客户端、Bundle ID 动态化与全套自动化门禁 |
| 2026-12-11 | 完成工作项 UP（UP-01 ~ UP-12）：在线更新控制器、空闲安全安装守卫、动态通道 Bundle ID、Universal 2/签名公证/Appcast/OpenResty/一键发布脚本与文档。 | bash App/Tests/OnlineUpdate/run.sh all (exit 0); swiftc -warnings-as-errors -typecheck (exit 0) | 排查并修复 Gestures/Tests/Learning 回归，随后执行完整 ./build.sh、./test.sh 与 8 个新增套件全量回归。 |
