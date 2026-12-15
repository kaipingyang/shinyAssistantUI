# UI behavior contract

This file records user-visible behavior that fixes and refactors must preserve. Tests should map to these rules rather than replacing one interaction with another.

## Streaming viewport

1. The existing down-arrow button is the single manual control for returning to the latest content. Do not add a duplicate “new response” control.
2. Submitting a new message scrolls to that new turn and enables follow mode, even if the user was previously reading an older turn.
3. If the viewport was already following the bottom, every streamed text/tool/status update remains visible as content grows. Layout growth alone must not disable follow mode.
4. If the user deliberately scrolls upward while a response is streaming, preserve that reading position and do not pull the viewport back down.
5. Clicking the existing down arrow or manually returning to the bottom re-enables follow mode.
6. (Plan 190) While an approval is pending and the viewport is following, the follow target is capped so the approval block stays just below the sticky current-question header; content appended after the approval card must not push it out of view. The down arrow shows that more content is below. After the decision, normal bottom follow resumes. A reader who scrolled up is not moved.

## Claude checklist

1. Completed items display a `✓` and struck-through text. Status matching is trimmed and case-insensitive.
2. The `×` close button is available for active and completed checklists.
3. Closing dismisses the exact checklist revision. A genuine later task revision may appear again.
4. Collapse/expand and `+N more` behavior remain available; a status update must not reset the user's collapse choice.

## Agent output and activity

1. Parented subagent text/thinking is not promoted into the top-level assistant response.
2. Parallel Agent cards and their nested tool calls remain visible and independently settled.
3. The top-level final summary appears after the Agent cards without interleaved subagent tokens. A complete non-parented top-level `AssistantMessage` is delivered when received rather than held for a later terminal `ResultMessage`.
4. Agent tool results remain completion-granularity SDK data: do not fake token streaming or promote parented child output to make them appear incremental.
5. Existing running labels, spinner/shimmer, and elapsed timing remain visible while a tool, Agent, or Task is active, then freeze/clear on completion.

## Permission prompts

Manual mode displays approval only when Claude Code requests it; it is not an ask-every-tool mode. Strict mode or an explicit Claude permission `ask` rule is the deterministic approval-card test path.

## Assistant status and message actions

1. `Thinking…`/`thinking_tokens` and `requesting` are transient foreground-run statuses. Done, error, and cancellation clear them, and a late event cannot restore them after the run ends. This includes wrapped CLI status messages shaped as `status="status", text="requesting"` (or `thinking_tokens`).
2. Other explicit backend statuses may remain visible outside a foreground run; do not globally suppress idle/proactive status reporting.
3. During an idle/proactive turn triggered by background-task completion, each authoritative transcript snapshot is published once stable; already-written assistant/tool content must not be held until the terminal `ResultMessage`. Final reconciliation remains authoritative and revision ordered.
4. The message footer belongs to the end of a turn (see "Message spacing"), not to every message. A tool-only assistant message that does not end the last turn (or a hovered/focused earlier turn) renders its tool cards without a footer or reserved footer spacing. When a tool-only message ends such a turn, its footer shows Reload only (no Copy/Export/timestamp); Reload from any row of a turn regenerates the whole turn from its user message.
5. When an assistant message with non-whitespace text—including mixed text plus tools—ends the last turn, or ends an earlier turn that is hovered or focused, its footer keeps the existing BranchPicker, Copy, Reload, Export, and timestamp behavior. Controls stay hidden while a run is active.

## Message spacing (OPT-001, Plan 172; gate `tests/verify/verify_message_spacing.R`)

A turn is a maximal run of non-user rows; live turns are split into one row per streamed text block and per tool call.

1. Row gaps depend on the adjacent pair: before and after a user message 24px (compact 8px); tool card ↔ tool card 2px; any other pair inside a turn (text ↔ tool, text ↔ text) 8px (compact 4px). Outer Markdown block margins do not add to these gaps.
2. In approval mode the Approved/Denied result keeps its own line inside the tool card, as before; tool cards without an approval record reserve no such line.
3. The Copy/Reload footer is shown by default only at the end of the last turn, including a tool-only last turn (Reload only). Earlier turns reserve no footer space.
4. Hovering (about 120ms intent delay; about 200ms to collapse) or focusing an earlier turn opens the gap at that turn's end and shows its footer; leaving collapses it. While it is open the viewport keeps its reading anchor: scrollTop does not move and the hovered turn stays under the pointer.
5. While a run is active no earlier footer opens, so hover cannot interrupt streaming follow mode.

## Colour scheme and agent wording (Plan 186; gate `tests/verify/verify_ui_polish.R`)

1. Until a complete dark theme exists the widget is always light: `dark_mode = TRUE` and `"auto"` render light, and an OS/RStudio dark preference or a host bslib dark page does not darken it or leak light host text into it (composer text contrast ≥ 4.5:1, no dark-on-dark text).
2. User-facing text names the backend's agent (`ui_capabilities.agent_label`): Kiro mode never shows "Claude" (approval "Deny & tell Kiro…"); widgets without a label keep "Claude".
3. At ≈420 px with the sidebar open the composer toolbar wraps: controls never overlap, stay inside the composer, and nothing scrolls horizontally. Wide layouts do not wrap.

## Performance Orb placement (OPT-025, Plan 187; gate `tests/verify/verify_orb_clearance.R`)

1. The Orb sits in the panel's bottom-right corner. When the composer footer (status panels, composer, toolbar, send button, meta line) or the visible scroll-to-bottom button reaches that corner, the Orb moves above it with an 8 px gap; it never covers a composer control at any width (checked at 1280 and 420 px, empty thread and after a turn, Claude and Kiro).

## RStudio Viewer fullscreen (OPT-024, Plan 188; gate `tests/verify/verify_viewer_fullscreen.R`, real RStudio)

1. Shown only when the addin page is in the RStudio Viewer pane (Background Job app, or the foreground gadget with `viewer = "pane"`) and rstudioapi is available; never in a browser/dialog viewer, a plain Shiny app or a generic widget.
2. Lives in the sidebar header next to the collapse button (next to the expand button when the sidebar is collapsed), never near the composer.
3. "Fullscreen" runs RStudio's `layoutZoomViewer` (tooltip: Ctrl+Shift+9); "Exit fullscreen" runs `layoutEndZoom` (tooltip: Ctrl+Shift+0). When the page can read its IDE parent (same origin, Workbench), the label is read from the layout: "Exit fullscreen" while the IDE pane holding the Viewer frame covers ≥ 95 % of the width and ≥ 98 % of the height of the IDE work area, whatever changed it (our button, Sidebar's own Maximize/Restore, Ctrl+Shift+9/0, View > Panes); re-checked only on size changes (ResizeObserver); a hidden pane keeps the label. Without a readable parent the label changes only on R's success reply; after a confirmed zoom, the page shrinking back to its pre-zoom size (manual restore) resets it to "Fullscreen". Gates `verify_viewer_zoom_sync.R`, real RStudio `case_viewer_zoom_sync.R` (0.5.8.9037).

## Background activity and interrupted turns (Plan 191; gates `verify_background_activity.R`, `verify_interrupted_resume.R`)

0. Plan 202: the line under the composer has a tone: waiting for an approval (amber, bold, “waiting for approval”) > a failure in the last minute (red, bold, “N failed”) > running (link blue, bold, breathing dot; no animation with reduced motion) > only finished work (grey). Red never means running. The popover's header with “Open in panel →” stays fixed; only the list scrolls.

0b. LOCAL-003 (0.5.7.9047): each state in that line is a light chip with darker text of the same hue (running blue with the breathing dot inside it, approval amber, failed red, just finished grey); chips share radius and height, wrap in a narrow pane, and keep text/background contrast ≥ 4.5:1. The “ · ” separators stay in the text for copy and screen readers but are not drawn.

0c. Plan 207 (0.5.7.9048): reopening a conversation whose reply is still running in the background (the page left, the Job kept the reply) shows it running with Stop; later output streams in live and the final text appears once after the reply ends. Stop interrupts the CLI. Sending in that conversation meanwhile explains that the previous reply is still running in the background.

0d. Plan 208 (0.5.7.9049): a conversation started in the page is one sidebar row for its whole life. When the session list is pushed again while the page is open, the row keeps its place, current selection, messages and draft, and takes the session's title (the AI title or a rename); archive and delete from that row act on the stored session.
0e. LOCAL-004 (0.5.7.9050): a tool's kind icon sits in a small light tile tinted by kind (same family as the activity chips); a running tool shows a spinner in its tile, a failed one a red dot on the tile's corner. Tool cards, tool groups and thinking blocks open and close by animating their measured height frame by frame; nothing holds full height and then jumps.
0f. Plan 209 (0.5.7.9051): the sidebar holds at most one blank "New chat" row. "New chat" while the current chat is still blank (no message, draft, attachment, rename or thread setting) stays on it; leaving a blank chat removes its row. Project switches and session list pushes never add blank rows.

1. Background agents and shells are summarized in one line under the composer ("2 agents · 3 shells running · 1 just finished"); the line is absent when nothing runs and nothing finished in the last minute. Task cards are not stacked in the message area.
2. Clicking the line opens a panel above the composer that overlays the thread without moving the composer or the scroll position; Escape, an outside click, or a second click close it; in a short pane the panel scrolls inside the window.
3. A shell started by a sub-agent is nested under that agent. An agent reported completed while its own shells still run is shown as "waiting on N shells" and has no Stop of its own; every running task has Stop / Retry Stop.
4. A task that starts again (SendMessage to a stopped agent, or an agent woken by its shell) is running again. A task listed in an earlier CLI background snapshot and missing from the next one is ended. Foreground tasks are never ended by a snapshot.
5. A restored conversation whose last turn stopped after a tool call (not stopped by the user) shows a notice above the composer. Nothing is sent until the user clicks "Continue from where it stopped" or sends a short continue message ("继续", "continue"); any other message is sent normally and the notice disappears. The resume instruction is sent to Claude only and never shown in history.
6. A reasoning block followed by a tool card is separated by the same gap as a tool card followed by a reasoning block (no blank line); before answer text it keeps its larger gap. Bootstrap's `.mb-4 !important` must not decide this spacing (gate `verify_reasoning_spacing.R`).

## Settings panel (Plan 191 polish, Plan 196 step 2; screenshots `tests/verify/shoot_settings.R`)

0. Settings opens as a centred dialog in the widget root (`aui_settings_dialog`, aria-modal): a section list on the left (`aui_settings_nav`; across the top below 560 px) and one scrolling body (`aui_settings_body`); the list follows the scroll and clicking it jumps. Esc, × or the backdrop close it. Only preferences live here; live readings are linked (`aui_settings_open_performance` opens the inspector's Performance tab).

1. Every setting is a title, one muted description line, then the control across the full width; checkboxes put the box left of the title and description. Labels never wrap into a narrow column beside a control.
2. Settings are grouped (Permissions, Model, R and RStudio, Appearance, Diagnostics); a group with no available setting is hidden.
3. Descriptions state what the setting really does; existing `data-slot` and `aria-label` names stay stable for gates.

## Quit addin and project path (Plan 192; gate `verify_addin_quit.R`)

1. Only a Background Job addin shows Quit (power icon) next to the fullscreen button, also when the sidebar is collapsed. It always asks first and names what is still running; Cancel, Escape or an outside click do nothing.
2. After Quit the page shows "The addin has stopped" (not Shiny's grey screen); the job ends normally. Closing the Viewer alone never stops the job.
3. The composer footer starts with the absolute path of the current project (Workspace: the current thread's project); the folder name is always visible, the parent path truncates, hovering shows the full path and clicking copies it.
4. The project path is green and medium weight (contrast at least 4.5:1); the git branch next to it stays muted.
5. Run-scoped statuses (Thinking…, requesting, Initializing…) never stay after a reply ends, including system init from background wake-ups.
6. The reasoning block follows the Assistant text size as a whole: letters, frame padding, header row, text indent and paragraph gaps (Default keeps 14 px text, 8 px padding, 24 px indent).
7. Notice bars keep their text beside the icon at a readable width in a narrow pane; their buttons wrap below.

## Late history (Plan 193; gate `verify_history_stall.R`)

1. Opening a history session never leaves a silently blank thread: after the 15 s initial wait the thread shows "History is taking longer than expected…" with Retry.
2. A late page (or indexing status) for that same request is still shown, without switching away and back, unless a newer request or a new reply superseded it.
3. A large transcript keeps "Loading history…" for the whole wait once R reports it is reading.

## Lost connection (Plan 194; gate `verify_connection_recovery.R`)

1. When the addin page loses its connection it says so at the top (above Shiny's grey overlay) and offers Reconnect.
2. When the user comes back (page visible, network online) and the app still answers, the page reloads by itself; the server restores history, tasks and approvals. At most 3 automatic reloads in 5 minutes, then manual only.
3. When the app no longer answers, the banner says it is not responding and how to reopen it; the page does not reload in a loop.
4. Quit addin is an intended disconnect and never triggers a reconnect.

## Inspector drawer (Plan 196; gate `verify_inspector_drawer.R`)

0. Plan 202: in the full addin layout a toggle at the main panel's top right (mirroring the left sidebar's) opens the inspector on the last tab (Activity the first time); it shows only while the drawer is closed. The drawer's × stays at the right end of its header. Quit addin is the leftmost control at the top (sidebar header when expanded, main panel when collapsed).

1. Status-line entries (activity bar, Orb; later MCP, usage ring) open a quick popover; its "Open in panel →" opens the right-hand inspector on the matching tab.
2. With the widget at least 840 px wide the inspector sits beside the chat (360 px) and the composer stays usable; the row being read does not move when it opens or closes. 520–840 px: it overlays the chat; below 520 px it covers the whole widget.
3. Escape and × close it. Live content (activity, performance) belongs in inspector tabs, not in Settings.
4. Tabs (only those available): Activity, Context, MCP, Artifacts, Performance (Plans 197–200; gates `verify_inspector_mcp.R`,
   `verify_inspector_activity_output.R`, `verify_inspector_context.R`, `verify_inspector_artifacts.R`).
5. Status line under the composer, right side: "N artifacts" (opens the tab), "MCP connected/enabled" (amber when a server failed),
   cost / tokens. All use `.aui-status-entry` (12 px). Context has no entry here (0.5.8.9021).
5a. Context (0.5.8.9021, gate `verify_context_view.R`): the only entry is the ring in the composer action row. It shows the
   percent of the window; in Warning / Critical it shows "Nk left" with the status icon. State = used ÷ auto-compact threshold
   (the window when auto-compact is off): Normal < 80 %, Warning 80–95 %, Critical ≥ 95 %. Click opens the quick popover
   (Compact button in Warning / Critical, "Open in panel →" in the footer); the drawer tab has the window bar, category table,
   Messages / Memory files / MCP tools lists, cost and cache, and the per-turn history kept on the page (≤ 60).
6. MCP: popover lists servers without actions; the tab has Reconnect / Enable / Disable and Refresh. Server `config` never reaches the browser.
   Kiro (Plan 201, gate `verify_inspector_mcp_kiro.R`): same entry and tab from `_kiro/mcp/status`; Reconnect only (capability `mcp.toggle = FALSE` hides Enable / Disable); error text is shortened with URLs and token-like strings removed.
7. Activity tab shows a sub-agent's forwarded text (last line, expandable); the composer popover stays compact. Forwarded text never enters the chat.
8. Context tab: tokens / window, stacked bar, categories (free space and autocompact buffer muted), message breakdown, memory files (base names only).
9. Artifacts open in the drawer (no separate side panel), the tab is wider (clamp(360px, 45%, 720px)); × closes the artifact and the drawer.

## Viewer restore (Plan 201; gates `verify_viewer_restore.R`, real-RStudio `case_viewer_restore.R`)

1. When the addin page goes away for any reason other than Quit (IDE reload, or the Viewer emptied without one) and no addin page reconnects within 6 s (Plan 212; 10 s in 9053, 20 s before), the addin is shown in the Viewer again (by the main R session, which checks every second; a Background Job cannot drive the Viewer). A busy main session shows it once the console is idle.
2. If, after the page left, the Viewer was given to other content (a widget, another app), the addin does not take it back. Clearing the addin page by hand also brings it back after 6 s; Quit addin closes it for good.
2a. (0.5.8.9002) If the page does not come back after the first show (the IDE may still be on the sign-in page), the Job asks again after 15 s, 30 s, 60 s and then every 60 s, for at most 2 h. It stops when a page connects, on Quit, when the main session reports that the Viewer shows other content or another addin, or at the limit. Each step is one line with the UTC time in the Job output.
3. After Quit addin nothing is restored; the main-session check ends when the Job stops answering.
4. The page brought back this way opens the conversation the previous page showed (its project in a Workspace), with the unsent draft, and loads its history; a reply still running there shows as running with Stop. If that conversation was deleted or archived the page starts as usual (the draft goes into the new chat). Pages the IDE restores by itself and pages opened from the Addins menu start as before (Plan 211).

5. Network evidence (Plan 212, Job only): the page heartbeats every 15 s and keeps offline/online, connection close/open and page-left moments in browser storage; they reach diagnostics once the page can send, or through the next page of the same Job. Nothing about this is shown in the UI, and nothing but times, counts and close codes is kept.

## Replies survive the page leaving (Plan 203; gate `verify_keep_runs_on_disconnect.R`)

1. In a Background Job, a reply keeps running when its page goes away (reload, white Viewer, cleared Viewer); only Stop or Quit addin end it. Embedded widgets still stop with their page.
2. Reopening the thread shows the reply so far; when it ends, the whole thread refreshes. No interrupted-turn notice is shown while it still runs.
4. 9056: an approval still waiting when its run ends stays answerable (a background task asking after the foreground reply). An approval that arrives after its thread was archived or deleted, or after the page ended without kept replies, is refused at once instead of waiting with no card.
3. An approval asked before or after the page left waits (no timeout, no automatic refusal) and is offered again on the next page that opens the thread.

## Tool card header (Plan 205; gate `verify_tool_card_header.R`)

1. A tool card's header reads `Tool(args)` in the Claude Code CLI style, with a line icon for the tool kind and no "Used tool:" text; the aria-label keeps "Used tool: …" / "Running tool: …". MCP tools read `server · tool`. Args are monospace and truncate on one line.
2. A summary sits before the duration only when it is reliable: Bash `exit N` (red when not 0), Read `N lines`, Edit/MultiEdit `+a −b`, Write `+n`.
3. Consecutive calls of the same tool under the same parent show as one row `Tool ×N` that expands; another tool or text breaks the run; ToolSearch joins the neighbouring run. Collapsed, cards that are running, awaiting or carrying an approval decision, or failed stay visible, and hidden rows leave no blank space.
4. 9056: a result its tool asks to show open (`defaultOpen = TRUE`, e.g. an HTML report) is never folded into a `Tool ×N` row; it stays a card of its own.


## Package reinstalled while the addin runs (Plan 210; gate `verify_package_reinstall.R`)

1. A Background Job serves its page from its own copy of the page assets: reinstalling or updating the package while it runs never leaves a newly opened page blank.
2. Within a minute of the change (and at once for a page that connects later) every page shows a banner at the top: "being reinstalled" while the installation is missing or locked, then "was updated to X; this window still runs Y". It names the running version, never the agent, and has a Quit button that asks for the usual confirmation. Nothing restarts by itself.
3. When the Job could not make its copy, Viewer restore no longer reopens a page it cannot render; the Job output says to stop it and reopen from the Addins menu.

## Boot screen, version and popover headers (0.5.7.9055; gate `verify_boot_and_version.R`)

1. The addin page paints a boot screen (spinner + one line) before the bundle runs: "Starting…", then "Loading conversations…" once connected. A page the Viewer restore brought back says "Restoring your conversation…" from its first paint and then shows a history skeleton until the conversation it reopens has loaded (at most 8 s). The screen is gone once the app has mounted. If nothing happens for 30 s, or the connection drops first, it says how to recover (reopen from the Addins menu) instead of spinning forever. Pages built with the public `assistantUIOutput()` have no boot screen and load as before.
2. The Background Job prints `[ADDIN] shinyAssistantUI <version> · <addin> · <library label>` after "Listening on". Settings ends with the same text in muted type and a copy button; the Quit confirmation shows it too. A library is named by a label (Home library, a configured label, other library), never by its path.
3. Every quick popover (Background activity, MCP servers, Context usage, Performance) has a fixed header: title on the left, "Open in panel →" on the right as a blue pill on a light-blue ground. Only the body below the header scrolls.
4. Tool tiles: Edit / Write are indigo; Agent stays a visibly different purple.

## File preview in the drawer (LOCAL-016, 0.5.8.9003; gate `verify_file_preview.R`)

1. Clicking a file name or path anywhere still opens it in RStudio, exactly as before. Previewing is a separate control.
2. Read / Edit / Write / MultiEdit / NotebookEdit cards with a path get an eye button (aria-label "Preview <file>") at the right of the title row, only for files the backend confirmed and that lie inside the current project. It opens the drawer's **Files** tab.
3. The Files tab shows a type tile, the file name and full path, a "完整内容 / 本轮改动" toggle (the second only when the turn changed the file), "在 RStudio 打开 ↗" (the same on_open_file path), line numbers with highlighting and the turn's written lines marked, and "最近查看" chips (at most 4). The diff is built from the tool-call arguments, never from disk history.
4. `.html` files add a "渲染" view in `<iframe sandbox="">` (no scripts); source stays the default. Images show inline; binary files or files over 512 KB show a note and "在 RStudio 打开"; text over 5000 lines is cut with a note.
5. After a reply ends (never while it runs) the turn's last message lists "本轮改动的文件": tile, file name (opens in RStudio), directory, +/− counts or "新建 +N", and "预览 ↗" (opens the diff). More than 5 files fold into "还有 N 个文件". Reopening the conversation from history shows the same card.
6. The R reader (`assistantUIServer(file_preview_reader=)`, off unless set; the addins set it) reads only readable regular files inside the project, follows no symlink out of it, and answers every request by requestId with either content or an explicit error.
