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
| 2 | 流式跟随：在底部时跟随最新；上翻时不被拉回；审批/工具卡滚入视野 | ~6 | verify_stream_follow_visibility / verify_plan88_auto_scroll / verify_approval_scroll / verify_virtualized_history | 共用 | 前端；assistant-ui 升级必跑 |
| 3 | Slash 菜单：高亮滚动、Tab 成 chip 后菜单关闭、Enter 执行、`/compact 参数` 原样传 | ~6 | verify_slash_context_history / verify_slash_submit / slash-composer.test.tsx | 需要（命令来源不同） | `load_claude_skills`、action_items |
| 4 | 工具卡：参数显示、不重复、diff 真实行号（实时+历史）、Write 卡滚动保留、懒加载结果不丢；Write/Edit 卡默认展开（用户决定），其余历史大结果默认折叠 | ~6 | test-edit-diff-* / test-lazy-tool-results / verify_edit_diff_line_numbers / verify_tool_card_fixes / verify_lazy_tool_ui / verify_approval_dedup | 部分 | 工具元数据 `record_tool_metadata` |
| 5 | 历史：列全部会话（>100）、重开续聊、快照不过期、大会话可同步、回合后仍可上翻、首次建索引自动送达、冷连接不阻塞其他会话 | ~6 | test-history-pager / verify_session_load / verify_bounded_history / verify_history_search / verify_addin_session_independence / verify_large_history_sync（大会话：增量索引、回合后仍可上翻、建索引占位与自动送达） | 需要 | `~/.claude/projects` + SDK session API |
| 6 | 审批与 Stop：不串 widget/线程；Deny 真中断；Stop 后卡片不转圈；刷新/历史替换后未答审批仍在 | ~6 | test-approval-disconnect / verify_approval / verify_claude_deny / verify_handler_protocol / verify_long_task_lifecycle | 需要 | `attach/detach_ui_owner`、ui_owner 透传 |
| 7 | 纯图片消息有回复、不死锁 | ~5 | test-claude-image / verify_image_only / verify_claude_image_reply | 需要 | — |
| 8 | 长历史下打字不卡；@ / slash 键盘导航；Viewer 内输入框样式 | ~5 | verify_typing_lag_synthetic_history / assistant-store-context.test / tap-production.test | 共用 | 前端 |
| 9 | Context 环显示当前占用、不阻塞回合结束 | ~5 | test-context-usage / verify_usage_ring / verify_nonblocking_usage | 需要（或隐藏） | Claude 专有 |
| 10 | AskUserQuestion/Form：参数完整、custom 互斥、结算持久化、只投递一次 | ~5 | test-ask-* / test-req-no-resend / verify_askquestion* / verify_ask_form | 需要（经 MCP） | handlers.R 参数合并；`mcp_servers` |
| 11 | run_r：首条不卡、输出捕获、不重复投递、review 流程 | ~4 | test-run-r-* / verify_run_r_review | 需要（经 MCP） | `set_run_r_enabled`、`mcp_servers` |
| 12 | 工作目录/收藏/Workspace：cwd 传给 CLI、切换不冻结、技能随目录刷新 | ~4 | test-make-opts-cwd / test-workspace-* / verify_working_dir_native / verify_claude_workspace | 需要 | `reset_clients` |
| 13 | 权限模式切换即时生效、新会话用默认模式 | ~3 | test-permission-switch / verify_permission_mode / verify_strict_mode | 按 Kiro 设计 | `set_default_permission_mode` |
| 14 | 内存 guard / Orb / 留存上限 | ~3 | test-memory-pressure-guard / verify_memory_guard_browser / verify_memory_breakdown | 共用（外壳） | 后台 Job |
| 15 | 模型切换 ACK | ~3 | test-model-selector；**无 verify 脚本** | 按 Kiro 设计 | — |
| 16 | 文件引用确认与点击打开 | ~3 | verify_file_reference_confirmation / verify_openfile_reveal | 共用 | — |
| 17 | 白屏/大会话 | 少 | **仅探针 probe_white_screen*，非断言** | 共用 | — |
| 18 | 跨会话并发、后台 Job、诊断、字号密度、copilot/kiro 后端 | 少 | test-cross-session-concurrency / verify_background_job_lifecycle / verify_diagnostics / verify_composer_density / verify_kiro_backend_real | 部分 | `.claude_bg_*` 记录 |
| 19 | 存储目录与迁移（Plan 176）：升级后历史/归档/收藏/设置/Kiro 权限模式不丢；迁移在后台、不阻塞 UI；旧版本并行写入的改动下次启动合并；Claude/Kiro 归档互不影响；Job 日志有留存上限 | 新 | test-storage-layout / test-kiro-addin（Plan 176 两项）/ verify_storage_migration | 需要（归档、权限模式） | `.aui_storage_path`、`layout.json`、`R/addin-settings.R` 分组 |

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
