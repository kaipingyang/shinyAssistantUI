# 插件回归测试清单（持久、增量维护）

用途：Claude Code Chat / Workspace（以及后续 Kiro Chat）中**修好后又容易坏**的功能。
任何触及插件外壳、handler、前端消息列表的改动，按"复测分层"跑对应门禁。

维护规则（增量）：
- 新出现一次回归：在对应行"回归"次数 +1，并在文末"更新记录"追加一行（日期、提交/plan、现象）。
- 新功能如果用户明确在意：新增一行，写清"必须成立的行为"和门禁；没有门禁就写**无门禁**，并在
  `documents/OPTIMIZATION-BACKLOG.md` 开一项补门禁。
- 门禁时好时坏：不允许直接删除（`96323b2` 教训），改为加重试与负载记录，并在此注明。
- "Kiro"列：该语义是否需要 Kiro 适配器自己实现（不会从 Claude 路径自动继承）。

来源：2026-11-30 两份只读调研（366 条提交、171 个 plan；dev @ 4544385）。

| # | 功能（必须成立的用户可见行为） | 回归 | 现有门禁 | Kiro | 解耦耦合点 |
|---|---|---|---|---|---|
| 1 | 回合终态：成功回合必有可见回复或明确提示；不停在 Thinking；仅工具回合也要结束 | ~7 | test-claude-terminal / test-auto-continuation / verify_claude_reasoning_terminal / verify_long_task_lifecycle | 需要 | handlers.R 流解析（最高风险） |
| 2 | 流式跟随：在底部时跟随最新；上翻时不被拉回；审批/工具卡滚入视野；**有审批等待时跟随封顶在“审批框位于置顶提问栏下方”，下方新增内容不得把它推出视野** | ~6 | verify_approval_visibility（Plan 190：s1–s6 + s4 读者上翻；多轮截图 `tests/verify/shoot_approval_rounds.R`）/ verify_stream_follow_visibility / verify_plan88_auto_scroll / verify_approval_scroll / verify_virtualized_history | 共用 | 前端；assistant-ui 升级必跑 |
| 3 | Slash 菜单：高亮滚动、Tab 成 chip 后菜单关闭、Enter 执行、`/compact 参数` 原样传 | ~6 | verify_slash_context_history / verify_slash_submit / slash-composer.test.tsx | 需要（命令来源不同） | `load_claude_skills`、action_items |
| 4 | 工具卡：参数显示、不重复、diff 真实行号（实时+历史）、Write 卡滚动保留、懒加载结果不丢；Write/Edit 卡默认展开（用户决定），其余历史大结果默认折叠；大 Write/Edit 渐进渲染（首 200 行，滚入视口补块，占位保持卡高，滚完/Show all 后内容完整）；大参数与 html/table/image 大结果为懒描述符（离屏不取、滚入后完整、实时与历史）；沙箱 HTML 结果仅在视口附近挂 iframe（等高占位、`loading=lazy`） | ~6 | test-edit-diff-* / test-lazy-tool-results / progressive-lines.test / fast-prism-renderer.test / verify_edit_diff_line_numbers / verify_tool_card_fixes / verify_lazy_tool_ui / verify_approval_dedup / verify_progressive_tool_render / test-lazy-tool-args / lazy-full-text.test / verify_lazy_tool_args / shiny-tool-result.lazy-frame.test / verify_html_lazy_mount / verify_html_sandbox | 部分 | 工具元数据 `record_tool_metadata` |
| 5 | 历史：列全部会话（>100）、重开续聊、快照不过期、大会话可同步、回合后仍可上翻、首次建索引自动送达、冷连接不阻塞其他会话；搜索命中可跳到已加载页（≤4 页往回）中的匹配消息并临时打开 footer 高亮，否则提示 “Match not in loaded history”（OPT-008） | ~6 | test-history-pager / verify_session_load / verify_bounded_history / verify_history_search / verify_history_jump / message-jump.test / virtualized-messages.jump.test / verify_addin_session_independence / verify_large_history_sync（大会话：增量索引、回合后仍可上翻、建索引占位与自动送达） | 需要 | `~/.claude/projects` + SDK session API |
| 6 | 审批与 Stop：不串 widget/线程；Deny 真中断；Stop 后卡片不转圈；刷新/历史替换后未答审批仍在 | ~6 | test-approval-disconnect / verify_approval / verify_claude_deny / verify_handler_protocol / verify_long_task_lifecycle | 需要 | `attach/detach_ui_owner`、ui_owner 透传 |
| 7 | 纯图片消息有回复、不死锁 | ~5 | test-claude-image / verify_image_only / verify_claude_image_reply | 需要 | — |
| 8 | 长历史下打字不卡；@ / slash 键盘导航；Viewer 内输入框样式 | ~5 | verify_typing_lag_synthetic_history / assistant-store-context.test / tap-production.test | 共用 | 前端 |
| 9 | Context 环显示当前占用、不阻塞回合结束 | ~5 | test-context-usage / verify_usage_ring / verify_nonblocking_usage | 需要（或隐藏） | Claude 专有 |
| 10 | AskUserQuestion/Form：参数完整、custom 互斥、结算持久化、只投递一次 | ~5 | test-ask-* / test-req-no-resend / verify_askquestion* / verify_ask_form | 需要（经 MCP） | handlers.R 参数合并；`mcp_servers` |
| 11 | run_r：首条不卡、输出捕获、不重复投递、review 流程 | ~4 | test-run-r-* / verify_run_r_review | 需要（经 MCP） | `set_run_r_enabled`、`mcp_servers` |
| 12 | 工作目录/收藏/Workspace：cwd 传给 CLI、切换不冻结、技能随目录刷新 | ~4 | test-make-opts-cwd / test-workspace-* / verify_working_dir_native / verify_claude_workspace | 需要 | `reset_clients` |
| 13 | 权限模式切换即时生效、新会话用默认模式 | ~3 | test-permission-switch / verify_permission_mode / verify_strict_mode | 按 Kiro 设计 | `set_default_permission_mode` |
| 14 | 内存 guard / Orb / 留存上限；CPU/事件循环滞后只暂停后台 warmup、从不拒绝前台，Orb 显示滞后与 CPU（OPT-007） | ~3 | test-memory-pressure-guard / test-cpu-pressure-guard / test-memory-monitor-addon / verify_memory_guard_browser / verify_memory_breakdown / verify_cpu_pressure | 共用（外壳） | 后台 Job |
| 15 | 模型切换 ACK：ACK 前 pending 不提交、拒绝显示失败并保留原模型、迟到 ACK 期间提交的消息等 ACK 后再发 | ~3 | test-model-selector / verify_model_switch_ack（本地脚本化 client） | 按 Kiro 设计 | — |
| 16 | 文件引用确认与点击打开 | ~3 | verify_file_reference_confirmation / verify_openfile_reveal | 共用 | — |
| 17 | 白屏/大会话：冷启动与重载 ≤ 20 s 挂载；打开大会话、上翻、侧栏收起展开、重载全程空白 ≤ 2 s、无错误边界；打开重内容页 / 重载 / Load older 单个长任务 ≤ 800 ms，最新消息在历史帧到达浏览器后 ≤ 1 s 可见，空闲补全 ≤ 10 s（超阈值重测一次）；全新空线程首条消息可提交（OPT-021） | 少 | verify_white_screen（`MEASURE` 行）/ virtualized-messages.progressive.test / message-window.test（探针 probe_white_screen*、probe_heavy_history_trace 保留作诊断） | 共用 | 宿主 Bootstrap `legend + *` 使子元素插入重算整个父子树 |
| 18 | 跨会话并发、后台 Job、诊断、字号密度、copilot/kiro 后端 | 少 | test-cross-session-concurrency / verify_background_job_lifecycle / verify_diagnostics / verify_composer_density / verify_kiro_backend_real | 部分 | `.claude_bg_*` 记录 |
| 19 | 存储目录与迁移（Plan 176）：升级后历史/归档/收藏/设置/Kiro 权限模式不丢；迁移在后台、不阻塞 UI；旧版本并行写入的改动下次启动合并；Claude/Kiro 归档互不影响；Job 日志有留存上限 | 新 | test-storage-layout / test-kiro-addin（Plan 176 两项）/ verify_storage_migration | 需要（归档、权限模式） | `.aui_storage_path`、`layout.json`、`R/addin-settings.R` 分组 |
| 20 | kiro-cli 版本门禁（OPT-022）：无 v3 引擎不开始对话、不退回 v2、旧历史仍可看；每天至多一次更新检查；“以后再说”按版本记住；升级先确认、后台运行、成功后重启 Kiro、失败给终端命令 | 新 | test-kiro-cli-version / test-kiro-addin（OPT-022 两项）/ kiro-cli-addon.test.tsx / verify_kiro_cli_version（假 kiro-cli，绝不真升级） | 仅 Kiro | `.kiro_cli_probe`、`kiro/cli-update.json` |
| 21 | 浅色可读与后端文案（Plan 186）：系统/RStudio/宿主 bslib 深色时 widget 仍为浅色且文字可读（`dark_mode` TRUE/"auto" 暂解析为浅色）；Kiro 界面不出现 "Claude"（审批 "Deny & tell Kiro…"）；≈420 px 侧栏展开时 composer 工具条换行不重叠、无横向滚动 | 新 | test-ui-polish / ui-polish.test.tsx / verify_ui_polish / verify_theme | 需要（agent_label） | `ui_capabilities$agent_label`、`resolveColorScheme` |
| 22 | Performance Orb 不压 composer（OPT-025）：默认右下角；composer 页脚（输入框、工具条、发送、meta 行）或可见的回到底部按钮伸到角落时，Orb 移到其上方 8 px；1280/420 px、空线程与回合后都不相交 | 新 | performance-orb-clearance.test.tsx / verify_orb_clearance | 共用（外壳） | `orbBottomOffset` |
| 23 | RStudio Viewer 全屏按钮（OPT-024）：仅在 Viewer 窗格（后台 Job / 前台 pane）且有 rstudioapi 时显示；侧栏标题栏；Fullscreen=layoutZoomViewer（Ctrl+Shift+9），Exit=layoutEndZoom（Ctrl+Shift+0）；后台 Job 中生效；Viewer 在 Sidebar 也生效 | 新 | test-addin-viewer-zoom / viewer-zoom-addon.test.tsx / verify_viewer_fullscreen（真实 RStudio）/ verify_orb_clearance（非 RStudio 隐藏） | 共用（外壳） | `.addin_viewer_zoom`、addon `viewerZoom` |
| 24 | claude-kiro 安装器（2026-12-02 用户反馈）：装好 claude-kiro 后安装器不被关闭（句柄由进程级 store 持有，GC/页面刷新不杀），用户可继续粘贴 Kiro API key；安装器打开期间 launcher 变 current 或 key 文件变化时自动重试 Kiro 代理；Settings（Kiro 后端）常驻 “claude-kiro setup”，代理失败时 Retry 旁有 “Open setup”，均复用同一安装器 | 1 | test-addin-claude-kiro / test-claude-backend / backend-select.test.tsx / claude-kiro-addon.test.tsx / verify_claude_kiro_notice（AUI_KIRO_STATUS=outdated / missing / current-flow）/ verify_claude_kiro_new_user（真实：临时 HOME 无 key → Open setup → 安装器填 key → 不刷新即就绪并真实回复） | 仅 Claude（Kiro 后端代理） | `.claude_kiro_installer_store`、`openClaudeKiroInstaller` |
| 25 | Kiro key 兜底（9027，同事反馈）：R 环境没有 `KIRO_API_KEY` 时，Kiro 适配器按 claude-kiro 规则从 `~/.bashrc` 读 key（最后一行、只认字面值，`$`/反引号跳过），仅传给 `kiro-cli acp`，不记录不显示；环境已有 key 或 `options$env` 指定时不变 | 1 | test-kiro-api-key / 真实：`~/pwb_runs/qsim/sim_kiro_key.R`（临时 HOME、未登录、key 只在 .bashrc → 有回复） | 仅 Kiro | `.kiro_child_env`、`make_kiro_handler(env = function)` |
| 26 | Kiro 上手（Plan 189）：没装 kiro-cli 时提示条 missing + Install kiro-cli，确认态原样显示安装命令并提示会改 `~/.bashrc`/`~/.local/bin`，确认后才执行；装到 `~/.local/bin` 且不在 PATH 也能找到并可聊天；认证错误（ACP -32000）显示 Set Kiro API key → 安装器第 2 部分 → 保存后重启 Kiro、重发成功；option 置空只给说明 | 新 | test-kiro-onboarding / kiro-cli-addon.test.tsx / verify_kiro_onboarding / 真实：`~/pwb_runs/qsim/real_install.R`（临时 HOME 真装） | 仅 Kiro | `.new_kiro_cli_service`、`.kiro_cli_use_local_bin`、`.kiro_is_auth_error` |

**复测分层**
- Tier 1（每个触及插件或 handler 的 PR）：#1 #5 #6 #10 #11 #12 的门禁 + 流式时延门禁。
- Tier 2（触及前端或 assistant-ui 升级）：#2 #3 #4 #8 + 间距门禁（`verify_message_spacing.R`，按 OPT-001 重写后）。
- Tier 3（发布到 Dev Shared 前）：全量 R + JS + 浏览器门禁，真 RStudio 启动插件。
- 新后端（Kiro）上线前：#1 #3 #5 #6 #10 #11 各有该后端的契约测试（fake peer）。

## 更新记录
- 2026-11-30 建立清单（取代临时的 plan 171 草案）。
- 2026-11-30 迁入 documents/（git 跟踪）；OPT-001 补充审批结果行规则，同步到 UI-BEHAVIOR-CONTRACT.md。
- 2026-11-30 plan 172：`verify_message_spacing.R` 按 OPT-001 重写（本地夹具 text→tool→tool→审批 tool→tool→text + 纯工具第二轮；逐对间距、审批行、仅末轮 footer、hover 展开/收回不跳 scrollTop、流式中 hover 不破跟随、历史重载路径、comfortable/compact、0 console/window 错误）。
- 2026-11-30 解耦基线（ead4043，日志 `~/pwb_runs/gate-logs-ead4043/`）：Tier 1/2 本地门禁通过。原本就失败、与解耦无关（4544385 同样失败）：
  `verify_long_task_lifecycle`（smoke：background approval after done 超时；controls：compact 不应挡 AI Stop）、
  `verify_addin_session_independence`（fake CLI 未被调用——疑因 OPT-011 `cli_path` 被丢弃）。
  `claude_workspace` / `slash_submit` / `rename` / `background_job_lifecycle` 断言全过但退出时遗留浏览器子进程（runner 判 LEAK）。
  `verify_session_load` 需真 AI，未跑。
- 2026-12-01 OPT-013：independence（normal/cancel）、long_task_lifecycle（smoke/controls）修复后通过；controls 暴露 compact 期间输入框可编辑的真实缺陷（0822ed4）。
- 2026-12-01 OPT-012（Plan 177）：#5 新增两条——回合结束的有界尾部替换后仍可"Load older"（尾部带 cursor）；首次大会话建索引显示 `aui_history_indexing` 占位、完成后自动送达、切走不串线程。门禁 `verify_large_history_sync.R` 已扩展（含 worker 延迟缝、console/window 错误），待安装后运行。
- 2026-12-01 OPT-014（Plan 176）：新增 #19 存储目录与迁移。门禁 `verify_storage_migration.R`（旧布局临时 HOME → 立即可用 → 后台迁移完成 → 重启后历史/归档/设置/收藏/Kiro 权限模式仍在），待安装后运行。#5 #12 #14 #18 的路径改走解析器：迁移前行为不变，迁移后同一进程仍用旧路径，下次启动切换。
- 2026-12-01 OPT-012/OPT-014 安装门禁：verify_large_history_sync、verify_storage_migration、verify_kiro_addin、settings_ux、slash_context_history 等通过；修复 Kiro 权限模式前端从未生效（ask/trust_all 被前端白名单忽略，且被 Claude 的默认模式覆盖）。
- 2026-12-01 OPT-004（Plan 178）：#4 新增“大 Write/Edit 渐进渲染”。新门禁 `verify_progressive_tool_render.R`（实时 + 历史 5,000 行 Write、5,000 行 Edit diff 行号 101…5100、Markdown 预览、切线程后卡内滚动位置精确恢复、记忆展开、0 console/window 错误）。回归：message_spacing / stream_follow_visibility / virtualized_history / lazy_tool_ui / tool_views / toolscroll 通过；edit_diff_line_numbers / html_sandbox / write_markdown 断言全过但脚本未注册 owned cleanup，runner 判 LEAK（既有）；tool_card_fixes 的“文件路径按钮”一项既有失败（fixture 未传 `on_open_file`，按钮按设计不渲染）。
- 2026-12-01 OPT-005（Plan 179）：#4 新增“大参数/大 html·table·image 结果懒加载”。新门禁 `verify_lazy_tool_args.R`（历史页帧 5.5 MB→71 KB、离屏不取、滚入后完整、diff 行号、实时 delta 封顶、0 错误）；单测 `test-lazy-tool-args.R`、`lazy-full-text.test.ts`、`tool-card-frame.lazy-args.test.tsx`。
- 2026-12-01 OPT-005 回归（`.kiro/verification-logs/browser-2026-12-01T07-21-09-495Z/`、`…07-28-20-220Z/`）：progressive_tool_render（实时断言改为等懒参数）/ lazy_tool_ui / message_spacing / stream_follow_visibility / tool_views / toolscroll / virtualized_history 通过；approval / edit_diff_line_numbers / html_sandbox / write_markdown 断言全过、脚本未注册 owned cleanup（runner LEAK，既有）；tool_card_fixes 既有一项失败同上。
- 2026-12-01 OPT-006（Plan 180）：#4 新增“沙箱 HTML 结果视口懒挂载”。新门禁 `verify_html_lazy_mount.R`（50 个默认展开 HTML：视口外 iframe 0、边距预挂、滚动全程 0、线程高度不变、沙箱属性、0 错误）。同批修正 IntersectionObserver root（`viewport-roots.ts`），OPT-004/005 的 600px 预渲染从此真正生效。
- 2026-12-01 OPT-006 回归全集（`.kiro/verification-logs/browser-2026-12-01T07-38-51-477Z/`）：html_lazy_mount / lazy_tool_args / progressive_tool_render / lazy_tool_ui / message_spacing / stream_follow_visibility / tool_views / toolscroll / virtualized_history 通过；approval / edit_diff_line_numbers / html_sandbox / write_markdown 断言全过（既有 LEAK）；tool_card_fixes 既有一项失败。
- 2026-12-01 OPT-007（Plan 181）：#14 增加 CPU/事件循环准入与 Orb 快照协议 v5。新门禁 `verify_cpu_pressure.R`。`verify_memory_guard_browser.R` 原本就失败（默认 claude-kiro 后端在临时 HOME 无代理，提交被挂起；断言仍写 v3 与旧面板文本），已修门禁本身；`verify_memory_breakdown.R` 改断言 v5。
- 2026-12-01 OPT-008（Plan 182）：#5 新增“搜索命中跳到消息”。新门禁 `verify_history_jump.R`；回归 history_search / message_spacing / virtualized_history / stream_follow_visibility。
- 2026-12-01 OPT-009（Plan 183）：#15 #17 补断言门禁（`verify_model_switch_ack.R`、`verify_white_screen.R`）；approval / edit_diff_line_numbers / html_sandbox / write_markdown / tool_card_fixes 注册 owned cleanup，不再 LEAK；tool_card_fixes 夹具补 `on_open_file`，原失败项通过（日志 `.kiro/verification-logs/browser-2026-12-01T08-27-44-585Z/`）。白屏门禁顺带测到打开重内容首页的主线程长任务 2.7–3.4 s（冻结非白屏，未修）。

- 2026-12-01 OPT-021（Plan 184）：#17 白屏门禁改为断言长任务——打开重内容页 / 重载 / Load older 单个长任务 ≤ 800 ms（用户规则：本机常测到 400–500 ms，故 500 放宽到 800）、最新消息在历史帧到达浏览器后 ≤ 1 s 可见、空闲补全 ≤ 10 s；超阈值重测一次，两次都超才失败，每次打印 `MEASURE`；新增“全新空线程首条消息可提交”。实测冷开 151–215 ms（原 2,830）、重载 370–478、Load older 440–560（原 931–1,129）。回归（`.kiro/verification-logs/browser-2026-12-01T12-08-38-652Z/`）：white_screen / stream_follow_visibility / virtualized_history / history_jump / message_spacing / progressive_tool_render / bounded_history / large_history_sync / approval_scroll / typing_lag_synthetic_history / kiro_addin / handler_protocol 通过；slash_submit 断言全过、脚本未注册 owned cleanup（runner LEAK，既有）。注意：延后行在 DOM 中是 `data-slot=aui_message-placeholder`（也带 `data-message-id`），门禁等待真实行请用 `[data-slot=aui_message-slot]`。
- 2026-12-01 Plan 186（OPT-018/019/020）：新增 #21。新门禁 `verify_ui_polish.R`（Claude/Kiro 假 peer + 宿主 bslib 深色夹具，48 项）；`verify_theme.R`、`verify_theming_tabs.R` 改为“深色暂时解析为浅色”；`verify_composer_density.R` 注册 owned cleanup（原先断言全过但 runner 判 LEAK）。回归：theme（bslib + standalone）/ kiro_addin / composer_density / settings_ux 通过；message_spacing 首次 compact 流式 hover 跟随一项失败（负载 ~7），重跑通过（偶发，既有时序敏感）。`verify_theming_tabs.R` 的 tab1/tab2 仍断言旧变量名 `--aui-primary`/`--aui-radius`（8862422 时代，既有失败，未改）。
- 2026-12-01 9025 发布前：verify_viewer_fullscreen.R 断言 12/12，但 rsession 退出慢偶被 runner 判 SUPERVISOR_LEAK（进程随后自行退出）。
- 2026-12-02 0.5.7.9026：#24 新增。用户反馈粘贴 Kiro API key 时安装器“没有反应”、之后再也打不开：launcher 变 current 后插件丢掉 callr 句柄，GC 杀掉安装器进程；且没有常驻入口。门禁 `verify_claude_kiro_notice.R` 新增 current-flow 模式（夹具每秒 gc）。
- 2026-12-02 0.5.7.9027/9028：#25 新增（同事 key 只在 .bashrc，kiro-cli 报 Authentication required）；#24 增补：安装器失败不中断、sha256sum 比对、已有 key 收起表单（团队原版改后同步）。
- 2026-12-02 0.5.7.9029：#26 新增（Plan 189）。真实安装验证：临时 HOME 中插件代码执行官方命令 4 s 装好 3.8.1（supported），`.bashrc` 被加一行 PATH，与确认提示一致。
- 2026-12-03 0.5.7.9030（Plan 190）：#2 回归 +1——审批卡下方持续追加子代理/工具卡时，跟随到底部把 Approve 推到置顶提问栏下（旧门禁未扣除置顶栏、单轮场景也没有“卡片后追加内容”）。新门禁 verify_approval_visibility 在 9029 上 s3/s5/s6 失败、9030 通过。顺带记录：verify_repro_scroll_approval 有 6 项在 9029 上同样失败（Bash code view、activity terminal、background turn 等，与滚动无关，待查）；verify_message_spacing 的 “hover while streaming keeps following” 在 9029 上也间歇失败（采样偶见 42/84 px）；读者在顶部附近时 correctScroll 的锚点恢复偶有约 40 px 微移（9029 同样）。
- 2026-12-04 三项“旧问题”查明，均为门禁问题、非插件 bug：① verify_repro_scroll_approval 6 项失败——夹具 stucktask 场景的 handler 返回 `NULL`（违反 handler 须返回 promise 的契约），server 立即结束该 run 并清掉审批 resolver（`release_run_ownership`），之后的 Approve 无处投递；另一项用 `querySelector` 取到了更早的 Bash 卡。修夹具返回 promise、断言取最后一张卡后 44/44。② verify_message_spacing “hover while streaming keeps following”——采样偶落在两段流式段落之间（84 px），下一次采样即回到 0，跟随未丢失；判据改为 max ≤ 130 px 且中位数 ≤ 60 px。③ 读者在顶部附近时约 40 px 的 scrollTop 变化——置顶提问栏出现（≈41 px）后锚点补偿，第一条消息屏幕位置保持不变（16→57→16），属正确行为；verify_approval_visibility 的 s4 改为检查读者所看消息行的屏幕位置。
- 2026-12-04 0.5.7.9031（依赖升级阶段 1，只升补丁/小版本：assistant-ui react 0.15.38、core 0.3.38、store 0.3.25、tap 0.9.27、react-lexical 0.2.25、react-generative-ui 0.1.12、base-ui 1.9.0、tailwindcss 4.3.5、vitest 4.1.12；Lexical/React/Vite 不动）。同一批 60 个本地浏览器门禁前后对比：基线 54 通过，升级后 56 通过；基线通过的门禁无一变差（history_jump / message_spacing / virtualized_history 首轮中止是因为门禁比对主仓库 `inst/www` 的 md5，而 Home 装的是工作树构建，在工作树内重跑 23/108/36 全过）；cpu_pressure、history_search 由失败转通过（负载波动，非升级所致）。构建期补丁 `deferAssistantViewportResize` 形状检查通过；前端 85 文件 979/979。仍失败、与升级无关：addin_session_independence、diagnostics、theming_tabs、usage_ring。
