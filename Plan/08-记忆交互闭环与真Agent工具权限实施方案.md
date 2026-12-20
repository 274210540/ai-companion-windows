# 08 · 记忆交互闭环与真 Agent 权限工具实施方案

> 状态：**方案已定稿，待确认后执行（当前未改动业务代码）**  
> 适用项目：星澜 · Astralis（Windows 桌面端，基线版本 `v0.11.0+30` / 提交 `c8a0ae5`）  
> 实施顺序：**第一批（记忆系统交互与持久化闭环）→ 第二批（真 Agent 多步工具引擎与权限执行闭环）**

---

## 一、背景与现状问题清单

用户实测反馈与源码核对发现以下两类核心功能缺口：

### 1. 记忆系统交互断层
| # | 实测现象 | 源码位置 | 根因分析 |
|---|---|---|---|
| M1 | 点击消息气泡「保存为记忆」弹出原生浏览器黑框（`astralis.app 显示`） | `web_ui/index.html#L3071`、`web_ui/index.html#L6403` | 仍直接调用 `window.confirm(...)`（删除供应商处也遗留了一处原生 `confirm`），未统一接入应用内毛玻璃弹窗。 |
| M2 | 记忆宇宙中星辰无法删除 | `web_ui/index.html#L2183-L2186`、`lib/web_bridge.dart#L1200-L1211` | 后端已有 `DELETE /api/memories/:partnerId/:id`，但前端详情卡缺少删除按钮与删除请求逻辑。 |
| M3 | 点击「定位原文」无实际跳转效果 | `web_ui/index.html#L2184`、`lib/web_bridge.dart#L2460-L2470` | 前端按钮是占位 `showToast(...)`；后端状态接口未下发 `sourceMessageId` 与 `sourceSessionId`；消息 DOM 节点未挂载 `data-message-id`。 |
| M4 | 点击「修正星辰」无效果，记忆无法修改 | `web_ui/index.html#L2185`、`lib/web_bridge.dart#L1148-L1211` | 前端按钮是占位 `showToast(...)`；后端缺少 `PUT /api/memories/:partnerId/:id` 接口（底层 `Store.saveMemory` 在 `lib/store.dart#L1222` 已支持按 `id` 更新与冲突检测）。 |
| M5 | 右侧栏始终显示「9 颗星辰记忆」；「✦ 模拟星辰诞生」产生假星辰 | `web_ui/index.html#L1561`、`web_ui/index.html#L4185-L4188` | 右侧栏数字在 HTML 中写死未随伙伴刷新；「模拟星辰诞生」仅在前端内存数组塞入无 `dbId` 假节点，刷新即丢且无来源原文。 |

### 2. 权限与 Agent 工具断层（“权限只是摆件”）
| # | 实测现象 | 源码位置 | 根因分析 |
|---|---|---|---|
| A1 | 开启「自动审查 / 完整权限」后仍无法读本地文件、查电脑时间或调用任何工具 | `lib/web_bridge.dart#L2306-L2321` | WebView2 聊天主链路调用 `clientRef.stream(...)` 时**完全未传入 `task: NativeToolRequest`**，也未接入 `AutoTools` / `local_files` / `local_tasks` / `device_runtime`。 |
| A2 | 打开「电脑协同总开关」后子能力仍全部关闭 | `lib/web_bridge.dart#L1214-L1220`、`lib/tool_runtime.dart#L84-L88` | `PUT /api/permissions/global` 只修改了 `tool_global_settings.enabled`，未联动开启 `tool_permissions` 表内的各子能力（`files`/`commands` 等），且 Web 端缺少单项能力配置接口，导致 `enabledFor(partner, cap)` 恒为 `false`。 |
| A3 | 现有工具引擎锁死单步单函数，缺少基础系统工具与流式容错 | `lib/chat.dart#L429-L453`、`lib/chat.dart#L508-L511`、`lib/auto_tools.dart` | `OpenAiClient.stream` 硬编码 `pass < 2`（最多调 1 次、1 个函数），无法多步探索（如列目录 → 读文件 → 总结）；缺少 `get_system_time` / `get_system_info` / `write_text`；`_Call` 对空参数 `""` 或多 `tool_calls` 分片会抛 `FormatException`。 |
| A4 | Web 端无交互式审批闭环与工具执行轨迹 | `web_ui/index.html`、`lib/web_bridge.dart` | 缺少 SSE 审批推送事件、审批回传 API、应用内毛玻璃审批卡，以及聊天气泡内可折叠的真实工具调用轨迹与审计日志面板。 |

---

## 二、总体架构原则与安全红线

1. **后端强制鉴权，前端永不越权**：所有工具调用、路径安全检查、审批决策均由 Dart 后端 `ToolRuntime` + `LocalFiles` 强制执行，前端仅展示与确认。
2. **账户版本与会话强绑定**：记忆编辑/删除/定位、工具审批与工具执行全部绑定当前账户快照与会话版本；切换账户、锁定 PIN 或取消生成时立即中止挂起审批与未完成工具调用。
3. **剧本工坊硬隔离**：`isRpSession(sid) == true` 时禁止写入现实长期记忆、禁止注入任何本机工具定义与执行权限。
4. **复用既有 Win32 安全底座**：文件访问继续复用 `lib/local_files.dart` 的 Win32 `CreateFileW` 句柄核验、防符号链接/硬链接穿越、系统敏感目录屏蔽（`Windows`/`AppData`/浏览器配置/凭据目录）及密钥 Token 脱敏机制。
5. **不碰用户真实数据**：研发与自动化测试全程使用隔离临时目录，不修改 `%APPDATA%\com.companionapp\companion\companion\companion.sqlite3`。

---

## 三、第一批实施计划：记忆交互完整闭环

### 3.1 应用内统一毛玻璃确认弹窗（消灭原生 `window.confirm`）
- **文件**：`web_ui/index.html`
- **设计**：
  - 复用 `#glassPromptOverlay` 同套玻璃视觉语言，新增 `#glassConfirmOverlay` 及全局 Promise 封装：
    ```js
    window.__astralisConfirm__({
      eyebrow: '星澜 · 确认操作',
      title: '...',
      body: '...',          // 支持纯文本多行摘录（escapeHtml 渲染，防 XSS）
      confirmText: '确认',
      cancelText: '取消',
      danger: false         // true 时确认按钮切换为柔和警示红
    }) // => Promise<boolean>
    ```
  - 支持 `Esc` 键与点击遮罩取消；在 `clearLiveUiState()`（切账户/锁定）时自动以 `false` 结算并关闭。
- **替换清单**：
  1. 消息气泡「保存为记忆」（`web_ui/index.html#L3071`）
  2. 记忆宇宙「删除星辰」二次确认（新增）
  3. 设置页「删除供应商」（`web_ui/index.html#L6403`）

### 3.2 后端记忆 API 补齐与来源字段增强
- **文件**：`lib/web_bridge.dart`（必要时在 `lib/store.dart` 增加只读辅助查询）
- **改动点**：
  1. **状态载荷补齐定位字段**（`_buildState()`，约 `lib/web_bridge.dart#L2460`）：
     - 通过一次 SQL 联查（`memories m LEFT JOIN messages msg ON msg.id = m.source_id AND msg.state = 'complete'`）批量取回 `source_session_id`，避免 N+1 查询。
     - 每条记忆 JSON 扩展为：
       ```json
       {
         "id": 12,
         "type": "喜好／雷点",
         "label": "浅烘手冲咖啡",
         "body": "每天清晨习惯喝九十度水冲的耶加雪菲",
         "confirmed": true,
         "pinned": false,
         "eventDay": null,
         "sourceMessageId": 345,
         "sourceSessionId": 101
       }
       ```
  2. **新增 `PUT /api/memories/:partnerId/:id` 编辑接口**：
     - 使用 `_readBoundJson(req)` 绑定请求时的账户仓库，防止跨账户误改。
     - 请求体：`{ type, label, body, confirmed?, eventDay?, keepBoth? }`。
     - 校验：`type` 必须属于 `memoryTypes`（`['基本信息', '喜好／雷点', '共同经历', '关系里程碑', '重要语句']`），`body` 非空且 ≤ 4000 字，`label` ≤ 80 字。
     - 调用 `s.saveMemory(pid, mid, safeType, label, body, confirmed: ..., eventDay: ..., keepBoth: ...)`：
       - 命中 `MemoryConflict` → 返回 `409` `{ error, conflict: { id, label, body } }`，前端可提示改标签或勾选“同时保留”。
       - 命中 `StateError`（已删除）→ 返回 `404` `{ error: '记忆不存在或已删除' }`。
       - 成功 → 返回 `200` `{ ok: true, id: mid, state: _buildState() }`。
  3. **加固 `DELETE /api/memories/:partnerId/:id`**：
     - 校验当前账户绑定有效性并在删除前确认归属伙伴，返回最新 `{ ok: true, state: _buildState() }`。

### 3.3 记忆宇宙详情卡真实交互（定位原文 / 修正星辰 / 删除星辰）
- **文件**：`web_ui/index.html`
- **改动点**：
  1. **节点数据完整映射**（`mapPartner` 与 `syncUniverseNodes`）：
     - 每个真实星辰节点保留 `dbId`、`rawType`（后端真实分类）、`rawLabel`、`rawBody`、`confirmed`、`eventDay`、`sourceMessageId`、`sourceSessionId`、`isPlaceholder`。
     - 空状态占位星（`isPlaceholder: true`）在详情卡中隐藏/禁用「定位原文 / 修正星辰 / 删除星辰」，改为引导「＋ 新建记忆」。
  2. **「定位原文」真实实现**：
     - 为 `createMsgNode()` 创建的每条消息行挂载 `row.dataset.messageId = String(m.id)`。
     - 点击「定位原文」时：
       - 若 `sourceMessageId` 或 `sourceSessionId` 为空，按钮置灰并提示「该记忆为手动创建，或原消息已被删除」。
       - 否则关闭记忆宇宙 → 若 `p.activeSessionId !== sourceSessionId` 则切至目标会话并 `await loadSessionMessages(p)`（校验账户 epoch 与伙伴 ID）→ 查找 `[data-message-id="${sourceMessageId}"]` → `scrollIntoView({ behavior: 'smooth', block: 'center' })` → 触发 2.4 秒柔和星光脉冲边框 `.msg-locate-flash`（若消息已被清理或未在当前页，则弹出清晰 toast 提示）。
  3. **「修正星辰」真实编辑态**：
     - 点击后在 `#uDetailCard` 内平滑切换为编辑表单（或应用内玻璃编辑弹层），可编辑：
       - 记忆类型下拉（5 项后端标准 `memoryTypes`）
       - 星辰标题 / 标签（`label`，最多 80 字）
       - 记忆正文（`body`，多行 textarea，必填）
       - 限时日期（可选 `YYYY-MM-DD`）与「确认记忆」开关（针对待确认候选记忆）
     - 提交调用 `accountApi('PUT', '/api/memories/${pid}/${dbId}', payload)`：
       - 若遇 `409` 标签冲突，弹窗询问是否修改标签或 `keepBoth: true` 同时保留。
       - 保存成功后同步刷新 `PARTNERS`、右侧栏记忆计数、顶栏徽章与 3D 星轨节点，并保持详情卡停留在更新后的星辰上展示最新内容。
  4. **「删除星辰」真实删除**：
     - 详情卡操作栏新增柔和警示样式「删除星辰」按钮。
     - 点击弹出 `window.__astralisConfirm__({ title: '删除这条星辰记忆？', body: ..., danger: true })` → 确认后调用 `accountApi('DELETE', '/api/memories/${pid}/${dbId}')` → 成功后关闭详情卡、刷新星轨与全部计数。

### 3.4 同步真实计数与「＋ 新建记忆」改造
- **右侧栏计数修复**：`web_ui/index.html#L1561` 增加 `id="ctxUniverseCount"`，在 `renderHeaderAndContext()` 中实时写入 `${p ? p.memories.length : 0} 颗星辰记忆`，消除写死的 `9 颗`。
- **替换「✦ 模拟星辰诞生」为「＋ 新建记忆」**：
  - 点击右上角按钮打开同一套记忆编辑表单（新建模式），提交走真实 `POST /api/memories`。
  - 落库成功后，将新生成的真实节点交给原有的 `uCometBirth` 彗星汇入动画播放，落地即成为真实可编辑、可删除的持久化星辰。

### 3.5 第一批验收标准
- `flutter analyze --no-pub` 0 issues；
- 新增 Dart 单测覆盖：`PUT /api/memories/:pid/:id`（正常更新、非法类型、空内容、不存在 404、标签冲突 409 与 `keepBoth`）、`sourceMessageId`/`sourceSessionId` 返回准确性、跨账户写拦截；
- Headless Edge CDP 实测：
  1. 点击「保存为记忆」弹出应用内毛玻璃弹窗（零原生 `confirm`）；
  2. 点击「定位原文」可跨会话切回并滚动高亮目标气泡；
  3. 点击「修正星辰」修改标题与正文并刷新页面后持久生效；
  4. 点击「删除星辰」二次确认后从星轨、计数与数据库中彻底移除；
  5. 点击「＋ 新建记忆」落库成功并同步更新右侧栏真实星数。

---

## 四、第二批实施计划：真 Agent 权限与多步工具执行系统

### 4.1 权限模型真正生效（能力总开关 × 单项能力 × 伙伴四级模式）

#### 能力与风险判定矩阵（后端 `ToolRuntime` 强制把关）
| 伙伴权限模式 | `get_system_time` / `get_system_info`（只读系统感知） | `list_files` / `read_text` / `find_files` / `search_text`（只读文件） | `git_status` / `git_diff`（只读 Git） | `write_text`（写文件） / `run_powershell`（命令行） |
|---|---|---|---|---|
| **仅聊天** / 总开关关闭 / **剧本工坊会话** | ❌ 禁用（不传工具 schema） | ❌ 禁用 | ❌ 禁用 | ❌ 禁用 |
| **请求批准 (`ask`)** | ✅ 自动放行（或按配置询问） | 🔔 每次弹窗批准 | 🔔 每次弹窗批准 | 🔔 每次弹窗展示原文批准 |
| **自动审查 (`review`)** | ✅ 自动放行 | ✅ 自动放行（受安全目录与脱敏保护） | 🔔 弹窗批准 | 🔔 强制弹窗批准 |
| **完整权限 (`full`)** | ✅ 自动放行（`get_system_info` 受 `files` 门控） | ✅ 自动放行（受 Win32 敏感目录/符号链接/脱敏保护） | ✅ 自动放行 | ✅ 免确认直接执行并记入审计（**安全边界声明**：`write_text` 受 Win32 路径隔离，但 `run_powershell` 按当前 Windows 用户权限运行、无 OS 级文件系统沙箱，仅保留工作目录检查、防提权、环境过滤、超时与实时撤权中止；开启完整权限即代表信任该伙伴直接执行非提权 PowerShell） |

#### 后端权限状态与配置修复（`lib/web_bridge.dart` + `lib/tool_runtime.dart`）
1. **严格区分「历史未配置」与「用户主动禁用」**：`PUT /api/permissions/global` 开启总开关时，仅当 `tool_permissions` 尚未存在 `files`/`commands` 记录时补种默认行，绝不在只读状态查询或用户显式全关后偷偷重新打开系统能力。
2. **系统能力与单伙伴权限严格解耦**：
   - `_buildState()` 返回全局 `toolCapabilities` 与各伙伴独立的 `blockedCapabilities`。
   - `PUT /api/permissions/capabilities` 仅由全局系统能力开关触发；单伙伴开关只写该伙伴 `blocked`，绝不扩大其他伙伴的系统授权。
   - `GET /api/tools/runs` 返回近期工具执行审计日志（准确区分 `已完成 / 已拒绝 / 已取消 / 已超时 / 失败`）。

### 4.2 升级 `OpenAiClient` 为多步 ReAct 工具循环
- **文件**：`lib/chat.dart`
- **改动点**：
  1. **多步执行循环**：
     - 将 `NativeToolRequest` 扩展可选参数 `maxSteps`（默认 `5`）与事件回调 `onToolEvent(AgentToolEvent)`，使单轮用户提问可以自然完成「查系统信息 → 列目录 → 搜文件 → 读文本 → 综合回答」的多步推理。
     - 每一步执行前与执行后均检查 `stopped`、`task.valid()`（含 `runtime.revision` 权限变更检测与账户切换失效检测）。
  2. **多 `tool_calls` 与第三方模型兼容性加固**：
     - 将单 `_Call` 升级为 `Map<int, _Call>`（按 OpenAI 规范的 `index` 聚合同一轮返回的多个并行工具调用，缺省 `index` 归入 `0`）。
     - 兼容无参函数：`arguments.trim().isEmpty` 时解析为 `{}` 而不是抛 `FormatException`。
     - 兼容非标准/不支持原生 Function Calling 的模型：收到 `unsupported_tools` 时自动剥离 `tools` 并平滑回退为纯文本回复，同时告知模型不要编造已执行本机操作。
  3. **多步上下文与安全提示**：
     - 保留防提示词注入约束：所有工具返回结果均明确标记为不可信外部数据，模型不得执行文件内容或命令输出中夹带的指令。
     - 单步与总输出字节上限控制（沿用 `maxToolOutput = 4000` 字符截断），防止大文件撑爆上下文窗口。

### 4.3 统一 Agent 工具注册与安全执行器（新建 `lib/agent_tools.dart`）
统一向 OpenAI Function Calling 暴露清晰、标准化的 JSON Schema，由模型按需自主调用（不再只靠脆弱正则猜路径）：

| 工具名 | 所属能力 | 风险级 | 功能说明与安全边界 |
|---|---|---|---|
| `get_system_time` | 基础感知（任意非仅聊天模式可用） | 0（只读） | 返回本机精准本地时间（`YYYY-MM-DD HH:mm:ss`）、星期、IANA/UTC 时区偏移、Unix 时间戳。彻底根治模型胡编时间日期的问题。 |
| `get_system_info` | `Capability.files` | 0（只读） | 返回本机可用固定磁盘盘符列表、桌面/文档/下载/图片系统目录真实路径（复用 `knownFolder`）、Windows 版本，方便模型后续精准定位路径。 |
| `list_files` | `Capability.files` | 0（只读） | 列出指定目录内安全可见的子目录与文件（复用 `local_files.dart` Win32 句柄校验 + 屏蔽受保护系统目录）。 |
| `read_text` | `Capability.files` | 0（只读） | 读取指定普通文本文件（支持 `offset`/`limit` 或截断预览，最大 256KB，自动脱敏密钥/Token，拒绝二进制与重解析点）。 |
| `find_files` | `Capability.files` | 0（只读） | 按文件名关键词在指定目录下递归查找（有深度与条目上限，避免全盘卡死）。 |
| `search_text` | `Capability.files` | 0（只读） | 在指定目录文本文件中检索关键词并返回命中的文件路径与片段（自动脱敏）。 |
| `git_status` / `git_diff` | `Capability.commands` | 1（只读命令） | 复用 `local_tasks.dart` 只读 Git 模板，查看仓库状态与变更统计。 |
| `write_text` | `Capability.files` | 2（写操作） | 创建或覆写指定路径的普通文本文件（受路径安全防线限制，禁止写入系统/敏感/程序目录；`ask`/`review` 下弹审批卡预览路径与内容，`full` 下免确认直接执行并记录审计）。 |
| `run_powershell` | `Capability.commands` | 2（命令执行） | 以非交互、无提权、环境过滤、30 秒超时与 32KB 截断运行 PowerShell，并绑定实时撤权/停止信号即时终止进程树；`ask`/`review` 下弹审批卡展示**完整命令原文（不截断）**，`full` 下免确认直接执行并记入审计（按当前 Windows 用户权限运行，无 OS 文件沙箱）。 |

- **审计落库**：每次工具调用均在 `tool_runs` 表记录 `started`、`decision`（`已完成 / 已拒绝 / 已取消 / 已超时 / 失败`）、`reason`、`finished`；需要审批的调用同步写入 `action_approvals`。

### 4.4 Web 端 SSE 审批协议与前端 Agent 体验（`lib/web_bridge.dart` + `web_ui/index.html`）

#### 后端 SSE 事件与审批接口
1. **`/api/chat/stream` 接入 `AgentTools`**：
   - 在非剧本、非仅聊天、且总开关开启时构建 `NativeToolRequest` 传给 `OpenAiClient.stream(...)`。
   - 新增实时 SSE 事件：
     - `event: tool_start` → `{ callId, step, tool, title, target }`
     - `event: tool_approval` → `{ approvalId, callId, tool, title, risk, target, preview, expiresAt }`
     - `event: tool_result` → `{ callId, tool, status, summary }`
2. **新增审批回调端点 `POST /api/tools/approvals/:approvalId`**：
   - 校验账户绑定（防止切账户后旧弹窗误操作新账户）与审批归属会话。
   - 接收 `{ approved: true | false }`，唤醒挂起的 `Completer<bool>`。
   - 审批超时（默认 60 秒）、前端点击「停止生成」、SSE 断开、切换账户或修改权限开关时，自动将挂起审批结算为 `cancelled/expired`，确保后端绝不泄露悬空协程。

#### 前端 Agent UI 升级
1. **应用内毛玻璃工具审批弹窗**（`#toolApprovalOverlay`）：
   - 展示：伙伴名称、工具中文名称、风险等级标签、目标路径或完整 PowerShell 脚本代码块预览（等宽字体、支持滚动审阅）、剩余倒计时秒数、「批准本次执行」与「拒绝」按钮。
   - 切账户 / 停止流式输出时自动关闭并清理状态。
2. **消息气泡内可折叠工具轨迹条**（`.msg-tool-trace`）：
   - 位于 AI 回复正文上方，默认展示紧凑摘要（如 `已调用 2 项本机工具 · 展开详情 ▾`），展开后按步骤显示：
     - 运行中：`⟳ 正在列出目录 E:\ ...`
     - 待审批：`⏸ 等待你批准运行 PowerShell`
     - 完成/拒绝：`✓ 已获取本机时间（2026-12-20 11:55）` / `✕ 已拒绝写入文件`
   - 仅显示摘要与状态，保持画面清爽、不喧宾夺主。
3. **权限弹窗升级为真实控制中心**：
   - 在现有 `#permOverlay` 中补齐：
     - 全局「单项能力开关」（文件访问 / 命令行）与总开关实时联动；
     - 底部折叠区「近期工具执行记录」（拉取 `GET /api/tools/runs`），可直观核验每次真实工具调用与拦截记录。

### 4.5 第二批验收标准
- `flutter analyze --no-pub` 0 issues；
- Dart 单元与集成测试全覆盖：
  1. `仅聊天` 与 `剧本工坊` 下 `web_bridge` 绝不传 `tools`、拒绝一切工具调用；
  2. `get_system_time`、`get_system_info`、`list_files`、`read_text`、`find_files`、`search_text` 在隔离测试目录中多步串联执行成功；
  3. 越权路径（`..`、符号链接、系统敏感目录、`AppData`）与密钥内容均被安全拦截或脱敏；
  4. `ask` 模式下读取文件挂起等待 `POST /api/tools/approvals/:id`；批准后继续生成，拒绝/超时/切账户后安全中止且无遗留 `streaming` 状态；
  5. `ask`/`review` 模式下 `write_text` 与 `run_powershell` 强制走审批流，`full` 模式下免确认直接执行且仍拦截系统敏感路径/提权操作，所有执行结果均写入 `tool_runs` 审计表；
  6. 多 `tool_calls` 与空参数 `""` 流式解析无异常，不支持工具的模型自动优雅降级。
- Headless Edge CDP + 桌面 Release 实机验收：
  1. 向伙伴提问「现在几点了」→ 真实触发 `get_system_time` 并返回准确本机时间与日期；
  2. 向伙伴提问「帮我看看 E 盘根目录有什么，顺便读一下里面某个文本文件」→ 真实触发多步 `list_files` → `read_text`，气泡上方展示真实工具轨迹；
  3. 切换「请求批准 / 自动审查」模式触发命令行或写文件 → 弹出毛玻璃审批卡，点批准执行、点拒绝拦截；切换「完整权限」模式 → 免确认直接执行并在气泡内展示完整工具轨迹；
  4. 切回「仅聊天」→ 立刻彻底关闭工具能力。

---

## 五、涉及文件总览

| 批次 | 文件 | 职责变化 |
|---|---|---|
| 第一批 | `lib/web_bridge.dart` | 补齐记忆 `sourceMessageId`/`sourceSessionId`、新增 `PUT /api/memories/:pid/:id`、加固 `DELETE` |
| 第一批 | `web_ui/index.html` | 统一 `__astralisConfirm__`、气泡 `data-message-id` 与定位高亮、详情卡编辑/删除/定位、计数同步、`+ 新建记忆` |
| 第一批 | `test/web_bridge_test.dart`（或新增专项测试） | 记忆 CRUD、来源定位、冲突与跨账户隔离单测 |
| 第二批 | `lib/chat.dart` | `OpenAiClient.stream` 多步 ReAct 循环、多 `tool_calls` 与空参数兼容、工具事件回调 |
| 第二批 | `lib/agent_tools.dart`（新建） | 统一 Agent 工具注册、风险分级、权限判定、安全执行与审计落库 |
| 第二批 | `lib/tool_runtime.dart` | 补充通用工具审批/执行审计辅助方法与默认子能力联动 |
| 第二批 | `lib/web_bridge.dart` | `/api/chat/stream` 接入 `AgentTools`、SSE 工具事件、`POST /api/tools/approvals/:id`、`PUT /api/permissions/capabilities`、`GET /api/tools/runs` |
| 第二批 | `web_ui/index.html` | 应用内毛玻璃审批卡、气泡内折叠工具轨迹条、权限面板子能力开关与执行审计记录 |
| 第二批 | `test/agent_tools_test.dart`（新建） | 多步工具循环、权限矩阵、安全越权防御、审批超时/拒绝/切账户中断测试 |

---

## 六、已确认策略与执行前约定

以下策略已按用户要求定稿，按此执行与验收。
1. **实施顺序**：严格按 **第一批（记忆完整闭环）→ 全量验收 → 第二批（真 Agent 工具与权限系统）→ 全量验收** 推进。
2. **「✦ 模拟星辰诞生」改造**：改为「**＋ 新建记忆**」（真实写入 SQLite + 保留彗星汇入星轨动画）。
3. **权限分级策略（已定稿）**：
   - `仅聊天` / 总开关关闭 / `剧本工坊`：彻底禁用全部工具。
   - `请求批准 (ask)`：文件读写、Git、命令行每次操作均弹应用内毛玻璃审批卡。
   - `自动审查 (review)`：安全只读文件自动放行；Git、写文件、PowerShell 弹审批卡确认。
   - `完整权限 (full)`：已开启的 `write_text` 与 `run_powershell` 免确认执行，保留审计、超时和取消能力。文件工具采用 Win32 路径和文件类型检查。PowerShell 按当前 Windows 用户权限运行，工作目录和命令过滤不构成 OS 级沙箱，界面须明确显示实际边界。
