# shinyAssistantUI — Developer Notes

## CRITICAL: 必须使用中文回复
所有回复必须使用中文，包括解释、分析、建议等。代码、命令、文件路径等技术内容保持原样。

Shiny htmlwidget wrapping `@assistant-ui/react`. R package + React/TypeScript frontend.

## ⚡ 2026-12-01 增补（截至 0.5.7.9029）—— 先读这节

- **后端解耦**（spec `.claude/specs/addin-backend-decoupling/`，全部完成）：插件外壳经 S3 适配器
  （`R/backend-adapter*.R`，`new_backend_adapter()`/`claude_adapter()`/`kiro_adapter()`）访问后端；
  `assistantUIServer()` 的 handler 属性契约不变。新增 **Kiro Chat / Kiro Workspace**
  （`kiro_addin()`，`kiro-cli acp`，会话与终端 kiro-cli 共享 `~/.kiro/sessions/cli`）。
- **存储**：所有持久化经 `.aui_storage_path()`，新目录 `~/.shinyassistantui/{shared,claude,kiro,logs,diagnostics,cache}`
  （`SHINYASSISTANTUI_HOME` 覆盖；测试必须指向临时目录），旧 `~/.claude_addin` 后台自动迁移、保留不删。
- **持久清单**：`documents/REGRESSION-CHECKLIST.md`（反复回归的功能 + 门禁，改动前后按 Tier 复测）、
  `documents/OPTIMIZATION-BACKLOG.md`（OPT-NNN 增量维护）、`documents/UI-BEHAVIOR-CONTRACT.md`。
- **验证 skill**：`.claude/skills/shinyassistantui-verify/`（有界 runner）、
  `.claude/skills/shinyassistantui-ide-cases/`（真 RStudio 用例，基于用户级 `~/.claude/skills/rstudio-ide-verify/`）；
  `.kiro/skills/` 是指向它们的符号链接。重的全量测试用 Workbench jobs（`~/.claude/skills/workbench-jobs`）。
- 契约测试 `tests/testthat/test-contract-*.R` 对 Claude 与 Kiro 双后端各跑一遍；新后端必须过。
- **Kiro 双引擎（OPT-016，官方名称）**：kiro-cli 3.x 有 **v3**（最新 KAS 引擎，默认）与 **v2**（旧引擎）。v3：会话 `sess_<uuid>`
  存 `~/.kiro/sessions/<hash>/<id>/`，通知 `_kiro/*`（MCP 就绪 `_kiro/mcp/status`）；v2：`~/.kiro/sessions/cli/<id>.json(l)`、
  `_kiro.dev/*`。kiro-cli 会对部分 clientInfo 名或 v2-only 参数（如 `--trust-all-tools`）悄悄退回 v2，所以适配器用
  `.kiro_default_acp_args()` 显式传 `--agent-engine v3`（旧 CLI 无此参数时不传）。两种存储都要读；探针用 `shinyAssistantUI` 作 clientInfo 并显式 `--agent-engine v3`。
  历史从转录文件显示（`R/kiro-session-files.R`），`session/load` 只在首次发送时懒执行。
- **kiro-cli 版本门禁（OPT-022，Plan 185，`R/kiro-cli-version.R`）**：默认启动（`options$args` 为 NULL）要求
  `acp --help` 含 `--agent-engine` 且 `--version` ≥ 3.0，否则不开始对话（`.kiro_shell_handler(cli_gate=)`），
  文件历史仍可打开；探针按可执行文件路径 + mtime 缓存并顺带写 `.kiro_acp_args_cache`；终端里升级后首次探测
  到“不支持→支持”会 teardown 适配器并 prewarm（旧 handler 带着旧 ACP 参数）。`update --check` 每天至多一次，
  结果与“以后再说”版本存 `kiro/cli-update.json`（storage key `kiro_cli_update`）。升级跑
  `kiro-cli update --non-interactive`（CLI 自述 update 从不提示；该 flag 为兼容旧版保留）。前端 addon
  `config$addons$kiroCli`、消息 `<id>:kiro-cli-status`、输入 `<id>_kiro_cli_action`。测试/门禁只用假 kiro-cli，
  **绝不跑真实 `kiro-cli update`**；带假 kiro-cli 的门禁脚本须应答 `--version` / `acp --help` / `update --check`。
- **claude-kiro 安装器（9026–9028）**：安装器句柄存进进程级 `.claude_kiro_installer_store`（callr 句柄被 GC 回收会杀子进程，
  曾在用户粘贴 key 时关掉安装器）；安装器打开期间 launcher 变 current 或 `~/.bashrc`/`~/.Renviron` 变化时重试 Kiro 代理。
  入口：Settings “claude-kiro setup”（Kiro 后端常驻）、代理失败时 “Open setup”，共用 `openClaudeKiroInstaller()`。
  `inst/claude-kiro/` 必须与 团队仓库 `$CLAUDE_KIRO_SOURCE`（真实路径见本地 `.claude/local-paths.md`） 逐字节一致（`test-claude-kiro-copy.R`）：
  `SOURCE.json` 只记仓库内相对路径（`Rspace/setup-claude-kiro`），副本里不得出现绝对路径（9057 前删掉了原版末尾写死的团队目录兜底）；
  **先改团队原版并提交，再 `bash tools/sync-claude-kiro.sh sync`**，不要只改包内副本。真实门禁 `verify_claude_kiro_new_user.R`
  （临时 HOME，key 只在进程内读取、从不打印）。
- **Kiro key 兜底（9027，`R/kiro-api-key.R`）**：Workbench 会话只在启动时继承 `~/.bashrc` 环境；R 环境没有 `KIRO_API_KEY` 时，
  适配器按 claude-kiro 规则（最后一行、只认字面值）从 `~/.bashrc` 读 key，仅传给 `kiro-cli acp`；`make_kiro_handler(env=)` 可为函数。
- **Kiro 上手（9029，Plan 189 / OPT-027）**：kiro-cli 服务新增 `missing`（Install kiro-cli，确认后后台跑
  `.kiro_cli_install_command()`，option 置空则只给说明）、`installing/installed`、`auth`（`.kiro_is_auth_error` 识别
  ACP -32000，`.kiro_shell_handler(on_auth_error=)` 上报；Set Kiro API key 复用 claude-kiro 安装器与进程级 store，
  key 文件变化后 restart）、`key_saved`；failed 带 `kind`（upgrade/install/key）。`.kiro_cli_available()` 找不到时用
  `.kiro_cli_use_local_bin()` 把 `~/.local/bin` 加进本进程 PATH。门禁 `verify_kiro_onboarding.R`（假 CLI、假安装脚本、假 key）。
- **协议清单与共享样例（OPT-028）**：`inst/protocol/manifest.json` 列出全部 R→JS 消息（`<id>:name`）、JS→R 输入
  （`<id>_name`）和 addon（`config$addons$key`）。**新增/改名/删除任何消息、输入或 addon 后**：`Rscript tools/protocol.R update`
  （保留已写的 note），给新条目写 note；`check` 核对。`inst/protocol/fixtures/<addon>/*.json` 是 R 真实代码生成的 addon 状态
  （`tests/testthat/helper-protocol-fixtures.R`），改了状态结构后 `Rscript tools/protocol.R fixtures` 重新生成。
  `test-protocol-manifest.R` 与 `srcjs/protocol-manifest.test.ts` 两边各自核对；新 addon 样例目录要在 JS 测试里登记解析函数。
- **中断续接与后台活动栏（Plan 191，9032）**：恢复中途被杀的会话时 CLI 先发自己的 `Result(num_turns=0, duration_api_ms=0, result="")`，
  `.claude_result_is_prelude()` 让它不结束本轮（本轮已有活动后不再适用）。历史转换给停在工具调用的末条助手消息标 `metadata.custom.endedAt`、
  用户主动停止标 `userStopped`，并隐藏 `<synthetic>` 的 “No response requested.”；前端提示条只在用户点按钮或输入“继续/continue”时经
  `bridge.markResumeInterrupted()` 发 `resumeInterrupted`，R 端 `.append_resume_context()` 加 `<resume_context>` 后缀（`.strip_ide_context_suffix`
  一并剥掉）。任务事件统一走 `.claude_task_event()`（含 CLI `background_tasks_changed` 快照，kind `snapshot`）；前端 `selectBackgroundActivity`
  产出层级，`started` 可复活已结束任务。任务行只在输入框下方活动栏的浮层里（`aui_background_activity` → `aui_background_panel`），
  门禁要先点开活动栏再找 `aui_task_card`。
- **Quit addin 与项目路径（Plan 192，9033）**：仅 Background Job（lifecycle nonce 存在）声明 addon `addinQuit`，`.bind_addin_quit()`
  先回执 `<id>:addin-quit-result` 再 `later` 延迟 `stopApp()`；Kiro 代理（kiro-rs）按设计常驻，不随退出停止。会启动插件的门禁
  要用临时 HOME（避免拉起真实 claude-kiro 代理）。输入框下方状态行的路径来自 runtime `currentProject`（当前会话项目 || workingDir）。
- **历史迟到（Plan 193，9034）**：初始历史请求 15 s 超时后进入 `historyLateRequestsRef`（显示 stalled + Retry），同一 requestId 的迟到页面或
  history-indexing / history-reading 状态仍被接收；R 端 > 16 MB 会话在阻塞的索引请求前先发 `history-reading`。
- **稳定库发布**：单独一步执行，先装临时库验证再整体换入；不要和 commit/push 串联（9033 发布被中断曾清空稳定库）。
- **重开接回后台回复（Plan 207，9048）**：kept turn 的路由有新 `ui_owner`（历史重开时 attach）时，`kept_dispatch` 把流式/工具/结束事件
  转发给该页 `ui_callbacks`（`kept_forward_names`），无页面时丢弃；server 历史分支自带按 thread 的 on_done/on_error（默认实现对 NULL run_id 直接返回），
  load-thread 后若 `handler_thread_running()` 发 `<id>:background-run`，前端 `onBackgroundRun` 用空 send 的 `startRun` 显示运行中 + Stop。
  WebSearch 摘要只解析 `Links:` JSON（`webSearchLinks`），认不出就不显示。
- **断线恢复（Plan 194，9035）**：addon `connectionRecovery`（仅插件）。Shiny 的 `shiny:connected/disconnected` 由 **jQuery trigger** 派发，
  原生 `addEventListener` 收不到——监听一律用 `srcjs/shiny-events.ts` 的 `onShinyEvent()`。诊断事件 `connection_gap` 已加入 schema 与生成表。
- **测试与存储隔离（Plan 195，9035）**：`tests/testthat/setup-isolate-home.R` 让所有单元测试用临时 HOME；`SHINYASSISTANTUI_HOME` 不在 HOME 下时
  不再使用该 HOME 的 `~/.claude_addin`（`.aui_storage_ctx`），无旧目录的全新安装直接用新布局（`.aui_layout_effective`）。门禁仍须同时设临时 HOME。
  浮在侧栏里的弹层要 portal 到 `.aui-root` + fixed 定位（侧栏 overflow 会裁剪）。
- **检查器抽屉（Plan 196，9036）**：`srcjs/inspector.tsx`。UI 方向：状态行/小图标是入口（摘要 + 快速浮层），实时内容放右侧抽屉的标签页，
  Settings 只放偏好。新的监控类功能（MCP、Context、子代理实时输出）做成抽屉标签页，不要再塞进 Settings。根宽 ≥ 840 并排、520–840 覆盖、< 520 铺满。
- **Viewer 白屏自动恢复（Plan 201，OPT-040）**：Workbench 刷新/重新登录后 Viewer 框架可能停在 `about:blank`（Job 仍健康，Addins 菜单再开可恢复）。
  页面（addon `viewerRestore`，仅 Job）监听同源 IDE 父窗口的 `pagehide`，以 `priority: "event"` 同步上报 `<id>_page_unload = list(reason="ide_unload")`；
  `R/addin-viewer-restore.R` 在最后一个页面**因任何原因**离开（Quit/disable 除外；9043 起，现场见过 Workbench 不重载 IDE、只清空 Viewer，
  页面离开时 unload=none）且 4 s（0.5.8.9002 起；9054 为 6 s，9053 为 10 s，原 20 s）内无新会话时，Job 原子写 `<lifecycle log>.viewer-request`（内容 `left_at=<epoch>`）；
  **Background Job 里无参数的 `rstudioapi::isAvailable()` 为 FALSE、`viewer()` 只退回系统浏览器**（真实 RStudio 实测；`isAvailable(child_ok = TRUE)` 在 Job 里本身就是一次到主会话的 IPC 往返，最长 10 s，见下方 9056 “IDE IPC 限时”），所以由主会话显示：
  `.run_claude_bg_job()` 的 `open_viewer()`（新建/复用统一出口）挂 `.watch_viewer_restore()`（later 每 1 s（9053 起；原 2 s）查文件，连续两次探测不到 Job 即停止）。
  `watch_viewer_restore` 默认参数须在 `show_viewer` 取默认值之前求值（惰性求值曾让检查永不启动）；
  主会话不抢别人的 Viewer：`.install_viewer_tracker()` 幂等包装 `options(viewer=)`（保留原函数，记录出错不影响调用），插件自己的显示在
  `.viewer_restore_own()` 内；`left_at` 之后、或插件上次显示（`own_at`，由 `.viewer_restore_own()` 记录）之后 Viewer 交给过非插件内容，则只消费请求不显示（0.5.8：widget 或应用把插件挤出 Viewer 时，页面离开晚于那次调用）。多个插件 Job 共用主会话：`.viewer_restore_own(owner = <请求文件路径>)` 按插件记 `.viewer_restore_seen$shown`，`.viewer_restore_taken()` 把**仍在被看门的其他插件**后来的显示也当作外来内容（0.5.8.9001：Claude Chat 与 Kiro Chat 曾互相恢复、不停刷新）；看门结束时删掉自己的记录。注意：RStudio 里 `rstudioapi::viewer()` 直接走 IDE 接口、不经 `getOption("viewer")`，这样打开的内容察觉不到（htmlwidgets、Shiny 应用、R Markdown 预览都经该选项，可察觉；真实 RStudio 实测）。手动清掉插件页也会回来（用户接受，彻底关闭用 Quit）。
  Quit 时 `disable()`。诊断事件 `page_session`（start/end/restore，`unload` 仍区分 ide_unload/none）。
  门禁 `verify_viewer_restore.R` 用同源父页面 + iframe 模拟 IDE，**用 reload 而不是跳走**（跳走会进 bfcache，WebSocket 不断开）。
  真实 RStudio 用例 `.claude/skills/shinyassistantui-ide-cases/scripts/case_viewer_restore.R`（负载高时在 Workbench Pod 上跑）。
  诊断写入器就绪等待 10 s（option `shinyAssistantUI.diagnostics_ready_timeout`）；原 2 s 在高负载下使诊断静默关闭。
  **0.5.8.9039（白屏排查补强）**：Job 卡住（事件循环被同步大读取阻塞）时页面心跳 5 s 无 pong（`network-watch.ts` 每个 ping 一个一次性计时器）
  或断线后探测 fetch（AbortController 5 s）超时 → 连接状态 `not_responding`，横幅 Restart… 只给说明（Quit 到不了卡住的 Job：Console 跑
  `addin_status()`、Background Jobs 面板停掉、Addins 菜单重开），pong 回来自动恢复；network-watch 记 `not_responding/responding`（schema 枚举已加）。
  主会话 `.watch_viewer_restore(watchdog=)` 的 `.new_job_watchdog()`（`R/addin-job-watchdog.R`）每 15 s 查实例文件刷新（> max(180 s, 3×刷新周期)）
  或对 `127.0.0.1:port` 发只有 R 才回的请求（非阻塞 socket，后续 tick 读，3 s 判失败）；同一 Job 只 message 一次、写 `job_not_responding/job_responding`，
  从不停 Job；判为卡住且 pid 还在时 watcher 不再因 alive 失败而停止。幽灵会话：`.new_viewer_restore(heartbeat_secs=)` 按会话 id 记最后一次
  start/page_ping，只有 2 个心跳周期内的算 open；最后一个有心跳的页面离开（`page_left reason=last_page`）或全部静默（一次性检查，每次 ping 重排，`silent`）
  即排恢复；心跳 0 照旧计数。生命周期日志（纯文本）加 page_start/page_end（open_sessions）、page_left（next_secs/reason）、
  diagnostics_start/diagnostics_disabled（category）、vanished 的 last_refresh。诊断：lease/closed 的 version 按数值比较（JSON 读回是 double），
  无 lease 且无日志的 .closed 清理；worker 遇 retention lock 忙退避（0.25 s 翻倍到 8 s）重试 ≤ 60 s，经 `.writer-<token>.state` 报 busy/failed=<类别>
  后退出，主进程据此 disable、打一行 `[ADDIN]`、Settings 显示 `writerStartup` busy/failed + `writerReason`。network-watch key = 插件模式+用户的哈希
  （`.network_watch_key()`），新 Job 的页面补报旧 Job 页面的记录（门禁要同一端口才同源）。门禁 `verify_whitescreen_watch.R`（Pod）。
- **页面断开后台不停（Plan 203，9044）**：`assistantUIServer(keep_runs_on_disconnect=)`，插件仅 Job 方式传 TRUE；需 handler 声明
  `attr(,"keep_runs_on_disconnect")` 且 `detach_ui_owner(ui_owner, keep_active=)`（Claude 有，Kiro 无 → 旧行为）。teardown 不取消、
  待审批 resolver 交给 `adopt_pending_approval`。handler 的 `kept_turns`：前台回调绑定的 owner/generation 失配但匹配 kept 时走
  `kept_dispatch`（流式丢弃、`is_cancelled` 只看 Stop、`wait_for_approval` 挂起）；新页 `attach_ui_owner` 可接管（原 owner 已走），
  `kept_deliver` 在新页重发卡片（`approval_cards` 记录前台 requiresApproval 调用）。回合结束：`reconciler$mark_unpublished` +
  `reconcile(after_run_id = NULL)` 把完整历史发给当前页（带旧 run id 会被新页丢弃）；无 project（聊天模式）时按 cwd 解析。
  历史加载时回复仍在跑：末条标 `custom.stillRunning`（前端 `detectInterruptedTurn` 跳过）。门禁 `verify_keep_runs_on_disconnect.R`
  （假 CLI `fixtures/claude_keep_runs.py`；假 CLI 必须对未知 control（如 MCP 状态）回成功，否则进程退出）。

- **插件状态与 CLI 回收（Plan 204，9045）**：Job 把 `<生命周期日志>.instance.json`（pid、启动令牌、端口、mode、版本、完整 nonce 与
  request_key/hash、clients 快照）每 60 s 原子刷新、退出时删除；退出事件带 reason/exit_code/signal/duration_ms 与净化的 condition 摘要；
  分到端口即写 `port_allocated`；被 SIGKILL 的 Job 由下次启动或 `addin_status()` 补写 `vanished`。`addin_status()`（导出）只探测实例文件里
  存活进程自己的 127.0.0.1 端口。主会话 registry 为空时 `.run_claude_bg_job()` 经 `.aui_find_live_instance()` 复用存活且应答身份的 Job
  （测试注入 `job_run` 时不复用）。Viewer 跟踪包装每次调用写 `logs/viewer.log`（只记 host:port，~500 行）。handler 按线程记录活动，
  later 每 `cli_idle_check_seconds`（60）检查，空闲 ≥ `cli_idle_minutes`（30，0 关闭）且不忙（active/kept/compact/初始化/审批卡片/
  后台 Task/coordinator busy）则 `retire_threads(async=TRUE)`，诊断 `cli_idle_close`。`.disconnect_claude_client_safely()` 断开前记下
  CLI 进程树（pid+启动令牌），断开后结束残留后代。page_session 行新增 visibility/idleMs（前端 `<id>_page_state`）。
  名称注意：`R/storage-layout.R` 已有 `.aui_write_json_atomic(value, path)` / `.aui_read_json`，实例代码用 `.aui_instance_*`。
  门禁 `verify_idle_cli_reclaim.R`（假 CLI，短空闲）。

- **运行中重装包（Plan 210，9052，`R/addin-package-watch.R`）**：Job 启动时把 `www` 复制到私有临时目录，option `shinyAssistantUI.job_assets`
  让 `.assistantui_dependency()`/`.katex_dependency()` 从副本提供（重装时 `addResourcePath` 曾找不到 www → 白屏）。安装指纹在实例定时器
  （option `shinyAssistantUI.instance_refresh_secs`，默认 60）和新页面连上时比对，变化发 `<id>:package-changed` / addon `packageWatch` → 顶部提示条 + Quit。
  门禁 `verify_package_reinstall.R` 只动它自己复制的私有库。**用户在 Home 库跑插件时，门禁一律装临时库，不重装 Home 库。**

- **空闲 CPU 与后台审批（9056）**：shiny `serviceApp()` 把 `later::next_op_secs()`（秒）当毫秒，有 later 定时器排队时每轮只等 1–5 ms；
  Job 进程里 `.aui_apply_shiny_service_fix()`（`R/addin-shiny-loop.R`）只对已知写法修正单位（option `shinyAssistantUI.fix_shiny_service_timeout`）。
  不要再加短周期的 `later` 轮询（run_r 审查服务已改为 nanonext promise 回调）。`release_run_ownership()` 不再删掉仍在等的审批 resolver，
  只解除 run 绑定；归档/删除/关页之后才注册的审批立即拒绝（保持运行时交给下一页）。`defaultOpen` 的结果不并进 `Tool ×N`。
  库标签可读已安装包目录下的 `LIBRARY_LABEL` 文件（发布脚本写入）。

- **恢复回到原对话与跨主机实例（Plan 211，9053）**：页面经 `<id>_page_view`（threadId/project/draft，草稿 800 ms 防抖）报给 Job，
  `.new_viewer_restore()` 的 `note_view` 记住；恢复写请求后（`restore_at`，30 分钟内）连上的第一个页面由 `.bind_viewer_restore()` 在 addon
  `viewerRestore.restore` 拿到目标，前端 `parseViewerRestoreTarget` → 首个会话目录到达时按 id/aliases 匹配未归档会话并打开（`pendingRestore` effect，
  复用 `dropBlankLocalThreads`/`switchCurrentThread`/`requestSessionLoad`）。等待默认 `.viewer_restore_grace_secs()` = 4（0.5.8.9002 起；9054 为 6，9053 为 10）。实例文件带 `host_id`
  （`.aui_host_id()` = 主机名 + `/proc/self/ns/pid`）；`.aui_instance_gone_here()`：别的主机从不判死/写 vanished/删文件，旧格式文件须停止刷新
  （`.aui_instance_stale_secs()` = max(300, 5 × 刷新周期)）且 pid 不在才清理。门禁 `verify_viewer_restore.R`（主会话重显用重设框架地址，
  不要导航 IDE 页——往返缓存会留住带活页面的旧页）、`verify_instance_remote_host.R`。

- **白屏前后的网络诊断（Plan 212，9054，`R/addin-network-watch.R`、`srcjs/network-watch.ts`）**：仅 Job（随 viewerRestore），addon `networkWatch`
  （每进程随机 `key`，不是 nonce；`heartbeatSecs` = option `shinyAssistantUI.network_heartbeat_secs`，默认 15、最小 5、0 关）。页面心跳 `<id>_page_ping` →
  `<id>:page-pong`；offline/online、WebSocket close（code）/重连、pagehide 同步写 localStorage `aui-net:v1:<key>`（≤ 50 条/页、≤ 4 页、≤ 32 KB），
  有诊断 monitor 且已连接时报 `network_event`（live）；别的页面留下的（含 page_left 或静默 ≥ max(30 s, 2 个心跳)）作为 previous_page 补报并附 `heartbeat_summary`；
  补报行带 `delayMs`（真实时刻 = ts − delayMs）。`page_session` 每行新增 pings/pingAgoMs/rttP50Ms/rttMaxMs/offlineCount/offlineAgoMs（start/restore 为 0）。
  白屏后查：`shinyAssistantUI:::.addin_network_report()`。门禁 `verify_network_watch.R`（CDP 断网 + 关 WebSocket + 清空框架）。
- **加载画面、版本号、弹出框标题栏（9055）**：插件页面（仅 `.claude_chat_ui()` / `.addin_page_ui()`，按请求生成）bundle 用
  `.assistantui_dependency(defer = TRUE)`，body 第一个元素是 `.addin_boot_screen()`（`#aui-boot`，data-phase；Viewer 恢复待接的页面为 restoring，
  `viewer_restore$restore_pending()`）；`srcjs/boot-screen.ts`：`initBootScreen()`（入口，跟随 shiny:connected/disconnected）+ `useBootScreen()`（挂载后移除；
  恢复时历史骨架 ≤ 8 s）；内联定时器 30 s 后换提示。**公开 `assistantUIOutput()` 不要加 defer**（renderUI 场景）。版本：`R/addin-version.R`，
  Job 在 runApp 前 `later` 排一行版本，addon `addinVersion` → Settings 底部（`AddinVersionLine`）与 Quit 确认框；库只显示标签，共享库标签来自
  option `shinyAssistantUI.library_labels` / 环境变量 `SHINYASSISTANTUI_LIBRARY_LABELS`（仓库里不写路径）。快速弹出框统一用 `PopoverHeader`
  （`aui_popover_header` / `aui_popover_body`，胶囊 `.aui-open-panel-chip`）。Edit/Write 方块靛蓝，Agent 墨色 `#8E35C9`。门禁 `verify_boot_and_version.R`。

- **Viewer 恢复重试（0.5.8.9002，LOCAL-017）**：重新登录时第一次显示会在 IDE 重连前丢失。`.new_viewer_restore()` 的 `state$run`
  按 `retry_delays`（15/30/60 s，之后每 60 s）重写请求，上限 `.viewer_restore_retry_max_secs()`（option `shinyAssistantUI.viewer_restore_retry_max_secs`，默认 7200，0 不限）；
  页面回来、Quit、主会话写的 `<request>.skipped` 回执（`.viewer_restore_taken_reason()`：other_content/other_addin）或到上限即停。每步一行带 UTC 时间的
  `[ADDIN]` 输出 + 生命周期事件 `viewer_restore_request/back/stop`（attempt、next_secs、reason）。`.viewer_restore_own(url=, kind=)` 把插件自己的显示写进
  `logs/viewer.log`（经 tracker 时不重复）。`/proc/.../children` 警告按用户要求保留。真实 RStudio 用例只在 Workbench Pod 上跑。

- **抽屉文件预览（0.5.8.9003，LOCAL-016）**：`assistantUIServer(file_preview_reader=)`（默认 NULL；插件传 `.file_preview_read` + `.addin_resolve_file_path`），
  输入 `<id>_file_preview` → 消息 `<id>:file-preview`（requestId 对应），config `file_preview_protocol = 1`。前端 `srcjs/file-preview.ts`（纯逻辑：行对比、
  `turnFileChanges` 按消息数组缓存、`createFilePreviewClient`）+ `components/assistant-ui/file-preview-ui.tsx`（眼睛按钮、`TurnFilesCard`、`FilesTab`，抽屉标签 `files`）。
  **点文件名的打开行为不动**；眼睛按钮要求文件引用已确认**且**确认路径在当前项目内（`insideProject`；文件引用确认对项目外绝对路径也会返回已确认）。
  本轮改动卡片挂在 `AssistantMessage`，运行中的最后一轮返回 null。门禁 `verify_file_preview.R`（假 CLI `fixtures/claude_file_preview.py`，只在 Pod 上跑）。

- **抽屉 Project 标签（0.5.8.9011，`R/project-tree.R`、`srcjs/project-tree.ts`、`components/assistant-ui/project-tab.tsx`）**：`assistantUIServer(project_tree_reader=)`
  （需同时有 `file_preview_reader`，config `project_tree_protocol = 1`），输入 `<id>_project_tree`（op list/search）→ 消息 `<id>:project-tree`。R 每次只列一层
  （`.project_tree_list`，2000 项分页 cursor，隐藏 `.WORKSPACE_BLOCK_DIRS` / 点开头项 / `git check-ignore`），筛选用 `@` 索引（`.project_tree_search`；索引的 `incomplete` 属性）。
  前端 store 按项目存在 AssistantUI（切标签不丢），窗口化渲染；不轮询，只在 Refresh 或回合结束（`dirsToRefresh`）时重读已展开目录。门禁 `verify_project_tab.R`。

- **性能视图（0.5.8.9014）**：`srcjs/performance-model.ts`（状态映射、有界历史 `appendBounded`/`appendBackendPoint`、推导值、格式化）、
  `performance-charts.tsx`（内联 SVG，宽度用 ResizeObserver，不在更新时 getBoundingClientRect）、`performance-view.tsx`（Orb 快速弹出框 `PerformanceQuick` +
  抽屉 `PerformanceDrawer`）。状态只映射现有状态（guard soft/recovering → Warning、hard → Critical；admission paused → Warning；Orb warning → Warning），
  会话 cgroup 数值不参与状态。折线历史：后台快照每收到一份记一点（runtime `memoryMonitorView.history`，≤ 60，重复快照不记）；帧 p95 借 Orb 已有 1 s 刷新。
  memory-monitor 协议默认 **v6**：cpu 对象加 `quotaUsec`/`periodUsec`（`cpu.max`；`max` = quota null + period 有值）；v5 帧不带这两个键。详细 slot 在抽屉里，
  门禁先点 Orb 再点 `aui_performance_open_panel`；Refresh（`aria-label="Refresh backend memory"`）在抽屉工具条。

- **Viewer 全屏按钮跟随布局（0.5.8.9037，`srcjs/viewer-zoom-addon.ts`）**：同源时经 `window.frameElement` 比较 `.windowframe` 与
  `.gwt-SplitLayoutPanel-Workbench`（宽 ≥ 95 % 且高 ≥ 98 % 为放大），IDE 窗口的 ResizeObserver 触发，不轮询；不用 `windowframe-*` 类（会残留）。
  跨源时退回本地状态。门禁 `verify_viewer_zoom_sync.R`；真实 RStudio 用例 `case_viewer_zoom_sync.R`（实测尺寸见 NEWS 9037）。

- **隐藏页面不算离开（0.5.8.9045，`R/addin-viewer-restore.R`、`srcjs/network-watch.ts`、`srcjs/viewer-restore.ts`）**：浏览器限流隐藏标签页/Viewer 的计时器（Chrome 最慢 1 分钟一次），
  心跳变稀。`.new_viewer_restore()` 的 `note_state` 记最后一次 `page_state`；为 hidden 的会话按 max(2 个心跳, 10 分钟) 判静默（0.5.9.9010 起 max(3 个心跳, 180 s)，见下方“卸载信标”），`page_state` 报告也算一次心跳；
  不发心跳的幽灵会话仍在 10 分钟后识别。页面隐藏时不启动 5 s 无 pong 计时器，隐藏期间到期的忽略，重新可见时立即补一次心跳；横幅文案 “The addin did not answer within 5 s.”。
  被判 silent 的页面再来心跳时 Job 停止重显并记 `viewer_restore_stop reason=page_alive`（原来 `ask()` 静默返回，重试链停在 try 2，之后不会再开新一轮）。
  Reconnect/自动重连刷新前把对话、项目、草稿写进 sessionStorage `aui-reload-view:v1:<key>`（2 分钟有效、按插件区分），新页面挂载时读一次；
  Job 恢复目标带 `at`（按 addon 的 `now` 换算到页面时钟），两者都有取较新的。门禁 `verify_whitescreen_watch.R` 新增隐藏页面场景。

- **文件夹引用（0.5.8.9046，`parseDirRef()`、`srcjs/dir-reference.ts`、`R/addin-context.R`）**：行内代码里以 `/` 结尾的路径，或绝对/`~/` 开头且末段无扩展名的路径算文件夹候选；
  正文不识别，相对路径必须以 `/` 结尾（`and/or`、`1.5` 不受影响），通配符、`$`、`..`、`//`、URL、单独 `/`、`./` 都不算。复用文件引用的批量确认（不新增轮询）：
  R 先按文件确认，不是文件再按文件夹（`.addin_resolve_reference()` / `.addin_resolve_dir_path()`，只 stat 不列目录，相对路径须在项目内，`.file_preview_sensitive()` 的目录确认为不可打开）。
  回执 `<id>:file-references` 的文件夹条目带 `kind = "dir"`，项目内另带 `projectPath`（项目本身为 `""`）；文件条目不变。点击：项目内 → 抽屉 Project 标签逐级展开并高亮
  （`store.reveal()`，≤ 32 层，只请求未加载的层，必要时打开 Show hidden）；项目外 → Files 面板（`<id>_reveal_file` → `on_reveal_file`）。仅当 `on_reveal_file` 或 Project 标签可用时开启
  （config `dir_reference`），否则页面不发候选、R 不确认文件夹。门禁 `verify_project_tab.R` 的文件夹场景。

- **主循环卡顿记录、异步 git、保留正在看的 CLI（0.5.8.9048）**：`R/stall-recorder.R`（仅 Job）用 `.aui_timed()` / `.aui_stall_enter()` 给可能阻塞主线程的同步调用计时
  （git、session map / tool decisions / tool metadata / sidecar 的 RDS 读写、历史索引请求、reconcile、实例刷新、文件引用确认、`git check-ignore`、`git diff` 等），最近 64 次进环形缓冲区
  （只有固定标签与时间，不含路径或用户内容）。memory guard 已有 tick 偏差 ≥ `shinyAssistantUI.stall_threshold_secs`（2 s）时追加到 `<生命周期日志>.stall`（> 1 MB 轮换 `.stall.1`），
  生命周期日志记 `main_loop_stall`（duration_ms、category = 窗口内最长调用）；不新增定时器。`shinyAssistantUI.stall_profile = TRUE` 另跑 `Rprof(event = "elapsed")`，第一次卡顿留下
  `.stall.prof`（每 Job 一次）。新的可能阻塞调用要包进 `.aui_timed()`。`.addin_git_branch()` / `.addin_git_head()` 改为 processx 子进程，最多等 `git_wait_secs`（0.25 s），
  未结束先用缓存值，结束经 `later::later_fd()` 更新，`git_timeout_secs`（10 s）杀掉；每项目同时一个子进程；rebuild worker 里同步等。
  `R/cli-idle-viewing.R`：最近 max(60 s, 3 × 心跳) 有心跳、正显示某对话、且未隐藏满 `cli_idle_minutes` 的页面，其 CLI 空闲也不回收（`shinyAssistantUI.cli_idle_keep_viewed = FALSE` 关闭）；
  回收的 `[CLAUDE]` 行写项目名、对话标题（≤ 40 字符）、空闲分钟数与 RSS，诊断 `cli_idle_close` 只记 `projectKey` / `sessionKey` 哈希。门禁 `verify_main_loop_nonblocking.R`。
- **Show in Files pane 与文件夹预览（0.5.8.9050，`R/dir-list.R`、`InlineDirRef`）**：RStudio 把 Files 与 Viewer 放在同一窗格，只 `filesPaneNavigate()` 时
  Files 标签留在插件后面；`.addin_reveal_file()` 导航成功后再执行 `activateFiles`（`.addin_files_pane_navigate(activate = FALSE)` 默认不切，跟随工作目录不挤走插件）。
  项目外文件夹引用点名字（及眼睛、卡片 Preview）在抽屉 Files 标签列一层（`data-dir-ref-action = "files-tab"`，插件留在前面）；只有悬停卡片的
  “Show in Files pane”（文件夹、图片）才动 RStudio 的 Files 面板；Files 标签列不了的（凭据目录、无 `dir_list_protocol`）点名字仍走 Files 面板。
  项目内文件夹仍开 Project 标签。列表复用 `<id>_file_preview` 的 `op = "list"`（只 stat、≤ 500 项、敏感目录拒绝、敏感文件标记）。
  门禁 `verify_project_tab.R`；真实 RStudio 用例 `case_folder_reveal.R`（窄 Viewer 里抽屉是覆盖模式会盖住回复，用例点完名字先关抽屉）。
- **抽屉按标签的默认宽度（0.5.8.9051，`srcjs/inspector.tsx`）**：Activity/Context/MCP/Performance 360 px（`INSPECTOR_WIDTH`），Project 320 px（`PROJECT_WIDTH`），
  Files 按 9035 计算，Artifacts `clamp(360px, 45%, 720px)`；push 模式按根宽与侧栏实测（`drawerDefaultWidth()` / `useDrawerRow()`，聊天列 ≥ 480 px、抽屉 ≤ 60%）。
  拖动只在当前标签这一次打开有效，切标签/关闭重开/双击回默认；抽屉不写 localStorage，挂载时删旧键 `aui-panel-width:v1:inspector` / `inspector-wide`。
  push 模式宽度变化统一 180 ms 过渡（拖动与 reduced-motion 不过渡）。门禁 `verify_drawer_tab_widths.R`、`verify_panel_resize.R`。
- **抽屉文件列表统一（0.5.8.9055，`srcjs/file-list.ts`、`srcjs/file-menu.ts`、`file-context-menu.tsx`）**：Project 树与 Files 列表用 `FileTypeTile size={20}`（无 tone 时按 `entryTile()` 的 `data-kind` 着色，颜色在 globals.css 与 `TILE_KIND_COLORS` 两处，须一致），文件夹在前按名称；树行显示修改时间：R 回复里与 `entries` 平行的 `mtimes` 数组（同一次 `file.info()`；每条目加字段会让 2000 项的 JSON 慢约 40%），< 360 px 隐藏（9056 起，原 300；用树视口已有的 ResizeObserver 写 `data-narrow`，不用容器查询；默认 320 px 抽屉只显示名称，拖到 ≥ 360 px 才显示时间，title 仍是完整时间）；Files 表头排序只在页面。右键菜单每插件一个 base-ui Menu（`FileMenuProvider`，行只调 `openMenu()`；Esc 由弹层 preventDefault，抽屉与放大面板见到菜单就不关）。不可打开的行用 `aria-disabled`（disabled 按钮收不到 contextmenu）。注意：bslib 页面里 Bootstrap 的 `.grid { gap: var(--bs-gap, 1.5rem) }` 未分层，盖过 Tailwind `gap-*`（`globals.css` 只回退了列模板）；新列表用 flex 或行内 gap。门禁 `verify_project_tab.R`、计时 `verify_file_list_perf.R`。
- **Markdown front matter（0.5.8.9055，`srcjs/markdown-front-matter.ts`、`front-matter-block.tsx`）**：第一行恰为 `---`、后有 `---`/`...` 收尾时，工具卡 Preview 与抽屉 Files 标签 Rendered 把这块显示为 YAML 代码块；`---` 后紧跟空行、未收尾、不在第一行时照旧。只扫开头 ≤ 400 行、按内容缓存 16 份；Source 视图与聊天消息 Markdown 不变。门禁 `verify_front_matter.R`。
- **ToolSearch 结果（0.5.8.9055，`R/handlers.R` 的 `.claude_tool_result_content_text()`）**：tool_result 里的 `tool_reference` 块显示为 “Loaded tools: A, B”，实时与历史相同；有结果记录但无可显示内容时为 “(no text result)”，只有缺结果记录才是 “Session ended”。ToolSearch 仍并入后面真实工具的 “×N” 组。门禁 `verify_toolsearch_result.R`（假 CLI `fixtures/claude_toolsearch.py`）。
- **桌面通知（Plan 214，0.5.8.9056，`srcjs/desktop-notify.ts`）**：addon `desktopNotify`（插件声明，两种后端），Settings “Desktop notifications” **默认开**（9056 用户决定：已授权直接生效；从未询问时第一次 Send 在 `onNew` 开头同步 `userSent()` 问一次，`aui-desktop-notify:v1:asked` 记住、不再自动问；denied 从不问；用户关掉存 `"0"`，无存值 = 开），偏好存 localStorage `aui-desktop-notify:v1`（故意不进 v2 设置文件：字段列表严格一致，加字段会让共用存储的旧版本判为损坏）。回复结束/出错/审批卡各发一次（tag `aui:<thread>:<kind>`），时机由 Settings “When to notify” 定（localStorage `aui-desktop-notify:v1:mode`，缺省 `other`）：`other` = 事件对话不是本页当前对话（`getShownThread` = `currentThreadIdRef`）或用户离开（页面隐藏/同源顶层窗口无焦点），`always` = 都发，`away` = 只在离开时；其他对话的事件经 bridge 按对话的 run 回调/后台工具回调到达发起页，不加消息；点击经 `onSwitchToThread`（Workspace 同时切项目），挂在 `startRun` 的 onDone/onError、`makeToolCallbacks().onToolCall`、`onLoadThread`/`commitProactiveReplacement` 上；结束正文在 `messagesMap` effect 里读已提交文字（`flush`）。0.5.9.9019：同 tag 的通知带 `renotify: true`（不再静默替换）；“离开”另含焦点不在插件页内（`isUserAway` 看本页 `document.hasFocus()`，在 RStudio 编辑器/Console 里算离开）。离开期间结束的回复靠 localStorage `aui-notify-runs:v1:<inputId>` + `pagehide` 补发一次。不加定时器；偏好关时不读写存储、不碰 `Notification`。无头 Chrome：同源 iframe 共享权限、可直接构造；未授权时 `requestPermission()` 直接 denied，门禁用 CDP `Browser.grantPermissions`。门禁 `verify_desktop_notify.R`。
- **Files 标签 Back 与面包屑（0.5.8.9056，`srcjs/files-tab-history.ts`、`FilesTab` / `PathLine`）**：标题行 ← Back（Alt+Left，输入框里不拦截）回上一个文件夹/文件视图，历史只在内存（≤ 50 条，最近 10 条带内容缓存，Back 不发请求；更早的 Back 时重读），切对话清空；恢复滚动、排序、预览视图。路径行是面包屑（家目录由 `~/` 请求与 resolvedPath 推出后写作 `~`），父级段在 Files 标签里 `op = "list"`，不切 Project 标签；文件夹视图 Refresh 只在点击时重列。不加消息、定时器或轮询。抽屉标题区不要用 `grid gap-*`（Bootstrap `.grid` gap 1.5rem），用 `flex flex-col gap-*`。门禁 `verify_project_tab.R`。
- **空闲回收保留无人值守工作（0.5.8.9056，`R/cli-idle-unattended.R`）**：`thread_busy` 另看最近一次 `background_tasks_changed` 快照（shell/Monitor/子代理）、成功的 `CronCreate`（到对应 `CronDelete`；一次性任务过时刻 30 分钟；其余 `shinyAssistantUI.cli_idle_schedule_max_days` 天，默认 7）与 `ScheduleWakeup`（延时后 30 分钟，`stop: true` 结束）；只用已收到的消息，不轮询 CLI。CLI 自行退出时输出 `[CLAUDE] … ended by itself (exit code N | signal N)` 并记 `cli_exited`。门禁 `verify_idle_cli_reclaim.R`。
- **CLI 自己开始的回合（0.5.8.9056，`thread_background_turn()`）**：`<task-notification>` 等唤醒的一轮由空闲消费者处理，从首条消息到 Result 记 `record$idle_turn_open`；期间的快照与重开历史把末条标 `stillRunning`，不出现中断提示。仍是逐条预览，无流式（Stop 见 9009）。门禁 `verify_cli_initiated_turns.R`（假 CLI `fixtures/claude_cli_initiated.py`）。
- **IDE IPC 限时（0.5.8.9056，`R/addin-ide-ipc.R`）**：插件里所有 rstudioapi 调用（含 isAvailable）都经 R/addin-ide-ipc.R：isAvailable 每个 Job 只问一次（超时不缓存），发送路径限时，新的 IDE 调用必须进卡顿记录；不要直接调 rstudioapi::isAvailable / getSourceEditorContext / documentSave（Plan 58 定的规则，9056 前只记在 plan 里，后来的 `.addin_save_dirty_docs` / `.addin_editor_context` 又加回了每次调用的 isAvailable）。Job 里每个 rstudioapi 调用都是到主会话的 IPC 往返（最长 10 s），主会话忙时 Job 主线程卡在 `Sys.sleep()`。发送路径（`ide_available`/`ide_context`/`ide_save_dirty`）与回合结束自动揭示（含 `navigateToFile`）最多等 `shinyAssistantUI.ide_timeout_secs`（0.4 s），超时后 `shinyAssistantUI.ide_slow_cooldown_secs`（10 s）内跳过；`isAvailable` 每 Job 只问一次（超时不缓存）；每次调用前删残留回复文件。用户点击的操作仍用 rstudioapi 自己的超时。插件里不要直接调 `rstudioapi::isAvailable`，新 IDE 调用要进卡顿记录。门禁 `verify_main_loop_nonblocking.R`。
- **审批卡跳动的根因（0.5.8.9057，`markdown-text.tsx` 的 `markdownRevealProps()`）**：已结束但不是最后一条的助手消息，`useSmooth` 只在 effect 里补上全文，文字晚一帧出现，把下面刚画出的审批卡推下约 26 px，再一帧视图跟随又推回，点击落在旧位置。不是最后一条的消息关闭逐字显示与延迟渲染、同一次提交显示全文；最后一条的流式效果不变。不要给非末条消息恢复 smooth。门禁点击前先等目标位置稳定（`verify_tool_approval.R` 的 `click_sel`）。
- **Stop 确认（0.5.8.9057，`srcjs/components/assistant-ui/stop-confirm.tsx`）**：SDK `interrupt` 会让 Claude Code 结束对话的全部后台子代理（CLI 说明 “the sweep of background subagents when an SDK or IDE client interrupts”，`agents_killed`；子代理自己的 shell 随之结束，主对话的 shell/Monitor 不受影响），无法保留。`countInterruptEndedAgents()` 只数 agent 类型、在 `background_tasks_changed` 快照里（`inSnapshot`）、未结束且未在 Stop 中的任务；> 0 时 Stop 按钮与输入框 Esc（`EscapeStopPlugin`，有 gate 时关掉 `LexicalComposerInput` 的 `cancelOnEscape`）先弹 `aui_stop_confirm`（Cancel 默认焦点，Esc = Cancel），否则立即停。按钮拦截要写在 `ComposerPrimitive.Cancel` 自己的 `onClick` 上 `preventDefault()`（asChild 子元素的 onClick 拦不住 Slot 合并的处理），并且 `stopPropagation()`：弹框的 outside-press / Escape 监听在打开它的同一事件冒泡途中就装上，不拦会立刻关掉（jsdom 测不出，只有真实浏览器门禁能抓到）。Kiro 无任务事件 → 不弹。门禁 `verify_stop_confirm.R`。
- **R 热路径提速（0.5.8.9058，`R/handlers.R`、`R/history-pager.R`，基准 `tools/bench/`）**：`.claude_terminal_suffix()` 原来逐长度试重叠（流式文字 × 消息文字的二次复杂度，80 KB 回复要几十秒），现在先试完全重叠，否则用码点多项式哈希一次算出候选长度再 `identical()` 确认（非 UTF-8 退回精确比较）；索引构建用 `grepRaw()` 找换行、`jsonlite::parse_json()` 解析（schema 不升级）；`.claude_msgs_to_thread()` 的 `argsText` 整页一次 `toJSON()` 后按顶层逗号切分（`.claude_json_texts()`，异常时逐个退回）。改热路径前先用 `tools/bench/` 的合成 transcript 测，结果须与原实现 `identical()`（`compare-history.R`）。测试 `test-perf-hot-paths.R`。
- **门禁稳定与两处 runtime 修复（0.5.8.9059，OPT-054，`srcjs/runtime.ts`、`tests/verify/browser_nav.R`）**：空的会话目录快照不再清掉本页新建、已有消息或正在运行的对话（只去掉快照覆盖的服务端对话；原来页面挂载后立即发送的第一条消息会消失）。发送打断历史刷新时，显示的消息里仍有那份历史的第一条则沿用它的 cursor，“Load older messages” 仍可用。门禁导航/发送统一用 `browser_nav.R`：`aui_navigate()` / `aui_reload()` 先注册 load 监听再导航，`aui_send()` 等输入框与 Send 就绪、发送后等输入框清空；门禁按状态等待，不加长固定 sleep。
- **AskUserQuestion 卡片（0.5.8.9059，`srcjs/tool-ui/ask-user-question-tool.tsx`、`ask-user-question-result.ts`）**：回答/跳过后与历史里都保持展开（`useToolCard` 的 `openOnSettle`、`completedDefaultOpen`），不并进 “×N” 组；选中项带 ✓，Other 文字单独一行，备注与 preview 显示在问题下；原始 Result 块（实时 JSON、历史文字）不再显示，只在拒绝/出错/记录答案不同时加一行说明（`data-ask-result-note`），认不出的结果格式照旧显示原块。文字结果解析认 CLI 2.1.x 的三种开头。仅前端，R 不变。门禁 `verify_askuser_card.R`。
- **Edit 行号来自 structuredPatch（0.5.8.9059，`R/tool-view.R` 的 `.claude_edit_patch()`、`srcjs/tool-views/edit-diff.ts`）**：CLI 的 Edit 结果常把 `originalFile` 置 null（`diffStartLine` 推不出），但总带 `structuredPatch`；校验后作为 `annotations.diffHunks` 发给页面（实时结果到达时重发工具卡；历史索引只为 Edit/MultiEdit 保留 hunk），超过 `shinyAssistantUI.edit_patch_max_lines`（4000）不发。标题 “+N −M” 与正文都来自 `editDiffLines()`（旧的 `lineChange()` 已删，不要恢复第二套计数）；没有 hunk 也没有起始行时隐藏行号列，不显示片段内序号。门禁 `verify_edit_line_numbers.R`（假 CLI `fixtures/claude_edit_patch.py`）。

- **折叠工具组与历史上滚（0.5.9.9000，`message-window.ts` 的 `selectCollapsedRows()`/`measureRowHeight()`、`tool-runs.ts` 的 `runMemberSignature()`）**：关着的 “Tool ×N” 组成员行是 `display: none`；原 `measureRows` 把宽 0 的行当“未布局”跳过，成员行永远按 120 px 估算 + 行间距，组旁出现大片空白，锚点按错误偏移恢复，向上滚被拉回（长 agent 回合里几乎每行都是单工具消息）。现在：列表宽 > 0 时 0×0 的行记为折叠（高度与间距都为 0），列表本身宽 0 才跳过；未测量的成员行按关着的组预测为 0（`useRunOpenVersion()` 跟随展开状态），测得的可见高度优先。另：工具结果框 `overscroll-contain` 会让 Chrome 在框上（即使框内无可滚内容）吞掉纵向滚轮，改为 `overscroll-x-contain`。浏览器只保留 240 条消息（`BROWSER_MESSAGE_WINDOW`），超出时前置的旧页被丢弃且 Load older 消失（已知，未改）。门禁 `verify_history_scroll_up.R`（合成转录，`AUI_SCROLL_WHEEL_X=center|edge`）。
- **草稿保留附件（0.5.9.9000，`srcjs/composer-drafts.ts`、`runtime.ts` 的 `rememberComposerDraft`）**：按对话的草稿除文字外还保留输入框的附件对象（pending 存原 File、complete 存 content），只在内存（最多 8 个对话、合计 64 MB，最旧的先丢附件、文字保留），页面重载仍只恢复文字。切回对话时按顺序逐个 `addAttachment()`，途中再切走则停止，未加回的仍算草稿。`hasDraft()` 让带附件的空文字草稿也不被当成空白对话丢掉。门禁 `verify_draft_attachments.R`。

- **快照诊断（0.5.9.9002）**：复现“回复到回合结束才出现”后，查 `grep '"history_snapshot"' ~/.shinyassistantui/diagnostics/diag-v1-*.jsonl | tail -40`
  （或 `SHINYASSISTANTUI_HOME/diagnostics`）：`origin=backend outcome=sent` 是 Job 发出，同一 `threadKey` 的 `origin=proactive` 行是页面收到后 `applied` 或没显示的原因；只有 sent 没有页面行 = 没送到页面。

- **发送耗时诊断（0.5.9.9003，`R/send-timing.R`）**：查 `grep '"send_timing"' ~/.shinyassistantui/diagnostics/diag-v1-*.jsonl | tail -20`（或 `SHINYASSISTANTUI_HOME/diagnostics`）：每次发送一行，`queuedMs`/`modelSwitchMs`/`coldConnectMs`/`consumerAcquireMs`/`sendingMs`/`firstEventMs`/`firstTokenMs` 看慢在哪一段；`tokenSeen=false` 时 `firstTokenMs` 为 0；`cliVersion` 0 = 未知。

- **等待中的发送卡住（0.5.9.9004，`srcjs/runtime.ts` 的 `armRunSettleFallback()`）**：后端 run-state 报 complete/error/cancelled 而同一 run 的 `:done`/`:error` 没到页面时，页面在 3 s（Stop 后 15 s，留给 drain）后用本 run 自己的 onDone 结束它（`runSettlersRef`），排队的发送按顺序发出；“Cancel waiting” 按钮改为无参调用（原来把点击事件当 threadId，什么都没删）。测试 `runtime.test.tsx` 的 0.5.9.9004 组。
- **排队消息列表（0.5.9.9011，`srcjs/message-queue.ts`、`components/assistant-ui/queued-messages.tsx`）**：`messageQueueRef` 现在是外部 store（`createMessageQueueStore()`，每项带 id，每次改动替换该线程数组），列表用 `useQueuedMessages(store, currentThreadId)`（`useSyncExternalStore`）只订阅当前线程，输入不碰它、改队列不重渲染 runtime hook；不加定时器。位置：审批坞之下、输入框之上。每行 ≤ 2 行预览（title 全文）、✎ 编辑（移出队列放回输入框，已有文字则换行追加）、× 删除，≥ 2 条显示 Cancel all（只清当前线程）。`continuationKind`（R 发的恢复续接）显示 “Continue…”，只能删不能编辑。改队列一律用 store 的 push/unshift/shift/remove/delete，不要再直接改 `get()` 返回的数组（已冻结/共享快照）。等服务的提交（`pendingSubmissionsRef`，“N submissions waiting” / Cancel waiting）不进此列表：它们已作为用户消息显示并在 R 端预留；同线程排队消息仍在其后发送。门禁 `verify_queue.R`（`slow …` 消息约 8 s）。
- **CLI 自己开始的回合显示为运行中（0.5.9.9009，`signal_idle_run()`、runtime `cliTurnRunsRef`）**：handler 回调 `on_background_run(running)`（persistent alias，server 发 `<id>:background-run` 带 `source = "cli"`）：
  首条 opener 消息发 TRUE；`on_idle_result`/`on_idle_failure` 的 `on_complete`（最终快照发出后、idle owner 释放时）、`retire_consumer`、`retire_threads` 发 FALSE；每次变化只发一次（`record$idle_run_signaled`）。
  历史加载时 `thread_background_turn()` 为真则在 load-thread 之后补发 TRUE。页面用空 send 的 `startRun` 显示运行中 + Stop（`hideWhenRunning` 藏掉 ↻），
  这期间该对话的快照直接应用（不再 run_active 丢弃），末条不带 `stillRunning` 的快照即结束；结束时恢复原 `settledRunIdsRef`（快照的 afterRunId 是上一轮用户 run）。
  运行中 Enter 不发送，与用户自己的回合相同用 Queue 按钮（`messageQueueRef`，onDone flush）；经 `onNew` 进来的发送进 pending submission（Cancel waiting 在 service 状态行）。回合结束后发出。Stop：server 无前台 run → `cancel_kept_turn()`，无 kept turn 且是 CLI 回合时
  调 `coordinator$interrupt_idle()`（同 `/interrupt`）；页面另 `armRunSettleFallback(…, cancelled = TRUE)` 15 s 兜底。回合之间只有后台代理在跑不算运行（活动栏负责）。
  已知：thread 被另一页面接管后，旧页面收不到 FALSE（与 Plan 207 相同）。

- **审批停靠区与后台审批不闪（0.5.9.9008，`srcjs/approval-dock.ts`、`components/assistant-ui/approval-dock.tsx`、`approval-dock-context.ts`）**：输入框上方一次只显示一个待批请求，标题 “1 / N · <agent>”（R 卡片注解 `agentLabel` = 后台任务 description/subagent_type，无 agentId 为 “Main conversation”），卡片沿用同一工具卡（`renderToolPart`，角色 `dock` 不读写 `_openRegistry`、不滚动线程）；消息列表里同一张卡（角色 `list`）保持关闭并只显示一行 “Waiting for approval below”，回答后变成 “✓ Approved”，行高不变；`useToolCard` 的 decision 现在也从 `_decisionRegistry` / `approvalResult` 推出（停靠区决定后列表副本跟随）。AskUserQuestion / AskUserForm / PromptUser 不进停靠区。计数：R 协调器 `on_queue_change`（`.new_claude_consumer_coordinator`，在 `buffered` 里排队的 PermissionRequestMessage，按 request_id 签名去重，poll_control/poll_idle 结束/poll_one 取到审批/retire/invalidate 时报）→ handler `publish_approval_queue()`（按线程存 `approval_queues`，`attach_ui_owner` 末尾 `replay_approval_queue()` 重发，kept 转发名含 `on_approval_queue`）→ server `on_approval_queue` → 消息 `<id>:approval-queue`（只含 requestId/toolCallId/toolName/agentId/agentLabel，不含工具参数）；页面总数 = 本轮已答 + 页面待批卡 + 队列里尚不是卡的条目（按 toolCallId 去重），本轮已答记在模块级 Map（线程视图会重挂载）。Kiro 无队列消息 → 只按页面卡计数。后台审批卡（idle 路径）带 `backgroundApproval`、`agentId`、`parentToolCallId`（agent_id → Agent 的 tool_use_id，`tracker$agent_info()`）；`mergePendingApprovals()` 保留已答的后台卡直到快照含它、其 Agent 任务结束（页面 `endedAgentCallsRef`，来自 terminal `:task` 的 toolUseId）或超过 64 张，并按原位置（前一条仍在的消息之后）放回，不再推到末尾；主动快照也先 `reuseUnchangedMessages()`。门禁 `verify_approval_dock.R`（假 CLI `fixtures/claude_approval_dock.py`：3 个后台 agent 同时请求，期间写主对话转录触发快照）。

- **换 Kiro key 后重启代理（0.5.9.9007，claude-kiro `proxy_has_key()`）**：kiro.rs 只在启动时读 `KIRO_API_KEY`，复用检查原来只看 `/v1/models`，换 key 后旧代理 403 仍被复用；现在比对代理 `/proc/<pid>/environ` 里的 key 与当前 key，不同就重启（keep / 有其他会话时 detach），`--stop-proxy` 回 in-use 时 stderr 提示用 `--probe <model>` 重启。门禁 `test-claude-kiro-launcher.R`（假 kiro-rs、临时 HOME、假 key）。

- **Kiro 后端清掉继承的 ANTHROPIC_*（0.5.9.9007，`.claude_kiro_backend()`）**：R 会话里的 `ANTHROPIC_API_KEY`（如来自 `~/.Renviron`）会让 Claude Code 同时发 `x-api-key` 与 Bearer，kiro.rs 一律 401；SDK 只能追加不能删除继承变量，claude CLI 对重名取最后一个、空值与未设置发出的头相同（本地假服务器实测），所以 overlay 未设的 ANTHROPIC_* 都追加为 ""。非 Kiro 后端不变。
- **AskUserForm 卡片显示问答（0.5.9.9006，替代 9005 只留标题行；`srcjs/tool-ui/ask-user-form-result.ts`、`ask-user-form-answers.tsx`）**：结果为 `submitted: true` 或用户/Stop/超时取消时，卡片正文按 `args.fields` + `result.values` 逐项显示问答（选项带 ✓、checkbox Yes/No、文本原样、空为 “—”；取消为一行 “Cancelled”），实时与历史一致；`thread.tsx` 的 `AskFormSummaryGate` 在同一对话里有标题与字段名一致的已结束 `mcp__ui__AskUserForm` 卡时隐藏 A2UI 只读摘要（`ask-form-*` 且根节点含 `status`、无 `actions`；Kiro 卡名不同，摘要照旧）；出错、被拒、`unavailable`、认不出的结果照旧显示参数与原始 Result。测试 `ask-user-form-answers.test.tsx`、`ask-user-form-open.test.tsx`。

- **卸载信标与幽灵会话计数（0.5.9.9010，`R/addin-viewer-restore.R`、`srcjs/viewer-restore.ts`）**：现场（2026-12-23）页面先报 hidden，11 ms 后 Viewer 框架被拆，
  WebSocket 已断（1006）、Workbench 代理保留上游连接 → Job 收不到会话结束，`<id>_page_unload` 也发不出，按 hidden 10 分钟才恢复。现在页面在自身或 IDE 父页
  `pagehide`（`persisted` 跳过）时 `navigator.sendBeacon` POST `{token, reason}` 到本会话的 `session$registerDataObj` 地址（会话级、只在 Job 的应用里、随会话消失、
  任何 HTTP 方法都进 filter；`addResourcePath` 不收 POST，app 级 httpHandler 要改 `shinyApp()` 包装，所以选它）。token 每进程随机（`.new_viewer_restore(beacon_token=)`，
  addon `viewerRestore.beacon = list(url, token)`，不写日志）；filter `.viewer_restore_beacon_filter()` 只认 POST、≤ 1 KB、token 一致，否则 405/413/403，有效则按
  `session_ended(..., via = "beacon")` 结束该会话一次（生命周期日志 `page_end reason=beacon_page_hide|beacon_ide_unload`），之后同 id 的 Shiny 结束被忽略。
  hidden 判静默改为 max(3 个心跳, `shinyAssistantUI.hidden_silent_secs` 默认 180 s)；超时会话移出 `state$sessions` 进 `state$gone`（≤ 32，记 `page_end reason=silent`），
  `open_sessions` 随之下降；gone/信标结束的会话再来心跳或 page_state 会回到 open（仍触发 `page_alive` 停止）。静默检查改为在“第一个”会话将超时时触发（仍只有一个待定计时器）。
  `session_ended(id=)` 给了未知 id 不再退回第一个会话。门禁 `verify_viewer_restore.R` 3b 场景经 `tests/verify/fixtures/hold_close_proxy.py`（吞掉 WebSocket 关闭的 TCP 代理）。
- **claude-kiro 安装器启动慢（0.5.9.9012）**：`app.R` 的 `.resolve_setup_dir()` 原来先 `Sys.glob("~/*/*/*/setup-claude-kiro")`（大的网络 Home 上 30 s 以上）再查工作目录，安装器约 1 分钟才监听，插件 60 s 超时报 “did not start”。现在按 this.path / ofile / `--file=` / 工作目录链 → 编辑器路径 → Home 搜索的顺序，命中即返回（编辑器的 `rstudioapi::isAvailable` 也延后）；`.claude_kiro_launch_installer(timeout=)` 默认 120 s。纯 Rscript 启动 48 s → 10 s。测试 `test-claude-kiro-copy.R` 从副本 app.R 取出该函数、替换 `Sys.glob` 检查不搜 Home。
- **安装器目录按固定规则（0.5.9.9013）**：`lib/`、`bin/` 总在 `app.R` 旁边。`.claude_kiro_launch_installer()` 经 `env = c(callr::rcmd_safe_env(), CLAUDE_KIRO_SETUP_DIR = copy_dir)` 传目录（`r_bg=` 测试接缝）；`.resolve_setup_dir()` 顺序：环境变量 → app.R 自己的目录（this.path / ofile / `--file=` / getwd 本身）→ 编辑器路径 → 兜底扫描（getwd 的上级、Home glob）。纯 Rscript 启动约 4–6 s。
- **输入框预热与冷连接期间的历史读取（0.5.9.9015，`srcjs/composer-prewarm.ts`、`R/cold-connect-guard.R`）**：已加载的历史对话里第一次在输入框点击或按键（`onPointerDownCapture`/`onKeyDownCapture`，autofocus 不算；打开对话不预热）发 `<id>_prewarm`（每对话每页一次；正在运行、预热中、本页跑过的对话不发），server 在 `prewarm = TRUE` 时交给原有 warmup 队列（排在所有运行之后、内存/CPU 守卫、按线程幂等），Kiro 无 warmup 不受影响；空闲回收照常。`send_timing` 新增 `prewarmed`（schema 与生成表已加）。前台发送等待冷连接期间（`get_client` 的 `defer_history_while()`；warmup 不算），历史加载器的 `.request_claude_history_index(defer_during_connect = TRUE)` 对 > 1 MiB 的 sidecar 读取或追加解析返回 `pending, deferred = TRUE`（首页显示 history-reading 并按 0.25 s 轮询），最长 `history_defer_connect_secs`（5 s）；reconcile 不推迟，内存里有效的索引直接用。sidecar 改为一次 `readBin()` + `unserialize()`（Lustre 冷缓存下比 `readRDS()` 快约 3 倍，压缩的旧文件仍走 readRDS）。门禁 `verify_cli_cold_connect.R`（假 CLI `claude_slow_init.py`，part 1 主循环心跳，part 2 无头浏览器）。

- **文档预览（0.5.9.9014，Plan 215，`R/document-preview.R`、`srcjs/document-preview.ts`、`components/assistant-ui/document-preview-ui.tsx`）**：Files 标签预览 .rtf/.docx/.doc/.pdf。
  `.file_preview_read(documents = TRUE)`（插件传）回 `kind = "document"` + `document {format, views}`（RTF 另带 content 供 Source），server 给 `document$id`（会话级授权，`.new_document_grants()`）；
  页面 `op = "document"`（documentId、view pdf/pages/html、page）→ 转换完成才回复（`kind = "document-view"`、url 或 content、pages、expectedPages）。需 `assistantUIServer(document_preview = TRUE)`，config `document_preview = {protocol, pdfjs}`。
  转换全部在 callr 子进程（`.aui_worker_run(tree = TRUE)`，退出唤醒，不轮询）：RTF 临时副本先 UTF-8 → `\uN?`（有 `\bin` 或不是合法 UTF-8 不动）再套团队修正（`\pagebb`、`\margb`），
  `soffice --headless -env:UserInstallation=<tempdir 私有 profile>`，RTF 必须 `--infilter="Rich Text Format"`；PNG 用 `pdftools::pdf_convert`（每次一页），HTML 用 `html:HTML (StarWriter):EmbedImages` 后 `.document_sanitize_html()`。
  `.document_converter()` 每进程一个：同时一个任务、队列 ≤ 4、相同任务共享、同一页面的新请求取代旧的（运行中的若无人等就取消）。缓存 storage key `document_cache`（`cache/documents/<key>/`，key = 路径+大小+mtime+转换器），≤ 500 MB / 200 份 LRU（子进程里淘汰）；> 50 MB 只给 Source。
  主循环只 stat 和读 meta.json（`.aui_timed`）。字节经会话 data object（`.new_document_store()`：每进程随机 token、只认本会话授权的 key、文件名只许 `document.pdf`/`page-N.png`、GET/HEAD）。
  PDF.js 6.5.438 放在 `inst/www/pdfjs/`（vite 构建时从 node_modules 复制，含 LICENSE），resource path `aui-pdfjs-<版本>`，首次打开文档时动态 import，不进 IIFE；升级时同时改 package.json 与 `.document_pdfjs_version`。
  v6 的 PDFDocumentProxy 没有 `destroy()`：释放用 loading task 的 `destroy()`（曾让卸载抛错进错误边界）。只画可见页 ±1；查找按页读 text content 并缓存，高亮是 text layer span 里的 `<mark>`；文字层 CSS 在 globals.css（`.aui-pdf-page`）。
  RTF 页数提示：PDF 页数 > `\page`+`\pagebb`+1 时横幅。门禁 `verify_document_preview.R`（本机即可，要 LibreOffice；装临时库）。
- **多文件 HTML 预览（0.5.9.9016，`R/html-preview.R`、`srcjs/html-preview.ts`、`components/assistant-ui/html-preview-ui.tsx`）**：`assistantUIServer(html_preview = TRUE)`（插件传；需 `file_preview_reader`，config `html_preview = {protocol: 1}`）。
  渲染的 HTML 文件回复带 `html` 挂载：经 `getShinyOption("server")$setStaticPath()` 原地提供所在文件夹（前缀 `aui-html-<i|t><哈希>-<进程随机>`，按文件夹+模式复用、不主动删除；**不用临时副本、不用 addResourcePath**），拿不到 server 或文件夹被拒时照旧 srcdoc。
  Isolated（默认）：iframe `sandbox="allow-scripts allow-forms allow-popups"`，响应头 CSP `sandbox …` + `Access-Control-Allow-Origin: *`（字体）+ no-store + no-referrer；Trusted（工具栏确认后，按文件夹存 `shared/html-trusted.json`，key `html_trust`）：无 sandbox、无 CSP sandbox 头。信任请求只认本会话给过的 `mountId`；Settings → Files 列表可删。
  **`excludeStaticPath()` 按原始路径匹配，`prefix/./.secret`、`prefix//.secret` 能绕过（实测），不要用它挡敏感文件**：有界扫描（5000 项、深 12）后只把整棵子树都安全的目录整体挂载，否则逐个挂安全子项；点开头、`.file_preview_sensitive()`、符号链接一律不挂。每次打开该文件夹的 HTML 重扫。家目录及其上级、`/`、凭据目录拒绝。
  页面 postMessage：只认 `event.source === iframe.contentWindow`，白名单 `aui:insert`（进输入框不发）/`aui:send`（确认框后经 `aui.thread().append`）/`aui:open-file`（项目相对路径），回 `aui:reply`。门禁 `verify_html_preview.R`（假站点 `tests/verify/fixtures/html_preview_site`）。
- **拆分大文件第 1–3 步（0.5.9.9017，纯移动，计划 `decouple-plan`）**：共享小文件 UI（`FileTypeTile`、`PreviewFileButton`、`usePreviewableFile`、`FilePreviewContext` 等）在 `components/assistant-ui/file-ui-common.tsx`（file-preview-ui.tsx 照旧再导出；file-context-menu / project-tab 从这里导入，不要再从 file-preview-ui 导入，否则回到循环导入）；runtime.ts 的 localStorage 读写在 `srcjs/runtime-storage.ts`、常量/超时/小类型在 `srcjs/runtime-constants.ts`；server.R 的 widget `config` 由 `R/server-config.R` 的 `.assistantui_server_config()` 生成（`usage_style` 传 server 的惰性 `match.arg(usage_style)`，`dir_listing`/`documents_on` 仍在 server.R 计算）。新的 config 字段加在该函数里。
- **拆分大文件第 4–5 步与 document 清理（0.5.9.9018，第 4–5 步纯移动）**：thread.tsx 的输入框上方状态面板（warming、service、checklist、rate limit）在 `components/assistant-ui/thread-status.tsx`，输入框底栏与发送组（项目路径、git、用量、Queue/Stop、`ShinyTimestamp`）在 `composer-footer.tsx`（thread.tsx 照旧再导出测试用的名字）；file-preview-ui.tsx 的 Files 标签状态在 `file-preview-store.ts`、本轮文件卡在 `turn-files-card.tsx`、行内文件/文件夹引用在 `inline-file-ref.tsx`、两者与 PathLine 共用的中间省略测宽在 `middle-ellipsis.ts`（file-preview-ui.tsx 照旧再导出）；`documents$close()` 并进 `teardown_session()`，server.R 只有一个 `session$onSessionEnded`（`test-cleanup.R` 检查），新的会话资源也在 teardown 里关。
- **任意格式文件引用与预览（0.5.9.9021，`srcjs/file-ref-candidate.ts`、`R/file-sniff.R`、`R/dataset-preview.R`、`dataset-preview-ui.tsx`、`binary-file-view.tsx`）**：行内代码含 `/` 或以 `~/` 开头即为文件候选（任意扩展名或无扩展名；拒绝 URL、通配符、`$`、`..`、`//`、以 `/` 结尾）；裸名仍用 `parseFileRef()` 白名单。`parseFileRef()` 本身不变（本轮文件卡的提及与 Bash 命令词仍只认已知扩展名）。预览按内容判断：`.file_sniff()` 读前 8 KB（一次 readBin，`.aui_timed`），只有 NUL 才算 Binary 视图；0.5.9.9022 起非 UTF-8 文本仍按文本显示，编码依次取 BOM（含 UTF-16）→ stringi 检测（置信度 ≥ 0.5 且为常见旧编码）→ 非 UTF-8 的本机编码 → latin1，整次预览读取用同一编码，页面显示 “Shown as <编码>”（非 UTF-8 的 CSV 只给源码）。`.sas7bdat`/`.xpt`（`.file_preview_read(datasets = TRUE)`，插件传）回 `kind = "dataset"`，主循环只查 haven 版本（读 DESCRIPTION，不加载）；页面 `op = "dataset"` → callr 子进程 haven 读前 200 行 / 500 列（`.new_dataset_reader()`，同页新请求取代旧的，不轮询）→ `kind = "dataset-view"`（values 按列，`I()` 防单行拆箱）。haven < 2.6.1 → binary + note。门禁 `verify_any_format_preview.R`。
- **门禁跟上 9001–9011 设计、审批结果可见（0.5.9.9023）**：停靠区里答完的主对话卡（非 `backgroundApproval`）在**结果到达时**按 9008 前的行为打开
  （`useToolCard` 的 `waitedInDock`；用户期间手动开/关过则不动；后台代理的卡保持关闭）；答的那一刻行高仍不变。停靠区里长请求（Edit diff、大 Write）
  在 45vh 内滚动，`.aui-approval-dock .aui-shiny-approval` sticky 贴底，Approve 始终可见。搜索跳转等页用“消息数 + 最早消息 id”判断页面已到
  （窗口滑动时消息数不变，原来只能等 30 s 超时才提示 “Match not in loaded history”）。门禁：审批一律在 `[data-slot=aui_approval_dock]` 里找/点，
  列表行找 `[data-approval-docked]`；排队消息查 `[data-slot=aui_queued_message_text]`；whitescreen 幽灵会话静默后 `page_end reason=silent`、
  `last_page open=0`；`verify_bounded_history` 翻到第一条（每次点击 1 个请求、窗口与 localStorage ≤ 240）；`verify_turn_files` 先等代理完成后
  CLI 自己的回合结束、引用位置稳定 2 s 再悬停（该回合运行时本轮卡片与 footer 隐藏，文字会移动）；`verify_long_task_lifecycle` 在 CLI 自己的后台回合运行时用 Queue 按钮排队 `AFTER_BACKGROUND`。

- **CLI 回合分隔线（0.5.9.9024，`R/cli-notice.R`、`srcjs/cli-notice.ts`、`components/assistant-ui/cli-notice-divider.tsx`）**：`.claude_msgs_to_thread()` 遇到 `<task-notification>` 合成 user 记录时，
  若上一轮已结束（尚无消息，或上条是以文字结尾的助手消息）就记下 summary（≤ 80 字符，解码 `&amp;` 等）/status/timestamp，挂到下一条助手消息的 `metadata.custom.cliNotice`（多条通知带 `count`）；
  原文从不发给页面，轮中途到达的通知不加。历史索引页（`.claude_index_convert_units()`）经 `.claude_index_notice_ids()` 把所选助手记录前未渲染、无 tool_result 的 user 记录作为依赖读入；
  `.read_claude_index_entries()` 只给 user 记录带 `timestamp`（索引 schema 不变，不重建 sidecar）。前端 `AssistantMessage` 顶部 `MessageCliNotice`（字符串选择器）画 `[data-slot=aui_cli_notice]`，
  是该行的一部分（消息窗口照常测量）；带 cliNotice 的消息在 `computeMessageRuns()` 里另起 “Tool ×N” 组（否则作为折叠成员被隐藏）。不改协议消息。门禁 `verify_cli_initiated_turns.R`。
- **拆分 runtime.ts 第 8–9 步（0.5.9.9025，纯移动）**：addon hook（copilot/claude-kiro 服务桥 `useServiceAddonBridges`、`useMemoryMonitorAddon`、`useDiagnosticsSettingsAddon`（设置 setter 作为参数传入）、`usePerformanceOrb`）在 `srcjs/runtime-addons.ts`，各自在原位置调用（effect 顺序不变）；`parseDiagnosticsLaunchConfig` 仍在 runtime.ts（manifest addon owner）。挂载 effect 里 usage/task/status/approval-queue/background-run/run-state/warming/console/commands/suggestions/服务状态/server-commands/IDE/workspace 的注册在 `srcjs/runtime-status-handlers.ts` 的 `registerStatusHandlers(bridge.current, deps)`：在同一 effect 原位置调用、函数开头一次解构 deps（不给每个回调加一层），`sendReady()` 仍最后；新的注册按顺序加在对应位置，不要拆成多个 effect。
- **默认 Auto-edit（0.5.9.9026，`R/addin-settings.R`）**：`.addin_settings_defaults()$defaultPermissionMode` 为 `acceptEdits`；`.addin_settings_follow_default()` 里的字段在 revision 0（用户从未写过，含旧 rds 迁移候选写入的旧默认）时一律取当前默认，revision ≥ 1 的用户选择（含 Manual）保留；不加设置字段。Kiro 不变。
- **拆分 runtime.ts 第 10–11 步（0.5.9.9027，纯移动）**：挂载 effect 里的 `:action-result` 处理在 `srcjs/runtime-action-results.ts`（`registerActionResultHandler`），`:working-dir`/`:git-branch`/`:projects`/`:proactive-messages` 注册/`:sessions` 在 `srcjs/runtime-session-handlers.ts`（`registerSessionHandlers`），`:load-thread` 在 `srcjs/runtime-history.ts`（`registerLoadThreadHandler`）；做法同第 9 步（同一 effect 原位置调用、deps 开头解构一次、`sendReady()` 最后），改这些处理时改对应文件。
- **拆分 server.R 第 12–13 步（0.5.9.9028，纯移动）**：warmup 队列在 `R/server-warmup.R` 的 `.new_warmup_pump()`（状态在构造函数环境里，外部只经 `current_thread()`/`state()` 读；server.R 保留 `_warmup`/`_prewarm` observer，并 `cancel_warmup <- warmup$cancel` 重绑早先的占位，teardown 调 `warmup$close()`）；审批 resolver、已关闭线程与 `_tool_approval` observer 在 `R/server-approvals.R` 的 `.new_approval_registry()`（`is_finalized` 是读 `session_finalized` 的函数；server.R 保留 `approval_resolvers <- approvals$resolvers_env` 与本地 `cancel_pending_approvals` 包装，test-cleanup.R 要求 teardown 里有该字面调用）。
- **拆分 thread.tsx 第 14 步与 file-preview-ui.tsx 第 17 步（0.5.9.9029，纯移动）**：ThreadRoot 的跟随滚动纯函数在 `thread-follow.ts`，refs、scroll-spy 状态与两个 `useLayoutEffect` 在 `use-thread-follow.ts` 的 `useThreadFollow()`（在 ThreadRoot 原位置调用，hook 顺序不变；视口事件处理以 `viewportHandlers` 展开到 Viewport）；thread.tsx 照旧再导出 `selectActiveQuestionIndex` 等。file-preview-ui.tsx 只留 `FilesTab`（含按结果分派视图：HTML/文档/数据集/二进制）；`CodeLines`/`DiffLines`/`HtmlFrame`/`MarkdownView`/`ImageView`/`CsvGrid`/`SourceView` 在 `file-viewers.tsx`，`PathLine` 在 `path-line.tsx`（用 `middle-ellipsis.ts`），文件夹列表与 Back 按钮在 `dir-list-view.tsx`。
- **拆分 runtime.ts 第 15 步与 server.R 第 18 步（0.5.9.9030，纯移动）**：每次 run 的回调对象在 `srcjs/runtime-run-callbacks.ts` 的 `createRunCallbacks(ctx)`（startRun 原位置每 run 调一次、ctx 开头解构一次，onChunk 等逐 token 回调直接读同样的 ref，不要再包一层或每 token 建对象；登记、`isLatestRun`、settle 兜底仍在 startRun），工具回调在 `srcjs/runtime-tool-callbacks.ts` 的 `makeToolCallbacks(threadId, deps)`（run 与后台工具路径共用）；server.R 的文件类输入（reveal/open file、文件引用确认队列、Files 预览含 list/document/dataset/page、Project 标签、turn files、task output）在 `R/server-file-inputs.R` 的 `.bind_file_inputs()`（原位置调用，`is_finalized` 读 `session_finalized`；teardown 在 finalized 判断前调 `cancel_turn_files()`、之后调一次 `close()`（含 `documents$close()`），绑定函数不注册 onSessionEnded；Run in Console 仍在 server.R）。
- **拆分 server.R 第 16 步（0.5.9.9031，纯移动）**：每次 run 的回调（`on_chunk`/`on_done`/工具事件/proactive/usage/task/warming/state 等）在 `R/server-callbacks.R` 的 `.new_run_callbacks(ctx, thread_id, run_id, project, queued_ms)`；server.R 每会话建一次 `callback_ctx` 环境（只放会话级、从不重绑的对象，`session_finalized` 经 `is_finalized()` 读），`make_callbacks()` 是一行包装（公开 `send_tool_call/send_tool_result` 与 `execute_run` 不变）。构造时把 ctx 成员绑成局部变量一次，逐 chunk 回调不经 `ctx$` 查找、不加调用层；`<<-` 改写的值不要放进 ctx（用函数读），每 run 的值只作参数。

> **0.5.8（2026-12）起**：以文件开头“⚡ 2026-12-01 增补”一节为准，它覆盖到 0.5.8 的全部改动；下面这一节停在 2026-07-21，只作历史参考。

## ⚡ 最新状态（截至 2026-07-21）—— 先读这节，历史小节数字可能滞后

> 本文档后半是**逐批次 changelog**（保留作历史）。若与本节冲突，**以本节 + `package.json` + `tests/` 为准**。
> 操作流程与硬约束见 **[AGENTS.md](./AGENTS.md) Rule #0**（codegraph sync → 双图探索 → 写 plan → 自审5遍 → 测试先行 → 无头浏览器验证）。

**当前 UI 栈（重要）**：已从 `@assistant-ui/react-ui` 的预制 `Thread` 迁移到**本仓自建组件树**
`srcjs/components/assistant-ui/*`（`thread.tsx`、`composer-input.tsx` 基于 Lexical、`thread-list.tsx`、
`shiny-tool-fallback.tsx` 等）。`srcjs/AssistantUI.legacy.tsx` 是**死代码**，live 树**不 import 它**
（CI 硬约束：`srcjs` 内不得出现 legacy import）。

**关键依赖实际版本（截至 9031，以 package.json 为准）**：`@assistant-ui/react` 0.15.38（core 0.3.38 / store 0.3.25 / tap 0.9.27）、`react-lexical` 0.2.25、
`react-markdown` 0.14.26、`react-generative-ui` 0.1.12、`react-devtools` 1.2.28、`@base-ui/react` 1.9.0、tailwindcss 4.3.5、
`lexical`/host peers 0.51.0、`react`/`react-dom` 19.2.7、`radix-ui` ^1.6.1、`vite` ^5.4.21、vitest 4.1.12。
构建为**单 IIFE**（`vite.config.mts` `lib.formats:["iife"]` +
`inlineDynamicImports:true`）→ **无法代码分割**，减体积只能靠 tree-shaking / 少 import 重物。

**测试规模**：JS **85 文件 / 979 用例**（9031）；R `testthat` **87 个 `test-*.R` / 3,538 断言**
（另有 1 个既有 On CRAN skip）。`tests/verify/` 有 40+ 真实 chromote 脚本（见下）。

**bundle 分析**：`npm run build` 产出 `inst/www/bundle-stats.html`（rollup-plugin-visualizer，gitignore）——
想评估体积先看它。曾用它当场抓出"误用 `@assistant-ui/react-syntax-highlighter` 工厂把 ~200 语言全内联使
bundle 翻倍"的回归；助手代码块高亮改用 `PrismLight` + 显式 `registerLanguage` 才回落。

**Claude addin 近期批次（均测试先行 + chromote 验证，见 `.claude/plans/08–11`）**：

| 能力 | R 接口 / 位置 | 前端 | 验证脚本 |
|---|---|---|---|
| 显式持久化 | `assistantUIServer(persistence=c("client","server","none"))`；addin 用 `server` | server/none 首帧不读写 localStorage | `verify_slash_context_history.R` |
| 历史分页 | `on_session_load(session_id,thread_id,send_thread,cursor,limit)` + LRU snapshot(≤3) | 初始最新50 + 向上加载/prepend去重 | `verify_slash_context_history.R` |
| 双阶段历史状态 | — | `Loading history…` / `Resuming Claude Code session…` | 同上 |
| Slash 菜单 + Tab | `commands`(skill,蓝chip) vs `action_items`(literal) | Tab 补全成 chip、Enter/点击执行；菜单高亮 scrollIntoView | 同上 |
| /context 精简 | `.format_context_usage` 仅摘要+分类表 | — | 同上（`test-context-usage.R`）|
| 工具卡默认折叠 | `toolHistoryDefaultOpen` | 历史大结果折叠、审批展开 | 同上 |
| 点击文件打开 | `assistantUIServer(on_open_file=)`；addin→`rstudioapi::navigateToFile` | 工具卡 `[data-open-file]` | `verify_openfile_reveal.R` |
| 编辑后揭示 | server `.new_edit_reveal_tracker` on_done flush | — | 同上（只揭示最近一次成功编辑）|
| 会话删除/归档(方案B) | `on_delete_session`(真删磁盘`delete_session`+确认) / `on_archive_session`(per-project rds 软隐藏,可恢复) | Delete→AlertDialog确认；归档区+Unarchive | `verify_delete_archive.R` |
| 助手代码块高亮 | — | `syntax-highlighter.tsx`(PrismLight+oneLight)接进 markdown | 同上 |
| 侧栏折叠 | — | `thread-sidebar.tsx`(折叠时消失、按钮移主面板)，localStorage 持久化(含 server 模式) | 同上 |
| workspace 索引 | `.addin_workspace_index_cached`(project+git HEAD 缓存, O(n²)→unique) | `@` 提及 | `verify_addin.R` |
| RStudio Viewer 输入框 | — | `composer-input.tsx` 挂载后写 inline 关键样式(Viewer 外部 CSS 失效兜底) | `verify_slash_context_history.R` |

**codegraph**：本仓与 `assistant-ui-src/`（上游源码 2600+ 文件）均已建索引，写码前 `codegraph query|explore|node`
双图查扩展点。`.codegraph/` 保持未跟踪。

---

## Architecture

```
R layer (htmlwidgets)          JS layer (React)
─────────────────────          ────────────────
assistantUIOutput()      →     HTMLWidgets.widget { name: "assistantUI" }
assistantUIServer()            useShinyRuntime(inputId)
  session$sendCustomMessage      ↔ Shiny.addCustomMessageHandler
  input[[input_id]]              ↔ Shiny.setInputValue
                                 AssistantRuntimeProvider
                                   └─ Thread (@assistant-ui/react-ui)
```

### Design decisions (why the code looks like this) — 2026-07-30

- **One integrated widget, not per-component Shiny UI.** Only `assistantUIOutput/Server/Page` are
  exposed (plus config/lifecycle helpers: `assistant_theme`, `make_claude_handler`,
  `assistant_tool_view`, `claude_addin`, session loaders/stores, `load_claude_skills`). The React
  UI primitives (button/dialog/thread/model-selector/tool-card…) are **internal** and deliberately
  NOT exposed as individual R components: the whole chat is one stateful React app (Zustand runtime)
  whose pieces share live state (streaming, thread list, approval queue, composer, usage). Decomposing
  them into R-level widgets would break that runtime, create a huge API surface bound to upstream
  internals, and force needless R↔JS round-trips. This mirrors **shinychat** (Posit), which likewise
  exposes one `chat_ui()` + module + server helpers (`chat_append/clear/…`) and keeps its Lit web
  components internal — the only standalone piece it factors out is `markdown_stream()` (streaming
  markdown outside a chat); we have no such need yet.
- **base-ui vs radix-ui.** `@base-ui/react` and `radix-ui` are two independent, competing headless
  libraries (base-ui uses floating-ui, not radix). Our vendored `@/components/ui/*` primitives are
  migrated to base-ui to match upstream `@assistant-ui/react` 0.15.1's `ui/` layer, and **no srcjs
  file imports `radix-ui`** anymore. `radix-ui` remains a *dependency* only because
  `@assistant-ui/react` (the npm package) still uses it internally for its own primitives
  (ActionBarMore / ThreadListItemMore / AssistantModal / Composer) — same as upstream 0.15.1.
- **Kept shadcn scaffold.** ~18 unused self-drawn `@/components/ui/*` files (card/table/alert/…) are
  kept as a component toolbox; they carry no radix (not old-version debt) and tree-shake out of the
  bundle. The 27 *radix-based* scaffold files that upstream 0.15.1 does not ship were trimmed. When a
  new control is needed, pull the base-ui version (shadcn base-ui registry / `@base-ui/react`) rather
  than restoring a radix copy.

### Key files

```
R/
  assistantUI.R       # assistantUIOutput() + renderAssistantUI()
  server.R            # assistantUIServer() — Shiny module, streaming logic
srcjs/
  index.tsx           # HTMLWidgets.widget registration
  AssistantUI.tsx     # Root React component (RuntimeProvider + Thread)
  runtime.ts          # useShinyRuntime() — ExternalStoreRuntime adapter
  bridge.ts           # createShinyBridge() — sendCustomMessage / setInputValue
inst/
  www/
    shinyAssistantUI.js   # compiled IIFE bundle (committed, pre-built)
    style.css             # compiled CSS (committed, pre-built)
  htmlwidgets/
    assistantUI.yaml      # htmlwidgets dependency declaration
```

### Communication protocol

| Direction | Mechanism | Message type |
|---|---|---|
| User → R | `Shiny.setInputValue(inputId, {text, attachments, ts})` | `input[[input_id]]` |
| R → React (stream) | `session$sendCustomMessage("ns:chunk", list(text=...))` | token append |
| R → React (done) | `session$sendCustomMessage("ns:done", list())` | finalize message |
| R → React (error) | `session$sendCustomMessage("ns:error", list(message=...))` | error display |

The `inputId` passed to the widget is `session$ns(paste0(id, "_input"))`, so multi-instance module isolation is automatic.

### JS dependencies

All npm deps are **local** to the project (not global). The compiled bundle is self-contained — no npm required by end users.

Key packages:
- `@assistant-ui/react` 0.14.7 — runtime + primitives（0.14.x 新增 `useToolArgsStatus`、`MessagePrimitive.Unstable_PartsGroupedByParentId`、ChainOfThought 原语、Voice session）
- `@assistant-ui/react-ui` 0.2.1 — pre-styled `Thread` component
- `@assistant-ui/react-markdown` 0.14.0 — Markdown primitive
- `@assistant-ui/react-lexical` 0.2.0 — Lexical 富文本输入 + directive chip
- `@assistant-ui/react-syntax-highlighter` 0.14.0 — 代码高亮工厂
- `@assistant-ui/core` — `AssistantRuntimeProvider`, `ThreadMessageLike`
- `vite` 5.x (Node 18 compatible, **not** latest which needs Node 20+)
- `@vitejs/plugin-react` 4.x (compatible with vite 5)

### Version constraints

构建用 Node 24（`~/.nvm/versions/node/v24.15.0`）。Vite 仍固定 5.x：升 Vite 6/7 属于大版本，需单独立项并跑全量门禁，不随常规依赖升级：
```json
"vite": "^5.4.21",
"@vitejs/plugin-react": "^4.7.0"
```

### Import paths (non-obvious)

```typescript
// AssistantRuntimeProvider is NOT in @assistant-ui/react main index
import { AssistantRuntimeProvider } from "@assistant-ui/core/react";

// Thread pre-styled component
import { Thread } from "@assistant-ui/react-ui";

// CSS (subpath export, not dist/ path)
import "@assistant-ui/react-ui/styles/index.css";

// ExternalStoreRuntime IS in main index
import { useExternalStoreRuntime } from "@assistant-ui/react";
```

## Build

```bash
npm run build   # outputs inst/www/shinyAssistantUI.js + style.css
npm run dev     # watch mode
```

Commit the compiled `inst/www/` files and generated `inst/htmlwidgets/assistantUI.yaml` cache version from `DESCRIPTION` — end users must not need npm or receive stale assets.

### ⚠️ 改完 R 或 JS 必须 `R CMD INSTALL .` 再测(否则测的是旧包)

示例 app 和验证脚本都用 `library(shinyAssistantUI)` 启动 —— 它加载**已安装**的包
(`~/R/.../library/shinyAssistantUI`,字节码 .rdb),**不是**开发树源码。所以:

- 改 **R**(`R/*.R`)后:`npm run build` 不够,必须重装。
- 改 **JS**(`srcjs/*`)后:`npm run build` 只更新**开发树** `inst/www/`,已安装包的 `www/`
  仍是旧的 —— htmlwidget 经 `system.file("www", package=...)` 从**已安装**位置取 JS,
  所以浏览器拿到的还是旧 bundle。也必须重装。

```bash
npm run build                                        # 先编 JS 到 inst/www/
R CMD INSTALL --no-multiarch --with-keep.source .    # 再把 R + inst/www/ 一起装进库
```

顺序:**先 build 再 install**(install 会把 `inst/www/` 拷进已安装包)。
`devtools::load_all(".")` 只对**当前** R 进程生效,对 `callr::r_bg` 起的示例 app **无效**
(那是独立进程,走 `library()` 读已安装包)。

### R 库安装与发布通道（强制门禁）

共享库写作 `$AUI_DEV_LIB`（Dev）、`$AUI_SHARED_LIB`（稳定）；真实路径见本地 `.claude/local-paths.md`（不进 git），装共享库前先读它。

1. **日常开发/验证默认只安装到当前用户 Home 库**（不传 `--library`）：
   `R CMD INSTALL --no-multiarch --with-keep.source .`。浏览器门禁也先验证这个安装。
2. **Dev 共享库仅用于用户测试**：只有用户明确表示需要让体验用户测试时，才安装到
   `$AUI_DEV_LIB`。安装命令必须显式带
   `--library=$AUI_DEV_LIB`，并验证
   `find.package("shinyAssistantUI")` 命中该目录。
3. **稳定共享库是受保护发布目标**：
   `$AUI_SHARED_LIB`。每一次写入前都必须向用户
   单独说明将发布到大多数用户使用的稳定通道，并取得谨慎、明确的当次确认；不得因为已获 Dev
   安装许可而推定稳定发布许可。
4. 安装 Dev 或稳定共享库时不得覆盖或清理另一通道；发布后记录目标路径、包版本和安装时间。

血泪教训:曾因忘记重装,连续多轮验证跑的都是昨天的旧包,`get_server_info`/`on_task`
等新代码"没生效"排查半天。改完即装。

## 测试

**本机测试不得连到真实 IDE**：RStudio 终端里起的 R 继承 IPC 变量，`rstudioapi::isAvailable(child_ok = TRUE)` 会为 TRUE，测试里的 `navigateToFile()`/`filesPaneNavigate()` 会真的弹到用户 IDE。单元测试靠 `tests/testthat/setup-isolate-ide.R`，`tests/verify/` 靠 `ide_isolation.R`；本机直接跑 R 时先 `env -u RSTUDIO -u RS_RPOSTBACK_PATH -u RSTUDIOAPI_IPC_REQUESTS_FILE -u RSTUDIOAPI_IPC_RESPONSE_FILE -u RSTUDIOAPI_IPC_SHARED_SECRET -u RSTUDIO_SESSION_STREAM -u RSTUDIO_WORKBENCH_JOB -u RS_SERVER_ADDRESS -u RS_SESSION_RPC_COOKIE -u PWB_SESSION_RUNTIME_DIR`。需要 IDE 的测试用 mock。

纯逻辑抽到独立模块（无 React/DOM 强耦合）：`srcjs/helpers.ts`（纯函数）、`srcjs/error-boundary.tsx`（ErrorBoundary class）。bridge.ts 用全局 `Shiny`，mock 即可测。

```bash
npx vitest run    # 全部 JS 测试（92 用例，5 文件）
```
```r
# R helper 测试（tests/testthat/test-helpers.R，13 测试）
devtools::load_all("."); testthat::test_dir("tests/testthat")
```

- **`helpers.test.ts`（43 用例）**：`expandSlashCommands`（前缀冲突）、`safeUrl`（XSS 白名单）、`markStaleToolCalls`、`stripAttachmentData`、`extractAttachments`、`preprocessStreamingMarkdown`、`detectSlashTrigger`、`storageKey`、`makeThreadId`、`applyEdit`（onEdit 截断三分支：null/命中/找不到）
- **`bridge.test.ts`（13 用例）**：多线程路由、缺 threadId 不串台 + warn、setRunCallbacks 隔离、多 widget inputId 隔离、sessions 缓冲回放、出站消息。mock `globalThis.Shiny`
- **`dom.test.tsx`（8 用例，jsdom）**：`createRemovalWatcher`（el 移除触发 unmount、disconnect、无父节点）、`ErrorBoundary`（抛错降级、resetKey 恢复/不误恢复）。文件顶部 `// @vitest-environment jsdom`
- **`runtime.test.tsx`（12 用例，jsdom）**：`useShinyRuntime` hook 集成测试。renderHook + mock `globalThis.Shiny`（捕获 handler + 记录 setInputValue）+ 真实 `useExternalStoreRuntime`。用 `fireR(type, data)` 模拟 R 回消息。覆盖：onNew 基本流、chunk 累积、done 落盘、onError、thinking 累积、tool 流式三段（start/delta/result）、ellmer 整包 tool-call、多线程隔离、多 tab storage 守卫（active 不覆盖 + 非活动同步）、跨线程 run 收尾隔离（切线程后旧线程 done 不清当前 running）。状态读 `runtime.thread.getState().messages` + localStorage
- **`approval-registry.test.ts`（9 用例）**：`srcjs/approval-registry.ts`（从 AssistantUI.tsx 抽出的审批 handler 注册表）。覆盖多 widget 隔离 HIGH 修复核心：按 inputId 路由、后注册 widget 不覆盖前者（修复前单例串台根因）、卸载只删自己不误清他者、多 widget 缺 inputId 返回 null 不猜不串台、单 widget fallback、重注册更新
- **R 覆盖**：`.attachment_text_sections`、`.claude_msgs_to_thread`
- `vitest.config.ts`：`include: srcjs/**/*.test.{ts,tsx}` + react plugin。**必须限定 include**——否则抓到 node_modules 里 @assistant-ui 源码自带测试（需 jsdom）报错
- **测试踩坑**：jsdom 的 `StorageEvent` dispatch **不会自动改 localStorage**——测多 tab 同步需先 `localStorage.setItem` 再 dispatch（否则 `loadMessages` 读空值，测试假阳性）
- **`runSeqRef`/`isLatestRun` 守卫的真实作用域**：bridge 的 `callbacksMap` 每线程只存最新 callbacks，R 消息经 `routeCallback` 总走最新——所以"同线程旧 run 的 done"在此模型下**不可构造**（能被调到的 onDone 必是最新 run 的）。守卫真正防的是**跨线程** stale：切线程后旧线程 handler 的 done 到达，靠 `currentThreadIdRef===threadId` 不误清当前线程 running。测试按此有效场景写
- **仍未单测**：`parseInline`（返回 JSX，纯渲染）、index.tsx factory 的 HTMLWidgets 胶水（纯逻辑已抽到 helpers/error-boundary 单测）。审批**逻辑**已单测（approval-registry），`examples/13_dual_widget_approval.R` 供 UI 视觉确认
- `node_modules/v18` 路径已失效，`package.json` scripts 改用 `vite build`（继承 nvm Node 24）

## 浏览器端到端验证（chromote/CDP，真实无头 Chromium）

`shiny::testServer()` 跑不出浏览器专属故障（async promise、reactive flush、Lexical
contenteditable、web-component 时序）。用 `chromote` 驱动真实无头 Chromium，读 DOM 真值断言。
脚本在 `tests/verify/`（已 `.Rbuildignore` 排除，不参与 R CMD check）。
**一键发布检查**在 `tools/release-check/release-check.sh <ref> [--quick]`（Workbench Pod 上跑单元测试 + 门禁，
路径全部来自环境变量，见 `tools/release-check/common.sh` 开头；`.claude/skills/shinyassistantui-verify/scripts/release-check/release-check.sh`
是转调它的薄包装）。完整检查默认 4 个门禁 Pod × 2 lane（`--gate-pods n`），门禁按最近 3 次完整检查的首轮用时中位数
分配（最长的 4 个与 load-sensitive 分散到不同 Pod）；重跑一波在门禁 Pod 结束后就开始，不等 R CMD check。
中间检查用 `--changed [--base <ref>]`：单元测试 + `smoke-gates.txt` 核心门禁 + `tools/release-check/gate-map.tsv`
（glob → 门禁）列出的门禁；默认 base 为最近一次 PASS 且是祖先的完整检查，否则 origin/dev；改动文件未登记或映射为 ALL
时自动转完整检查。**新增源文件要在 gate-map.tsv 登记**；发布候选必须跑完整检查。

```r
Rscript tests/verify/verify_e2e.R       # 15 项:流式/thinking/工具卡/sub-agent 层级/建议/附件/侧边栏
Rscript tests/verify/verify_approval.R  # 5 项:审批卡片→点 Yes→R 异步收到→回 result→后续文本
```

- **驱动方式**：`callr::r_bg` 后台起 app（固定端口）→ `ChromoteSession$new()` → 聚焦
  contenteditable（`inputId=chat_input`）→ CDP `Input$insertText` 输入 + `dispatchKeyEvent`
  Enter 提交 → `Runtime$evaluate` 读 DOM。**必须走 composer 提交**（`onNew` 才注册 startRun
  callbacks；直接 `setInputValue` 会因无 callbacks 丢弃 R 回消息）。
- **D2 断言**：`[data-tool-depth]` / `[data-parent-tool-call-id]` 属性；实测 depth map
  `[{d:0,p:null},{d:1,p:parent-1},{d:1,p:parent-1},{d:2,p:child-2}]`。
- 每次 navigate / click 后 `Sys.sleep()`（CDP 异步 + WebSocket 往返非即时）。用完
  `b$close(); proc$kill()` 防端口泄漏。

## R package

```r
devtools::load_all()   # load for dev
devtools::check()      # CRAN checks
devtools::build()      # build tarball
```

`.Rbuildignore` excludes `node_modules/`, `srcjs/`, `package.json`, `vite.config.ts`, `examples/`.

## Gotchas

### Slash action chip 的尾随分隔符（Plan 153）

`TrailingSpacePlugin` 对新建且处于行尾的 directive 统一补空格，包括 `slash-action`。
不要恢复 `4cc7e42` 的 action 裸 chip 特例：react-lexical 0.2.14 同步真实光标后，
裸 `/compact` 会重新进入 slash trigger 范围，使 Tab 补全后的菜单不关闭。
空格不是 chip 标签的一部分；`matchSlashAction()` 的 trim 保持独立命令的本地路由，
带参数的 `/compact focus on tests` 仍传给后端。保留 created-only 处理，不在用户
主动删除分隔符时反复补写，也不通过强制关闭菜单掩盖光标与文本不一致。

### 历史侧栏搜索与目录覆盖（Plan 151）

`thread-search.ts` 只索引已加载会话标题和已有 `custom.preview`，按 NFKC、
大小写无关的字面子串匹配；不读取正文、不临时生成摘要、不逐键请求 R。
Claude SDK 的首条提问预览约 200 字，`sessionsToWorkspaceThreads()` 必须保留它。
普通/Workspace addin 列举元数据时显式 `limit=NULL`，避免漏掉第 100 条之后的会话；
公开 `list_claude_sessions()` 的默认值仍是 100，调用方可显式传 `NULL`。

渲染先按完整元数据筛选，再分页（首批 100）。`ItemByIndex` 必须使用原运行时索引，
不能用筛选后数组的下标。Workspace 搜索仅临时展开匹配项目，清除后恢复用户的
折叠选择；搜索全局分页不能按项目叠加成无限量 DOM。`verify_history_search.R`
用 2,001 条合成元数据、双实例、历史工具恢复和三轮有/无预览对照验收。

会话目录接收路径不再逐条格式化 `createdAt` 到无消费者的 `sessionDates`。
该旧缓存曾在启动补发目录时占用主线程并触发 GC，拖慢搜索首键；日期分组仍使用
运行时的 `lastMessageAt`。保留 sessions-ready 补发协议，不通过推迟可输入时机掩盖开销。
相同目录快照复用已有 thread/custom、项目顺序和消息表引用，避免握手补发再次
刷新整个列表；真实标题、预览、归档、项目或顺序变化仍按服务端快照更新。

**OPT-008（Plan 182）跳到命中消息**：搜索中点击命中项只记录跳转请求（`srcjs/message-jump.ts`），
会话打开后在已加载页里按同一归一化找最新的文本命中；找不到才经现有 Load older 通道最多再取 4 页，
仍无则显示 “Match not in loaded history”。命中行由 `MessageWindow` 固定、滚到视口 25%、复用 OPT-001
`openEnd` 打开该轮 footer 并高亮 2.5 s。不为搜索新增任何 R 请求或正文索引。门禁 `verify_history_jump.R`。

### 网页链接与按钮主色分离（Plan 152）

助手/工具 Markdown 和 URL 参数使用 `.aui-web-link[href]`，在 `.aui-root` 内
应用 `--aui-link-color` / `--aui-link-hover-color`：浅色 `#2563EB` / `#1D4ED8`，
深色 `#60A5FA` / `#93C5FD`。保留下划线及键盘焦点，不能重新绑定灰阶 `--primary`，
也不能全局改宿主的 `a`。无有效 `href` 的文本不使用链接色；本地文件引用保持自身确认协议。
`verify_theme.R` 检查实际颜色与对比度、紫色按钮与蓝色链接隔离、系统主题切换和历史恢复。

### 文件确认调度与首击回执（Plan 150）

R 的 file-reference queue 每次最多4条，并在调用之间检查8ms预算；后续用1ms
正延迟让出，至多1个owned timer。新请求退役旧工作，session teardown取消；
resolver在显式Shiny domain与isolate中执行，不能恢复整批32条同步lapply。
单次文件系统调用仍不可抢占，也可能超过8ms预算。

确认缓存重验时保留同scope的旧positive结果，明确negative才撤掉链接；不能把首次
未确认文件变成链接，也不能让旧request/thread/project回执操作新视图。
file-open v1回执按requestId/thread匹配；Opening等待真实回执，重复pending点击合并，
超时仅报告失败，不自动重放。旧无回执callback保留1500ms反馈。
显式点击传focus=TRUE并直接navigateToFile（同文件也定位/聚焦），自动edit reveal传
focus=FALSE才使用当前文件跳过逻辑。测试使用合成文件与IDE seam，不打开用户配置。

### 行内文件引用必须先确认（Plan 148）

文件扩展名只用于识别候选，不代表可以打开。`file-reference.ts` 仅订阅已挂载
行内引用，25ms 合批、每批最多32条、每 widget 至多1批在途；按 thread/project
隔离并缓存，未订阅项有界淘汰。历史替换、重开和前台结束失效相关缓存，禁止每次
render 扫盘或新增轮询。只有后端确认的引用有蓝底、虚线、button语义与点击处理；
未知/不存在/歧义引用保持灰色行内代码。

`assistantUIServer(file_reference_resolver=)` 为可选追加参数，配合 `on_open_file`
自动启用 v1 批量确认。addin 复用 `.addin_resolve_file_path`：显式 `~/` 先展开，
普通相对路径必须留在项目内，裸名仅查询已经热过的 workspace index，且必须唯一。
候选须为可读普通文件；不读取文件内容，不从 Bash 命令文本猜路径。
打开时再确认，文件被删除或 IDE 导航失败要通知，不能静默假装成功。
`verify_file_reference_confirmation.R` 在隔离 Home 与合成历史验证灰态、真实点击、
行号、批量与线程隔离，不读取用户实际配置文件。

### 会话内存口径与快照协议（Plan 147）

Performance Orb 的 `Plugin guard` 只说明插件进程 PSS/RSS，不代表整个 Session 健康。
`Raw total` 是含缓存的 cgroup 用量；工作集**估计**为 `current - inactive_file`，
缺失或 `inactive_file > current` 时显示 Unavailable，不能当成精确可分配预算。
`file` 包含 shmem，不应全部称为可立即回收缓存；dirty/writeback 分开展示。

独立 memory-monitor 协议默认 v4，严格 allowlist 的 `session` 保存 nullable
stat、PSI avg10、累计计数及采样间增量；旧 v2/v3 帧保持原形状。
增量窗口取真实 `cgroup_captured_at`，不是点击 Refresh 的间隔；快 RSS tick
复用缓存窗口，首样本、计数回退或时间缺失不能伪造零增量。只有明确的 `max`
表示 Unlimited；缺值与真实零分开。stat/PSI 沿用原有慢采样节奏，不新建轮询。
不改变 guard/admission/GC，也不修改 canonical diagnostics 日志 schema。
`verify_memory_breakdown.R` 用已安装 Home 包与小型假 cgroup 验证真实浏览器，
无需制造实际内存压力、执行清缓存或调用外部模型。

**OPT-007（Plan 181）CPU / 事件循环**：协议默认 **v5**，sample 增加 allowlist 的 `cpu` 对象
（cpu.stat 计数与按真实 `cpu_captured_at` 的差分、cpu.pressure avg10、`loopLagMs`/`loopLagMaxMs`、
`admission`）；v2–v4 形状不变。CPU 文件随现有 cgroup 慢采样读取，滞后探针是 guard 自身 tick 的到期偏差，
不新建定时器（分辨率即 guard 节奏）。CPU PSI 或滞后高时 `allows()` 只拒绝后台操作（warmup 等），
前台从不看 CPU；CPU/滞后字段不写入冻结的诊断日志。门禁 `verify_cpu_pressure.R`。

### 深色暂停、后端文案与窄工具条（Plan 186）

OPT-018：内置深色调色板不完整，`dark_mode` 的 TRUE/"auto" 暂时都解析为浅色（R `.aui_resolve_dark_mode()`
每会话警告一次；JS `resolveColorScheme()` 恒为 light）。`widget-theme.ts` 给挂载元素写
`data-bs-theme="light"` + `color-scheme: light`，`globals.css` base 层让 `.assistantUI/.aui-root` 自带
`color: var(--foreground)`——否则宿主 bslib 深色的浅色正文会继承进白底（实测对比 1.27）。调色板类与
Tailwind `dark:` 变体改为 widget 自有 `.aui-dark`，宿主 `.dark` 不再影响。恢复深色时只改 `resolveColorScheme()`。
OPT-019：用户可见的 agent 名走 `ui_capabilities$agent_label` → `useAgentLabel()`，缺省 "Claude"；
新增提到 agent 的文案不要硬编码 "Claude"。OPT-020：`ComposerAction` 是 `flex-wrap`，控件组 `display: contents`，
发送组 `ml-auto`；不要恢复 `justify-between` + 不换行（420 px 时互相压住）。门禁 `verify_ui_polish.R`。

### bslib 与 Tailwind 主色类

**间距类（9039）**：Bootstrap 的 `m*/p*-{3,4,5}`（含 `ms/me/ps/pe/mx/my/px/py`）与 Tailwind 同名但刻度不同（1/1.5/3rem vs 0.75/1/1.25rem）
且未分层 `!important`；`globals.css` 在 `.aui-root` 内统一 `revert-layer !important`，`ul/ol` 的 2rem 缩进与表单控件
`font-size/line-height: inherit` 也回退。0–2 档两者相同不处理。新写组件不必再为单个类打 `!important` 补丁。

Bootstrap 的 `.bg-primary` / `.text-primary` 使用未分层的 `!important`，会盖过
widget 的 `--primary`，使发送按钮和主色控件显示宿主主色。`globals.css`
只在 `.aui-root` 内用 `revert-layer !important` 回退这些声明，让 Tailwind 原有
普通、hover 和透明度样式继续生效；不要全局提高所有 utility 的优先级或硬编码主色。
`verify_theme.R` 用已安装包验证三个实例的实际颜色、宿主隔离、媒体主题切换与历史重载。
默认覆盖 bslib 页面；`AUI_THEME_HOST=standalone` 复核无 Bootstrap 的独立页面。

### useRef lazy initialization（关键）

**不要** 写 `useRef(sideEffectFn())`——参数在**每次 render** 都会被求值，即使 `useRef` 只用第一次的值。凡是初始化有副作用（注册 handler、创建连接等）的 ref，必须用懒初始化模式：

```typescript
// ❌ 错误：createShinyBridge 每次 render 都会被调用
const bridge = useRef(createShinyBridge(inputId));

// ✅ 正确：只在第一次调用
const bridge = useRef<ShinyBridge>(null!);
if (!bridge.current) bridge.current = createShinyBridge(inputId);
```

**背景**：这个错误曾导致一个难以定位的 bug。`createShinyBridge` 在每次 re-render 时都重新调用 `Shiny.addCustomMessageHandler`，把 Shiny 的 handler 替换成了新 bridge 的闭包（`currentCallbacks = null`）。`useRef` 仍然持有第一个 bridge，`setRunCallbacks` 也写入第一个 bridge，但 chunks 到达时触发的是最新 handler 的闭包——callbacks 为 null，消息被静默丢弃，表现为只有加载动画、没有回复。

### R 端接收 JS 消息的属性名用 camelCase

JS 通过 `Shiny.setInputValue` 发送 `{ threadId, text, ... }`，R 端用 `msg$threadId`（camelCase），**不是** `msg$thread_id`。Shiny 保留 JSON 属性名，不做任何大小写转换。

### @assistant-ui/tap 必须保持生产模式（Plan 135）

旧版 `tapEffectEvent` 的生产分支曾返回陈旧回调，导致 `@` 菜单键盘导航失效。
**当前安装版本已修复**：`useEffectEvent` 在生产模式也返回稳定包装函数，调用时读取最新 ref。
原先强制整个 tap 包 `isDevelopment = true` 的 Vite 补丁已移除；它会保留额外快照检查和开发模式重放，
增加长历史输入时的脚本成本，不能作为历史修复重新加回。

`srcjs/tap-production.test.ts` 在独立生产进程验证回调身份稳定、状态更新可见及无开发模式重放。
构建后仍需验证真实 `@`/slash 键盘行为。旧故障记录见 `.claude/docs/tap-production-bug.md`。

### 长历史的 store 事件上下文兼容（Plan 135 / 153）

`@assistant-ui/store` 0.3.11 的 `useAuiRoot` 每次更新创建新的
`{ clientRef, emit, destroySignal }` 事件上下文；所有消息的 ComposerClient 都订阅它，
使输入时连未挂载的历史消息资源也重新计算。仅减少 DOM 数量不能解决这部分脚本成本。
`vite.config.mts` 曾为此提供 `stabilizeAssistantStoreContext` 构建期转换。

**0.3.15 起上游已自行修复，本地补丁已移除。** 现在 `dist/useAui.js` 自带
`const tapContextValue = useMemo(() => ({ clientRef, emit: notifications.emit }),
[clientRef, notifications.emit])`，与原本地转换语义等价。不要因为读到旧 Plan 记录
就把补丁加回来：0.3.15 传给 provider 的是**变量**而非内联对象字面量，旧正则匹配数为 0，
恢复补丁只会让构建 fail-fast 中止。

`srcjs/assistant-store-context.test.ts` 现在是**不打任何补丁**的真实生产依赖行为门禁：
输入不重算 240 条不变历史（`typingRenders: 0`）、单条消息更新仅重算该条、内容和事件仍正确。
若上游日后退回“每次更新新建事件上下文”，该门禁会失败——它测行为而非代码形状，
比正则守卫更可靠。实际性能与交互仍以安装后的 Chromium 验收为准。

### 视口尺寸通知的布局反馈（Plan 145）

历史切换时，上游 `useOnResizeContent` 的同步 ResizeObserver 回调会驱动滚动/
at-bottom 状态与布局，可能产生 `ResizeObserver loop completed with undelivered notifications.`。
这种原生 ErrorEvent 不触发 CDP `Runtime.exceptionThrown` 或 `console.error`；
浏览器门禁还需直接监听 `window.error`，可复用 `tests/verify/window_error_capture.R`。

`vite.config.mts` 的 `deferAssistantViewportResize` 仅转换已核实的
`@assistant-ui/react/dist/utils/hooks/useOnResizeContent.js`：resize 通知合并到下一动画帧，
调用最新回调，卸载时取消待执行帧；MutationObserver 的即时处理与 style 过滤保持不变。
模块形状变化会显式中止构建，升级依赖时须复核。不要全局替换 ResizeObserver、
过滤告警或关闭滚动/虚拟化来替代修复，也不要修改上游目录或 `node_modules`。
`srcjs/assistant-viewport-resize.test.ts` 验证真实生产 hook 的调度与清理契约。

### useEffect 依赖数组与对象引用稳定性

`useEffect([objState])` 每次 render 都比较引用。若 setState 每次传新对象（即使值相同），effect 每次都触发。例如 `setSlashState({ query, offset })` 每次 keyup 创建新对象 → 触发重置焦点的 effect → 方向键焦点归零。

**修复**：用 functional update，值不变时返回 `prev`（同一引用）：

```typescript
setSlashState(prev => {
  if (prev && prev.query === next.query && prev.offset === next.offset) return prev;
  return next;
});
```

详见 `.claude/docs/react-useeffect-object-identity.md`。

### 工具结果卡片含 Shiny input/output 时的 DOM 操作顺序

若未来工具结果卡片内嵌入含 Shiny input/output 的 HTML（通过 `session$sendCustomMessage` 推送），JS 端插入 DOM 时**必须**按如下顺序操作，否则报 `"Duplicate binding for ID ..."` 错误：

```javascript
Shiny.unbindAll();
// DOM 操作（insertAdjacentHTML、append、replaceWith 等）
Shiny.initializeInputs();
Shiny.bindAll();
```

R 端如果发送的是 Shiny tag 对象（含依赖），必须先用 `htmltools::renderTags()` 打包：

```r
rendered <- htmltools::renderTags(my_shiny_tag)
session$sendCustomMessage("tool-result", list(
  html         = rendered$html,
  dependencies = rendered$dependencies
))
```

JS 端用 `Shiny.renderHtml(html, $([]), dependencies).html` 解析后再插入 DOM。

**纯静态 HTML**（无 Shiny input/output）不需要此序列，直接 `innerHTML` 即可。

### Claude 前台协程必须保持小而纯编排（Plan 138 / 140）

Shiny 默认深层异步栈会在 promise 订阅时捕获 coro 生成的状态机调用。
不要把消息解析、工具处理等大函数定义塞回 `coro::async()` 的函数体内，
即使只是内部嵌套一个普通 helper，AST 仍会进入状态机。
`make_claude_handler()` 的同步状态位于兄弟闭包 `new_foreground_turn()`；
async 只编排模型切换、warming、consumer acquire、单次 foreground pump await 与 reconcile。
前台沿用单 owner coordinator，每批最多 32 条/8ms，审批与 Result 立即停止；
`.claude_foreground_pump()` 用一个完成 promise 和至多一个待执行 timer，
空队列等 50ms、缓冲未空时让出后立即继续。审批暂停聊天分发；
同一个 owner/timer 每秒接收控制 ACK、Task 状态和失活信号，不得另起 reader。
不要恢复每次 idle 都 `coro::await` 的热循环、逐消息固定 10ms 等待，
也不要通过全局关闭 `shiny.deepstacktrace`/JIT 掩盖回归。
当前 promises 无公开的 domain getter；内部 getter 的签名与 domain 形状有显式兼容检查，
升级后若不兼容必须复核，不能静默丢失 Shiny 上下文。usage publisher 只捕获已求值小快照；
默认 owner fallback 在兄弟 dispatcher 作用域创建，不能重新捕获已完成 turn。
`later::later()` 返回的是绑定 owning loop 的取消函数；取消时调用它本身，
不要传给内部 `later:::cancel(callback_id_s, loop_id)`。公共 `.cancel_later_timer()`
与 pump 都使用该契约，非法 handle/取消异常不得伪装成成功。
`verify_handler_performance.R` 用真实安装包、默认深栈与本地 SDK peer 检查内存和时延，
`verify_foreground_pump.R` 覆盖 60/120 秒慢流、长静默及迟到/不回复 usage，
`verify_handler_protocol.R` 覆盖历史工具、审批、Stop 和线程隔离；不再用 AST 克隆替换 handler。

### Claude 长任务与终态恢复（Plan 142）

120 秒是后台静默提示阈值，不是健康 CLI、工具或审批的总时长上限。
parented Agent 消息不打开顶层 owner。取消/失败先 drain 已有 Result；
超时未确认、死亡或 compact 失去终态则退役旧连接，不能交给下一轮复用，
也不能自动重放可能已执行的工具。cleanup/delete 会立即退役并结算等待者；
配置重连等待活跃后台 Task，不能只看前台 `active_turns`。

后台审批仅沿结构化调用及活跃 Task 的父链登记，终态撤权；过期 promise
的 cancel 只移除自己的 Shiny resolver，迟到决策不得操作新连接。
审批的浏览器身份使用稳定 `ui_owner`，不能把同一浏览器的历史刷新
（更新 `ui_generation`）当成换 owner。history/proactive 两个替换入口共用
`mergePendingUiMessages()` 保留未回答审批与尚未结算的客户端动作回执；
审批部分复用 `mergePendingApprovals()`；提交决策写 `approvalResult`，
真实执行结果仍由 SDK 的 UserMessage ToolResult 回传，不能用批准代替完成。
暴露 `attach_ui_owner` 的 handler 包装器即使只声明 `...`，server 也必须
透传同一 `ui_owner`，否则前台 legacy owner 与历史 owner 会互相替换。
history-only callbacks 同样携带当前 browser 的 `wait_for_approval`（run 为
NULL）；否则历史重开之后才到达的新后台审批会被误判为没有交互通道。
新浏览器尚未发送时，bridge 只为明确已知 threadId 的无 runId 工具事件
使用独立后台回调，不污染普通 run map/legacy fallback。实际工具更新复用
`makeToolCallbacks()`，不能创建伪 run。新 history owner 清旧浏览器 runId
并失效旧同步 job，已确认的前台来源标记与浏览器因果 ID 分开保存。
Task Stop 使用 SDK `stop_task_async()`：ACK 不是终态，失败/未确认可重试。
必须配套 ClaudeAgentSDK `>= 0.2.5.9001`，升级后重启既有 Job。

终态转录的短等待与最多 30 秒补读分离；首个已变化的 user-only 快照
不代表完整答复已落盘。`reconcile()` 先 force 跨 timer 参数，完成通知后
置空回调，`consumer_guard()` 在兄弟作用域捕获轻量 record，
不能因补读重新留住整个 foreground turn。新轮次/连接代际失效旧补读。
错误轮次可恢复权威回复但保留错误；本地取消和发送失败不准被旧快照覆盖。
`verify_long_task_lifecycle.R` 是真实 SDK/JSONL/Chromium 长任务门禁，
覆盖活跃审批时的历史分页，以及完整 browser reload 后才到达的新审批和结果；
后者不能先发伪前台消息来注册回调。`smoke` 模式不能代替 125 秒验收。

`/compact` 会先同步权威历史，再发送完成回执。history/proactive 替换前必须
按 thread 快照尚未结算的 ack ID，并保留相应反馈卡；不能等 React state updater
运行时才读 registry（同批终态可能已删请求）。只保留 ack，不保留本地动作 user
气泡，避免重复 SDK 历史中的 `/compact`。终态后下一次权威替换正常清理临时反馈。
`verify_long_task_lifecycle.R` 的 `AUI_LONG_TASK_MODE=controls` 用本地协议模拟端
覆盖模型 ACK/拒绝、权限、context、compact 完成反馈及真实历史重载，不调用外部模型。

### 历史会话异步冷连接（Plan 143）

前台通过 SDK `connect_async()` 等待一次初始化 promise；不要在已有会话流式输出时
重新调用阻塞的 `client$connect()`，也不要用嵌套 `later::run_now()` 假装异步。
初始化只有自己的单个 timer/reader，完成后才交给原 coordinator。
`pending_connections` 按 thread 保存取消句柄；取消初始化不发送 prompt、不进入普通
resume 失败的 fresh fallback。真实 SDK 的能力检查必须包含 `connect_async()`；
内部同步 fake client 仅用于原有无网络测试 seam，不能给旧生产 SDK 静默降级。
`verify_addin_session_independence.R` 用真实安装 addin、SDK、Chromium 和隔离历史，
让第二 CLI 延迟 3 秒初始化，检查第一会话流和 host heartbeat 不出现同等暂停。
`AUI_INDEPENDENCE_MODE=cancel` 还检查初始化中 Stop、无 prompt、无孤儿进程和再次恢复。

### ellmer / codeagent 的调度与清理（Plan 141）

codeagent 本地适配器的同步逻辑放在普通 `new_turn()` 闭包，外层只做小协程编排；
上游 codeagent 的 `codeagent_stream_async()` 也需使用共享小 driver，不能只更新本包。
保留 JIT、深栈与 Shield/citation 全段扫描/渲染语义；不能靠关掉保护来缩短首块时间。
ellmer 与上游 codeagent 用普通 promise callback 推进真实 iterator，外层协程只等待一次，
不要改成固定空轮询；`finally` 必须等待 iterator 的异步 `close`，不能先释放本轮引用。
标准 promise domain 传播须保留。两者都在异常安全的退出路径解除 current 回调。
ellmer handler 可被多个 session 复用，因此关闭时取消 server 自己的
`cancel_fns`，不能全局清空聊天缓存。
remote 已是单完成 promise：每批最多 32 事件/8ms，保留原 40ms idle 间隔；
完整 raw JSONL frame 才解码，双向 UTF-8 半帧必须保留。审批 promise 暂停分发，
但继续轻量检查 worker 存活。关闭/错误只结算一次，失效句柄不能复用。
worker 主循环用 `later::run_now()` 的工作信号；仅回调和命令都无工作时短暂 sleep，
不能恢复每轮固定 10ms sleep，否则 promise 链会把快流节流成数十秒。
`verify_codeagent_latency.R` 验默认 JIT 的真实安装组合，
`verify_backend_handlers.R` 用本地 SSE peer 驱动真实后端与 Chromium，不读取模型凭据。
200 片段快流门禁还未全部通过：最小公开 ellmer 通路也有同样的依赖内部开销，
不能把外层 driver 变小或合成首块改善写成全负载性能已解决；`ellmer-direct`
仅用于定位边界，不能代替实际 handler 验收。

### CRITICAL: coro::async 内禁止 if-as-expression 赋值

**不要** 在 `coro::async(function() { ... })` 函数体内用 `x <- if (cond) a else b`：

```r
# ❌ 报错：Can't assign the result of a if expression.
full_message <- if (nzchar(text_sections)) paste0(text_sections, "\n\n", message) else message

# ✅ 正确：改用普通 if 语句
full_message <- message
if (nzchar(text_sections)) full_message <- paste0(text_sections, "\n\n", message)
```

coro 的 AST 转换器不支持 if 表达式作为右值。此限制同样适用于 `<-` 右侧的所有复杂表达式（switch、tryCatch 等作为右值时也可能触发）。普通函数（非 async）不受此限制。

## CRITICAL: R 示例 app 必须用 bslib，禁止用 Shiny 原生布局函数

所有 `examples/` 下的 Shiny app **必须**使用 `bslib` 的布局函数，**禁止**使用 Shiny 原生函数：

| 禁止使用 | 替换为 |
|---|---|
| `fluidPage()` | `bslib::page_fluid()` |
| `navbarPage()` | `bslib::page_navbar()` |
| `sidebarLayout()` | `bslib::layout_sidebar()` |
| `column()` / `fluidRow()` | `bslib::layout_columns()` |
| `wellPanel()` | `bslib::card()` |

示例写法：
```r
library(bslib)
ui <- page_fluid(
  layout_columns(
    col_widths = c(3, 9),
    card(...),          # 左栏
    assistantUIOutput("chat", height = "80vh")
  )
)
```

## 新增功能批次（2026-07-04 batch 2）

以下功能本批次实现并经真实浏览器（chromote）端到端验证:

| 功能 | R 接口 | 前端 | 验证脚本 |
|------|--------|------|----------|
| 线程重命名 | `assistantUIServer(on_rename=)` + 侧栏 `…`→Rename | `renameThread` + `.aui-thread-rename-input` | `verify_rename.R` 5/5 |
| 消息时间戳 | `assistantUIServer(show_timestamps=TRUE)` | `formatMessageTime()` 从 id 解析 + `MessageTimestamp` | `verify_timestamps.R` 2/2 |
| HTML 沙箱 | 工具 `resultType="html"`(默认沙箱)+ `annotations$htmlSandbox=FALSE` opt-out | `<iframe sandbox=''>` 隔离 | `verify_html_sandbox.R` 3/3 |
| 引用/来源 | handler 参数 `on_source(url, title, id)` | `source` content part + `SourceCite` 脚注 | `verify_sources_image.R` |
| 原生图像 part | handler 参数 `on_image(image)` | `image` content part + `img.aui-message-image` | `verify_sources_image.R` |
| 消息队列 | (纯前端)运行中 composer 时钟按钮 | `messageQueueRef` + `onDone` flush | `verify_queue.R` 4/4 |
| Artifacts 侧面板 | handler 参数 `on_artifact(id, title, content, type, lang)` | `artifacts` state + `ArtifactPanel`(右侧 45%) | `verify_artifacts.R` 4/4 |

**主题风格示例**:`examples/15_style_base.R` … `20_style_perplexity.R` 用 `assistant_theme()` 复刻官网 6 种风格。
**编号**:`examples/` 全部文件加 `NN_` 序号前缀(01–25),`verify_examples.R` 动态 `list.files` 自适应。

**新回调传法**:handler 用 `...` 捕获,或显式声明形参(`server.R` 按 `names(formals(handler))` 过滤注入)。`on_source`/`on_image`/`on_artifact` 与 `on_chunk` 等同级,在 handler 执行期间调用。

**关于 assistant-ui/ink**:官网 Ink 项目是 assistant-ui 的**终端(React Ink / ANSI)渲染目标**,与本项目(浏览器 htmlwidget,渲染 `@assistant-ui/react` + DOM)是**不同渲染栈**,无法集成进 Shiny widget。二者共享同一 runtime 概念但 UI 层完全不同。若需终端 AI 聊天,应独立用 `@assistant-ui/react-ink`,而非本包。

## Known gaps / future work
- **Theme customization API (CSS variables)** — ✅ **已实现（2026-07-04）**。`assistant_theme()` 构造器（R/theme.R，`col2rgb`→HSL 分量，已是分量则幂等透传，`radius` 非色透传）+ `assistantUIServer(theme=, dark_mode=)`（`dark_mode` ∈ FALSE/TRUE/"auto"）。`config$theme` 经 `themeToCssVars()`（srcjs/helpers.ts）在 `index.tsx` factory 的 `applyTheme()` 注入 widget `el` 的 inline CSS 变量（`--aui-*`，per-widget scoped），`dark_mode` 切 `dark` 类（"auto" 用 matchMedia，teardown 清理监听）。测试:R 9 组、JS 5 组、浏览器 7/7（`tests/verify/verify_theme.R`）。示例 `examples/08_theming.R`。
- **Gap 1: 流式 tool call 参数（input_json_delta）** — ✅ **ClaudeAgentSDK 路径已实现**。三段式：`content_block_start`→`on_tool_call_start`（建空壳 part）、`input_json_delta`→`on_tool_call_delta`（逐字追加 argsText）、`content_block_stop`→`on_tool_call`（补全解析后 args，幂等更新同一 part）。链路：`handlers.R` StreamEvent → `server.R` `:tool-call-start`/`:tool-call-delta` 消息 → `bridge.ts` `onToolCallStart`/`onToolCallDelta` → `runtime.ts` 追加 `argsText` → `GenericToolCard` 自动逐字渲染（已优先读 argsText）。
  - **ellmer 仍阻塞（复核于 2026-07-04，ellmer 0.4.1.9000 开发版）**：ellmer `stream="content"` 仍只把完整的 `ContentToolRequest` 作为整体对象吐出，`stream_content.ProviderAnthropic` 把逐字 `input_json_delta` 吞掉，公开 API 摸不到，工具参数只能完整后整体显示。需 ellmer 上游改动。`server.R` 用 `names(formals(handler))` 过滤——ellmer handler 不声明 `on_tool_call_start/delta` → 自动不注入 → 走整包新建路径，无副作用。
- **Gap 2: Sub-agent 层级展示** — ✅ **已实现（2026-07-04）**。多级 agent 调用时展示嵌套工具树。采用轻量方案（未上真 sub-thread runtime）：R 端 `on_tool_call` 的 `annotations` 带 `parentToolCallId`（`on_tool_call` 已原样透传 annotations，无需改 R），前端 `computeToolDepth()`（`srcjs/helpers.ts`，walk parent 链 + 环检测 + maxDepth 封顶）算深度，`GenericToolCard` 按 depth 缩进（`marginLeft=depth*20px` + `borderLeft` 连接线），并输出 `data-tool-depth` / `data-parent-tool-call-id` 属性。模块级 `_toolParentRegistry` 按 inputId 命名空间隔离多 widget。**未用**官方 `Unstable_PartsGroupedByParentId`——因本项目 tool-call 是独立 assistant 消息（每 toolCallId 一条 `tool-${id}` 消息），CSS 缩进方案不改 runtime 数据模型、零迁移风险，且已通过真实浏览器验证（`tests/verify/verify_e2e.R` depth map `[0,1,1,2]` 正确）。
- Interrupt support — **已实现 Level 2**（两条路）：

  | 路径 | 机制 | 状态 |
  |------|------|------|
  | ClaudeAgentSDK | `client$interrupt()` → CLI 子进程终止 HTTP → drain → ResultMessage | ✅ Level 2 |
  | ellmer | `stream_controller` + `register_cancel` → httr2 callback 返回 FALSE | ✅ Level 2（需 ellmer ≥ 0.4.0.9000）|

  **server.R 机制**：`cancel_fns` env 存储每线程 cancel fn；cancel observer 收到 Stop 信号后立即调用注册的 fn（`ctrl$cancel()` 或 `client$interrupt()`），再 auto-deny 所有挂起的 `wait_for_approval` promise 防止死锁。

  **关键 bug 已修**：
  - `onCancel` 不再清 `streamingIdRef.current`（否则残余 chunk 创建第二 AI 头像）
  - `onCancel` 不再清 `setRunCallbacks(null)`（否则 `on_tool_result("Interrupted")` 被静默丢弃，tool card 卡在 running）
  - ExtendedTask func 必须始终返回 promise（否则 `as.promise(NULL)` 报错）
  - **流式工具参数中断卡死**（流式参数功能引入后放大）：用户在工具参数流式途中（`content_block_stop` 前）点 Stop，drain 只认 ResultMessage、漏掉半截 tool block，卡片永久转圈。修复双保险：① R `handlers.R` interrupted 时立即 `interrupt_tool_blocks()` 对所有未审批 block 发 "Interrupted" result；② JS `runtime.ts` onDone 用 `markStaleToolCalls()` 兜底标记任何 `result===undefined` 的 tool-call part（与 localStorage 恢复逻辑共用 helper）。
  - **drain 无超时**：interrupt 后若 SDK 子进程崩溃不再吐 ResultMessage，repeat 死循环、ExtendedTask 永不 resolve。修复：`DRAIN_MAX_EMPTY_POLLS=200`（≈10s）空轮询封顶强制退出。
  - **cancel auto-deny 跨线程**：`approval_resolvers` 原以 toolCallId 为键无 thread 信息，取消线程 A 会否决线程 B 的挂起审批。修复：resolver 存 `list(fn, thread)`，cancel 仅否决 `entry$thread == tid` 的（`make_wait_for_approval(thread_id)` 工厂绑定）。

  **资源/session 健壮性已修**：
  - **ClaudeSDKClient 子进程泄漏**：长 Shiny session 不断新建线程累积子进程，从不回收。修复：`make_claude_handler` 经 `attr(handler, "cleanup")` 暴露 `disconnect()` 全部 client 的清理函数，`server.R` 在 `session$onSessionEnded` 调用。
  - **进程内导入 session 不 resume**：`make_claude_handler` 与 `make_claude_session_loader` 各持独立 `session_map` 内存副本，loader 写盘不同步到 handler，进程内导入历史 session 续聊丢上下文。修复：handler 的 `get_client` 经 `read_session_id()` 在内存 miss 时回读磁盘（磁盘为单一真相源）。
  - **drain 超时改墙钟**：原"连续空轮询计数"在中断后子进程持续吐非-ResultMessage 垃圾事件时会被不断重置而失效（永不超时）。改为 `Sys.time()` 墙钟封顶（`DRAIN_TIMEOUT_SECS=10`），覆盖"崩溃静默"和"持续吐垃圾"两种场景。

  **安全 / 数据完整性已修**：
  - **附件 base64 撑爆 localStorage**：图片/文件 base64 data 原样落盘，一张几 MB 图即触发 QuotaExceededError → 整个 thread 历史无法落盘 → 刷新丢失。修复：`saveMessages` 经 `stripAttachmentData()` 落盘前剥离 image/file 的大 data 字段（内存态仍持完整 data 供当前会话显示 + 发往 R），只持久化元信息。
  - **localStorage 配额静默吞**：所有 `save*` 函数 `catch {}` 完全静默，配额满后数据丢失用户无感。修复：catch 改 `console.warn` 告警。
  - **markdown link `javascript:` XSS**：工具结果 markdown（可能来自 WebFetch 抓取的不可信网页）的 `[text](url)` 不过滤 scheme，`javascript:` URL 可点击执行。修复：`parseInline` 经 `safeUrl()` 白名单（http/https/mailto/tel/相对路径），不安全 scheme 降级为纯文本。`html` resultType 的 `dangerouslySetInnerHTML` 仍是文档化信任契约（责任在调用方，仅用于可信输出）。
  - **file 类附件静默丢弃**：两 handler 只消费 image/text，用户上传 PDF/xlsx 等 file 类时 UI 显示 chip 但 AI 完全无感知。修复：共享 helper `.attachment_text_sections()` 把 file 名/类型作为文本提示注入（`[Attached file: name (type) — binary content not directly readable]`），AI 至少知道有文件、能回应，并消除两 handler 的重复代码。

  **健壮性 / 性能小修**：
  - **多 tab localStorage 互相覆盖**：两个 tab 同 inputId 各持独立 state，last-write-wins 覆盖对方新建/删除的线程。修复：`runtime.ts` 加 `storage` 事件监听，跨 tab 同步 threads/archived 列表；某 thread 消息仅在它非本 tab 活动线程时同步（活动线程本地优先，防覆盖流式中状态）。server 权威模式跳过。
  - **`preprocessStreamingMarkdown` O(n²)**：每个流式 token 都 split+遍历全文，长回复卡顿。修复：无 `|` 时快速短路直接返回（绝大多数 markdown 无表格）；顺带修单 `|` / `||` 行被误判为表格（`line.length > 2` + `cols > 0` 校验）。
  - **`onToolResult` 定位不一致**：原用 `content[0]` 假设 tool-call 在首位，与 `markStaleToolCalls`/`onToolCallDelta` 的"按 type findIndex"不一致，未来多 part 消息会失配。修复：统一为 `findIndex(type==="tool-call" && toolCallId 匹配)`。

  **消息回调 / 资源生命周期已修**：
  - **onEdit 编辑后 user 消息消失**（HIGH）：外部存储模式下 messagesMap 是唯一真相源，onEdit 原来只截断不重新插入编辑后的 user 消息 → 编辑后气泡消失、界面变"截断点→assistant 回复"。修复：截断后重新插入 user 消息（含附件），抽 `extractAttachments()` helper 与 onNew 共用；parentId 找不到时保守保留全部不清空。
  - **run 重入致 callbacks 抢删**（MEDIUM）：同 thread run A 未结束又起 run B，run B 覆盖 callbacks 后 run A 的 onDone 无条件 `setRunCallbacks(null)` 删掉 run B → run B 回复丢失。修复：`runSeqRef` per-thread run 序号 + `isLatestRun()` 守卫，仅最新 run 的 onDone/onError 才注销 callbacks。
  - **slash 命令前缀冲突**（MEDIUM）：`/test2` 被 `/test` 子串命中错误展开。修复：抽 `expandSlashCommands()` helper，按 name 长度降序 + 词边界正则 `/(?![\w-])` 匹配；用函数式 replace 避免 prompt 含 `$` 被解释。
  - **多 tab 同步保护维度**：storage 同步 guard 原用"是否当前活动 thread"，漏了后台并发 run 的非活动 thread（流式中本地领先磁盘会被覆盖）。修复：`activeRunsRef` 集合记录正在 streaming 的 threadId，guard 改为"正在跑 OR 当前活动"才跳过同步。
  - **ellmer_store 并发丢数据**（MEDIUM）：多 worker 共享 .sqlite 写-写撞锁立即 `SQLITE_BUSY`。修复：`PRAGMA busy_timeout = 5000` 重试；`load` 加 tryCatch 损坏数据降级 NULL（`.ellmer_chat_set_state` 调用点已有 tryCatch 回退 fresh chat）。
  - **index.tsx React root 泄漏 + ErrorBoundary 不恢复**（MEDIUM/LOW）：widget 无 unmount 钩子，modal 反复开关累积孤儿 root + Shiny handler；ErrorBoundary 出错后永久卡错误态。修复：`MutationObserver` 监听 `el.isConnected` 变 false 时 `root.unmount()`；ErrorBoundary 加 `resetKey`（renderCount），renderValue 重渲染时清错误态恢复。
  - onReload 残留调试 `console.log` 已删；onEdit 编辑带附件不再静默丢弃（走 extractAttachments）。

  **多实例隔离 / 审批 / 路由已修**：
  - **多 widget 审批串台死锁**（HIGH）：模块级 `_toolApprovalHandler` 单例，两个 chat widget 同页时后挂载者覆盖前者 → A 的审批发到 B 的 inputId → B 找不到 resolver → A 永久死锁（前端却乐观显示 ✓ Approved）。修复：改 `Map<inputId, handler>`，R 端 `on_tool_call` 的 annotations 注入 `inputId`，card 经 `annotations.inputId` 定位（`resolveApprovalHandler`，单 widget 缺 inputId 时 fallback 唯一项）。卸载只 `delete` 自己的 key。
  - **onEdit parentId 陈旧仍 startRun**（MEDIUM，流式参数修复后引入）：`setMessagesMap` 里 `return prev` 拦不住其后同步的 `startRun`，产生孤儿 assistant 回复 + UI/R 发散。修复：`aborted` 标志在 updater 里置位，updater 后据此跳过 startRun。
  - **MutationObserver 监听 body 全子树**（MEDIUM 性能）：被 widget 自身流式 DOM 变动高频自触发。修复：改监听 `el.parentNode` 的 childList（非 body subtree），只关心 el 是否被移除。
  - **bridge 缺 threadId fallback 掩盖错误**：原静默路由到"第一个"回调，多线程并发会投递错线程。修复：抽 `routeCallback()`，单线程回退唯一项，多线程 `console.warn` + 放弃。
  - **审批 UI LOW 批次**：删重复 "Yes" 选项（copy-paste bug）；`suggestionIdx` 加 R 端边界校验（`>= 0 && < length`）防越界抛错；`send_tool_call`/`send_tool_result` 注释提示非默认 thread 须显式传 `thread_id`。
  - **已知限制（未改，影响低）**：审批"已发送"状态仅存 `useState`，切 thread 再切回会重现审批按钮（R 端 no-op 安全，仅 UI 困惑）；run 重入时 `streamingIdRef` 共享致气泡视觉碎裂（callbacks 守卫已防数据丢失）。

## 版本稳定性评估

当前版本已实现 ClaudeAgentSDK 核心需求，基础功能稳定：
- ✅ 多线程对话 + localStorage 持久化
- ✅ 工具调用 + 7 种结果类型（table/markdown/code/image/file/html/auto）
- ✅ 工具审批（requiresApproval）+ 用户取消
- ✅ 附件上传（image/text/file）
- ✅ ExtendedTask 异步 + reactive flush
- ✅ 主要 bug 已修复（duplicate ID、localStorage 腐败、useRef 懒初始化）
- ✅ 生产模式 tap bug 已绕开
- ✅ Level 2 打断（ClaudeAgentSDK drain 模式 + ellmer stream_controller）
- ✅ localStorage 历史恢复：pending tool card 自动标记为 "Session ended"
- ✅ ClaudeAgentSDK session 持久化：`client$session_id` 自动 capture，`client$resume()` 跨进程恢复上下文

**稳定性**：高。核心流程经过测试，无已知阻塞性问题。Gap 1/2 为增强功能，不影响当前使用。
