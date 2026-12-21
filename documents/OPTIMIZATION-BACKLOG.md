# 插件功能优化清单（持久、增量维护）

与 `documents/REGRESSION-CHECKLIST.md` 配套：那边记"不能再坏的"，这里记"要改进的"。
维护规则：每项一个稳定编号 OPT-NNN，不复用；状态只追加不删除
（`待定 → 已定 → 进行中 → 完成(提交) / 放弃(原因)`）；完成后若产生新门禁，回填到回归清单。

来源：2026-11-30 两份只读调研 + 用户决定。

## 进行中 / 已定

### OPT-001 消息间距规则 + 间距门禁重写　【完成，P0】
完成（plan 172）：行间距按相邻行类型计算（用户消息前后 24/compact 8px，工具↔工具 2px，文本↔工具 8/compact 4px），footer 只挂在每轮末行、末轮常显、早先轮 hover/focus 展开；门禁 `verify_message_spacing.R` 已重写并通过。
用户规则（2026-11-30）：
- 工具卡与工具卡之间几乎不留空（0–2px）。
- 只在用户消息、审批记录处保留间隙。
- 审批模式下，Approved / Denied 等审批结果提示**仍单独占一行**（现状如此，保持不变）；
  没有审批记录的工具卡不预留这一行。
- 复制/重试栏默认只在**最后一轮末尾**显示；最后一轮如果是纯工具回合，也挂在回合末尾。
- 查看历史时，鼠标移到上一轮对话，**临时展开间隙**显示该轮的复制/重试栏，移开收回。
现状差距：每条消息统一 `paddingBottom` 24px（compact 8px，`srcjs/virtualized-messages.tsx:31-32,96`）；
每个工具是独立消息，连续工具卡间 24px；非最后文本消息预留 30px action-bar（文本→工具实测 54px，
`thread.tsx:1220-1222,1373-1381`）；最后一条是工具卡时没有 action bar。
审批结果行（卡内 `mt-1`，`tool-card-frame.tsx:471,497`）现状正确，门禁需断言它保留。
现门禁 `verify_message_spacing.R` 断言"统一 24px"，把违规固化成通过条件。
做法：行间距按相邻消息角色计算；footer 不预留高度，最后一轮常显、其他轮 hover 展开（注意展开不能
引起虚拟列表跳动和跟随滚动误判）。门禁改用"文本→工具→工具→审批工具→工具→文本"夹具逐对断言，
并断言 hover 前后只有目标轮出现 action bar。

### OPT-002 大会话历史不阻塞（Plan 169）　【完成（安装门禁 13/13 通过），P0；Plan 173】
实现（2026-11-30，Plan 173，`R/history-pager.R` + `R/handlers.R` + `R/server.R`）：
- sidecar schema 3：记录 `complete_end` + 头尾样本哈希 + 16 窗前缀探针；文件变长且前缀不变 →
  只解析 `[旧 complete_end, 新 complete_end)` 的完整行并追加；缩短/重写/compact/旧格式 → 整体重建一次。
  解析改为按字节块读取（精确偏移，UTF-8/CRLF 安全，残行不消费）；sidecar 不压缩（写 0.13 s）。
- `.claude_index_chain` 改为整数父索引的线性实现；`.claude_index_units` 向量化。
- reconciler 的 `read_snapshot` 改用 `.new_claude_history_snapshot_reader()`：源文件身份 + 决策/元数据
  文件戳未变 → 直接返回上次快照（不解析）；变了 → 增量索引 + 按 16 MiB 字节预算取最新单元
  （小会话等于全量），单元转换按内容键缓存。索引不可用时仍回退 SDK 全量解析。
  后台建索引中的读取抛 `claude_history_index_pending`，每次给新的 30 s 窗口（上限 600 s）。
- 首次大文件（未解析字节 > 16 MiB）用 `callr::r_bg` worker 建索引；loader 经新可选参数 `on_status`
  发 `history-indexing` "Indexing large conversation history…"，最多等 12 s（低于前端 15 s 超时）后送页；
  更晚完成则提示 "Reopen the conversation"。无 callr 时同步建（旧行为）。
- 实测（pod，104 MB 合成）：首次建 9 s（worker 中）；追加一轮 + 快照 1.18 s；未变重读 0.01 s；首页 0.49 s。
- 安装门禁 `tests/verify/verify_large_history_sync.R`（298.7 MB，14,354 轮，2026-11-30）13/13 PASS：worker 建索引 21 s、期间事件循环最大停顿 1.02 s；重开显示最新轮、向上翻页 48→96；首次 reconcile 1.74 s、追加一轮 0.92 s、未变 0.008 s；全程最大停顿 1.83 s。索引另存列向量（chain/units 向量化），尾部另有 200 单元上限（`history_reconcile_units`）。
- 后续：前端可把 "Indexing…" 放进
  历史占位并接受 pending 请求的迟到回包（本批 srcjs 冻结）。巨型会话发布的是有界尾部，
  浏览器在下次重开前看不到更早页（proactive replace 会清 hasMore）。
原始分析：
现状：sidecar 索引在文件任何变化时整文件重建（`R/history-pager.R:312-354`）；每轮结束 reconciler
仍走 SDK 全量解析（`R/handlers.R:4033-4047`，30s 超时，同步阻塞 Shiny 事件循环）；300 MB 会话
必然超时 → "History synchronization is still unavailable"。
做法（核心是**全量 → 增量**，工作量与新增内容成正比，而非与文件总大小成正比）：
1. 索引记录已解析到的字节偏移 `complete_end` 和前缀哈希；文件变长且前缀未变 → 只解析新增行
   追加到索引；前缀变了（被重写、compact）才整体重建。
2. 每轮结束的 reconciler 改为：size+mtime 未变直接判稳定；变了只读增量部分 + 索引最近 N 单元，
   不再调 SDK 全量解析。
3. 首次为大文件建索引（无法避免全量）放 callr worker，前端显示 "Indexing…"，不阻塞事件循环。门禁：合成 300 MB JSONL，追加一轮后 reconcile < 5s，
heartbeat 无停顿。

### OPT-003 后端无关的契约测试骨架　【已定，P0，随解耦 spec 步骤 1】
把回合终态（清单 #1）、审批/Stop（#6）、AskUserForm 参数（#10）写成只依赖 handler 契约的测试，
用 fake peer 驱动；Claude 先跑通，Kiro 适配器直接复用。
状态：完成（待提交）。`tests/testthat/helper-contract-backends.R`（`contract_backends()` 参数化，
Claude=脚本化 SDK client seam，Kiro=`fixtures/fake_acp_contract_peer.R` 真 ACP stdio）+
`test-contract-terminal.R` / `test-contract-approval-stop.R` / `test-contract-ask-args.R`，
26 测试 / 143 断言，Claude 全过。Kiro KNOWN BUG skip（条件触发，修复后自动转为断言）：
KIRO-STOP-CARD（Stop 后在途/审批工具卡无终态 result）、KIRO-PERM-ARGS（tool_call 无 rawInput 时
permission 的完整参数被丢弃）、KIRO-LATE-UPDATE（紧随 prompt 响应的 update 漏进已结束回复，约 2/3 次）。

## 待定

### OPT-004 Write/Edit 卡展开后的渐进渲染　【待定，P1；不好做就保持现状】
用户决定 Write/Edit 卡**保持默认展开**。可选改进：展开但内容渐进——大 diff/大文件只先渲染前
~200 行，滚入视口再补；离开视口的卡用固定高度占位。前提是不破坏 Write 卡滚动位置保留与真实行号
（清单 #4）。评估成本后再定。
状态：完成（待提交，2026-12-01，Plan 178）。决定：做（实测值得）。基线（历史打开单卡，Chromium）：Write `.R`
5,000 行 **44.6 s** 主线程阻塞、120k DOM 节点、卡高 90,120 px；Edit 5,000 行 diff 1.4 s / 20k 节点；
Markdown 5,000 段 1.7 s / 15k 节点。根因两层：① react-syntax-highlighter 15.6.1 默认 renderer 每个 token
重建整张主题 selector 表（O(K²)，约 10 ms/行）→ 新 `fast-prism-renderer.tsx` 经官方 `renderer` prop 输出逐字节
一致、缓存 selector/style（助手代码块与工具结果同样受益）；② 一次挂载全部行 → `progressive-lines.tsx`：
固定 200 行一块，首块立即渲染，其余块是"测量行高 × 行数"的占位，进入视口 600px 内（IntersectionObserver，
含卡内滚动区）才渲染，占位内有 "Show all N lines"；已渲染块按卡片 LRU 记忆，重挂载高度不变。
有保存的卡内滚动位置、参数流式中、≤400 行、无 IntersectionObserver 时全量渲染（行为同旧）。diff 只切片
完整 `computeDiff` 结果 → 真实行号不变；Write/Edit 仍默认展开。之后：Write 5,000 行 0.36–0.8 s、初始
≤400 行 / 9.7k 节点、卡高不变；Edit 0.31 s / 200 行；Markdown 0.34 s。门禁 `verify_progressive_tool_render.R`。
已知取舍：块边界处跨行 token（多行字符串/注释）可能着色不同；未渲染行不能被浏览器 Ctrl+F 搜到。

### OPT-005 工具参数与 html/table 结果的懒加载　【待定，P1】
参数（Write/Edit 全文、`input_json_delta`）无截断；html/table/image 结果最多 1 MiB 内联
（`R/server.R:542,982`）。超过阈值存 descriptor，用到时再取。与 OPT-004 一起评估。
状态：完成（待提交，2026-12-01，Plan 179）。复用懒结果协议（同一 `_tool_result_chunk` 通道），新增独立
`full-` 前缀仓（256 KiB 块，独立 LRU 配额，阈值选项 `shinyAssistantUI.lazy_tool_full_threshold_bytes`，默认 64 KiB）：
① 参数 JSON > 阈值 → 浏览器只收有界 preview（保留 file_path 等短字段，长字符串取前 200 行 ≤8 KiB）+
`artifact$lazyArgs` 描述符（owner `<id>::args`）；服务器侧 diffStartLine / metadata / edit reveal / 审批仍用完整参数；
AskUserQuestion/AskUserForm 豁免。② html/table/image 结果 > 阈值 → 整取描述符（owner `<id>::full`），`file` 不变。
③ `input_json_delta` 转发累计超过阈值即停止，最终 tool-call 用 preview 替换浏览器累加的 argsText。
前端 `srcjs/lazy-full-text.ts` 顺序取完再交付、完成文本 LRU（8 项 / 32 MiB）；卡片展开且进入视口 600px 内才取
（Edit 取到前不渲染截断 diff，只显示 "Loading full arguments…"；失败显示错误 + preview）。历史页与实时同路径。
实测（`verify_lazy_tool_args.R`）：历史页帧 5.5 MB → 71 KB；实时 tool-call/result 帧最大 18 KB；200 个 delta 只转发 9 个；
离屏卡不取，滚入后完整（20,000 行 Write、5,100 行 diff 行号 101…5100、570 KB html）。

### OPT-006 HTML 结果视口懒挂载　【待定，P1】
会话 ≤60 条时全部挂载，`defaultOpen` 的 HTML 卡会同时挂多个 iframe。IntersectionObserver 离屏卸载
+ 高度占位，iframe 加 `loading="lazy"`。门禁：50 个默认展开 HTML 结果，视口外 iframe 为 0。
状态：完成（待提交，2026-12-01，Plan 180）。`shiny-tool-result.tsx` 新 `SandboxedHtmlFrame`：外框固定为 iframe
同高（`resultHeight` 或 240px），IntersectionObserver（以聊天视口为 root，600px 边距）进入时挂 iframe、离开卸载，
iframe 带 `loading="lazy"`；无 IntersectionObserver 时直接挂载；受信 HTML（`htmlSandbox=FALSE`）与 A2UI 不变。
同时修正：隐式 root 的 rootMargin 会被聊天视口裁剪而失效 → 新 `srcjs/viewport-roots.ts`，卡片/HTML 用聊天视口，
OPT-004 块占位用最近的真实纵向滚动区（`overflow-x:auto` 计算出的 overflow-y 不算）。
实测（50 × 160px 历史 HTML）：iframe 50 → 4（2 可见 + 边距预挂），打开 0.78 s → 0.28 s，long task 0.59 s → 0.12 s；
滚动全程视口外（±600px 外）iframe 为 0，线程高度不变。门禁 `verify_html_lazy_mount.R`。
已知取舍：卸载会丢 iframe 内部滚动位置（沙箱静态内容，重挂内容一致）。

### OPT-007 CPU / 事件循环卡顿监控与限流　【待定，P1】
目前完全没有 CPU 控制。读 cgroup `cpu.stat`、`cpu.pressure`；`later` 调度偏差探针（>1s 记诊断、
Orb 显示）；高压时经现有 `allows()` 暂停 warmup/proactive/索引重建。
状态：完成（待提交，2026-12-01，Plan 181）。决定：做。
- 采样：`cpu.stat`（usage_usec / nr_throttled / throttled_usec）与 `cpu.pressure`（some/full avg10）并入现有 cgroup 慢采样
  （与 memory cgroup 同 10 tick 节奏、同缓存），无新轮询；`cpu_captured_at` 只在 usage_usec 有效时设置。
- 事件循环滞后探针：guard 自身 tick 定时器的到期偏差（`now - due`，≥0），32 项有界环、60 s 窗口最大值；
  分辨率 = guard 节奏（忙 1 s / 闲 5 s），短于剩余等待的阻塞可能看不到（不另起定时器，已记录）。
- 准入：CPU PSI some avg10 ≥ 50（`cpu_psi_some_high`）或最近一次滞后 ≥ 1 s（`loop_lag_high_seconds`，
  保持 `loop_lag_hold_seconds`=30 s）→ `allows()` 拒绝后台操作（warmup/proactive/auto_continue）；
  显式操作（foreground/compact/resume/reload）从不看 CPU。warmup 拒绝文案说明“R session busy”。
- 未做（有意）：proactive 发布不新增门控（UI 契约 Assistant status #3：已写出的内容不能扣留）；
  历史索引 worker 不门控（进程外、不会造成 loop lag，且用户正在等 “Indexing…”）。
  诊断 schema 冻结：`memory_guard_sample` 指标是显式列表，CPU/lag 字段不进日志，也不新增事件（偏离原文“>1s 记诊断”）。
- 快照协议 v5：sample 增加 allowlist 的 `cpu` 对象（计数、真实采样时间差分、PSI、`loopLagMs`/`loopLagMaxMs`、
  `admission` normal|paused|unknown），v2–v4 请求形状不变。Orb 新增 “Backend CPU” 块（`aui_backend_cpu`）。
- 门禁 `tests/verify/verify_cpu_pressure.R`（假 proc/cgroup + cpu.pressure；PSI 75 → warmup 拒绝、恢复后放行；
  2 s 阻塞 → 滞后 1.85–1.95 s、warmup 拒绝、前台照常到达 SDK 构造；Orb v5 显示滞后与 Paused；0 错误）。
  同批修正既有门禁：`verify_memory_guard_browser.R`（默认 claude-kiro 后端代理缺失会挂起提交 → 写 copilot；
  过时的 v3/Session 文本断言）、`verify_memory_breakdown.R`（v5 信封 + CPU 块未知时诚实显示）。

### OPT-008 跳转到历史某条消息　【待定，P2】
现在侧栏搜索只能打开整个会话。搜索命中 → 滚到该消息 → 临时间隙高亮（与 OPT-001 hover 机制共用）。
状态：完成（待提交，2026-12-01，Plan 182）。决定：做，范围如实收窄。
- 侧栏搜索仍只匹配已加载的标题与预览（Plan 151 约束不变：不逐键请求 R、不索引未加载会话的正文）。
  搜索中点击命中项 → 记录一次跳转请求（`srcjs/message-jump.ts`，每 widget 一个 store）；会话打开后在**已加载页**中
  用同一归一化（NFKC/大小写/空白）查找文本部分（只查 user/assistant 文本，不查工具参数/结果），取最新的命中。
- 已加载页没有 → 经现有 “Load older messages” 通道最多再取 4 页（且不超过 240 条浏览器窗口）；仍没有 →
  临时提示 “Match not in loaded history”（`aui_jump_notice`，4 s）。常见原因：标题被重命名、命中词只在标题里。
- 命中后：关闭跟随、固定该行、滚到视口约 25% 处（3 帧内随上方行高校正）、打开该轮 footer 间隙（复用 OPT-001
  `openEnd` 规则：hover ＞ focus ＞ jump；命中的是用户提问时打开其回答轮的 footer），行加 `data-jump-highlight`
  轮廓 2.5 s 后撤销。运行中不开 footer（同 hover 规则）。请求 30 s 过期，新点击替换旧请求；不搜索时点击行为不变。
- 门禁 `tests/verify/verify_history_jump.R`（三个合成分页会话：首页命中、往回 2 页命中、重命名未命中提示、
  无搜索点击仍停在底部；0 console/window 错误）。

### OPT-009 补门禁：模型切换 ACK、白屏断言　【待定，P2】
`model_switch_ack_app.R` 只有 app 无 verify；白屏只有探针。
状态：完成（待提交，2026-12-01，Plan 183）。
- 模型切换：`model_switch_ack_app.R` 增加 `MODEL_SWITCH_ACK_FAKE=1` 脚本化本地 client（不起 CLI、不接模型；
  sonnet 0.3 s ACK、opus 拒绝、haiku 3 s 迟到 ACK），无该变量时仍是原真实夹具（Python 脚本）。新门禁
  `tests/verify/verify_model_switch_ack.R` 走真实 `make_claude_handler` 动作路径：ACK 前 pending 且不提交、
  ACK 后提交、拒绝显示 “Model change failed” 并保留原模型、迟到 ACK 期间提交的消息在 ACK 之后才发送、0 错误。
- 白屏：新门禁 `tests/verify/verify_white_screen.R` + `white_screen_app.R`（151 个会话、450 条重内容分页历史）：
  冷启动/重载挂载 ≤ 20 s，冷开大会话 + 上翻一页 + 侧栏收起展开 + 重载重开全程空白 ≤ 2 s、无错误边界、0 错误。
  实测挂载 3.8–5.4 s、空白 0 ms。发现（未修，记录）：打开该 50 条重内容首页时主线程长任务 2.7–3.4 s
  （界面冻结而非白屏；门禁只报告不判失败）。旧探针保留作诊断（load 探针依赖用户真实数据）。
- LEAK：`verify_approval` / `verify_edit_diff_line_numbers` / `verify_html_sandbox` / `verify_write_markdown` /
  `verify_tool_card_fixes` 注册 owned cleanup（退出 finalizer + 结尾显式清理），runner 不再判 LEAK；
  `verify_tool_card_fixes` 夹具传 no-op `on_open_file`，“文件路径按钮”一项通过（测试修正，产品未改）。

## 放弃
- OPT-000 浏览器 240 条窗口改为可无限上翻 —— 放弃（2026-11-30 用户：240 条以前没人关心）。
  保留现状 `BROWSER_MESSAGE_WINDOW = 240`。

### OPT-010 修复契约测试发现的 Kiro 问题　【已定，P0，spec 阶段 2 前】
KIRO-STOP-CARD、KIRO-PERM-ARGS、KIRO-LATE-UPDATE（详见 OPT-003 状态行）。修复后对应 skip 自动转为断言。
状态：完成（待提交）。Plan 174（`.claude/plans/174-kiro-contract-fixes.md`）：`.acp_client()$request()` 新增可选
`on_response` 同步钩子（响应行分派时、promise settle 前执行），handler 借此在 prompt 响应处同步关闭 turn（LATE-UPDATE）；
Stop/cancelled/出错时为本 turn 未出结果的卡片发 `Interrupted`，只结算本 turn 挂起权限并过期其审批（STOP-CARD）；
卡片按同 id 幂等更新，权限快照只补缺失参数键（PERM-ARGS）。契约 Kiro 三项不再 skip；`test-contract-terminal.R` 10 轮全绿。

### OPT-011 make_claude_handler 丢弃传入的 cli_path　【完成，P0】
0.4 门禁发现：`make_opts()`（`R/handlers.R` ~4159）每次连接重建 `ClaudeAgentOptions` 时丢掉调用方的
`cli_path`，SDK 改按 PATH 找 `claude`。门禁因此曾误连真实 CLI（只读 Bash，审批卡未批准，已清理）。
修复后补单测：传入 `cli_path` 必须用于每次（重）连接。
状态：完成（待提交）。`make_opts()` 改为以调用方 options 为底（`.claude_caller_carry_options()`），
再由 handler 覆盖自管字段。原先同样被丢的还有 `extra_args`、`add_dirs`、`hooks`、`agents`、
`setting_sources`、`disallowed_tools`、`max_turns`、`fallback_model`、`enable_file_checkpointing`、
`stderr`、`plugins`、`sandbox` 等全部非自管字段（`/rewind` 所需的 checkpoint + `extra_args` 也因此从未生效）。
有意不透传（见 `.claude_handler_managed_option_fields` 注释）：每线程会话身份
`session_id`/`continue_conversation`/`fork_session`/`resume_session_at`/`resume_drops_turn`，
以及 `can_use_tool`（审批归 handler UI）。claude-kiro 单一 `--settings` 合并逻辑未改。
单测 `tests/testthat/test-make-opts-carry-through.R`（首连/reset 重连/resume/权限切换/后端 overlay，
假 CLI 哨兵断言未被执行）。

### OPT-012 超大会话的前端跟进（OPT-002 遗留）　【完成】
实现（2026-12-01，`R/history-pager.R` + `R/handlers.R` + `R/server.R` + `srcjs/runtime.ts` + `thread.tsx`）：
- 有界尾部再按一页（`history_reconcile_page`，默认 50 条记录，同 `on_session_load` 分页单元规则）截断，
  并随 proactive replace 发布 `cursor`/`hasMore`（cursor 的 traversal id 由索引 revision 派生，
  loader 自行解析会话并校验 revision 后接管为活动 traversal；transcript 再变即 stale）。全量快照不变。
- 前端替换时采用 payload 的 cursor（超出 240 窗口则不提供）；替换前已加载的更早页丢弃，重新上翻按 id 去重。
- 首次后台建索引：`history-indexing` 状态 → 历史区显示 "Indexing large conversation history…" 占位
  （`aui_history_indexing`），请求超时延长到 660 s；索引完成后服务端用原 requestId 推送历史；同会话更新的
  请求使旧等待静默；600 s 上限 → `history-index-timeout`（可重开重试）。不再提示 "Reopen"。
- 测试缝：`shinyAssistantUI.history_index_worker_delay`。单测 `test-history-large-followups.R`、
  vitest "OPT-012"；门禁 `verify_large_history_sync.R` 已扩展（待协调者安装后运行）。
原始问题：
1. 回合结束后只发布有界尾部（≤16 MiB / 200 轮），proactive replace 清掉了 `hasMore`，需重开会话才能
   继续上翻；前端应在替换时保留 cursor。
2. 首次后台建索引超过 12 s 时，前端 15 s 超时并提示重开；前端应显示 "Indexing…" 并接受迟到的历史回复。

### OPT-013 两个原本就失败的 Tier 1 门禁　【完成，P0】
状态：完成（2026-12-01）。根因：(1) fake claude 只认 `--resume <id>`，新版 SDK 传 `--resume=<id>` → 0e701f3；
(2) independence 门禁未选无代理后端（addin 默认 Kiro）→ 0e701f3；(3) 真实产品缺陷：compact 期间输入框仍可编辑
（Lexical 覆盖 DOM 的 contentEditable）→ 0822ed4。四种模式均通过。
`verify_addin_session_independence`（normal/cancel：Alpha 一直收不到流，`peer-events.jsonl` 未生成，
fake `claude`（Python 包装）疑似未被拉起；OPT-011 修复后仍失败，排除 cli_path 原因）与
`verify_long_task_lifecycle`（smoke：background approval after done 超时；controls：compact 不应挡 AI Stop）。
4544385（解耦前）同样失败，非解耦回归；但它们守护回归清单 #1/#5/#6，需尽快修复门禁或定位产品缺陷。
注意：运行 independence 需先设 `AUI_INDEPENDENCE_OUT`。

### OPT-014 统一 HOME 存储目录 `~/.shinyassistantui`　【完成】
状态：已实现（2026-12-01，待提交）。`R/storage-layout.R`：`.aui_storage_path(key, backend)` 单一解析器
（`layout.json complete` 前返回旧 `~/.claude_addin` 路径；`SHINYASSISTANTUI_HOME` 可覆盖）；
app `onStart` 后 `later` 分片后台迁移（每 tick 一项，锁 + temp→sha256(+readRDS)→rename，不覆盖已有目标，
`layout.json` 最后写，旧目录保留 + `MIGRATED.txt`，可续跑；旧设置迁移日志/隔离文件存在时推迟）；
本进程钉住启动时布局，下次启动切换；启动漂移守护（只旧变→复制，双变→map 类并集/其余新值，写
`logs/storage-events.log`）；设置拆分 shared/ 与 claude/（CAS/revision 语义不变）；归档按后端拆分
（Kiro id = Kiro 会话头文件存在）；Job 日志 `logs/jobs/<backend>-<mode>-*.log`，30 天/200 个后台清理；
Kiro 权限模式持久化 `kiro/settings.json`（显式启动参数仅本次优先）。
单测 `test-storage-layout.R`、`test-kiro-addin.R`（Plan 176 两项）；门禁 `verify_storage_migration.R`（待安装后运行）。
后续：确认所有通道（Stable/Shared）都已带解析器后，在用户同意下删除旧 `~/.claude_addin`。

### OPT-015 Kiro 找不到注入的 run_r / AskUserForm　【完成】
真实 kiro-cli 3.7.1 默认开启 MCP tool search：注入的 `r_session`/`ui` 服务在运行、工具也在列表里，
但模型不先"加载"就看不到，常直接回答"工具不可用"（2026-12-01 真实验证 2/4 次）。
方向：给 Kiro 会话加简短的工具使用指引（ACP 无 system prompt，需走 Kiro agent 配置或首轮上下文），
或为注入的服务关闭 tool search（若 kiro-cli 提供该选项）。验证：真实 prompt "用 run_r 算 1+1" 一次即调用。

状态（2026-12-01，待提交）：读 kiro-cli 3.7.1 自带的 v3 引擎源码（`~/.local/share/kiro-cli/kas/3.7.1-*/node_modules/@kiro/agent/dist/server/acp-server.js`）后确定三件事并实现：
1. **钉住工具（主机制）**：v3 默认把**所有** MCP 工具放进延迟列表（需 `load_resource`/`tool_load` 才可调用）；
   客户端在 `initialize` 的 `clientCapabilities._meta.kiro.settings.toolSearch.neverDefer` 给出 `server::tool` 即常驻工具列表。
   `make_kiro_handler(pin_tools=)`；适配器有 `mcp_servers` 时默认钉 `r_session::run_r`、`ui::AskUserForm`（`.kiro_shell_tool_pins()`）。
   每个 ACP 进程一次；不改用户 `~/.kiro` 设置；用户其他 MCP 仍延迟。未选 agent 文件方案（无需写 `~/.kiro/agents`）。
2. **等 MCP 就绪**：Kiro 常在 stdio 服务连上前就应答 `session/new`；首轮若早于连接，钉住的工具也不在首个工具列表里
   （真实日志：prompt 05:04:03.7，r_session 连上 05:04:05.4 → 模型答"run_r 不可用"）。会话首轮等注入服务的
   `_kiro.dev/mcp/server_initialized`（`mcp_ready_timeout` 默认 20 s，可 Stop，超时照发；之后不再等；new/load 都适用）。
3. **steering 指引**：`session/new`/`session/load` 的 `_meta.kiro.steering`（Kiro 客户端 steering 文档，inclusion always，
   名 `shinyassistantui-tools`），按线程实际挂载的服务列出 run_r / AskUserForm 并要求直接调用——是会话上下文不是用户消息，
   不进 prompt、不出现在 session/load 回放里，重连/续聊不重复。`.kiro_shell_steering()`。
真实验证（`~/pwb_runs/kiro-opt015/`，共 3 次真实 prompt）：`handler_opt015.log`（仅钉住）"Use run_r to compute 1+1" → 直接 `@r_session/run_r`，
无 Tool Load，`[1] 2`；`real_browser_opt015.log`（仅钉住）浏览器无 Tool Load 卡、run_r 直接调用（模型先试了一条 shell）；
`real_browser_opt015_final.log`（钉住+steering，**等待就绪之前**）模型答"run_r 不可用"→ 由 Kiro 日志定位为上面第 2 点的时序竞争并已修。
**待办**：额度允许时跑一次 `AUI_ALLOW_REAL_KIRO=1 Rscript tests/verify/verify_kiro_addin_real.R` 复验最终组合（门禁已改为只认
`@r_session/run_r` 调用卡，并断言无 Tool Load 卡）。单测：handler-kiro 219、backend-adapter-kiro 138；假 peer 浏览器门禁 44/44。

### OPT-016 Kiro 首轮冷启动约 28 秒才出现 Stop　【完成，P1】
真实 kiro-cli（2026-12-01）：新会话第一轮从发送到 Stop 按钮出现约 28 s，期间只显示 "connecting"，用户无法停止。
**根因（实测，`~/pwb_runs/kiro-opt016/`）**：kiro-cli 3.7.1 对 clientInfo `shinyAssistantUI` 改用 **v2 引擎**（会话 id
`sess_<uuid>`，存 `~/.kiro/sessions/<hash>/<id>/{session.json,messages.jsonl}`；clientInfo `probe` 仍是 v1）。v2 不再发
`_kiro.dev/mcp/server_initialized`，而发 `_kiro/mcp/status`（全部服务器的 connecting/connected 列表）→ OPT-015 就绪等待
从不满足、**每个新会话白等满 20 s**。分解（无模型调用的 handler 探针 `probe_turn.R`）：initialize 3.4 s → session/new 1.7 s →
等待 20.3 s（超时）→ prompt → 首 token 1.5 s。另：新线程从不触发 `session/load`；但打开历史走 ACP `session/load` 全量回放，
54 MB 会话 7 s（进程内 handler 12.3 s + 转换 1.3 s）。
**修复**：① handler 识别 `_kiro/mcp/status`（服务器不再 connecting 即视为就绪；failed 也不再等），默认等待 20→10 s；
② 插件挂载/切换项目时 `adapter$warmup(project)` 后台 spawn + `initialize`（**不**预建会话：MCP 环境带线程 id、
预建会在 `~/.kiro` 留空会话）；③ 连接阶段 `on_warming(TRUE)`（"Starting Kiro…"+可用 Cancel，Stop 立即结算本轮、不发 prompt，
会话后台建好供下一条复用），prompt 一发出即 `on_run_phase("streaming")` 显示 Stop；④ 历史**直接读会话文件**显示
（`R/kiro-session-files.R`，v1/v2 两种格式，从文件尾按字节游标分页、每页 ≤2 MB、在用户提问边界切），线程只
`bind_session`，首次发送才 `session/load`；无转录文件时退回 ACP 回放。另：v2 的 `available_commands_update` 也喂 slash 菜单。
**结果**：真实门禁（预热后）`TIMING stop button after 7.0s`（原 28.1 s），run_r 直接调用 `[1] 2`、0 错误；无模型探针
`probe_noprompt.R` 预热后 handler→prompt 3.9 s（session/new 1.6 s + MCP 连接 2.3 s），冷启动再加 initialize 1.5–5 s；
历史首屏 54 MB 会话 0.8 s / 322 MB 会话 0.5 s（原 ACP 回放 13.6 s）；假 peer 门禁 49 项全过（文件历史 0.3 s、Stop 1.0 s）。

### OPT-017 Kiro 侧栏大量会话标题是裸 UUID　【完成】
v1 存储里 29 个顶层会话没有 `title`，**全部是 `.jsonl` 为空的未发言会话**（ACP `session/new` 后未提问即建档，含插件/探针）。
`list_kiro_sessions()` 现在：隐藏转录为空（v1 空 `.jsonl` / v2 无 `messages.jsonl`）的会话；标题回退为首条用户提问
（只读转录前 64 KB，按 UTF-8 边界截断，超长行用正则取前缀；按路径缓存），再回退 "Untitled Kiro session"，绝不显示 id；
`preview` = 标题或首问（≤200 字），供侧栏搜索。同时纳入 v2 存储（同 id 取最新更新的那份）。真实目录：21 个可见会话，0 个裸 id；
全量列举冷 1.15 s / 热 0.29 s。

### OPT-018 深色模式下输入框与工具结果不可读　【部分完成（待提交）：暂时只用浅色；真正的深色主题仍待做，P1；Plan 186】
截图脚本（tools/screenshots，2026-12-01）发现：dark 时 composer 仍是白底、按钮文字几乎不可见；工具结果框文字不可见
（`dark_mode = "auto"` 的 fixture 同样）。addin 外壳也没有深色开关。
- 用户决定（为尽快发布）：深色时保持浅色样式。`dark_mode = TRUE` 与 `"auto"` 都解析为浅色（R 每会话警告一次，
  `@param` 已注明暂停）；前端 `resolveColorScheme()` 恒为 light，widget 元素固定 `data-bs-theme="light"` +
  `color-scheme: light`，`.assistantUI/.aui-root` 在 base 层自带文字色（宿主 bslib 深色时不再继承浅色正文 → 白底浅字）；
  调色板类改为 widget 自有的 `.aui-dark`（宿主 `<html class="dark">` 不再翻转变量；目前无人设置，留作将来深色主题入口）。
- 门禁 `verify_ui_polish.R`（系统深色 + 宿主 bslib 深色：composer 底色亮、文字对比 ≥ 4.5、无 < 3:1 可见文字）；
  `verify_theme.R` / `verify_theming_tabs.R` 改为新契约。
- 仍待：完整深色调色板（composer、工具结果框、代码块），届时只需改 `resolveColorScheme()` 并恢复门禁中的深色断言。

### OPT-019 Kiro 审批按钮仍写 "Deny & tell Claude…"　【完成（待提交），P2；Plan 186】
Kiro 后端下应换成不提 Claude 的文案（如 "Deny & explain…"），按后端能力选择。
- 实现：`ui_capabilities$agent_label`（Claude handler "Claude"，Kiro 外壳 "Kiro"）→ 前端 `resolveAgentLabel()` /
  `useAgentLabel()`；缺省 "Claude"（通用 widget 文案不变）。Kiro 显示 "Deny & tell Kiro…"、占位 "Tell Kiro what to do differently"。
  同时改走标签：IDE 文件眼睛按钮、Starting/Waiting for …、… checklist、run_r 审核面板、Auto-run R (…)、context 提示、
  Show … edits in RStudio、Performance Orb CLI 提示。未改：slash 分类 "Claude Code"（仅 Claude SDK 实时命令）。
  门禁 `verify_ui_polish.R`（审批卡与整页无 "Claude"）。

### OPT-020 窄宽度（≈420 px，未折叠侧栏）Claude 的 Manual/Default 控件重叠　【完成（待提交），P2；Plan 186】
RStudio Viewer 窄窗口常见；需在 composer 工具条做换行或折叠。
- 修复：`ComposerAction` 改为 `flex-wrap`（gap-x-1.5 / gap-y-1），控件组 `display: contents` 让每个控件单独换行，
  发送组 `ml-auto shrink-0` 留在最后一行右侧；宽屏不换行、间距不变，紧凑密度规则不变。Kiro 原先也重叠（权限下拉压住麦克风）。
- 门禁 `verify_ui_polish.R`：420 px 且侧栏展开时 Claude / Kiro 工具条控件矩形两两不重叠、都在 composer 内、无横向滚动。
- 观察（未改）：420 px 时侧栏约占 220 px，composer 仅约 150 px 宽（工具条 3 行）；Kiro 页右下角 Performance Orb 浮在发送按钮上，可另开项。

### OPT-021 打开重内容历史页主线程冻结 2.7–3.4 s　【完成（待提交），P1；Plan 184】
OPT-009 白屏门禁发现：打开 50 条重内容首页（每轮 400 行 Write 卡 + 30 段 Markdown + 42 行 R 代码块 + 20 行表格）
主线程长任务 2.7–3.4 s。
- 测量（Plan 184，CDP CPU profile + timeline/invalidation trace，探针 `tests/verify/probe_heavy_history_trace.R` +
  `analyze_heavy_history_trace.mjs`，未压缩构建经 CDP Fetch 替换）：最长任务 3,217 ms 中**强制样式重算/布局 1,809 ms**
  （47,399 个元素，约 31 µs/元素，在 base-ui Collapsible 的 `getComputedStyle` 处付账）、Markdown 解析 382、React 321、
  Prism 175（助手代码块已用 OPT-004 快速渲染器，无需再改）、GC 128、DOM 创建约 150；表格无法单列（解析在 Markdown、
  DOM 在样式/布局里）。随后又两个约 1.5 s 的任务＝**同样 47k 元素再整树重算两次**：宿主 Bootstrap reboot 的
  `legend + *` 兄弟规则使 Chromium 在父元素下插入/删除任一子元素时重算**整个父子树**（`ShinyCurrentQuestion` 出现时插进 viewport）。
- 修复：① 自下而上渐进挂载：`ids` 变化时“本该新挂载”的一批行，只有最新的（权重 ≤16k 字符、至少 1 行）同一提交挂载，
  其余为**逐行占位**（同一元素、估算高度、不测量），空闲时（requestIdleCallback，超时 120 ms）自下而上每块 ≤16k 释放；
  不含最新行的重批次（Load older）整批延后；逐条追加（流式/提交）从不延后；固定行（编辑/A2UI/焦点/跳转目标）立即挂载；
  ≤60 行全挂载规则与 tail/overscan 不变。占位行就是将来的行元素，释放时内容插进该行，重算只影响这一行
  （先试的 spacer 方案每块随列表变大从 130 涨到 840 ms）。② `ShinyCurrentQuestion` 放进常驻 `display:contents` 槽位。
  ③ `SyntaxHighlighter`/`JsonHighlighter` 按 language+code memo（Load older 翻转 ShinyConfig 时不再对每个代码块重跑 Prism）。
  ④ `reuseUnchangedMessages`：历史替换中 JSON 相同的消息沿用旧对象（重载时 localStorage 恢复后服务器同页替换不再整页重渲染）。
- 结果（已安装压缩包，门禁 `MEASURE`，本机 load 4–9）：冷开最长任务 2,830 → **151–215 ms**，最新消息可见
  3,011 → **224–294 ms**（自历史帧到达），空闲补全 3.9–5.6 s；重载 2,540 → **370–478 ms**；Load older 931–1,129 →
  **440–560 ms**。
- 门禁 `verify_white_screen.R` 改为 FAIL：单个长任务 > 800 ms、最新消息在历史帧**到达浏览器后** > 1 s 才可见（不计网络/服务器时间）、
  补全 > 10 s、空白 > 2 s、错误边界、console/window 错误；新增“全新空线程首条消息可提交并得到回复”。每次打印 `MEASURE`；
  超阈值的阶段重测一次，两次都超才失败，两次都打印。**阈值 500 → 800 ms 的原因**：用户规则（本服务器经常测到 400–500 ms
  则放宽到 800 ms）；Load older 稳定在 440–560、重载 370–478 ms，地板是仍挂载的约 11k 元素（8 条 tail + 阅读位置行）被
  `legend + *` 整树重算两次，每元素约 31 µs（主要是内联样式的 Prism token span，无法共享样式缓存）。
- 已知取舍/后续：补全完成前浏览器 Ctrl+F 搜不到延后行（约 4 s）；窗口化模式（>60 行）下窗口移动仍是列表级插入，
  会整表重算已挂载行（流式追加新行同理，非本次引入）；后续可评估 Prism token 改用 class 样式（降低每元素样式成本）。

### OPT-022 kiro-cli 版本要求与升级提示　【完成，P1；77511ca，Plan 185】
用户决定（2026-12-01）：**必须支持 v3 引擎**（`kiro-cli acp --help` 含 `--agent-engine`，且版本 ≥ 3.0），否则 Kiro Chat
不开始对话，只显示“需要支持 v3 的 kiro-cli，当前 x.y”+“升级 kiro-cli”。支持 v3 时，后台 `kiro-cli update --check`
（≤ 每天一次，结果存 `~/.shinyassistantui/kiro/`）发现新版则提示“kiro-cli b 可用（当前 a），是否升级？”，
“以后再说”按版本记住。升级按钮先确认，再后台跑 `kiro-cli update`，显示进度；成功后重新探测并重启插件内的 Kiro
进程，失败给出终端命令。能力探测按“可执行文件路径 + mtime”缓存。v2 会话存储（`sessions/cli/`）仍可只读打开。
测试：模拟 kiro-cli 覆盖 缺失 / 无 `--agent-engine` / 有更新 / 最新 / 升级成功 / 升级失败；真实只跑 `--check`。

### OPT-023 全量 testthat 单进程连跑时卡在 test-addin-plugin-boundary.R　【完成，P2】
2026-12-01 三次单进程全量运行都在该文件处挂住（单独运行 3/3 通过，HEAD 与改动版相同）。
- 根因：前面的测试文件在全局 `later` 循环里留下**永不结束的定时器**；`shiny::testServer()` 的
  `session$getOutput()` 经 `shiny:::extract()` → `wait_for_it()` 执行 `while (!later::loop_empty()) run_now()`，
  于是永远等下去。二分（每次 前驱文件 + plugin-boundary，单进程）定位到第一个：`test-acp-client.R` 的
  “event loop stays responsive” 用例里自我重排的 `tick` 定时器从不取消。修掉它后，同样的挂起移到
  `test-diagnostics.R` 的 testServer 用例；逐文件扫描（每文件单独进程，跑完后最多排空 10 s 看循环是否清空）
  又找出 12 个文件：建了 `make_claude_handler()` 却从不调用 `attr(handler, "cleanup")`（连接协调器的 idle
  reader 按设计一直轮询，生产中由 `session$onSessionEnded` 清理），以及 `test-files-pane-sync.R` /
  `test-claude-workspace.R` 建了 `.claude_chat_app()` 却不调用 `shinyAssistantUI_cleanup`（还留下 callr 子进程）。
  R/ 产品代码无泄漏。
- 修复（仅 tests/testthat）：tick 用 `later::later()` 返回的取消函数在退出时取消；新增
  `helper-claude-handler.R` 的 `local_claude_handler()`（在调用帧上 defer cleanup，先于 mock 还原），12 个文件改用它；
  两个 app 用例 defer `shinyAssistantUI_cleanup`。回归：`test-acp-client.R` 末尾断言本文件排空后循环为空（去掉取消即失败），
  `test-zzz-later-loop-hygiene.R` 在单进程全量最后断言全局循环可排空，并测 helper 的清理时机。
- 验证（pod，`testthat::test_dir` 单进程）：两次均 121 文件 / 6,035 断言 / 0 失败 / 0 错误 / 7 跳过，约 263 s、266 s；
  逐文件分片扫描 120 文件全绿，改动的 14 个文件复扫全绿且排空后循环为空、无残留子进程。
- 注意：`test-diagnostics-isolated.R` 等会用 callr 子进程 `library(shinyAssistantUI)` 加载**已安装**包；
  若别的进程同时在 `R CMD INSTALL`，这些用例会偶发失败，与本项无关。

### OPT-024 RStudio Viewer 全屏按钮　【完成，P3（锦上添花）；Plan 188】
在插件里加“全屏 / 退出全屏”按钮，R 端调用 `rstudioapi::executeCommand("layoutZoomViewer")` /
`"layoutEndZoom"`（等同快捷键 Ctrl+Shift+9 / Ctrl+Shift+0）。待确认：后台 Job 进程能否调用 executeCommand；
状态与用户手动切换不同步时按“切换”处理；非 RStudio Viewer（浏览器、普通 Shiny）时隐藏。门禁用 rstudio-ide-verify
在真实 rsession 中验证面板放大与恢复。
- 真实 RStudio（2026.10.1，私有配置）确认：两个命令 id 存在；View > Panes 菜单显示 Zoom Viewer = **Ctrl+Shift+9**、
  Show All Panes = **Ctrl+Shift+0**。Viewer iframe 673×523 → 1479×829 → 恢复原尺寸；`layoutZoomViewer` 本身也是切换。
  后台 Job 里调用两者都生效（rstudioapi 经 IPC 交给主会话执行，与 `navigateToFile` 同路）。未知命令也返回 NULL，
  所以只能回报 R 层错误。Viewer 移到 Sidebar（`panes$sidebar`）时 `layoutZoomViewer` 仍把它放大到全宽并可恢复
  （`layoutZoomSidebar` 效果相同），无需判断区域、不读写用户布局偏好。
- 实现：`R/addin-viewer-zoom.R`（`.addin_viewer_zoom()` 动作→命令、错误返回不抛；调用前删除过期的 IPC 应答文件，
  同 `.addin_rstudio_dialog()`）；插件内部 addon `viewerZoom`（输入 `chat_input_viewer_zoom` {action, requestId}，
  回执 `chat_input:viewer-zoom-result`）。只在 Viewer 窗格显示：后台 Job 应用（总由 `rstudioapi::viewer()` 打开）
  在 rstudioapi 可用时；前台 gadget 仅 `viewer = "pane"`；dialog/browser、普通 Shiny、通用 widget 不显示。
  前端 `viewer-zoom-addon.ts` + `ViewerZoomButton`：侧栏标题栏折叠按钮旁（侧栏折叠时在左上角展开按钮旁），远离 composer；
  状态以成功回执为准，8 s 未回执提示但迟到的成功仍生效；确认放大后窗口缩回放大前尺寸（用户按 Ctrl+Shift+0 或点了别的
  窗格）则自动回到“Fullscreen”。已知限制：从 Viewer “在新窗口打开”后按钮仍显示，作用于 RStudio 的 Viewer 窗格。
- 验证：testthat `test-addin-viewer-zoom.R`（mock rstudioapi / 执行器）；vitest `viewer-zoom-addon.test.tsx`（8）；
  真实 IDE 门禁 `tests/verify/verify_viewer_fullscreen.R` 12/12（控制台启动 Claude 插件 Job、点按钮、IDE DOM 断言放大
  与恢复、菜单快捷键一致、0 console 错误）；`verify_orb_clearance.R` 断言非 RStudio 不显示按钮。注意：无头 Chromium
  中 IDE 标签页若在后台会被节流，Job 的 IPC 与布局要几十秒后才生效，门禁每次点击前把 IDE 标签页置前（测试夹具问题）。

### OPT-025 Kiro 页面 Performance Orb 浮在发送按钮上　【完成，P2；Plan 187】
OPT-020 验收时发现：右下角 Orb 与 composer 发送按钮重叠（窄宽度更明显）。Orb 位置应避开 composer。
- 根因：Orb 固定 `absolute bottom-3 end-3`（距底 12 px），composer 在 sticky 页脚里；内容列伸到面板右缘时
  （420 px，以及 Kiro/Claude 1280 px 回合后）Orb 正压在发送按钮那一行。改前门禁 4/8 个场景相交（发送按钮、composer、meta 行）。
- 修复（仅前端 `srcjs/performance-orb.tsx`）：纯函数 `orbBottomOffset()`——默认仍在右下角；若 Orb 与 composer 页脚
  （`[data-slot=aui_thread-viewport-footer]`：状态面板 + composer + 工具条 + meta 行）或可见的回到底部按钮相交，
  就移到其上方 8 px（多障碍逐个清除，夹在面板内）。只在布局变化时测量（ResizeObserver：面板 / 页脚 / 内容列 /
  消息组；回到底部按钮 `disabled` 变化；窗口 resize），不轮询、不随帧测量。Orb 原本不可拖动，仍不可拖动。
- 验证：vitest `performance-orb-clearance.test.tsx`（7）；`tests/verify/verify_orb_clearance.R`（Claude/Kiro 假 peer，
  1280 与 420 px、侧栏展开、空线程与回合后，Orb 与页脚内所有可见控件不相交，0 console 错误）34/34；
  改前（旧安装包）同脚本 4 项 FAIL。

### OPT-026 插件放进 RStudio Sidebar（左侧全高度面板）　【待定，暂不排期】
RStudio 2026.10.1 已有 Sidebar 区域（命令 `layoutZoomSidebar` / `layoutZoomChat`；Posit Assistant 1.7.0 也在此）。
`side::kick()`（simonpcouch/side）的做法与本插件相同：后台 Job + `rstudioapi::viewer()`，由用户把 Viewer 放进 Sidebar。
因此无需迁移：① 使用说明加“把插件放进侧边栏”一节（零代码）；② 可选“在侧边栏打开”（`writeRStudioPreference` 改
面板布局，必须用户主动且可恢复）；③ ~~OPT-024 全屏在 Sidebar 内应调 `layoutZoomSidebar`~~（0.5.8.9037 实测：Sidebar 内 `layoutZoomViewer` 与 `layoutZoomSidebar`、Sidebar 自带 Maximize 结果相同，无需改命令；按钮状态改为从 IDE 布局读取）。另：Posit Assistant 支持

2026-12-02 真实 RStudio 2026.10.1 核实：命令面板与 Sidebar 有关的只有 Show/Hide Sidebar、Move Sidebar Location Left/Right、Zoom Sidebar（Ctrl+Alt+Shift+F10）、Adjust Sidebar Splitter，**没有“把 Viewer 放进 Sidebar”的命令**；做法是空 Sidebar 的 Configure Panes…（= Tools → Global Options → Pane Layout）在 *Sidebar on Left* 列勾选 Viewer。已写入 README 与更新教程（含截图，`~/pwb_runs/sidebar-shot/shots.R` 可重拍）。注意：Sidebar 默认约 400 px，插件历史列表展开时聊天区很窄（约 170 px），建议拖宽或收起历史列表；可考虑 Viewer 宽度 < 480 px 时默认收起插件历史列表。
MCP/自定义 provider，可考虑把 run_r / AskUserForm 注册给它、把 claude-kiro 代理作为其 Anthropic baseURL（均未实测）。

### OPT-027 Kiro 新用户上手：安装 kiro-cli、设置 Kiro API key　【完成，P1；Plan 189；0.5.7.9029】
2026-12-02 实习生反馈：没装 kiro-cli 时打开 Kiro Chat 无提示，发送后才在 Background Job 报 “not found”；
没有 key 时只见 `ACP error -32000: Authentication required`。方案：kiro-cli 提示条新增 missing（确认后后台执行官方
`curl -fsSL https://cli.kiro.dev/install | bash`，`~/.local/bin` 兜底解析）与 auth（打开包内安装器第 2 部分写
`~/.bashrc`，保存后重启 Kiro 进程）两种状态；不自动执行、不显示 key。key 读取兜底已在 9027 完成。

### OPT-028 R↔JS 协议清单与共享样例　【完成，P2】
借鉴 shinyreact 的 surface manifest / shared fixtures，不引入依赖。`inst/protocol/manifest.json`（51 消息、44 输入、9 addon，
附 JS 文件归属与 note）+ `tools/protocol.R`（update / check / fixtures）；`inst/protocol/fixtures/` 15 个由 R 真实代码生成的 addon
状态（kiroCli 11、claudeKiro 3、copilotService 2）。R 与 JS 测试双向核对名字、样例逐字一致、解析不丢字段；反向测试确认能检出单边新增。
顺带发现：`diagnosticsExport` addon 由 R 发送但前端从不读取（导出走 export-support-bundle 动作）；2026-12-03 已删除该配置行（`export_capability` 本身保留，它决定是否提供导出动作）。

### OPT-029 审批框被跟随推出视野（老顽疾）　【完成，P1；Plan 190；0.5.7.9030】
根因：官方“卡片内审批”依赖其 autoScroll，我们为单一滚动所有者关闭了它（cfd1867），自建的揭示是一次性滚动 + 8 px 判断；
审批卡下方继续追加内容（并行子代理、其他工具）时，跟随到底部把审批推到置顶提问栏下。修复：`viewport-bottom.ts` 的
`followTargetScrollTop()` 在有 `.aui-shiny-approval` 时封顶，线程跟随、虚拟列表 correctScroll、工具卡揭示三处共用；揭示改看
线程真实跟随意图（`registerViewportFollowing`），不再用 8 px 判断。备选的“审批条停靠输入框上方”暂不做。
遗留：读者在顶部附近时锚点恢复偶有约 40 px 微移（与本修复无关，9029 同样存在），可另查。

### OPT-030 中途被杀的会话：恢复回合误判 + 用户同意后续接　【完成，P1；Plan 191；0.5.7.9032】
真实会话反馈：主进程跑完一个 Bash 后被杀，打开插件说“继续”先出现空回复保护提示。真实 CLI 2.1.336 探针：中断会话恢复时，
在接收用户消息之前先发 stopped 通知和一条 `Result(num_turns=0, duration_api_ms=0, result="")`（正常会话恢复没有），插件把它当作本轮终态。
修复：`.claude_result_is_prelude()`——本轮还没有任何活动时，这种 Result 不结束本轮。续接：历史转换给末尾停在工具调用的助手消息标
`endedAt`，用户主动停止标 `userStopped`，隐藏 CLI 合成的 “No response requested.”；前端 `detectInterruptedTurn` 显示提示条，按钮或
输入“继续/continue”才经 `markResumeInterrupted` 发出 `resumeInterrupted`，R 端附加 `<resume_context>` 后缀（只发给 Claude，历史剥掉）。
CLI 本体的 `resume_interrupted_turn` 在 SDK 模式不触发；不做自动续接（用户只想看历史时不应开始跑工具）。

### OPT-031 后台活动栏：子代理/子 shell 层级 + CLI 快照　【完成，P1；Plan 191；0.5.7.9032】
原平铺任务卡：看不到 SendMessage 继续的子代理（归并规则“结束即不再复活”，恢复时先收到 stopped），子代理开的 shell 与主进程 shell
平铺无法区分，且多张卡挤占消息区。改为输入框下方一行汇总 + 上方浮层（层级：子代理 → 它的 shell；主 shell；最近完成 ≤5）。
R 端 `.claude_task_event()` 统一前台/空闲两条路由，`TaskStarted` 转发 `parent_task_id/owned_by_subagent/subagent_type/task_type`，
处理 CLI 的 `background_tasks_changed`（当前全部后台任务的权威快照；之前被当作状态行丢弃）。前端：started 可复活已结束任务；
快照新增/刷新任务，之前在快照里、之后消失的标 ended；前台任务不受快照影响；进度描述存为 activity，不覆盖任务名。

### OPT-032 Quit addin：真正结束 Background Job　【完成，P2；Plan 192；0.5.7.9033】
关掉 Viewer 只结束浏览器会话，Job 继续运行是有意的（复用秒开、后台任务跑完），但缺少退出入口；RStudio Jobs 面板停止是直接终止进程。
`R/addin-quit.R` `.bind_addin_quit()`（仅 lifecycle nonce 存在即 Job 模式声明 addon `addinQuit`）：回执后 `later` 延迟 `stopApp()`，
runApp 返回、Job 记 completed。前端 `addin-quit-addon.ts` + `QuitAddinButton`（全屏按钮旁，确认框列出进行中的回复/后台任务数）
+ `AddinStoppedScreen`。Kiro 代理按设计常驻，不随退出停止。可选的“空闲自动退出”未做，需要时再加（默认关闭）。

### OPT-033 输入框下方显示项目绝对路径　【完成，P2；Plan 192；0.5.7.9033】
状态行左侧与 git 分支并列（Claude Code / Codex / Kiro 的习惯位置；输入框上方已有中断提示、checklist、文件引用条）。
文件夹名始终可见、上级路径截断，title 完整路径，点击复制。runtime `currentProject` = 当前会话项目 || workingDir。

### OPT-034 窄窗口下 Kiro 提示条文字被挤成一词一行　【完成，P3；Plan 192；0.5.7.9033】
侧栏展开且主区很窄（≈180 px）时，ShinyServiceStatus / claude-kiro 提示条为单行 flex，按钮占位后正文列极窄。
改为可换行布局（正文占满一行、按钮另起一行右对齐），与 Settings 的统一排版一致。截图：verify_addin_quit 的 39-path-narrow。
修复：`.aui-notice-text`（flex 基准与最小宽度都封顶为“整行减图标”，按钮换到下一行），服务状态 / claude-kiro / kiro-cli / 中断续接四个提示条共用；verify_addin_quit 在 420 px 下检查正文与图标同行且宽度可读。

### OPT-035 历史请求超时后留白、迟到页面被丢弃　【完成，P1；Plan 193；0.5.7.9034】
前端初始历史等待 15 s，超时即作废请求、清掉 Loading，迟到的页面/状态因 requestId 不再 pending 被忽略，页面空白直到用户切走再切回。
大会话（实测 325 MB）冷缓存时 R 端同步阻塞约 11 s 才发 history-indexing，叠加其他回复在跑时会晚于 15 s。修复：超时请求进入
`historyLateRequestsRef`，页面显示 “History is taking longer than expected…” + Retry；同一 requestId 的迟到页面或 history-indexing/
history-reading 状态在无更新请求时被接收；R 端 > 16 MB 的会话在阻塞步骤前先发 history-reading（浏览器延长等待，界面不变）。
待办（可选）：`.claude_history_index_capability()` 每次 `packageVersion()`/`getFromNamespace()`，独立进程冷调用约 1.6 s，可按进程缓存。

### OPT-036 断线自动恢复与断线时长诊断　【完成，P1；Plan 194；0.5.7.9035】
离开电脑很久后连接断开，Job 仍在运行，页面只剩 Shiny 灰色遮罩。`srcjs/connection-recovery.ts`（addon `connectionRecovery`，仅插件）：
断线提示条；页面可见 + 在线时探测（GET 当前页）成功则重载（sessionStorage 记录原因），失败显示 not responding 并每 10 s 重试；
自动重载 5 分钟至多 3 次，超出转 paused（手动 Reconnect）；Quit（pending/stopped）抑制。重载后 runtime 写诊断 `connection_gap`
{durationMs, visibility, recovery}（schema 与生成表同步）。修复 Shiny 事件经 jQuery 派发导致原生监听收不到（`shiny-events.ts`，
诊断与 Quit 同步改用）。未覆盖：IDE 自身重载后 Viewer 内容消失的纯白——页面内无法介入，需从 Addins 菜单重新打开（复用 Job）。

### OPT-037 存储与测试隔离：覆盖根外不碰真实旧目录、全新安装直接新布局　【完成，P1；Plan 195；0.5.7.9035】
9033 门禁只设 `SHINYASSISTANTUI_HOME`（/tmp）而保留真实 HOME，迁移把真实 `~/.claude_addin` 当来源，改写其 MIGRATED.txt 并写入诊断文件。
`.aui_storage_ctx()`：覆盖根不在 HOME 下时旧目录 = `<root>/.legacy-claude_addin`；`.aui_layout_effective()`：无旧目录即视为新布局
（pin 与路径解析用它，迁移仍写 layout.json 防止旧版本日后建目录导致回退）；`setup-isolate-home.R` 全测试临时 HOME（暴露并修复
test-addin-copilot 对真实 copilot-api 脚本的依赖）。用户侧：恢复 MIGRATED.txt，删除迁移前旧诊断（88 MB，迁移设计不搬诊断/日志）。

### OPT-038 UI 重构：状态行入口 + 右侧检查器抽屉 + 分类设置页　【进行中，P1；Plan 196 起】
用户 2026-12-05：功能持续堆进 Settings 不好；设计理念“简约，同时复杂功能容易被发现”。方向（ASCII 示意图已确认）：
状态行小标签 = 入口（摘要，点开快速浮层，浮层“Open in panel”进抽屉）；右侧检查器抽屉（Activity / MCP / Context / Performance / Artifacts 标签）；
Settings 改为左侧分类的设置页且只放偏好；宽屏推开、窄屏覆盖。第一步（9036）：抽屉框架 + Activity + Performance。
第二步（9037）：Settings 改为左侧分类的设置页，内存监视器移到 Performance 标签。
第三至六步（9038，Plans 197–200）：MCP 标签（状态/Reconnect/Enable/Disable）、子代理实时输出（forward_subagent_text）、
Context 标签（结构化 context usage）、Artifacts 并入抽屉 + 状态行入口统一。
9040（Plan 201）：Kiro 后端的 MCP 标签（v3 `_kiro/mcp/status` 状态 + `_kiro/mcp/resetServer` 重连；Kiro 无启停方法，不显示 Enable/Disable）。
9042（Plan 202）：右上角抽屉开关、Quit 移到左上角最左、活动栏按状态上色、浮层头部固定 Open in panel。后台 shell 输出（需结构化路径）待定。
后续：MCP 标签（reconnect/toggle_mcp_server）；子代理实时输出（forward_subagent_text）；Context 标签；Artifacts 并入。

### OPT-040 IDE 重载后 Viewer 白屏，插件自动回到 Viewer　【完成，P1；Plan 201；0.5.7.9041】
现象：Workbench 页面刷新/重新登录后 Viewer 停在空白，后台 Job 仍健康（Addins 菜单再开可恢复）。页面内恢复（Plan 194）此时已不存在，无从介入。
做法：页面监听同源 IDE 父窗口卸载并上报；最后一个页面因此离开且 20 s（0.5.7.9053 起 10 s，见 OPT-048）内无重连时，Job 写请求文件，主会话（打开插件的会话）显示插件。
实测：Background Job 内 rstudioapi 不可用、viewer() 不影响 IDE Viewer，所以必须由主会话执行。
9043 修正：9042 现场又出现白屏，诊断显示页面离开原因为 none（Workbench 未重载 IDE，只清空 Viewer），旧规则只认 IDE 重载而未恢复。
改为任何离开（Quit 除外）都请求恢复；主会话包装 `options(viewer=)` 记录别的内容是否占了 Viewer，占了就不抢回。后续可选：诊断写入器异步启动（当前高负载下约 8 s 才就绪）。

### OPT-041 页面断开后台回复不停　【完成，P1；Plan 203；0.5.7.9044】
现象：白屏/刷新后后台 Job 与 CLI 都还在，但正在进行的回复被取消，需重开插件说“继续”。根因：页面会话结束时主动取消回复并拒绝待审批。
做法：Job 方式下保持回复与待审批，新页接管审批、回合结束把完整历史推给当前页。
9048（Plan 207）已做后续：重开后显示进行中状态与 Stop（中断 CLI），之后的流式内容实时转发到新页面；遗留：重开时正在生成的那一条消息要等结束后的历史校正才出现。

### OPT-042 插件状态诊断、启停与 Viewer 调用记录、空闲 CLI 回收　【完成，P1；Plan 204；0.5.7.9045】
白屏排查需要服务器端证据而不是依赖 Viewer：`addin_status()`、Job 实例文件与退出原因、端口分配记录、Viewer 调用日志；
每个对话常驻的 CLI 在空闲 30 分钟后关闭（会话可恢复），断开时一并结束其子进程。重启 R 后可接上仍在运行的 Job。

### OPT-043 工具卡标题：CLI 写法、图标、摘要与合并同类项　【完成，P2；Plan 205；0.5.7.9046】
用户 2026-12-06：一串 “Used tool: X(...)” 难以分辨。保留 Claude Code CLI 的 `工具(参数)` 写法，加线条图标、结果摘要，
连续同一工具合并为 “工具 ×N” 可展开。9048（Plan 207）：WebSearch 结果条数 + 最多 3 个域名（解析 `Links:` JSON，认不出不显示），合并行显示总条数；WebFetch 显示域名（失败附状态码）。

### OPT-044 新对话与目录条目重复显示　【完成，P1；Plan 208；0.5.7.9049】
用户 2026-12-06：侧栏出现两条相同对话（第一条消息开头 / AI 标题）。目录推送附 `aliases`（session_map 中指向该 uuid 的本地 id），
前端 `adoptLocalAliases` 让本页本地线程采用服务端元数据、去掉 uuid 条目；归档按 uuid 存、删除先解析本地 id。门禁 verify_no_duplicate_threads。

### OPT-045 工具卡图标底块与折叠闪烁　【完成，P2；LOCAL-004；0.5.7.9050】
用户 2026-12-06：9046 的灰色线条图标太朴素；展开/收起工具卡有闪烁。方案 B：图标放进按类别着色的 24px 浅色底块（`ToolKindTile`，
颜色变量 `--aui-tile-*`，与活动栏 chip 同色系），工具名加粗、参数浅灰等宽；运行中转圈、失败右上角红点（不做文件类型标记与来源圆点）。
闪烁根因：tw-animate-css 的 `collapsible-up/down` 只读 Radix 系变量，base-ui 面板实际从 `auto` 动画、中途跳变；工具卡、工具组、思考过程
三处改用 `h-(--collapsible-panel-height)` + `transition-[height]` + `data-[starting-style]/[ending-style]:h-0`，去掉内容 blur。
门禁 verify_tool_tile_collapse（9049 上复现：打开直接满高、收起保持满高后跳到 0）。

### OPT-046 空的 “New chat” 行越积越多　【完成，P2；LOCAL-006 / Plan 209；0.5.7.9051】
用户 2026-12-06：Workspace 切换项目再切回后侧栏多一个空 “New chat”。复现后确认切换项目与目录推送本身不新增行：多出的是页面打开时自带的
空对话——在它还空着时点项目的 “New chat” 会再建一个，离开空对话也从不清理。`createNewThread` 现在沿用目标项目里的空白本地线程（优先当前），
否则新建并去掉其余空白线程；侧栏切换线程前去掉其余空白线程（`isBlankLocalThread`：本页新建、未进目录、无消息/排队/待发送/运行/线程动作
（权限、模型等）/草稿/附件/手动标题）。门禁 verify_no_duplicate_threads 第 0 段（9050 上复现：同项目再点 New chat 变 2 行，离开后仍 3 行）。

### OPT-047 插件运行中重装包导致白屏　【完成，P1；LOCAL-005 / Plan 210；0.5.7.9052】
2026-12-06 实测两次：Job 运行中 Home 库被 `R CMD INSTALL .` 重装（R 先把旧包目录移进 `00LOCK-<pkg>` 再新建），旧 Job 渲染页面时
`addResourcePath` 找不到 `<lib>/shinyAssistantUI/www` → Viewer 白屏、Quit 也点不到；Viewer 恢复还反复重开这个页面。现在 Job 启动时把
`www`（脚本、样式、KaTeX）复制到 Job 私有临时目录，`.assistantui_dependency()`/`.katex_dependency()` 读 option `shinyAssistantUI.job_assets`
从副本提供，退出时删除。安装指纹（DESCRIPTION Version/Built + `R/<pkg>.rdb` 大小与 mtime）在实例文件定时器（默认 60 s，option
`shinyAssistantUI.instance_refresh_secs`）和每个新页面连上时比对：unchanged / reinstalling（目录缺失，或有锁且指纹已变）/ updated；变化时发
`<id>:package-changed`，addon `packageWatch` 带当前状态给新页面，前端顶部提示条 + Quit；写生命周期日志与诊断事件 `package_changed`。检查用到的
函数在 Job 启动时强制加载。副本不可用时 Viewer 恢复不再重开。未覆盖：未用过的 R 函数在包被替换后首次调用仍可能 lazy-load 失败。
门禁 verify_package_reinstall（9051 上复现：重装期间页面 HTML 为 “An error has occurred!”、Job 输出 addResourcePath 报错）。


### OPT-048 Viewer 恢复更快、回到原对话；跨主机不误判 Job 已退出　【完成，P1；Plan 211；0.5.7.9053】
用户反馈（2026-12-07）：白屏能自动恢复，但要等约 25 s，且恢复后停在默认位置，不在原来的对话。现在页面离开后等 10 s（原 20 s），主会话每 1 s
（原 2 s）查请求文件；页面切换对话或输入草稿时经 `<id>_page_view` 报给 Job（草稿 800 ms 防抖，≤ 50,000 字），Job 记住最近一次；Viewer
恢复写请求后连上的第一个页面（30 分钟内）在 addon `viewerRestore.restore` 里拿到 threadId/project/draft，前端在首个会话目录到达时打开该对话
（按 id 或 aliases 匹配，未归档），Workspace 切到其项目，加载历史（仍在后台跑的回复按 9048 的 background-run 接回），草稿放回输入框；对话已删/归档
时照旧（草稿放进新对话）。IDE 自己恢复、从 Addins 菜单打开的页面照旧。
发布检查（2026-12-07）发现：别的主机（另一个 Workbench 会话或 Pod）调用 `addin_status()` / 打开插件时，按 pid 看不到正在运行的 Job，
写了 `vanished` 并删掉其实例文件。现在实例文件记 `host_id`（主机名 + pid 命名空间）；别的主机不判死、不写、不删，`addin_status()` 标
“on another host”（超过 max(5 分钟, 5 个刷新周期) 未刷新再注明 may have ended）；复用时跳过别的主机的 Job；旧格式文件只在停止刷新且 pid 不在时清理。
门禁 verify_viewer_restore（扩展：默认时长、回到原对话与草稿、IDE 自己恢复照旧）、verify_instance_remote_host（9052 上复现误判）。


### OPT-049 白屏前后的网络诊断；恢复等待 6 s　【完成，P2；Plan 212；0.5.7.9054】
用户问（2026-12-07）：白屏是不是本地电脑与服务器之间网络波动、IDE 重连时清空 Viewer 造成的？现有诊断只有页面离开时的可见性和空闲时长，
看不到网络。现在（仅 Job）页面每 15 s 心跳（`<id>_page_ping`，Job 回 `<id>:page-pong`，页面算往返），断网/联网、WebSocket 关闭（关闭代码）/重连、
pagehide 同步写进 localStorage（键带 Job 每进程随机 key，不用 nonce）；能发时报 `network_event`（live），Viewer 清空毁掉的旧页面由同一 Job
的下一个页面补报（previous_page + `heartbeat_summary`，`delayMs` 还原真实时刻）；`page_session` 行加最后一次心跳的摘要；
`.addin_network_report()` 读诊断文件列出最近一次离开前后 60 s 的记录。顺带把 Viewer 恢复等待从 10 s 再缩到 6 s。
未覆盖：页面所在的浏览器与 Workbench 之间的代理层、IDE 自身的重连看不到；隐藏标签页的定时器会被浏览器节流（心跳间隔可能被拉长到 1 分钟）。
门禁 verify_network_watch。

### OPT-050 加载画面、版本号、靛蓝 Edit/Write、弹出框标题栏　【完成，P2；0.5.7.9055】
用户提出（2026-12-07）：白屏恢复时页面加载那几秒仍是白的；想知道插件跑的是哪个版本；Edit/Write 的琥珀色不协调；“Open in panel →” 位置不统一。
- 加载画面：测量（9053，热缓存）发现首次可见 = React 挂载（约 1.0 s，降速 CPU 约 2.1 s，冷缓存慢网 5–8 s），因为 head 里同步加载的 bundle 挡住 body 解析。
  插件页面（只这一处）改为 bundle `defer` + body 第一个元素放纯 HTML/CSS 加载画面（`.addin_boot_screen()`、`.addin_page_ui()` 按请求生成，
  Viewer 恢复的页面从第一字节就是 restoring）；前端 `srcjs/boot-screen.ts` 跟随 shiny:connected / disconnected，挂载后移除，恢复时显示历史骨架
  直到原对话加载（≤ 8 s）；内联定时器 30 s 后换成提示。公开 `assistantUIOutput()` 依赖不变（renderUI 场景已验证）。
- 版本号：`R/addin-version.R`，Job 在 runApp 前用 `later` 排一行（在 “Listening on” 之后打印）；addon `addinVersion` → Settings 底部与 Quit 确认框。
  只显示库标签（Home library / 配置的标签 / other library），共享库标签由 option `shinyAssistantUI.library_labels` 或环境变量提供，仓库里不写路径。
- 配色：Edit/Write 靛蓝 `#ECEEFE`/`#4338CA`；Agent 墨色挪到 `#8E35C9`（与靛蓝色相差 ≥ 25°，单元测试守住）。
- 弹出框：共享 `PopoverHeader`（`data-slot=aui_popover_header`，内容 `aui_popover_body`），胶囊 `.aui-open-panel-chip` 用 Read 方块的蓝色。


### OPT-051 空闲 Job CPU 与后台审批结算　【完成，P1；0.5.7.9056】
- 空闲 CPU（LOCAL-014）：一个开着页面的空闲插件 Job 每分钟约 12 s CPU。Rprof 与 later/httpuv 计数显示：run_r 审查服务每 100 ms 轮询（约 600 次/分钟），且 shiny `serviceApp()` 把 `later::next_op_secs()`（秒）当毫秒传给 `httpuv::service()`，只要有 later 定时器排队就每轮只等 1–5 ms（约 25,000 轮/分钟）。shiny 1.8.1 / 1.14.0 / 1.15.0.9000 都是这样，应向上游报告。
  处理：Job 进程里 `.aui_apply_shiny_service_fix()` 只对已知写法把该项乘 1000（`R/addin-shiny-loop.R`，option 可关）；审查服务改为 nanonext 的 promise 回调（旧 nanonext 退回轮询）。同机同分钟：关 7.0 s/分钟、开 0.13 s/分钟。
  未改：主会话的 R 控制台服务（`.addin_start_r_console_server`）仍每 100 ms 轮询并每次最多阻塞 150 ms 等待，在用户的 R 会话里，留作后续。
- 审批：`release_run_ownership()` 删掉仍在等的审批 resolver 而不结算 → 后台任务的审批卡片点了无效、任务永远等待。改为解除与回复的绑定（run = NULL），cancel 句柄按 resolver 比较；归档/删除/关页之后才注册的审批立即拒绝（保持运行时交给下一页）。
- `Tool ×N` 合并跳过 `defaultOpen = TRUE` 的结果（HTML 报告等），`verify_html_lazy_mount.R` 由此恢复通过。
- 库标签：已安装包目录下 `LIBRARY_LABEL` 文件（发布脚本写入）。

### OPT-052 Viewer 恢复重试与日志　【完成，P1；LOCAL-017；0.5.8.9002】
现场（2026-12-09/10）：重新登录时 Job 6 s 后请求一次，主会话约 1 s 内显示；IDE 若晚于请求十几秒以上才重连（还在登录页），这次显示丢失，
RStudio 还原旧 Viewer 地址（`system error 111 (Connection refused)`），之后再无请求。改为首次 4 s，未回来按 15/30/60 s、之后每 60 s 重试，
最多 2 h；页面回来/Quit/Viewer 被占用（主会话 `.skipped` 回执）/到上限即停。Job 面板每步带 UTC 时间，生命周期事件
`viewer_restore_request/back/stop`；插件自己的显示写进 `logs/viewer.log`。门禁 `verify_viewer_restore.R`（Pod）。

### OPT-053 右侧抽屉文件预览　【完成，P2；LOCAL-016；0.5.8.9003】
用户确认原型（2026-12-10）。点文件名照旧在 RStudio 打开；工具卡眼睛按钮与回复末尾“本轮改动的文件”卡片打开抽屉 Files 标签。
协议：输入 `<id>_file_preview`、消息 `<id>:file-preview`（按 requestId 对应，带 threadId/project），`assistantUIServer(file_preview_reader=)` 默认关闭、插件启用；
R 端 `.file_preview_read()` 复用 `.addin_resolve_file_path`，限项目内、512 KB / 5000 行、NUL 判二进制、图片 ≤ 2 MB 转 data URI。
改动对比由工具参数计算（`srcjs/file-preview.ts` 的 LCS 行对比），不读磁盘历史。文件引用确认对项目外绝对路径也返回已确认，眼睛按钮因此另判项目内。
未做：只认 Read/Edit/Write/MultiEdit/NotebookEdit/NotebookRead 这些工具名，其他后端工具名不同时不显示眼睛、不进卡片；大文件只截断，不分页。

### OPT-054 完整发布检查里的时好时坏门禁　【进行中，P1；0.5.8.9059 已修 11 个门禁的已知原因，待连续 3 次完整检查确认】
完整检查（`tools/release-check/release-check.sh`）里反复出现、重跑一波后通过的门禁：
`verify_settings_ux`、`verify_long_task_lifecycle`、`verify_history_search`、`verify_foreground_pump`、
`verify_connection_recovery`、`verify_p1_correctness`；偶发：`verify_storage_migration`、`verify_timestamps`、
`verify_desktop_notify`、`verify_inspector_mcp_kiro`、`verify_cpu_pressure`。
做法：逐个看失败那一项的断言与当时负载（区分门禁时序问题与产品问题；0.5.8.9057 的 `verify_tool_approval` 偶发查明是产品问题，
见回归清单 #64）。按回归清单规则不删门禁：门禁时序问题改为等状态稳定再断言、加重试与负载记录；产品问题修复并登记回归。
完成标准：连续 3 次完整检查首轮都不出现这些门禁。
0.5.8.9059（分支 prerelease/0.5.9-checks）逐个看首轮失败日志：
- 产品问题 2 个：空的第一份会话目录快照清掉刚发出的消息（`verify_inspector_mcp_kiro`，回归清单 #66）；发送打断进行中的历史刷新后 hasMore 不恢复（`verify_long_task_lifecycle`，#5）。
- 门禁时序：`navigate(); loadEventFired()` 错过 load（settings_ux、timestamps、connection_recovery、desktop_notify）→ `tests/verify/browser_nav.R`；
  点到移动中的目标（p1_correctness 的 Refresh、history_search 的 Show more）→ 稳定 + 命中 + 悬停后复核；回复在页面隐藏前就结束（desktop_notify）→ 假 CLI `hold_stream`；
  迁移在页面挂载前就完成（storage_migration）→ 延迟 30 s；单次时延阈值（history_search）→ 3 次取最小；真实事件循环滞后超过 1 s（cpu_pressure）→ 阈值 1.5 s、阻塞 3 s；
  启动耗时算进被测一轮的超时（foreground_pump）→ 分开计时。
- 验证：Pod（单个，2 lane）第一版 5 轮中 8 个门禁 5/5；其余在本机复现并修好后各连续 ≥ 3 次通过（见 NEWS 0.5.8.9059）。

### OPT-055 CLI 自己开始的回合没有流式与 Stop　【待定，P2；0.5.8.9056 后】
`<task-notification>` 等唤醒的一轮由空闲消费者处理（`on_idle_event`），0.5.8.9056 起不再误显示中断提示（回归清单 #62），
但仍只按完整的助手消息逐条预览：没有逐字流式，也没有 Stop 按钮，用户无法打断这一轮。
可能做法：`record$idle_turn_open` 期间把这一轮接到页面的运行态（类似 Plan 207 的 `background-run`），转发流式事件，Stop 走同一个 interrupt。
注意 OPT-056：interrupt 会结束全部后台子代理，Stop 需同样走确认。

### OPT-056 SDK interrupt 结束全部后台子代理　【待定，P3；上游 Claude Code】
Stop 经 SDK `interrupt` 打断回复后，Claude Code 结束这个对话的全部后台子代理（CLI 2.1.351：“the sweep of background subagents when an SDK or IDE client interrupts”，
系统消息 `agents_killed`），子代理开的 shell 随之结束；没有保留它们的选项。0.5.8.9057 只能在 Stop 前确认（回归清单 #65）。
后续：向上游提功能请求，要一种只打断前台回复、保留后台任务的 interrupt；上游支持后插件改用它并去掉或改写确认框。对外内容按用户规则先给用户审阅草稿。

### OPT-057 审批等待时隐藏 “Generating…” 卡片　【待定，P3；UX 选择，非 bug】
有审批卡等待回答时，下方仍显示 “Generating…”，而回复实际在等用户。可选：审批待答期间隐藏或改写这张卡片。先由用户决定要不要改。

### OPT-058 bslib 页面里其他 `grid gap-*` 容器的间距　【待定，P2；0.5.8.9055/9056 后】
Bootstrap 未分层的 `.grid { gap: var(--bs-gap, 1.5rem) }` 盖过 Tailwind `gap-*`（`globals.css` 的 `.aui-root .grid` 只回退了列模板与 `--bs-gap` 变量）。
9055 修了 Files 列表、9056 修了 Files/Project 标签标题区（改为 `flex flex-col` 或行内 gap）。仍用 `grid` + `gap-*` 的地方（dev @987097c6 行号）：
`srcjs/components/assistant-ui/file-preview-ui.tsx` 416（本轮改动卡片行）、516、570（`aui_turn_files` 卡片）、662、770（Changed 悬停卡）；
`context-display.tsx:214`；`context-view.tsx:109`；`thread.tsx:1744`（9056 记录时为 1727）；`srcjs/components/ui/` 的 dialog、card、alert、chart。
做法：逐个在 bslib 页面量实际间距，确有多出的改为 flex 或行内 gap；或在 `globals.css` 里 `.aui-root .grid` 回退 `gap`（需确认不影响有意依赖 1.5rem 的地方）。门禁：间距断言加进 `verify_ui_polish.R` 或对应组件门禁。
