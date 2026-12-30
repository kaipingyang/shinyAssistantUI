# shinyAssistantUI 0.5.9.9031

## Internal

* Gate `verify_large_history_sync.R`: the cold-open poll reads the history
  text and the indexing placeholder in one `Runtime$evaluate` snapshot, so
  history arriving between two separate reads no longer reports a missing
  placeholder.

* The per-run message callbacks of `assistantUIServer()` (`on_chunk`,
  `on_done`, the tool-call events, the proactive and background events, usage,
  tasks, warming, state) moved to `.new_run_callbacks()` in
  `R/server-callbacks.R`. Pure move (decouple plan step 16): server.R builds a
  `callback_ctx` environment once per session (session-scoped objects only;
  `session_finalized` through a getter) and keeps `make_callbacks()` as a
  one-line wrapper, so `send_tool_call()`/`send_tool_result()` and
  `execute_run()` are unchanged. The ctx members are bound to locals once per
  run, so `on_chunk` and the other per-chunk callbacks look up the same names
  one level up as before; one `on_chunk` call measured 42-43 us before and
  39-40 us after (bench::mark, mock session, 20,000 iterations); building the
  callbacks once per run went from 15 us to 22 us.

# shinyAssistantUI 0.5.9.9030

## Internal

* The per-run stream callbacks of `useShinyRuntime()` moved out of `runtime.ts`:
  the tool-call callbacks (`makeToolCallbacks()`, shared with the background
  tool path) to `runtime-tool-callbacks.ts`, and the `RunCallbacks` object that
  `startRun` builds (text, reasoning, streamed tool arguments, parts, artifacts,
  auto-continue, `onDone`/`onError`) to `createRunCallbacks()` in
  `runtime-run-callbacks.ts`. Pure move (decouple plan step 15): the object is
  still built once per run and its context is destructured once, so the
  per-token callbacks gain no call layer; run registration, `isLatestRun` and the
  settle fallback stay in `startRun`.
* The file inputs of `assistantUIServer()` (reveal and open file, the
  file-reference check queue, the Files tab preview with its list, document,
  dataset and page ops, the Project tab, the turn-files check and task output)
  moved to `R/server-file-inputs.R` (`.bind_file_inputs()`). Pure move (decouple
  plan step 18): server.R calls it where those observers were created;
  `teardown_session()` calls its `cancel_turn_files()` before the finalized
  guard and its `close()` (download links, documents, datasets, file-reference
  queue) once after it, as before. `session$onSessionEnded` is still registered
  once, in server.R.

# shinyAssistantUI 0.5.9.9029

## Internal

* ThreadRoot's scroll-follow logic moved out of `thread.tsx`: the pure helpers
  (`resolveStreamingFollow()`, `hasAppendedUserMessage()`, `hasNewUserMessage()`,
  `selectActiveQuestionIndex()`, viewport metrics) to `thread-follow.ts`, and the
  refs, scroll-spy state and the two layout effects to `useThreadFollow()` in
  `use-thread-follow.ts`, called where those hooks were. Pure move (decouple plan
  step 14); thread.tsx re-exports the helpers.
* The Files tab viewers (`CodeLines`, `DiffLines`, `HtmlFrame`, `MarkdownView`,
  `ImageView`, `CsvGrid`, `SourceView`) moved to `file-viewers.tsx`, `PathLine`
  to `path-line.tsx`, and the folder listing (`DirListView`, `DirListRow`) with
  the Back button to `dir-list-view.tsx`. Pure move (decouple plan step 17);
  `FilesTab` and its viewer dispatch (HTML, document, dataset and binary views)
  stay in `file-preview-ui.tsx`.

# shinyAssistantUI 0.5.9.9028

## Internal

* The warm-ahead pump of `assistantUIServer()` (queue, yield timer, pending
  connect promise and its cancel hook) moved to `R/server-warmup.R`
  (`.new_warmup_pump()`). Pure move (decouple plan step 12): the `_warmup` and
  `_prewarm` observers stay in server.R, `cancel_warmup` is rebound to the
  pump's cancel, and teardown calls `warmup$close()`.
* The tool approval registry (resolver and closed-thread environments, the
  `_tool_approval` observer and the per-run `wait_for_approval` factory) moved
  to `R/server-approvals.R` (`.new_approval_registry()`). Pure move (decouple
  plan step 13): server.R keeps `approval_resolvers` and a local
  `cancel_pending_approvals` wrapper for the run-detach and teardown paths.

# shinyAssistantUI 0.5.9.9027

## Internal

* The `:action-result` handler of `useShinyRuntime()`'s mount-only bridge
  effect (permission and model change results, the `/compact` progress card,
  action acknowledgements) moved to `runtime-action-results.ts`
  (`registerActionResultHandler(bridge, deps)`). Pure move (decouple plan step
  10): it is called inside the same effect at the same place.
* The `:working-dir`, `:git-branch`, `:projects` and `:sessions` handlers (and
  the `:proactive-messages` registration between them) moved to
  `runtime-session-handlers.ts` (`registerSessionHandlers(bridge, deps)`), and
  the `:load-thread` handler to `runtime-history.ts`
  (`registerLoadThreadHandler(bridge, deps)`). Pure move (decouple plan step 11):
  both are called inside the same effect at the same place, so registration
  order and the values the handlers close over are unchanged, and `sendReady()`
  still runs last. runtime.ts is down from 4,569 to 3,988 lines.

# shinyAssistantUI 0.5.9.9026

## Changes

* The Claude addins now start conversations in Auto-edit (Claude Code
  `acceptEdits`: file edits run without asking, Bash and other tools still show
  an approval card) instead of Manual. This applies only to users who never
  picked a "New-conversation default" in Settings; a saved choice, including
  Manual, is kept. The settings file is unchanged: a permission mode stored at
  revision 0 (never written by the user, e.g. the old default copied in by the
  legacy rds migration) now follows the current default. `claude_addin()` and
  `claude_workspace_addin()` list `"acceptEdits"` first. Kiro is unchanged.

# shinyAssistantUI 0.5.9.9025

## Internal

* The addon hooks of `useShinyRuntime()` moved from `runtime.ts` to
  `runtime-addons.ts`: the copilot-api and claude-kiro service bridges
  (`useServiceAddonBridges`), the backend memory monitor
  (`useMemoryMonitorAddon`), the diagnostics settings bridge
  (`useDiagnosticsSettingsAddon`, which gets the setters of the settings it
  writes) and the Performance Orb controller (`usePerformanceOrb`). Pure move
  (decouple plan step 8): each hook is called where its code was, so effects run
  in the same order; no protocol, render or timer change.
* The status handlers of the runtime's mount-only bridge effect (usage, agent
  state, tasks, rate limit, status line, approval queue, background and CLI
  runs, run state, warming, Run in Console results, commands, suggestions, the
  claude-kiro and copilot-api status subscribers, server commands, IDE context,
  workspace results) moved to `runtime-status-handlers.ts`
  (`registerStatusHandlers(bridge, deps)`). Pure move (decouple plan step 9): it
  is called inside the same effect at the same place, so registration order and
  the values the handlers close over are unchanged, and `sendReady()` still runs
  last. The small types `HistoryPageState`, `Suggestion`, `UsageInfo` and
  `RateLimitState` moved from the hook body to `runtime-constants.ts`.

# shinyAssistantUI 0.5.9.9024

## New features

* A turn that Claude Code starts by itself after a background task notification
  (a sub-agent, background command or Monitor finishing) now begins with a thin
  divider: "Background task finished · <summary> · HH:MM" (the notification's
  `<summary>`, at most 80 characters, local time), or "Background update · HH:MM"
  when the notification has no summary. Before, its reply followed the previous
  reply with no separation. The divider is the same live and after reopening the
  history; the notification text itself is still not shown. The divider is part
  of the turn's first assistant row (`metadata.custom.cliNotice`, set by the
  history conversion), and that row starts a new "Tool ×N" group. A notification
  that arrives during a turn adds no divider.

# shinyAssistantUI 0.5.9.9023

## Fixed

* After an approval answered in the approval dock, the main conversation's tool
  card opens again when its result arrives (as before 0.5.9.9008), so the result
  (a Write's "File written", a Kiro tool's output, a denial message) is visible
  without an extra click. Answering still keeps the list row's height; cards of
  background agents stay closed. A card the user opened or closed meanwhile is
  left as it is.
* The approval dock keeps its buttons visible: a long request (an Edit diff, a
  large Write) scrolls inside the dock while the approval section stays pinned at
  the dock's bottom edge. Before, Approve was below the dock's 45vh limit until the
  user scrolled inside it.
* Search jump to a history message: a miss in a conversation whose 240-message
  window slides (0.5.9.9001) shows "Match not in loaded history" after the
  bounded older pages again. The jump waited for the message count to change,
  which a sliding window keeps the same, so the notice only came after the 30 s
  timeout; it now also watches the oldest loaded message.

## Internal

* Gates updated to the approval dock (0.5.9.9008: `verify_approval_visibility`,
  `verify_repro_scroll_approval`, `verify_handler_protocol`), the queued-message
  list (0.5.9.9011: `verify_cli_initiated_turns`), silent sessions leaving the open
  count (0.5.9.9010: `verify_whitescreen_watch`) and the sliding message window
  (0.5.9.9001: `verify_bounded_history` now pages to the first message, one
  request per click, window and localStorage <= 240). `verify_turn_files` hovers the
  inline references only after the CLI's own turn that follows the background agent
  (0.5.9.9009, shown as running) has ended and the reply stopped moving.
  `verify_long_task_lifecycle` queues `AFTER_BACKGROUND` with the composer's Queue
  button while the CLI's own background turn shows as running (0.5.9.9009).

# shinyAssistantUI 0.5.9.9022

## Fixed

* Files tab: text that is not valid UTF-8 shows as text again instead of the
  Binary view (a regression in 0.5.9.9021). Only a NUL byte in the first 8 KB
  makes a file binary; UTF-16 files with a BOM are decoded. The encoding comes
  from the BOM, else `stringi::stri_enc_detect()` (when stringi is installed;
  now in Suggests) if its top guess is GB18030/GBK/Big5/Shift_JIS/EUC-*/
  windows-125x/ISO-8859-* with confidence >= 0.5, else the session's native
  encoding when that is not UTF-8, else latin1. The whole preview read uses
  that encoding (`iconv(sub = "?")`) and the tab shows a muted
  "Shown as <encoding>" line above the text. A non-UTF-8 CSV shows its decoded
  source instead of the grid.

# shinyAssistantUI 0.5.9.9021

## New features

* Inline file references of any format: inline code with a folder part or a
  leading `~/` (`out/t_ae.lst`, `/a/b/run.log`, `~/x/README`) is a file
  candidate whatever its extension, or without one. Bare names keep the
  known-extension list (`df.head`, `shiny.ui` stay plain). URLs, globs,
  variables, `..`, `//` and paths ending in `/` are refused as for folder
  references. R still confirms each candidate in the existing batches; folder
  candidates are resolved as before (file first, then folder).
* The Files tab decides text or binary from content: R reads the first 8 KB
  (one `readBin()`, timed for the stall recorder). No NUL byte and valid UTF-8
  is text (known extensions keep their highlighting, others show as plain
  text); anything else shows a "Binary file" view with "Open in RStudio" and
  "Show in Files pane" (`binary-file-view.tsx`). Size caps and the sensitive
  file rules are unchanged.
* SAS datasets (`.sas7bdat`, `.xpt`) preview as a table: haven (>= 2.6.1, now in
  Suggests) reads the first 200 rows (at most 500 columns) in a callr worker
  (`R/dataset-preview.R`; one read at a time, a newer request from the same page
  replaces the older one, nothing polls). The header shows each column's name,
  label, format and type; dates and times are formatted; only the rows and
  columns in view are in the DOM (`dataset-preview-ui.tsx`). Clicking a
  confirmed dataset name opens the preview (RStudio's editor refuses it).
  Without haven 2.6.1 the file shows as binary with a one-line reason. Reuses
  `<id>_file_preview` (`op = "dataset"`) and `<id>:file-preview`
  (`kind = "dataset"` / `"dataset-view"`); no new messages or inputs.

# shinyAssistantUI 0.5.9.9020

## Internal

* From `thread.tsx`, the history paging controls moved to
  `thread-history-controls.tsx`, the assistant message (part rendering, action
  bar, tool-run grouping, message error, AskUserForm summary gate) to
  `assistant-message.tsx`, the user message, edit composer and branch picker to
  `user-message.tsx`, and the `ThreadComponents` context to
  `thread-components-context.ts` (shared by the thread and the assistant
  message). `thread.tsx` still exports the `ThreadComponents` and
  `ThreadGroupPart` types. No behaviour change.
* From `R/server.R`, the IDE context refresh, working directory and project,
  settings toggle and workspace search observers moved to
  `.bind_settings_inputs()` in `R/server-settings-inputs.R`, called where they
  were created before. No behaviour change.

# shinyAssistantUI 0.5.9.9019

## Fixed

* Desktop notifications show a banner again when an earlier notification of the
  same conversation is still in the OS notification center: they are created
  with `renotify: true` (the per-conversation tag is kept, so they still collapse
  into one entry). Before, Chrome replaced the old one silently, without banner
  or sound.
* "When to notify": working in another RStudio pane (editor, Console) in the
  same browser tab now counts as away. The user is present only while focus is
  inside the addin page; a hidden page or an unfocused IDE window is away as
  before. In the default mode a reply in the conversation shown in the addin
  now notifies while you type in the editor.

# shinyAssistantUI 0.5.9.9018

## Fixed

* Document preview cleanup is part of the one session finalizer again:
  `assistantUIServer()` closes the document grants and drops the page's
  converter jobs inside `teardown_session()` instead of a second
  `session$onSessionEnded()` (added in 0.5.9.9014), so they are closed once even
  if teardown runs twice. `test-cleanup.R` passes again.

## Internal

* The status panels above the composer (warming indicator, service status,
  claude-kiro notice, checklist, rate limit) moved from `thread.tsx` to
  `thread-status.tsx`, and the composer footer and action row (project path,
  git branch, usage, queue and send/stop group, message timestamp) to
  `composer-footer.tsx`. `thread.tsx` still re-exports `serviceStatusLabel`,
  `ShinyServiceStatus`, `ShinyStatusPanels` and `ProjectPathFooter`. No
  behaviour change.
* Internal: from `file-preview-ui.tsx`, the Files tab state
  (`useFilePreviewStore` and its types) moved to `file-preview-store.ts`, the
  end-of-turn files card to `turn-files-card.tsx`, the inline file and folder
  references to `inline-file-ref.tsx`, and the middle-ellipsis width helpers
  they share with the Files tab path line to `middle-ellipsis.ts`.
  `file-preview-ui.tsx` re-exports every name importers use. No behaviour
  change.

# shinyAssistantUI 0.5.9.9017

* Internal: the small shared file UI pieces (`FileTypeTile`, `PreviewFileButton`,
  `usePreviewableFile`, `FilePreviewContext`, Open in RStudio / Show in Files pane,
  the download button) moved from `file-preview-ui.tsx` to `file-ui-common.tsx`;
  `file-context-menu.tsx` and `project-tab.tsx` import them from there, which removes
  the import cycle between `file-preview-ui.tsx` and `file-context-menu.tsx`. No
  behaviour change.
* Internal: the localStorage helpers of `useShinyRuntime()` (threads, archived
  threads, messages, A2UI checkpoints) moved from `runtime.ts` to
  `runtime-storage.ts`, and its constants, timeouts and small types to
  `runtime-constants.ts`. Storage keys are unchanged; no behaviour change.
* Internal: the widget `config` that `assistantUIServer()` sends to the page is
  built by `.assistantui_server_config()` in `R/server-config.R` (moved
  unchanged; output checked `identical()` against the old code). No behaviour
  change.

# shinyAssistantUI 0.5.9.9016

* The Files tab previews multi-file HTML pages: a rendered HTML file is served
  from its own folder through the running httpuv server
  (`setStaticPath()`, prefix `aui-html-<i|t><hash>-<random>` per folder and
  mode, relative to the app so it works behind the Workbench path proxy).
  Relative CSS, images, web fonts and links to other pages work; nothing is
  copied. New argument `assistantUIServer(html_preview = FALSE)` (config
  `html_preview`); the addins pass `TRUE`. Without a server object, or when the
  folder is refused, the inline `srcdoc` preview is used as before.
* Isolated by default: the iframe has `sandbox="allow-scripts allow-forms
  allow-popups"` (never `allow-same-origin`) and every response carries
  `Content-Security-Policy: sandbox allow-scripts allow-forms allow-popups`,
  `Access-Control-Allow-Origin: *` (web fonts in the opaque origin),
  `Cache-Control: no-store` and `Referrer-Policy: no-referrer`. "Trust this
  folder" in the preview toolbar (after a confirm) reloads the page without
  the sandbox and without the CSP header; trusted folders are stored R side in
  `shared/html-trusted.json` (storage key `html_trust`), listed in Settings >
  Files with Remove, and revoked from the toolbar. The page cannot pick its
  mode: R mounts the trusted prefix only for a listed folder, and the trust
  request names a mount this session was given. "Open in new tab" uses the
  same URL.
* Credentials are never served. `excludeStaticPath()` matches the raw request
  path (`prefix/./.secret` and `prefix//.secret` still reached an excluded
  file), so instead a bounded scan (5,000 entries,
  `shinyAssistantUI.html_preview_max_entries`; depth 12) mounts a folder as a
  whole only when nothing below it is a dotfile, a credential name
  (`.file_preview_sensitive()`) or a symlink; otherwise its safe children are
  mounted one by one and unsafe entries not at all (requests for them get
  Shiny's 404). The scan runs again whenever an HTML file of the folder is
  opened. The home folder, folders above it, `/` and credential folders are
  never served.
* Previewed pages can post `aui:insert` (text into the composer, never sent),
  `aui:send` (sent only after a confirm in the addin) and `aui:open-file` (a
  project-relative path through `on_open_file`) with
  `parent.postMessage({type, id, ...}, "*")`; the addin answers
  `{type: "aui:reply", id, ok}`. Only messages from the preview iframe are
  read, they are size-limited, and nothing else exists.
* New input `<id>_html_preview` and message `<id>:html-preview` (trust, revoke,
  list). Gate `verify_html_preview.R`.

# shinyAssistantUI 0.5.9.9015

* The first click or keystroke in the composer of a loaded history conversation
  connects and resumes its Claude CLI in the background (input
  `<id>_prewarm`, once per conversation per page; needs `prewarm = TRUE`, which
  the addin uses). Opening a conversation still starts nothing. The warmup uses
  the existing queue and guards: it waits for running replies, respects the
  memory guard and CPU admission, is skipped for a conversation that is running
  or already ran on this page, and idle reclaim closes it like any other CLI.
  Kiro has no such warmup and is unaffected. The first Send then reuses the
  connected CLI; in the local gate the reply came in 0.9 s instead of 2.3 s with
  a CLI that takes 1.5 s to initialize.
* `send_timing` rows have a new `prewarmed` flag (the send used a client a
  warmup connected, or joined one still connecting).
* History sidecars are read in one `readBin()` and decoded with
  `unserialize()` instead of `readRDS()` on a file connection (older
  compressed sidecars still use `readRDS()`). On the network file system with a
  cold cache a 7 MB sidecar took 0.46 s; a 14 MB one took 1.6-1.9 s through
  `readRDS()` before. The result is identical.
* While a send waits for a cold CLI connection, history loaders (first page,
  older pages, the tail cursor) defer reading a sidecar or parsing an append
  above 1 MiB (`shinyAssistantUI.history_defer_bytes`), so the CLI's
  initialize reply is not left unread behind a long read on the main loop. The
  page keeps "Loading history…" and is read once the connection is up, at most
  `shinyAssistantUI.history_defer_connect_secs` (5 s, 0 turns it off) after the
  connection started. Warmups and turn-end reconciles never defer, and an index
  already in memory is served at once.
* Gate `verify_cli_cold_connect.R`.

# shinyAssistantUI 0.5.9.9014

* The Files tab previews documents: RTF, DOCX, DOC and PDF (the eye on a tool
  card, "Preview" under a reply, and the Project tab; clicking a file name
  still opens it in RStudio). A document opens on **PDF**, drawn in the page by
  PDF.js 6.5.438 with a text layer (text can be selected), find in document
  with a match count and next / previous, page navigation, and Fit width /
  100 %. **Pages** shows one PNG per page (pdftools, used when PDF.js cannot
  load), **HTML** is LibreOffice's HTML, sanitized in R and shown in the
  sandboxed iframe, and **Source** is the RTF text. A PDF offers PDF and Pages
  only and is not converted.
* Conversions run with LibreOffice (`soffice --headless`, a private profile,
  `--infilter="Rich Text Format"` for RTF) in a child R process, only when a
  view is opened, one at a time per addin, with a 90 s limit; a newer request
  from the same page replaces its older one. Results are cached in
  `~/.shinyassistantui/cache/documents` by path, size, modification time and
  converter (at most 500 MB and 200 documents, least recently used first). The
  page gets the PDF and PNG files through a link that only this Shiny session
  serves, only for its own conversions, and only GET / HEAD with the right
  token. Files over 50 MB show Source only. Without LibreOffice, RTF shows its
  source with a one-line note; without pdftools there is no Pages view.
* RTF is prepared on a temporary copy (the file is never changed): raw UTF-8
  text, which LibreOffice reads as cp1252 ("Â±"), becomes `\uN?` escapes, and
  the team's RTF-to-PDF fix is applied (`\page` blocks become `\pagebb`; the
  bottom margin gives back room the header takes when every `\margt`,
  `\headery` and `\margb` value is the same and `\headery >= \margt`). When
  LibreOffice produces more pages than the RTF asks for, the preview says
  "Content overflows the page: LibreOffice produced N pages, the RTF expects M."
* PDF.js is not part of the page bundle: its module and worker are served from
  the package (`www/pdfjs`, with its licence) and loaded the first time a
  document is shown, with scripting, eval and annotations off. The page bundle
  grows by 17 KB (5.6 KB gzip). New `assistantUIServer(document_preview = )`
  argument; pdftools is a new suggested package.

# shinyAssistantUI 0.5.9.9013

* The claude-kiro installer finds its folder by a fixed rule: `lib/` and
  `bin/` always sit next to `app.R`. The addin now passes the shipped folder
  in the `CLAUDE_KIRO_SETUP_DIR` environment variable, and the installer
  checks it first, then its own folder (this.path, `source()`, `--file=`, the
  working directory), then the editor's file. Scanning the working directory's
  parents and the home directory is only the last resort. In a plain R session
  the shipped app answers in about 4-6 s, which is mostly loading shiny and
  bslib. The shipped copy is synced from the team folder.

# shinyAssistantUI 0.5.9.9012

* The claude-kiro installer opens again from the addin. Its folder lookup
  searched the whole home directory for unzipped copies before checking the
  working directory, which took over 30 s on a large network home, so the app
  needed about a minute to start and the addin gave up after 60 seconds with
  "The installer app did not start within 60 seconds." The installer now tries
  the cheap places first (this file, `Rscript --file=`, the working directory
  and its parents, then the editor's file) and searches the home directory
  only when none of them holds the installer. In a plain R session the shipped
  app now starts in about 10 s instead of 48 s. The addin also waits up to
  120 seconds (was 60) for the installer to answer. The shipped copy is synced
  from the team original.

# shinyAssistantUI 0.5.9.9011

* Queued messages are now listed above the composer, below the approval dock
  (the request to answer now, then what is sent next, then the input box).
  Each row shows the first two lines of the message (full text on hover), with
  a pencil to edit and a cross to remove it; "Cancel all" appears from two
  items. Edit takes the message out of the queue and puts its text back in the
  composer (after a new line when the composer already has text). A recovery
  continuation sent by the backend shows as "Continue…" and can only be
  removed. Only the current conversation's queue is shown; every conversation
  keeps its own. The queue is a small external store (`srcjs/message-queue.ts`)
  that the list reads with `useSyncExternalStore`, so typing does not touch it
  and queue changes re-render only the list; no timers or polling.
* Submissions waiting for the service ("N submissions waiting" / "Cancel
  waiting") are not in this list: they are already shown as user messages in
  the conversation and reserved with the backend. Queued messages of a thread
  are still sent only after that thread's waiting submissions.

# shinyAssistantUI 0.5.9.9010

* Viewer restore: the addin page now also reports that it is going away with a
  small `navigator.sendBeacon` POST on `pagehide` (its own, or the IDE page's).
  When the Viewer frame was torn down after the page's WebSocket had already
  dropped, the Job did not see the session end (the proxy kept the server side
  of the socket open) and the page's unload report could not arrive, so a page
  that had just gone hidden stayed blank for the 10 min hidden-page limit. The
  beacon goes to a URL of the page's own Shiny session
  (`session$registerDataObj`, served only by the Job's app) and carries a
  random per-process token from the `viewerRestore` addon config
  (`beacon = list(url, token)`, never logged). The Job accepts only a POST of at
  most 1 KB with that token, ends that page session once (lifecycle log
  `page_end reason=beacon_page_hide` / `beacon_ide_unload`) and, when it was
  the last open page, shows the addin again after the usual 4 s. A page that is
  heard from again after its beacon counts as open again. Pagehides into the
  back/forward cache send nothing.
* A hidden page now counts as gone after max(3 heartbeats, 180 s) without a
  heartbeat or page-state report (was max(2 heartbeats, 10 min)); option
  `shinyAssistantUI.hidden_silent_secs` sets the 180 s. A page taken for silent
  that pings again still stops the asks (`viewer_restore_stop reason=page_alive`).
* Pages that fall silent (ghost sessions whose Shiny session never ends) now
  leave the open-page count when they pass their limit, logged as
  `page_end reason=silent`; before, `open_sessions` kept growing (1 to 6 in one
  Job) until the Job ended. The silent check now fires when the first page
  would fall silent rather than the last, still as one pending timer. A late
  Shiny end of such a page is ignored instead of ending another page.

# shinyAssistantUI 0.5.9.9009

* A turn the Claude CLI starts by itself (a `<task-notification>` after a
  background agent or Monitor, a scheduled wakeup) now shows as running, like a
  turn you sent: the generating state and Stop appear, and the last reply no
  longer offers Refresh (regenerate) while it runs. Stop interrupts the CLI for
  that conversation, as `/interrupt` does; the Stop confirmation for running
  background agents still applies. The R side sends `<id>:background-run` with
  `source: "cli"` when the turn opens and again with `running: false` once its
  final snapshot is out, when it fails, or when the CLI closes (idle reclaim,
  retire, Quit). A page that opens the conversation during the turn gets the
  running notice after the history. If the end notice is lost, the first
  snapshot of the conversation that is no longer marked still running ends it;
  after Stop the page also ends it on its own after 15 s.
* During such a turn the composer behaves as during a turn you sent: Enter does
  not send, and the Queue button queues the message, which is sent when the
  turn ends (sends that wait for the service keep "Cancel waiting"). Before, a
  message started a new run at once, and the CLI turn's later snapshots were
  held back until that run ended. Snapshots of the CLI turn are applied while
  it runs.
* Between turns, background agents that are still working do not show the
  conversation as running; the background activity bar covers them.

# shinyAssistantUI 0.5.9.9008

* Approval dock: waiting permission requests are answered in a box above the
  composer, one at a time, headed "1 / 3 · <agent>" (the background agent's
  description, or "Main conversation"). Approve, Deny and the "Always allow"
  options work as on the card. The message list keeps a one-line "Waiting for
  approval below" row in place of each waiting card and shows the decision there
  afterwards, so answering no longer changes the list's height. The count
  includes requests the CLI already sent that wait behind the shown one (new
  message `<id>:approval-queue`, resent when a page opens the thread). With the
  Kiro backend the count comes from the cards on the page. Questions and forms
  (AskUserQuestion, AskUserForm) stay in the list as before.

* Background sub-agent approval cards no longer flicker while background agents
  run. The sub-agent's call is not part of the history snapshots the page
  receives after every main-conversation message, so an answered card used to
  vanish on the next snapshot and an unanswered one moved to the end. The page
  now keeps these cards in place until a snapshot contains them or their agent
  ends (at most 64 per conversation), the card sits under its Agent call, and
  messages a snapshot repeats unchanged are not redrawn.

# shinyAssistantUI 0.5.9.9007

* claude-kiro (the shipped installer copy, synced from the team's original) now
  restarts the kiro.rs proxy when the Kiro API key changed since it started.
  kiro.rs reads the key only at start-up, so after a new key went into
  `~/.bashrc` the old proxy kept answering 403 and was reused, because it still
  answered `/v1/models`. The launcher compares the key in the proxy's start-up
  environment with the current one; a proxy kept by `--ensure-proxy` or used by
  other sessions is restarted detached. `--stop-proxy` that answers
  `PROXY|in-use|N` now also says on stderr that `claude-kiro --probe <model>`
  restarts the proxy with the new key.

* With the Kiro backend, `ANTHROPIC_*` variables inherited by the R session (for
  example `ANTHROPIC_API_KEY` from `~/.Renviron`) no longer reach the `claude`
  process; only the claude-kiro overlay's values apply, as with the terminal
  launcher. Before, Claude Code sent `x-api-key` next to the overlay's bearer
  token and kiro.rs rejected every request with 401. The other backends are
  unchanged.

# shinyAssistantUI 0.5.9.9006

* A submitted AskUserForm card now lists each field with its answer (chosen
  options with a check mark, Yes/No for checkboxes, text as typed, "—" when
  empty), live and when the conversation is reopened from history. A cancelled
  form shows one "Cancelled" line. The separate read-only form summary is hidden
  when the card already shows the same form. Failed or refused calls, forms that
  could not be shown, and unknown results still show the raw arguments and result.

# shinyAssistantUI 0.5.9.9005

* A submitted or cancelled AskUserForm card now shows only its header row; the form
  summary below it shows the answers or the cancelled state. The card no longer
  repeats the raw arguments (title, fields) or the raw JSON result. Failed or
  refused calls, forms that could not be shown, and results in an unknown shape
  still show the arguments and the raw result.

# shinyAssistantUI 0.5.9.9004

* Waiting sends no longer stay stuck after a turn that ended without its final
  message (for example when the CLI went away). When the backend reports the run
  finished but its `done`/`error` message never reaches the page, the page ends the
  run itself after 3 s (15 s after Stop, to leave time for the drain) and sends the
  waiting messages in order. "Cancel waiting" now clears the waiting sends: the
  button passed its click event, which was read as a conversation id and matched
  nothing.

# shinyAssistantUI 0.5.9.9003

* Diagnostics: one `send_timing` row per Claude send, to see where the wait before
  a reply goes. Integer ms: `queuedMs` (submit to scheduler slot), `modelSwitchMs`,
  `coldConnectMs` (CLI start/resume; 0 when the client was reused),
  `consumerAcquireMs`, `sendingMs` (query write), `firstEventMs` (send to first CLI
  message), `firstTokenMs` (send to first top-level text/tool delta); flags
  `tokenSeen`, `reusedClient`, `resumed` (`"true"`/`"false"`); `cliVersion`
  (major*1e6 + minor*1e3 + patch from the CLI init message, 0 when unknown);
  `threadKey` (same hash as `history_snapshot`). Written at the first token, or at
  run end with `tokenSeen = "false"` and `firstTokenMs = 0`. Built from the existing
  run stages (`R/send-timing.R`); no new timers. No content and no ids.

# shinyAssistantUI 0.5.9.9002

* Diagnostics for history snapshots (investigating replies that appear only at the
  end of a turn the CLI started by itself, e.g. after an AskUserQuestion answer).
  New diagnostics event `history_snapshot` (`origin`, `outcome`, `threadKey`,
  `messageCount`): the Job writes one row per proactive snapshot it sends
  (`origin = "backend"`, `outcome = "sent"`), and the page one row per snapshot it
  receives, saying whether it was shown (`applied`) or why not (`not_current`,
  `window_detached`, `queued`, `stale_revision`, `run_active`,
  `after_run_mismatch`, `unknown_thread`, `deleted`); explicit history reads are
  `origin = "history"`. `threadKey` is the 32-bit hash used by `cli_idle_close`
  (same value on both sides); no ids or content. No new messages or timers.
* Tests: an AskUserQuestion answered in a running turn keeps the run live, and a
  CLI-initiated turn keeps publishing previews after the answer.
* The AskUserForm card (`mcp__ui__AskUserForm`) is open again while it waits, after
  the form is submitted and when the conversation is reopened, like AskUserQuestion.
  Since 0.5.8.9052 a closed "Tool ×N" run hides every card in it, and the ToolSearch
  that loads AskUserForm joined it into such a run. AskUserForm and A2UI surface parts
  now never join a run (`toolRunKeys()`), and the fallback card opens them by default
  (`useToolCard(alwaysOpen=)`).

# shinyAssistantUI 0.5.9.9001

* Long conversations can be read back to their first message. The browser still
  keeps at most 240 messages of a conversation, but the window now slides: an older
  page that does not fit evicts whole pages from the newest end instead of being
  dropped (and "Load older messages" stays). Scrolling back down (or "Load newer
  messages") re-reads the evicted pages with the cursors that fetched them; the newest
  page is kept aside and restored without a request. Sending, a live reply or Scroll
  to bottom first shows the newest messages again; a history replacement while reading
  older pages only refreshes the kept newest messages (`srcjs/message-window-pages.ts`).

# shinyAssistantUI 0.5.9.9000

## Conversation history

- Scrolling up through a long conversation with many collapsed tool rows ("Bash ×6") works again. The rows hidden inside a collapsed group kept a reserved height, which left large blank areas next to the groups and made the scroll position jump back while scrolling up. Hidden rows now take no space.
- The mouse wheel scrolls the conversation again while the pointer is over a tool result box. A result box that had nothing to scroll used to stop the wheel.

## Composer

- A conversation's unsent draft now keeps all its pasted or attached files when you switch to another conversation and back, in the order you added them; removing one or sending the draft updates it. Previously only the text was kept and the attachments were dropped on every switch. Attachments are kept in the page's memory only (up to 8 conversations and 64 MB in total; the oldest drafts lose their attachments first, their text stays), so a page reload still keeps only the text.

# shinyAssistantUI 0.5.9

User-facing summary of all development versions since 0.5.8.1.

## Viewer restore and connection

- After you log back in to Workbench, the addin returns to the Viewer by itself. If the first attempt does not show, it retries after a while, and the Background Jobs pane logs each step.
- After Reconnect or an automatic reconnect reloads the page, you return to the same conversation and draft.
- A page hidden in the background is no longer treated as gone or "not responding".
- When the addin is stuck, the page explains what happened and how to recover. The main session can detect an addin Job that no longer answers.

## Notifications and Stop

- New desktop notifications (on by default, can be turned off in Settings): you get an alert when a reply finishes, fails, or needs approval. "When to notify" can limit alerts to other conversations or to when you are away from the page.
- While background subagents are running, Stop or Esc asks for confirmation first, because stopping also ends those subagents.
- Approval cards no longer jump after they appear, so the buttons work on the first click.

## Right drawer: files and project

- Preview files in the drawer, shown by type (Markdown, code, CSV/TSV, HTML, images), with expand and download. Images can switch between Fit and 100%.
- New Project tab: browse project files one level at a time, filter by name, and see modified times.
- The end of a reply lists the files changed in that turn, each with a preview. Clicking a file name still opens it in RStudio.
- Folder and image paths in replies can be opened too. A folder outside the project is previewed in the addin first; "Show in Files pane" brings the Files pane to the front.
- File lists share one style: type tiles, folders first, column sorting, and a context menu.
- The Files tab has Back (Alt+Left), and the path line is a clickable breadcrumb.
- The sidebar and drawer can be resized by dragging. Each tab has its own default width.
- Markdown preview shows leading YAML front matter correctly.

## Tool cards and messages

- Edit tool cards show real file line numbers, and the added/removed counts in the title match the body.
- AskUserQuestion cards stay open after you answer, show the chosen answers, and no longer show the raw result.
- ToolSearch cards show which tools were loaded and no longer show "Session ended" after reopening.
- Bash results are shown as command output. Tools without a dedicated view no longer dump whole JSON, and more tools have their own icon and small view.
- Background activity shows live logs for subagents and shells.
- The model picker shows the Claude CLI's own model list. Context usage is shown in one place, the ring in the composer.
- Long user messages are collapsed by default, and their font size follows the Assistant text size setting.
- The first message sent right after the page opens no longer disappears.

## Idle reclaim

- When Claude Code processes idle for 30 minutes are reclaimed, the conversation you are viewing is kept, as are conversations with background tasks, scheduled tasks, or planned wakeups. Both reclaims and CLI self-exits log the reason.
- Replies the CLI starts on its own (for example after a background task finishes) are no longer shown as "stopped unexpectedly".

## Performance

- Session warm-up on open, git queries, deleting large sessions, and history paging no longer freeze the addin.
- Sending no longer waits for RStudio to respond when RStudio is busy.
- Streaming long replies and loading large session histories are faster. The `@` file index and the session list start faster from cold.
- New performance view (open it from the Orb), and main-loop stalls are recorded for troubleshooting.

# shinyAssistantUI 0.5.8.9059

- **页面刚打开就发送的第一条消息不再消失**（`srcjs/runtime.ts` 的 `onSessions`）。server 持久化模式下，空的会话目录快照（新用户、新项目）原来一律清空全部对话并新建一个空白对话；如果用户在第一份目录到达前（页面挂载后几百毫秒内）已经发送，刚发出的消息和回复被一起丢掉（回复仍在后台跑完，页面上看不到）。现在本页新建、已有消息或正在运行的对话保留，只去掉快照覆盖的服务端对话。门禁 `verify_inspector_mcp_kiro` 在发送不再有固定等待后 4/5 次复现（消息 313 ms 出现、398 ms 消失，紧接着页面换到新对话 id）。测试：`runtime.test.tsx` “an empty first sessions snapshot keeps a message sent before it arrived”。
- **发送打断进行中的历史刷新后，“Load older messages” 仍可用**（`srcjs/runtime.ts` 的 `onLoadThread`）。切回一个对话会重新读取历史（请求时先把 hasMore 清掉），若回复到达前用户已发送，这份历史因 run 已更新而不应用，但 hasMore 也没恢复，本轮结束前无法上翻。现在显示的消息里仍有这份历史的第一条时，沿用它的 cursor。门禁 `verify_long_task_lifecycle` 的 “active foreground can request older history” 偶发失败（12-17 一次）与此一致，未单独复现。测试：`runtime.test.tsx` “keeps older pages reachable when a send supersedes a history refresh”。
- **门禁时好时坏（OPT-054）**：按首轮失败日志逐个查明并改成按状态等待，不加长固定等待。
  - 新 `tests/verify/browser_nav.R`：`aui_navigate()` / `aui_reload()` 先注册 load 监听再导航、不等 Page.navigate 回复、以新文档 readyState 兜底，一个超时（原来 `navigate(); loadEventFired()` 在负载下错过已发生的 load，报 “timed out waiting for event Page.loadEventFired” / “… Page.navigate”）；`aui_send()` 等焦点、文字进入输入框、Send 可用，再按 Enter，并等输入框清空。用于 settings_ux、timestamps、connection_recovery、desktop_notify、inspector_mcp_kiro、storage_migration、history_search、p1_correctness。
  - `verify_desktop_notify`：假 CLI 的 SLOW_STREAM 支持 `hold_stream` 文件，页面确实隐藏后才放行回复结束（原来 4 s 的回复可能在页面隐藏前就结束）。
  - `verify_storage_migration`：迁移延迟 6 s → 30 s（应用一开始服务就计时，Pod 上页面挂载曾超过 6 s），完成等待相应加长；端口改随机。
  - `verify_p1_correctness`：点击先等目标位置连续不变且命中，悬停后再确认仍命中才按下（曾点到回复的 `<p>` 而不是 Refresh）；Refresh 等本轮真正结束再点。
  - `verify_history_search`：时延阈值改为每个查询 3 次重复取最小值（单次在 Pod 上波动 100–300 ms）；点击只滚动一次再判稳定、悬停后复核（曾点到 “Show more” 上一行）。
  - `verify_cpu_pressure`：阻塞 2 s → 3 s、事件循环滞后阈值 1 s → 1.5 s（Pod 上真实滞后略超 1 s 把 PSI 恢复判为未恢复）；PSI 已清除但被真实滞后挡住时，凭 guard 自己的证据（reason loop_lag、滞后 ≥ 1.5 s）判通过。
  - `compare_sdk_memory.R`（`verify_foreground_pump`）：启动、浏览器、历史加载有自己的上限（180 s），`events × interval + 45 s` 只算被测的那一轮。
  - `verify_timestamps`：随机端口、等 Listening、失败时退出码 1。
- **AskUserQuestion 卡片回答后保持展开，去掉原始结果**（`srcjs/tool-ui/ask-user-question-tool.tsx`、新文件 `srcjs/tool-ui/ask-user-question-result.ts`、`srcjs/tool-views/ToolArgsView.tsx`、`srcjs/tool-ui/tool-card-frame.tsx`、`srcjs/tool-ui/tool-header.ts`）。仅 Claude 后端（Kiro 没有对应工具）；不新增 R 消息、输入或定时器，R 端不变。
  - 回答（Submit）或跳过后卡片展开，结果到达时也保持展开；历史里这个工具默认展开（`useToolCard` 新选项 `openOnSettle` 与 `completedDefaultOpen: true`）。用户仍可手动收起。连续多个 AskUserQuestion 不再并进收起的 “AskUserQuestion ×N” 组（`toolRunKeys` 与 9056 的 `defaultOpen` 同样处理）。
  - 选中的选项后面加 ✓（`data-question-check`）；“Other” 里输入的文字显示为单独一行 “Other: …”（带勾）；选择题不再重复显示 “Answer:” 行（文字/数字题仍显示）。结果里的用户备注（notes）与所选 preview 显示在对应问题下（`data-question-notes` / `data-question-preview`）。答案与 ✓ 已表示批准，卡片下的 “✓ Approved” 行不再显示。
  - 原来的 Result 块（实时是 CLI 的 `tool_use_result` JSON，历史是 “Your questions have been answered: …” 文字）不再显示。只在以下情况加一行说明（`data-ask-result-note`）：被拒绝/跳过 → “Declined”；出错或中断 → 错误第一行；结果里记录的答案与卡片显示的不同 → “Recorded answer differs — Color: Red”。卡片本身没有答案时（例如在终端里回答），用结果里的答案补上，不加说明。结果格式认不出时照旧显示原 Result 块，不丢信息。
  - 结果解析：结构化结果读 `answers` / `annotations`；文字结果认 CLI 2.1.x 的三种开头（“Your questions have been answered: ” / “The user answered: ” / “User has answered your questions: ”），按已知问题文字定位每个 `"问题"="答案"`（答案里可以有引号和逗号），再读 ` selected preview:` 与 ` user notes: `。多选答案的逗号串与数组视为相同。
  - 测试：`srcjs/tool-ui/ask-user-question-result.test.tsx`（解析与显示规则；实时回答后与结果到达后保持展开、历史从文字补答案、拒绝、答案不同、Other 文字与备注、多选、未知结果保留原块、不并组）；更新 `ask-user-question-tool.test.tsx`、`ToolArgsView.test.tsx`。门禁 `verify_askuser_card.R`（新夹具 `askuser_card_app.R`）；`verify_askquestion.R` 按新显示更新断言。
- **Edit 工具卡：真实文件行号，标题与正文的增删数一致**（`srcjs/tool-views/edit-diff.ts`、`R/tool-view.R` 的 `.claude_edit_patch()`）。
  - **行号缺失的原因**：卡片只在已知真实起始行（`annotations.diffStartLine`）时显示行号列；该行号在工具执行后由 `tool_use_result$originalFile` 推出。当前 Claude Code 的 Edit 结果常把 `originalFile` 置为 `null`（本机近两天的会话里约六成是 null），自动编辑又在插件读盘前已执行，于是行号列被隐藏。结果里始终带有 `structuredPatch`（jsdiff 的 hunk：`oldStart/oldLines/newStart/newLines/lines`）。
  - **现在**：Edit / MultiEdit 的成功结果把 `structuredPatch` 校验后作为 `annotations.diffHunks` 发给页面（实时：结果到达时重发一次工具卡；历史：索引读取只保留 Edit/MultiEdit 的 hunk，`.claude_msgs_to_thread()` 放进 artifact）。正文按 hunk 显示 git 风格的 diff：上下文行、每行真实的旧/新行号，不相邻的 hunk 之间是一行 `⋯`（`data-slot="diff-viewer-gap"`）；`replace_all` 的多处替换也各自带行号。超过 `shinyAssistantUI.edit_patch_max_lines`（默认 4000 行）或格式不对的 patch 不发送。
  - **没有 patch 时**（工具还在运行、出错、旧的 SDK 历史路径）：仍用 `diffStartLine`；两者都没有就继续隐藏行号列，不显示从 1 开始的片段内序号（看起来像文件行号但不是）。
  - **增删数**：标题的 “+N −M” 原来按公共前后缀之外的行数算（`lineChange()`，已删除），正文用 jsdiff `diffLines()`，而 `diffLines()` 把末尾没有换行的 “b” 与 “b\n” 当成不同行，例如 `a\nb` → `a\nb\nc\nd` 标题 +2 −0、正文 +3 −1。现在两者都来自 `editDiffLines()`（有 hunk 时按 hunk 计数），片段比较前统一补末尾换行；分散的改动标题也不再把中间未变的行算进去。
  - 行号列只有一列：删除行显示旧行号，其他行显示编辑后文件里的行号（原来未变的行显示旧行号，插入几行之后的上下文会和新增行的行号重复）。
  - Write 卡片仍是代码视图，不用 patch。
  - 测试：`srcjs/tool-views/edit-diff.test.ts`、`ToolArgsView.test.tsx`、`resolve.test.ts`；`tests/testthat/test-edit-patch-hunks.R`、`test-edit-diff-live-race.R`（`originalFile = null` 的自动编辑）。门禁 `tests/verify/verify_edit_line_numbers.R`（假 CLI `fixtures/claude_edit_patch.py`）。

# shinyAssistantUI 0.5.8.9058

- **R 热路径提速：回复流处理与大会话历史**（`R/handlers.R`、`R/history-pager.R`；基准脚本 `tools/bench/`，不进包）。先用 Rprof + `bench::mark` 在合成数据上测量（5,036 条 CLI 消息的回复流；20 MB / 100 MB 的合成 transcript，形状仿真实会话：逐块的 assistant 记录、带 `toolUseResult` 的工具结果、progress/system/attachment、compact 与 sidechain；不读用户 transcript），只改测出来的瓶颈，结果与原实现逐值相同（`tools/bench/compare-history.R` 在 20 MB 与 100 MB 上逐项 `identical()`）。以下数字为 Workbench Pod（large）上的中位数。
  - **回复结束时的文字去重是 O(流式文字长度 × 消息文字长度)**（`.claude_terminal_suffix()`）：每条 AssistantMessage 与回合结束时都要找“已流式文字的结尾”与“消息文字开头”的最长重叠，原实现从最大长度逐个试，每次对整段流式文字取两次 `substr()`。消息文字与流式文字不一致时（例如两轮之间的分隔不同），一轮 80 KB 的回复要几十秒，期间 Job 主线程阻塞。现在只取流式文字末尾 `min(两者长度)` 个字符，先试完全重叠（常见情况，一次比较），否则用码点多项式哈希一次算出所有可能的重叠长度，再逐个用原来的 `identical()` 确认（非 UTF-8 / latin1 文本退回按首字符筛选的精确比较）。`identical(trimws(a), trimws(b))` 改为只扫两端空白的等价比较。5,036 条消息的回放：消息文字与流式文字不一致时 101 s → 1.95 s；一致时（CLI 的正常情况）2.28 s → 1.62 s（454 → 321 µs/条）。单次调用（本机）：流式 68 KB、600 字符的消息不重叠 134 ms → 0.9 ms；流式 136 KB、末尾 2 KB 与 22 KB 消息的开头重叠 10.5 s → 36 ms。
  - 同一流程里每个文字片段的 `nzchar(trimws())` 改为一次 `grepl()`，`.claude_passive_message()` 改为一次 `inherits()`，`flush_tool_blocks()` 没有工具块时直接返回。
  - **索引构建**（`.history_parse_index_range()` / `.history_parse_index_line()`，大文件在后台进程，追加的 < 4 MB 在主线程）：换行查找用 `grepRaw()`（原来 `which(buffer == 0x0A)` 每个字节分配 4 字节逻辑向量），逐行解析用 `jsonlite::parse_json()`（`fromJSON()` 会先对短字符串做 validate 并当作 URL/文件路径检查），`renderable` 的空白判断与 `.is_synthetic_system_user_text()` 不再先 `trimws()` 复制整段文字；`.history_index_columns()` 用原语 `[[` 取列，字段类型不符时退回逐项检查。解析结果不变，`.history_index_parser_schema` 不升级，已有 sidecar 继续有效。20 MB：1.73 s / 296 MB 分配 → 1.34 s / 136 MB；100 MB：8.79 s / 1,585 MB → 6.55 s / 789 MB；列计算 100 MB 0.90 s → 0.48 s。
  - **历史转换**（`.claude_msgs_to_thread()`）：工具卡的 `argsText` 原来每个工具调用一次 `jsonlite::toJSON()`（约 0.2 ms 的参数匹配与分派），现在整页一次 `toJSON()` 后按顶层逗号切分（`.claude_json_texts()`，字符串作为整体 token 跳过；非普通列表、出错或数量不符时退回逐个调用）。全量转换 27,913 条：3.77 s → 2.67 s；20 MB 0.67 s → 0.54 s。单页（约 50 条）基本不变（100 MB 0.110 s → 0.106 s）。
  - **回合结束后的尾部同步**（`.claude_index_tail_messages()`，主线程）：每个单元的字节数原来在循环里逐个算，每次把全部工具结果 id 与该单元的工具 `match()` 一遍；现在对可能用到的最新 `max_units` 个单元一次算完（按 id 汇总结果字节）。100 MB：0.184 s / 41 MB → 0.138 s / 15 MB（有缓存时本机 136 → 82 ms）。
  - 项目树、文件夹列表、文件引用确认本轮没有测到明显耗时，未改。
  - 测试：`tests/testthat/test-perf-hot-paths.R`（`.claude_terminal_suffix()` 对照原二次实现的 1,000 组随机文本含 emoji/中文/空白与 latin1；长回合不重叠 < 5 s；`argsText` 批量与逐个 `toJSON()` 相同，含引号、括号、反斜杠、Unicode、空列表、带 class 的值；可见文字与合成通知判断对照 `trimws()` 版本；索引列快路径与退回）。基准：`tools/bench/gen-transcript.R`、`bench-history.R`、`bench-stream.R`（假 client 经 `make_claude_handler()` 回放，`match` / `mismatch` 两种文字）、`compare-history.R`。

# shinyAssistantUI 0.5.8.9057

- **Stop 会同时结束后台子代理时先确认**（`srcjs/components/assistant-ui/stop-confirm.tsx`、`srcjs/task-monitor.ts` 的 `countInterruptEndedAgents()`、`thread.tsx` 的 Stop 按钮、`composer-input.tsx` 的 `EscapeStopPlugin`）。Stop 经 SDK `interrupt` 打断回复（`R/handlers.R` 的 `begin_interrupt` → `client$interrupt()`），Claude Code 随后结束这个对话的全部后台子代理（CLI 2.1.351 的说明：“the sweep of background subagents when an SDK or IDE client interrupts”，系统消息 `agents_killed`），没有保留它们的选项；子代理自己开的 shell 随之结束（`killRunningShellTasksOwnedBy … owner_ended`）。主对话开的后台 shell 与 Monitor 不在这次清理里。
  - 现在当前对话有后台子代理在跑时，点 Stop 先弹出页面内确认框 “Stop this reply? / Stopping will also end N background agent(s). Stop anyway?”，按钮 [Cancel] [Stop]；焦点在 Cancel，Esc 等同 Cancel。没有后台子代理时 Stop 照旧立即生效。
  - 输入框里按 Esc（运行中时等同 Stop，原来由 `LexicalComposerInput` 的 `cancelOnEscape` 直接打断）走同一个确认；打开的 `/`、`@` 菜单仍先收到 Esc。
  - N 只数页面已有的后台活动数据（`selectBackgroundActivity`）：任务类型含 agent（`local_agent` / `remote_agent`）、出现在 CLI `background_tasks_changed` 快照里（前台 Agent 调用从不在快照里，本来就随回复结束）、未结束、未在 Stop 中的任务，嵌套的子代理也算；shell（`local_bash`）、Monitor 不算。不新增 R 消息、输入或定时器。Kiro 后端没有后台任务事件，N 恒为 0，行为不变。
  - 测试：`srcjs/components/assistant-ui/stop-confirm.test.tsx`。门禁 `verify_stop_confirm.R`（`stop_confirm_app.R`：无后台任务、只有前台 Agent 时立即停止；2 个后台子代理 + shell + Monitor 时弹框、文案为 2、Cancel / Esc 不停、输入框 Esc 也弹框、确认后才停）。

- **审批卡出现后不再跳动**（`srcjs/components/assistant-ui/markdown-text.tsx`）。回复先发一段文字、紧接着发工具调用时，文字消息在审批卡第一次绘制时还是空的：逐字显示（`useSmooth`）只在 effect 里补上已结束消息的全文，所以文字晚一帧才出现，把下面的卡片推下 26 px，下一帧视图跟随到底部又把它推回原位。点卡片按钮的人或门禁会点到旧位置（`verify_tool_approval.R` 在 Pod 上约 60% 失败，12-14 起）。现在不是最后一条的消息关闭逐字显示与延迟渲染（`markdownRevealProps()`），在同一次提交里显示全文；最后一条消息的流式效果不变，消息外（文件预览、测试）照旧。逐帧记录（Pod，各 3 次）：改前卡片第一帧 “Deny & tell Claude…” 中心 y = 267.5，约 16–20 ms 后文字消息（“checking...”）从 0 变为 26 px 高，按钮到 293.5，再约 33 ms 视图跟随到底部回到 267.5；改后从第一帧起就在 267.5，1.5 s 内不再变化。消息列表里的 “Generating…” 卡片（`aui_warming`，38 px）和 “●” 指示（17 px）全程高度不变、只随内容整体移动，这个夹具里没有 “requesting” 状态行，所以它们都不是原因。
  - 测试：`srcjs/components/assistant-ui/markdown-text.settled.test.tsx`。门禁 `verify_tool_approval.R` 的 `click_sel` 改为瞬时 `scrollIntoView`，并等目标位置连续 2 次 100 ms 采样不变（最多 2 s）再点击（视口是 `scroll-smooth`，原来测完位置后滚动还在进行）。

- **桌面通知新增 “When to notify”**（`srcjs/desktop-notify.ts`、`srcjs/components/assistant-ui/settings-controls.tsx`、`srcjs/runtime.ts`）。Settings “Desktop notifications” 下方新增选择框，默认 `other`。
  - 何时发：回复结束、出错、出现审批卡时，按 Settings 里 “When to notify” 决定（存在本浏览器 localStorage `aui-desktop-notify:v1:mode`，与开关同一命名空间；没存或值不认识时为 `other`；开关的存值与默认开不变）：
    - `other`（默认，“Other conversations, or when I'm away”）：事件所属对话不是本页当前显示的对话；或是当前对话但用户离开了。用于在项目 A 的对话里工作时，项目 B（Workspace）或同一插件里另一个对话的回复结束。
    - `always`：每次都发，包括正在看的对话。
    - `away`（“Only when I'm away”，即原规则）：只在离开时发。
    “离开”指页面隐藏（`document.visibilityState === "hidden"`）或 IDE 窗口没有焦点（同源时看 `window.top.document.hasFocus()`，否则看本页）。在 RStudio 里切到 Console 等别的窗格不算离开，IDE 顶层窗口仍有焦点。用户点 Stop 的回复不发。开关关闭时选择框禁用，选项保留。
    其他对话的事件怎样到达本页：回复的结束/出错走 bridge 按对话存的 run 回调，切到别的对话后发起回复的页面照样收到（不清回调）；审批卡在有 run 时走 run 回调，没有 run 的对话（例如 Plan 207 重开后接回的后台回复）走已有的后台工具回调（bridge 只为已知 threadId 的无 runId 工具事件使用）。没有新增消息、定时器或轮询。点击其他对话的通知会切到该对话，Workspace 下经已有的 `onSwitchToThread` 一并切换项目（`<id>_set_working_dir`）。
  - 多个页面：结束、出错与审批事件只发给发起回复的页面，其他页面收不到，所以 `other` / `always` 下也只有那一页发；补发记录只被消费一次；tag 兜底去重。门禁实测同一 Job 两个标签页、`always`：一次回复一条通知。
  - 测试：`desktop-notify.test.ts` 的决策表（模式 × 是否当前对话 × 可见性 × 顶层焦点 × 种类，72 例）、模式读写与默认、没有当前对话读取函数时 `other` 退回离开规则、`setMode` 立即生效、开关关时不读当前对话、可见页面补发只在 `always`；`runtime.desktop-notify.test.tsx` 覆盖切到别的对话后原对话回复结束（可见且有焦点）在 `other`/`always` 发、`away` 不发，当前对话只在 `always` 发，Workspace 里另一项目对话的后台审批在可见页面发、点击切到该对话并切换项目；`settings-controls.test.tsx` 覆盖选择框；门禁新增：可见且有焦点、显示 Beta 时 Alpha 的回复结束在 `other`/`always` 发一条、`away` 不发，Beta 自己的回复只在 `always` 发，Settings 选择框写入模式，同一 Job 两个标签页 `always` 只发一条。

# shinyAssistantUI 0.5.8.9056

- **空闲回收不再关掉还有无人值守工作的 Claude Code 进程**（`R/cli-idle-unattended.R`、`R/handlers.R` 的 `thread_busy` / `retire_consumer`）。关闭 CLI 会结束它的整个进程树（`.disconnect_claude_client_safely()` 结束残留后代），会话级定时任务也只活在这个进程里，所以过夜的后台 shell、Monitor、后台子代理、CronCreate / `/loop` / ScheduleWakeup 都会被一起杀掉。原来只看 task_started / task_notification 建的任务表；现在一个对话在以下情况也算忙，不回收（只用 handler 已经收到的消息，不新增对 CLI 的轮询或定时器）：
  - CLI 最近一次 `background_tasks_changed` 快照里还有任务（shell 与 Monitor 是 `local_bash`，子代理是 `local_agent` / `remote_agent`，其他类型也算）。
  - 定时任务：CLI 的消息流里不报告定时任务，所以成功的 `CronCreate` 一直算，直到对应 id 的 `CronDelete`（结果里读不出 id 时，下一次 `CronDelete` 去掉最早的一个）；只固定一个时刻（分、时、日、月）的一次性任务在那个时刻后 30 分钟结束；其余在 `shinyAssistantUI.cli_idle_schedule_max_days` 天后结束（默认 7，即 CLI 自己让循环任务过期的期限）。`ScheduleWakeup` 算到它的延时过后 30 分钟，之后的调用替换前一个，`stop: true` 立即结束。失败的调用不算。连接关闭时一并清空（新的 CLI 没有会话级任务）。
  - 工作结束后照常要再空闲满 `shinyAssistantUI.cli_idle_minutes`（默认 30，0 关闭回收）才关；这个 option 不变。
- **CLI 自己退出时写明原因**：不是插件关的 CLI 结束后，Job 输出一行 `[CLAUDE] HH:MM The Claude Code process ended by itself (exit code N | signal N[, possibly out of memory]). The next message starts it again and resumes this conversation. ("项目 · 标题")`，生命周期日志加 `cli_exited`（exit_code / signal、project_key / session_key 哈希）；空闲时发现的退出在对话状态行显示同一句（原来是 “Claude Code process exited while waiting for messages.”）。
- 测试：`tests/testthat/test-cli-idle-unattended.R`（快照计数、CronCreate/CronDelete 与失败调用、无 id 的删除、循环任务过期、一次性任务时刻、ScheduleWakeup 替换与 stop、清空、handler 里有 shell 或 cron 的对话不回收、结束后再空闲才回收、退出说明与 processx 退出码/信号）。门禁 `verify_idle_cli_reclaim.R` 新增：假 CLI 报告一个 15 s 的后台 shell（真实 `sleep` 子进程）时 10 s 后 CLI 与 shell 都还在、shell 结束后再空闲即关闭；CronCreate 后 10 s 仍保留、CronDelete 后关闭；CLI 以退出码 3 自行结束时对话与输出都显示 “ended by itself (exit code 3)”。

- **发送时不再因 RStudio 慢而卡住插件**（新 `R/addin-ide-ipc.R`；`R/addin-context.R`、`R/addin.R`）。Background Job 里每个 rstudioapi 调用（包括 `isAvailable(child_ok = TRUE)`）都是一次到主会话的 IPC 往返：写请求文件，每 0.1 s 查一次回复，最长等 10 s（rstudioapi 0.19.0 `callRemote()`）；主会话忙（Console 在跑代码）时 Job 主线程就停在 `Sys.sleep()` 里。现场 7.08 s 的卡顿约 41% 在这里，而卡顿记录把它算到了 `git_branch` 头上（这些调用没有计时），页面同时显示 “The addin did not answer within 5 s”。
  - 一次 Send 原来要 10 次往返（输入框预览与提交各调一次 provider，每次 `isAvailable` ×2、`getSourceEditorContext` ×2、`documentSave` ×1）。现在 `isAvailable` 每个 Job 只问一次（超时不算答案，下次再问；Job 外照旧本地判断）；provider 每次只读一次编辑器上下文，同一对话与项目 1 s 内的预览与提交共用这次读取；编辑器内容与磁盘文件相同时不发 `documentSave`（文件 > 4 MB、读不了或不同时照旧保存）。
  - 发送路径上的调用（`ide_available`、`ide_context`、`ide_save_dirty`，以及回合结束自动揭示文件的 `ide_reveal_context`）最多等 option `shinyAssistantUI.ide_timeout_secs`（0.4 s，加上 0.1 s 的查询间隔约 0.5 s）；超时后 option `shinyAssistantUI.ide_slow_cooldown_secs`（10 s）内这些调用直接跳过（自动揭示也跳过，它的 `navigateToFile` 同样限时）。代价：IDE 慢时这次 Send 没有 `<ide_context>` 后缀、也不先保存文档；IDE 及时回复时行为不变。用户点击的操作（打开文件、Run in Console、目录选择框）仍用 rstudioapi 自己的超时。超时后主会话迟到的回复会被当成下一次请求的回复，所以每次调用前删掉残留的回复文件。
  - 所有 IDE 调用都进卡顿记录：上面几个标签加 `ide_navigate`、`ide_markers`、`ide_files_pane`。
- 测试：`tests/testthat/test-addin-ide-ipc.R`（假 IPC 文件：IDE 不回复时一次 Send < 0.8 s、冷却期内立即返回、rstudioapi 选项还原；残留回复被删；`isAvailable` 只问一次且超时不缓存；Job 外不缓存；一次读取、未改不保存、改了保存、换对话重读；末尾空行算相同；IDE 慢时自动揭示跳过、点击照常打开；插件里不再直接调 `rstudioapi::isAvailable`）。
- 门禁：`tests/verify/verify_main_loop_nonblocking.R` 新增 `ide_context_send_fast_ide` / `ide_context_send_slow_ide_3s` / `ide_context_send_after_slow`（子进程按 rstudioapi 的 Job IPC 文件应答，慢 IDE 3 s 后才回复；一次 Send = 预览 + 提交）。Workbench Pod，改前（8772ab1a）→ 改后：快 IDE 最大间隔 1.316 s / 10 次往返 → 0.290 s / 2 次；慢 IDE 30.679 s / 10 次 → 0.418 s / 1 次（无上下文）；IDE 恢复后 1.234 s → 0.117 s，上下文回来。

- **桌面通知（默认开，可在 Settings 关闭）**（`srcjs/desktop-notify.ts`、`srcjs/runtime.ts`、`srcjs/components/assistant-ui/settings-controls.tsx`，addon `desktopNotify`，Plan 214）。Settings 新增 “Notifications → Desktop notifications”，默认勾选；下方一行显示状态：on、等待浏览器权限、被浏览器阻止（说明在网站设置里允许通知后重载页面）、浏览器不支持（复选框禁用）。
  - 默认开：浏览器已授权（`Notification.permission === "granted"`，含同源 `window.top`）时不需要任何操作；从未询问过（`"default"`）时，用户第一次点 Send（或回车发送）在这次操作里同步调用一次 `Notification.requestPermission()`，不等待、不推迟发送，并在 localStorage `aui-desktop-notify:v1:asked` 记下已问过，以后不再自动询问（之后在 Settings 里关掉再打开会再问一次）；已拒绝（`"denied"`）时从不询问；浏览器不支持时不询问。用户在 Settings 里关掉会存为 `"0"` 并一直有效；没有存过偏好的用户（含 9055 之前关着的，那时“关”就是不存）按默认开。
  - 何时发：回复结束、出错、出现审批卡，且页面隐藏（`document.visibilityState === "hidden"`）或 IDE 窗口没有焦点（同源时看 `window.top.document.hasFocus()`，否则看本页）。在 RStudio 里切到 Console 等别的窗格不算离开，IDE 顶层窗口仍有焦点。用户点 Stop 的回复不发。
  - 内容：标题是对话标题，没有标题时用 agent 名（`ui_capabilities.agent_label`，不写死 “Claude”）；正文是回复的第一行（≤ 120 字，去掉 `**`、`` ` `` 等标记），或 “Waiting for your approval: <工具>”，或 “Error: <错误第一行>”。`tag` 为 `aui:<对话>:<done|error|approval>`，同一对话的同类通知替换旧的而不是堆叠。点通知：聚焦窗口（含同源顶层窗口）、切到该对话、关闭通知。
  - 页面离开期间结束的回复（Viewer 被清空、重载）：发起回复的页面在 localStorage `aui-notify-runs:v1:<inputId>` 记下对话与 run id（结束时删掉），`pagehide` 时把自己的记录标为离开；下一个收到该对话完整历史（`load-thread` 或主动推送的历史）且回复已不在运行（无 `custom.stillRunning`）的页面补发一次并删除记录，再次刷新不会重复；页面可见时只删除不发。超过一天的记录忽略。重开时回复仍在后台跑（Plan 207）走正常的结束通知。
  - 多个页面：结束、出错与审批事件只发给发起回复的页面，其他页面收不到；补发记录只被消费一次；tag 兜底去重。
  - 偏好存在本浏览器（localStorage `aui-desktop-notify:v1`），不进服务端设置文件：通知权限本身按浏览器授予；而且设置文件 v2 要求字段列表完全一致，加字段会让共用 `~/.shinyassistantui` 的旧版本（稳定库/Dev 库）把文件判为损坏。公开的 `assistantUIServer()` 应用没有这个 addon，不显示该设置。
  - 性能：不新增定时器或轮询，只挂在已有的结束/错误/工具调用/历史事件上；偏好关时每个入口立即返回，不读写存储、不访问 `Notification`；默认开后发送时多一次 `Notification.permission` 读取（只在从未询问时再读一次 localStorage）。回复正文在 `messagesMap` 提交后的 effect 里读取（无待发项时为空操作）。
  - iframe：无头 Chrome 实测同源 iframe（含 `sandbox="allow-scripts allow-same-origin"`）与顶层窗口共享通知权限，能直接构造通知；所以优先用本页的 `Notification`，本页没有时才用同源 `window.top.Notification`。无头 Chrome 没有权限提示框（未授权时 `requestPermission()` 直接返回 denied），门禁用 CDP `Browser.grantPermissions` 授权；真实 RStudio Viewer 里的提示框未在真实 IDE 里验证。
- 测试：`srcjs/desktop-notify.test.ts`（addon、偏好读写、Notification 来源、状态映射、离开判断（隐藏、顶层焦点、跨源）、第一行截断、标题/正文/tag、偏好关时零写入、只发一次、可见不发、Stop 不发、错误与审批、无权限不发、点击、开启时请求权限、拒绝为 blocked、离开补发与不重复、超过一天的记录、构造函数抛错）、`srcjs/runtime.desktop-notify.test.tsx`（运行时接线：结束正文取已提交的文字、审批、错误、可见/偏好关/无 addon 不发）、`settings-controls.test.tsx`（设置项）、`tests/testthat/test-contract-notify-inputs.R`（Claude 与 Kiro：审批卡带工具名、错误信息非空）、`test-addin.R` / `test-kiro-addin.R`（两种后端都声明 addon）。新门禁 `tests/verify/verify_desktop_notify.R`（假 CLI `fixtures/claude_desktop_notify.py`）。默认开的检查：单元测试覆盖无存值即开、显式关存 `"0"`、已授权不需操作即发、从未询问时第一次 Send 只问一次（第二次 Send、新页面都不再问）、denied/不支持/关闭时 Send 不问；运行时测试覆盖默认开即发、第一次 Send 问一次；门禁覆盖已授权无操作即发、显式关后隐藏页面不发且重载后仍关、denied 不问不发且显示 blocked、从未询问时第一次 Send 问一次且不耽误回复、第二次 Send 与重载后都不再问。
- **抽屉 Files 标签可以后退，路径行改为可点击的面包屑**（`srcjs/files-tab-history.ts`、`srcjs/components/assistant-ui/file-preview-ui.tsx` 的 `FilesTab` / `PathLine`）。原来在 Files 标签里打开文件夹后再点其中的文件，预览替换了列表，回不到该文件夹，也到不了上级文件夹。
  - 标题行左侧的 ← 按钮（aria-label “Back”）回到上一个视图（文件夹列表或文件），可连续后退；后面没有内容时禁用。焦点在抽屉内时 Alt+Left 等同 Back（在输入框里不拦截）。历史按插件页面保存在内存里（不写 localStorage），最多 50 条；最近 10 条连同列表/文件内容一起缓存，Back 到这些不发请求，更早的只记路径，Back 时再读一次；切换对话时随 Files 标签一起清空。
  - Back 恢复文件夹列表的滚动位置和表头排序，文件预览恢复所选视图（Rendered/Source/Changes）。新打开的文件夹沿用当前列表的排序（同以前），从顶部开始；Files 标签关闭后再打开的新文件夹用默认排序（同以前）。
  - 路径行是面包屑：`~ / pwb_runs / home_swap / old_…/`（已知家目录时，家目录写作 `~`；家目录从一次 `~/` 请求与 R 返回的 resolvedPath 推出，推不出就显示绝对路径；为此回复里 `~/` 开头的文件夹引用按原文请求列表，R 照旧展开）或 `/ data / …`。当前段不可点；其余各段在 Files 标签里列出该文件夹（复用 `op = "list"`，不切到 Project 标签，项目内的文件夹也一样）；凭据目录照旧拒绝并显示原有提示。文件预览的面包屑是各级父文件夹加文件名。宽度不够时沿用原来的中间省略，省掉的文件夹合成一个 “…” 按钮（title 为省掉的路径，点击展开整条路径）；复制路径按钮不变；页面没有文件夹列表能力时各段只是文字。
  - 文件夹视图标题行新增 Refresh（aria-label “Refresh folder”），只在点击时重新列出当前文件夹；不新增 R 消息、定时器或轮询。Recent 胶囊不变。
- 测试：`srcjs/files-tab-history.test.ts`（栈的进出、50 条上限、旧条目去掉缓存、家目录推断、`~` 显示、面包屑分段：`~/`、`/`、相对路径、中间省略与 `…/name` 回退）、`srcjs/files-tab-back.test.tsx`（Back 不发请求、可连续后退、恢复滚动/排序/视图、同一路径不入栈、reset 清空、未加载完的条目 Back 时重读、Refresh、Alt+Left 与输入框、面包屑点击与当前段）。门禁 `verify_project_tab.R` 新增：外部文件夹 → 文件 → Back（列表与排序恢复、无列表请求）、Alt+Left、指向 `~/.ssh` 的链接被拒绝后 Back、父级面包屑列出上级（一次请求、不切标签）、`~/outside/` 的面包屑以 `~` 开头且 `~` 列出家目录。
- **Project 树的修改时间改为树宽 ≥ 360 px 才显示**（`project-tab.tsx` 的 `DATES_MIN_WIDTH`，原 300 px）。9055 给树行加时间后，默认 320 px 抽屉里第 2 层的 30 字符文件名放不下（需要 184 px，只有 176 px；`verify_drawer_tab_widths.R` 失败）。现在默认宽度只显示名称，把抽屉拖到 ≥ 360 px 才显示时间；行的 title 仍是完整时间。仍用树视口已有的 ResizeObserver，不加容器查询或新的观察者。测试：`project-tab.test.tsx`（320 隐藏、360 显示、359 隐藏）；门禁 `verify_project_tab.R`（默认 320 隐藏、360 显示且 title 为完整时间、回到 320 隐藏）。
- **Files 标签与 Project 标签的标题区行距修正**（`file-preview-ui.tsx` 的文件夹/文件标题区与二进制/过大文件提示、`project-tab.tsx` 的标题区）。这些容器用 `grid gap-*`，bslib 页面里 Bootstrap 未分层的 `.grid { gap: var(--bs-gap, 1.5rem) }` 盖过 Tailwind，标题行与路径行之间多出约 18 px（同 9055 的 Files 列表）；改为 `flex flex-col` 加同样的 gap。插件里其他 `grid` + `gap-*` 的地方（本轮改动卡片、Changed 悬停卡、Context 视图、线程列表等）本版未改。

- **CLI 自己开始的回复不再显示为“意外停止”**（`R/handlers.R` 的 `thread_background_turn()` / `publish_persistent_messages()`，`R/server.R` 历史加载）：
  - 现象：Agent 启动 Monitor（或任何后台任务）后，CLI 收到 `<task-notification>` 会自己开始新一轮（用户没有发送）。这一轮停在工具调用时，插件把对话显示为 “Claude Code process ended”，并提示 “Continue from where it stopped.”，而 CLI 进程其实还在工作。
  - 原因：这一轮由空闲消费者处理（`on_idle_event`），中途的历史快照（空闲预览、上一轮结束后的历史跟踪）经 `publish_persistent_messages()` 发给页面；历史转换给停在工具调用的末条消息标 `endedAt`，页面上又没有运行中的回复，`detectInterruptedTurn()` 就显示了中断提示。`thread_running()` 只看前台回合，所以重新打开对话时也一样。
  - 修复：从这一轮的第一条消息起到 Result（或失败）为止，handler 记为后台回合（`record$idle_turn_open`，handler 属性 `thread_background_turn`）；期间发出的快照与重新打开对话时的历史都把末条消息标为 `stillRunning`（去掉 `endedAt`），与 Plan 203 的保留回复相同。只有 CLI 真正结束或 Job 重启后，中断提示才会出现。不新增消息、定时器或轮询；不改空闲回收（`reap_idle_clients` / `thread_busy`）。
  - 同样覆盖后台子代理完成通知唤醒的一轮停在 AskUserQuestion 等待回答时（13:15、14:02、17:39 的现场：问题卡与中断提示同时出现）。
  - 这一轮仍按完整的助手消息逐条显示（空闲预览），没有逐字流式和 Stop 按钮。
- 测试：`tests/testthat/test-claude-idle-proactive.R`（真实 handler + 假 SDK 客户端：上一轮结束后 CLI 自己开始一轮、停在 Bash 调用时发出的快照末条为 stillRunning 且无 endedAt；Result 后的最终快照不再标记）、`tests/testthat/test-keep-runs-on-disconnect.R`（后台回合期间打开历史：末条 stillRunning，不发 background-run；其他对话不受影响）。门禁 `tests/verify/verify_cli_initiated_turns.R`（假 CLI `fixtures/claude_cli_initiated.py`：启动 Monitor、结束本轮，2 s 后自己开始一轮、Bash 运行 25 s；检查工具调用出现、运行期间与重新加载并打开对话后都没有中断提示、结束文字出现、CLI 未被中断；另一对话里子代理完成通知开始的一轮发 AskUserQuestion：问题卡出现、等待期间无中断提示、回答送到 CLI；0 页面异常；Pod 上跑，修复前的包在三处“无中断提示”检查失败）。`test-claude-long-tasks.R` 两处空闲预览断言改为期望末条带 stillRunning。

# shinyAssistantUI 0.5.8.9055

- **抽屉里的文件列表统一样式：类型方块、同一排序、修改时间、表头排序和右键菜单**（`srcjs/file-preview.ts` 的 `fileTile()` / `entryTile()`、`FileTypeTile`、`srcjs/file-list.ts`、`srcjs/file-menu.ts`、`srcjs/components/assistant-ui/file-context-menu.tsx`、`project-tab.tsx`、`R/project-tree.R`）。按已确认的原型（方案 B：20 px 方块、26 px 行、无分隔线、圆角悬停行）。
  - 类型方块：Project 树和 Files 列表原来是 16 px 小字标签与单独的文件夹/锁图标，现在用与 Changed 卡片相同的方块（20 px）。没有动作色时按类型着色（`data-kind`，复用已有的 read/edit/web/agent/mcp/plan/shell/other 与活动条颜色，新增 PY、JS/TS、HTML、CSS、SQL、IMG、ZIP 七种；每对文字/底色 ≥ 4.5:1，测试按 WCAG 公式检查）。新标签 RMD、QMD、RDS（.rds/.RData/.rda）、PDF、ZIP（.zip/.gz/.tgz/.tar）、PKG（DESCRIPTION、NAMESPACE）、LOG；Changed 卡片保留动作色，标签一起更新（.Rmd 原来显示 R）。文件夹是琥珀色方块加文件夹图标（展开时换成打开的文件夹），凭据文件是锁图标；隐藏项与 git 忽略项方块 50 % 透明（隐藏项名称变灰，忽略项名称与时间 50 %）。
  - 顺序：两处都是文件夹在前，再按名称（不分大小写）。Files 列表原来只按名称混排。
  - Project 树每行右侧显示修改时间（今年 “MM-DD HH:MM”，往年 “YYYY-MM-DD”，title 为完整时间）；树宽小于约 300 px 时隐藏（容器查询）。R 端 `.project_tree_list()` 用已经在调用的 `file.info()` 的 `mtime`，不多读磁盘；回复里是与 `entries` 平行的一个数组 `mtimes`（毫秒，未知为 null，指向项目外的链接不带时间），页面按下标并回条目。每个条目加一个字段曾让 2000 项一页的 JSON 序列化慢约 40%（首次展开从约 1.06 s 到约 1.5 s），一个数组则测不出差别。
  - Files 列表表头 Name / Size / Modified 可点击排序，再点一次反向，文件夹始终在最上面；只在页面里排序（≤ 500 项），不发请求。时间列改为 “YYYY-MM-DD HH:MM”（原来的 “Dec 16, 2026, 12:02 PM” 在 118 px 列里被截断；不再每行调用 `toLocaleString`），title 为完整时间。
  - Files 列表行距修正：列表用了 `grid` 类，bslib 页面里 Bootstrap 未分层的 `.grid { gap: var(--bs-gap, 1.5rem) }` 盖过 Tailwind，行与行之间多出 24 px（行距 52 px）；改为 flex 列，行内网格用行内 `gap`。插件里其他用 `grid` 类且靠 Tailwind `gap-*` 的地方同样受影响（`globals.css` 的 `.aui-root .grid` 只回退了列模板与 `--bs-gap` 变量，`gap` 本身仍取 1.5rem 兜底），本版未改，记录待处理。
  - 右键菜单（base-ui Menu，每个插件一个实例，portal 到 `.aui-root`、fixed 定位）：Project 树行、筛选结果行、Files 列表行，以及回复里已确认的行内文件/文件夹引用。键盘：Shift+F10 或 ContextMenu 键打开，Esc 只关菜单（抽屉与放大的 Files 面板不跟着关），焦点回到原来的行。文件：Preview、Open in editor（图片不显示）、Show in Files pane、Copy path、Copy relative path（项目内为项目相对路径，项目外灰显）、Insert as @ reference（与 `@` 菜单同一格式，文件夹以 “/” 结尾）、Download（复用预览回复里的 `downloadUrl`；当前预览的文件直接用，其他文件点击时请求一次预览）。文件夹：Preview（Project 树与 Files 列表里在 Files 标签列出；项目内的行内引用照旧打开 Project 标签）、Show in Files pane、两种复制、Insert as @ reference，以及灰显的 “Download as zip · coming later”。凭据文件的 Preview / Download 灰显。Files 列表不可打开的行改用 `aria-disabled`（禁用的按钮收不到右键事件）。
  - 不新增定时器或轮询，不多读磁盘；方块查找返回共享的冻结对象（按扩展名缓存），树的窗口化不变；行的 class 直接拼接，不经 tailwind-merge。树宽判断用视口已有的 ResizeObserver（`data-narrow`），不用 CSS 容器查询。bundle 增加约 43 KB（base-ui Menu）。
  - 计时（`verify_file_list_perf.R`，同一个 Pod 上改前 0.5.8.9054 与改后交替各跑两次，毫秒）：Project 标签首次展开 2000 项目录（含 R 列目录）1113 / 1303 → 1165 / 1278（噪声范围内）；已加载后再次展开（只渲染）中位数 21 / 24 → 26 / 28；Files 标签 500 项列表首次 634 / 583 → 532 / 543，再次挂载中位数 242 / 262 → 242 / 250。再次展开多出约 5 ms：CPU profile 里脚本时间每次只多约 0.6 ms，其余是新增的日期列与方块的样式、布局与绘制。
- 测试：`srcjs/file-list.test.ts`（标签与类型、缓存、文件夹/锁图标、颜色对比度、排序与反向、时间格式、菜单项与能力、项目相对路径、@ 引用文本、菜单键）、`srcjs/components/assistant-ui/file-context-menu.test.tsx`（右键打开、插入引用、Shift+F10、文件夹项、Esc）、`srcjs/dir-list.test.tsx`（文件夹在前、表头排序、aria-disabled）、`srcjs/project-tree.test.ts`（mtime 解析）、`tests/testthat/test-project-tree.R`（条目带毫秒 mtime）。门禁 `tests/verify/verify_project_tab.R` 新增方块、时间（含 280 px 隐藏）、文件夹在前、右键菜单全部动作（复制、打开、Files 面板、插入、下载、凭据灰显、文件夹 Preview）、Files 表头排序；新门禁 `tests/verify/verify_file_list_perf.R` 计时 2000 项目录展开与 500 项列表渲染。
- **Markdown 文件预览正确显示 YAML front matter**（`srcjs/markdown-front-matter.ts`、`srcjs/components/assistant-ui/front-matter-block.tsx`）。以 `---` 开头的文件（如 Claude 的 memory 文件）在 Write/Edit 工具卡 Preview 与抽屉 Files 标签 Rendered 视图里，`---` 曾被当成分隔线 / setext 标题，`type: project` 等变成 `<h2>` 或挤成一段。现在第一行恰为 `---`、后面有一行 `---` 或 `...` 收尾时，这一块显示为浅色的 YAML 代码块（沿用现有高亮），正文照常渲染。没有收尾、`---` 后紧跟空行（分隔线）或不在第一行时与以前相同；空块不显示。只扫描开头的行（≤ 400 行），按内容缓存 16 份。Source 视图与聊天消息的 Markdown 不变。
  - 测试：`srcjs/markdown-front-matter.test.ts`（CRLF、`...` 收尾、无 front matter、未收尾、正文里的 `---`、空块）与 `srcjs/markdown-front-matter-render.test.tsx`（工具卡与 Files 标签两处）。
- **ToolSearch 卡片显示加载了哪些工具，重开后不再是 “Session ended”**（`R/handlers.R` 的 `.claude_tool_result_content_text()`）。用户报告：重开的会话里 `ToolSearch(select:WebSearch)` 的结果是 “Session ended”。Claude Code 给 ToolSearch 的 tool_result 内容是 `{"type":"tool_reference","tool_name":"WebSearch"}` 块，不是文字。历史转换（`.claude_msgs_to_thread`）只取块的 `text`，得到空串，于是走了“没有结果记录”的回退 “Session ended”；实时路径把 `tool_use_result`（`matches` / `query` / `total_deferred_tools`）当 JSON 显示。现在 tool_reference 块显示为 “Loaded tools: WebSearch”（多个按顺序用逗号连接），实时与历史相同；ToolSearch 的 `tool_use_result` 归入按文字显示的结构。有结果记录但没有可显示内容（只有未知块、内容为空）时显示 “(no text result)”，卡片照常结束（实时路径内容为空时原来传 NULL）；含图片块的结果照旧原样传给卡片。只有找不到结果记录时才是 “Session ended”。ToolSearch 仍按 `INTERNAL_TOOLS` 并入后面的 “WebSearch ×N” 组（组名与计数只算真实工具），分组未改。
  - 测试：`tests/testthat/test-tool-reference-result.R`（实时：有/无 `tool_use_result`、多个工具、未知块、空内容；历史：tool_reference、只有未知块、缺结果记录仍为 Session ended）。门禁新增 `tests/verify/verify_toolsearch_result.R`（假 CLI `fixtures/claude_toolsearch.py`：ToolSearch → tool_reference 结果 → WebSearch，临时 HOME）：修复前 4 项失败（实时显示 JSON，重开后 “Session ended”），修复后实时、回合结束、重开三处都显示 “Loaded tools: WebSearch” 且归在 “WebSearch ×1” 组下。

# shinyAssistantUI 0.5.8.9054

- **Files 标签里的图片按面板缩放，可切换 Fit / 100%**（`srcjs/image-fit.ts`、`srcjs/components/assistant-ui/file-preview-ui.tsx` 的 `ImageView`）。用户报告：约 520 px 宽的面板里预览 800×300 的 PNG，图片按原尺寸显示、右侧被切。原来的写法是 grid（`grid gap-2 p-3`）→ flex（`flex items-center justify-center`）→ img（`max-w-full`）：img 是 flex 项、flex 容器又是 grid 项，两层的 `min-width: auto` 都按图片的固有宽度算最小尺寸，`max-w-full` 能否压住它取决于浏览器怎样解析这条链。在 9053 的已安装包与无头 Chromium 里实测这条链能缩到面板宽（1400 / 720 / 520 px 视口下 800×300 分别显示为 629 / 317 / 453 px），用户截图的裁切没能在这里复现；外层 `aui_inspector_body` 是 `overflow: hidden`，`aui_files_scroll` 是 `overflow: auto`。为了不再依赖这条布局链，现在按面板实测的可用宽度和可见高度算出图片的像素宽高直接写到 img 上，各层加 `min-w-0` / `min-h-0`，图片容器自己滚动。
  - Fit（默认）：等比缩小到面板宽度，太高时以抽屉可见高度为上限；只缩小不放大，小图保持原尺寸。
  - 100%：点图片或尺寸行右侧的 “100%” / “Fit” 按钮切换；原始大小时在图片框内滚动，面板与页面宽度不变。放大（expand）模式同样适用。小图（Fit 与 100% 相同）不显示按钮。切换另一个文件回到 Fit。
  - 尺寸行显示当前比例，例如 “800 × 300 px · 65%”（缩小时不会四舍五入成 100% 或 0%）。
  - SVG：读取根标签的 `width` / `height` / `viewBox`（只看数据 URI 开头 4 KB）；有固定尺寸时与位图相同；没有固定尺寸（无 width/height 或用百分比）时按面板宽度、viewBox 比例显示（过高同样缩小），不能切换，尺寸行写 “No fixed size · fits the panel width”。SVG 仍只经 img 显示。
- 测试：`srcjs/image-fit.test.ts`（缩放比例、宽图/高图/小图、切换、百分比取整、SVG 尺寸解析与无尺寸 SVG）。门禁 `tests/verify/verify_file_preview_render.R` 新增 1600×300、300×1600、40×40 三张图在抽屉 420 / 600 px 下的检查（Fit 时 img 的 getBoundingClientRect 完全在面板内、比例不变、小图不放大；100% 时为原始尺寸、图片框可滚动、页面与面板 scrollWidth 等于 clientWidth）、放大模式与无尺寸 SVG。

# shinyAssistantUI 0.5.8.9053

- **打开会话时的预热不再卡住主循环**（`R/handlers.R` 的 `warmup` 属性、`R/server.R` 的预热泵）。用户 Job 的墙钟 Rprof（9.36 s，0.02 s 采样）显示：预热经 `get_client()`（未传 `async`）→ `.claude_connect_with_resume_policy()` → `connect_new_client(async = FALSE)` → SDK 的同步 `client$connect()`，占 8.48 s（90.6 %），`--resume` 大会话时页面停 4–13 s。Plan 143 只把前台发送改成了 `connect_async()`。现在预热也用 `get_client(async = TRUE)`：连接中返回 promise（属性 `cancel`），连上后再发模型列表（`on_commands`）并启动 idle；已连接或同步的假 client 照旧直接返回。预热泵等 promise 结束（成功或失败）后才清掉 warming 指示、处理下一个，同一时间只有一个预热。
  - 预热未完成时发送：复用同一个正在初始化的连接（`pending_connections`），不起第二个 CLI。发送参与后（`warmup_inflight` 记录被标为 joined），取消预热不会关闭这条连接；发送先开始连接时，之后的预热只等待、不能取消它。
  - 取消：打开另一个会话（`load_session` 的 threadId 不同）、归档/删除该会话、页面关闭（session teardown）都会取消还在连接的预热，经 Plan 143 的 `pending$cancel()` 结束初始化中的 CLI，之后的发送重新冷启动。预热失败只清掉状态，不影响之后的发送。
  - 没有新增 `later` 轮询，没有嵌套 `later::run_now()`；真实 SDK 的能力检查（`.new_claude_client()`）仍要求 `connect_async()`。
- 会话列表扫描（9042 的分步扫描）在同一 Rprof 里约 0.74 s，分成两段连续 0.30 s 与 0.44 s（每步预算 0.25 s）。超出来自两处不可中断的单元：每个项目目录先对全部转录 `file.info()` 取 stamp（约 0.2 s），以及启动 `git worktree list` 子进程（这台机器约 0.1 s，注释估计 10–30 ms）。预算检查本身生效；本版未改，记在这里。
- 测试：`tests/testthat/test-claude-warmup-async.R`（延迟初始化的假 client：预热返回 promise 且不调用同步 `connect()`、连接期间心跳最大间隔 < 0.3 s、预热中发送复用同一连接、发送在先时预热不能取消、取消后重新冷启动、预热失败不影响发送；预热泵等 promise、打开另一会话取消、teardown 取消）。门禁 `tests/verify/verify_main_loop_nonblocking.R` 新增 `warmup_resume_cli_init_8s`（假 CLI `fixtures/claude_slow_init.py`，initialize 延迟 8 s，带存储的 session id 走 `--resume`）：9052 心跳最大间隔 8.285 s，9053 为 0.270 s。

# shinyAssistantUI 0.5.8.9052

- **收起 “Tool ×N” 时，组里的卡片全部收起**（`srcjs/tool-ui/tool-card-frame.tsx`）。用户报告：同一轮里两条失败的 Bash 合并成 “Bash ×2 · 2 failed”，后面还有一条 Bash 在运行时点开第一张卡片、再收起这一组，两张卡片没有收进组里，而是平铺在组标题下面。根因不是分组重算：组的 key（首个成员的 toolCallId）在流式更新和回合结束后的历史同步中都不变，子卡片的展开状态也不影响隐藏。收起时只隐藏没有 `data-tool-attention` 的卡片，而 Plan 205 让运行中、失败、已审批的卡片都带这个标记，所以失败的两张一直露在外面（9051 上回合结束后也是如此）；同样，ask 模式下已批准的 Bash、组里正在运行的那条也收不起来。现在只有等待审批的卡片带标记、收起时仍显示；运行状态与失败数照旧显示在组标题上（转圈、“N failed”、红点）。9056 的 `defaultOpen` 结果不并入组的规则不变。
- 测试：`srcjs/components/assistant-ui/tool-run-collapse.test.tsx`（真实 Thread 与 globals.css 的组规则：[失败, 失败, 文字, 运行中] 与 [完成, 完成, 运行中] 两种组，展开第一张卡片、收起组、推送一次流式更新、结束后再开合一次；组 key 不变；已批准的卡片收起、等待审批的仍显示；同一消息内的组）；`srcjs/tool-card-header.test.tsx` 按新规则更新。门禁新增 `tests/verify/verify_tool_run_collapse.R`（假 CLI `fixtures/claude_tool_run_collapse.py`，第三条 Bash 运行 20 s，临时 HOME）：9051 上 6 项失败，9052 全部通过；`verify_tool_card_header.R`、`verify_message_spacing.R` 改为失败与已审批的卡片随组收起。

# shinyAssistantUI 0.5.8.9051

- **抽屉每个标签有自己的默认宽度，拖动只是临时的**（`srcjs/inspector.tsx`）。Activity、Context、MCP、Performance 用 `INSPECTOR_WIDTH`（360 px）；Project 用 `PROJECT_WIDTH`（320 px，与拖动下限相同；1270 px 窗口实测 30 个字符的文件名在第 1–3 层都不截断）；Files 仍按 9035 的方式计算；Artifacts 仍是 `clamp(360px, 45%, 720px)`。push 模式下默认宽度按插件根宽与展开的侧栏实测（`drawerDefaultWidth()` / `useDrawerRow()`），聊天列至少 480 px、抽屉不超过根宽 60%，不低于 320 px；覆盖与铺满模式照旧。
  - 原来 Project 与 Artifacts/Files 共用 45% 的宽档和 localStorage 键 `inspector-wide`：1270 px、侧栏 240 px 时默认就是 572 px（聊天列只剩 459 px），拖过的宽度长期沿用；状态标签共用键 `inspector`。
  - 拖出的宽度只在当前标签、这一次打开期间有效：切换标签、关掉再打开、双击分隔条都回到该标签的默认宽度。抽屉不再写 localStorage，旧键 `aui-panel-width:v1:inspector` / `inspector-wide` 在挂载时删除（`clearPanelWidth()`）；侧栏宽度仍记住。
  - 宽度变化在 push 模式下统一 180 ms 过渡（原来只有 Files），拖动时与 `prefers-reduced-motion` 下不过渡。
  - 抽屉标签栏可以换行，关闭按钮不收缩：320 px 时五个标签（Activity、Context、MCP、Performance、Project）已比抽屉宽（344 px），关闭按钮被挤到窗口外、点不到（合并检查时 `verify_memory_guard_browser.R` 发现；900 px 窗口实测关闭按钮在 x = 901–925）。`verify_drawer_tab_widths.R` 新增检查：Project 320 px、加上 Files 标签后，关闭按钮都在抽屉内且能点中。
- 测试：`srcjs/drawer-tab-widths.test.tsx`；`files-preview-width.test.tsx` 更新；门禁新增 `tests/verify/verify_drawer_tab_widths.R`（真实插件页面、临时 HOME），`verify_panel_resize.R`、`verify_project_tab.R` 按新规则更新。

# shinyAssistantUI 0.5.8.9050

- **"Show in Files pane" 现在把 Files 面板切到前面**。9046 的文件夹引用与 9041 的图片 “Show in Files pane” 其实已经让 Files 面板换了目录，但 RStudio 默认把 Files 与 Viewer 放在同一个窗格，插件在 Viewer 标签里，Files 标签一直留在后面，看起来点了没有反应。真实 RStudio（Pod 上的独立 rsession，Background Job 方式启动插件）里实测：`rstudioapi::isAvailable(child_ok = TRUE)` 与 `filesPaneNavigate()` 从 Job 转发都正常，面包屑确实变成了目标目录，只是 Files 标签没有被选中。现在 `.addin_reveal_file()` 导航后再执行 RStudio 命令 `activateFiles`（View > Show Files）；`.addin_files_pane_navigate(activate = FALSE)` 默认不变，“Sync Files pane to folder” 跟随工作目录时不会把插件挤到后面。导航失败时不切换。回到 Viewer 标签后插件页面仍在。
- **点项目外的文件夹引用，默认在插件里预览**。点名字（或回车）与眼睛按钮相同：在抽屉的 Files 标签里列出这一层，插件留在前面，RStudio 的 Files 面板不动（`data-dir-ref-action = "files-tab"`）。要把 RStudio 的 Files 面板切到这个文件夹，用悬停卡片里的 “Show in Files pane”（会把 Files 标签切到前面，插件退到后面）。Files 标签不能列出的文件夹（`.ssh`、`.aws` 等凭据目录，或没有文件夹列表时）点名字仍走 Files 面板。项目内的文件夹不变（点名字打开 Project 标签）；图片引用点名字仍在 Files 标签预览（9040），预览标题栏与悬停卡片的 “Show in Files pane” 走上面的切换。
- **文件夹引用也有眼睛按钮**（悬停卡片另有 “Preview ↗”，图标与文件相同）。项目内的文件夹：打开抽屉的 Project 标签并展开、高亮该文件夹（与点名字相同）。项目外的文件夹：Files 标签显示这一层的只读列表（名字、大小、修改时间，按名字排序、不区分大小写，最多 500 项，超出时写明 “Showing the first 500 of N items”；点开头的条目不列出，与 RStudio Files 面板一致）。点列表里的文件走现有的文件预览，点子文件夹再列一层，Recent 里文件夹记为 `name/`。
  - R 端 `.dir_list_read()`（`R/dir-list.R`）：只 stat、不打开任何文件；`.file_preview_sensitive()` 的目录（`.ssh`、`.gnupg`、`.aws` …）拒绝（`sensitive`）；可能含凭据的文件照常列出但标 `sensitive`，页面不提供预览；相对路径规范化后必须在项目内。调用包进 stall recorder（标签 `dir_list`）。
  - 协议：复用 `<id>_file_preview` / `<id>:file-preview`，新增 `op = "list"`（回复 `kind = "dir"`、`entries`、`total`、`truncated`）；config `dir_list_protocol = 1` 仅在文件夹引用开启且有 `file_preview_reader` 时声明。manifest 说明已更新。
  - 长文件夹路径换行时，眼睛按钮放在最后一行之后（零宽锚点 `.aui-ref-eye-anchor`），不会超出回复右边界。
- 测试：`tests/testthat/test-dir-list.R`（排序、大小与时间、无读权限的文件也能列出、500 上限、敏感目录与文件、项目外相对路径、server `op = "list"`、导航后 `activateFiles`、跟随工作目录不切换、导航失败不切换）；`srcjs/dir-list.test.tsx`（解析与 500 上限、请求、store、Files 标签文件夹视图）；`srcjs/components/assistant-ui/dir-reference-ui.test.tsx`（项目内外的眼睛与卡片 Preview；项目外文件夹点名字进 Files 标签、只有卡片的 “Show in Files pane” 调 `on_reveal_file`；凭据目录点名字仍走 Files 面板）；门禁 `verify_project_tab.R`（项目外文件夹点名字后 Files 标签列出、`panes` 为空，卡片 “Show in Files pane” 后才到 Files 面板）。真实 RStudio 用例 `.claude/skills/shinyassistantui-ide-cases/scripts/case_folder_reveal.R`：0.5.8.9049 上 Files 标签从不到前面（3 处失败，没有眼睛），0.5.8.9050 全部 31 项通过（点项目外文件夹的名字：插件 Files 标签列出、Viewer 标签仍在前面、面包屑不变、不发 `reveal_file`；项目外文件夹卡片、`/usrfiles` 卡片、图片卡片的 “Show in Files pane” 都让面包屑变到目标并切到 Files 标签；文件夹列表与列表里的文件预览）。

# shinyAssistantUI 0.5.8.9049

- **`SHINYASSISTANTUI_HOME` 指向 HOME 下的新目录、旧 `~/.claude_addin` 已有 `MIGRATED.txt` 时，直接用新布局**。原来 `.aui_layout_effective()` 只要旧目录存在、新目录还没有完成的 `layout.json`，就按旧布局解析，诊断等目录仍写进 `~/.claude_addin`，可那里的数据早已复制到另一个根目录。现在 `.aui_storage_ctx()` 带 `override`（根目录不是该 HOME 的 `.shinyassistantui`），`override` 且旧目录有 `MIGRATED.txt` 时视为新布局。默认根目录（未设置，或等于 `~/.shinyassistantui`）不变，仍只看 `layout.json`；HOME 之外的根目录仍用私有的旧目录（Plan 195）。
- 公开仓库清理：`srcjs/file-preview-render.test.ts` 的样例路径改为 `/data/project/...`；`tools/sync-claude-kiro.sh` 不再写死团队目录，从环境变量 `CLAUDE_KIRO_SOURCE` 读取，未设置时给出提示并以 2 退出（`check` / `sync` 用法不变）。
- 测试：`tests/testthat/test-storage-layout.R`（HOME 下新根目录 + 已迁移的旧目录走新布局；未迁移的旧目录仍共用；默认根目录只看 `layout.json`）。

# shinyAssistantUI 0.5.8.9048

- **主循环卡顿记录**（`R/stall-recorder.R`，仅 Background Job）。可能阻塞主线程的同步调用（git 子进程、session map / tool decisions / tool metadata / 历史 sidecar 的 readRDS 与 saveRDS、转录来源采样、历史索引请求、reconcile 读取与发布、实例文件刷新与安装检查、文件引用确认、Project 标签的 `git check-ignore`、workspace 的 `git diff`）用 `.aui_timed()` / `.aui_stall_enter()` 计时，最近 64 次（固定标签、开始时间、耗时，不含路径或用户内容）放在环形缓冲区。memory guard 已有的 tick 偏差达到 `shinyAssistantUI.stall_threshold_secs`（2 s）时，把缓冲区与仍在进行的调用追加到 `<生命周期日志>.stall`（超过 1 MB 轮换为 `.stall.1`），生命周期日志记一条 `main_loop_stall`（`duration_ms`、`category` = 卡顿窗口内最长的调用）。不新增定时器。
  - option `shinyAssistantUI.stall_profile = TRUE`：同时运行 `Rprof(event = "elapsed")`，每个 guard tick 重新开始，第一次卡顿时保留为 `<生命周期日志>.stall.prof`，之后停止（每个 Job 一次）。默认 Rprof 按 CPU 时间采样，阻塞等待不会出现。
  - 起因：2026-12-15 一个 Job 在流式输出时主线程停了约 21 s；RSS 前后不变（不是大块解析），本地与 Pod 复现（同样的两个 90–105 MB 转录并发）都没出现，需要现场数据。
- **状态行的 Git 分支与 workspace 索引的 HEAD 不再在主线程同步跑 git**。`.addin_git_branch()` / `.addin_git_head()` 用 processx 子进程（只传 argv），最多等 `shinyAssistantUI.git_wait_secs`（0.25 s）；还没结束就先用缓存值（分支：首次为空；HEAD：`NA` = 未知，workspace 索引保留缓存的列表），子进程结束时由 `later::later_fd()` 更新缓存，超过 `shinyAssistantUI.git_timeout_secs`（10 s）杀掉并保留旧值。同一项目同时只有一个子进程。rebuild worker 里同步等到超时。git 命令可用 `shinyAssistantUI.git_command` 指定。
- **空闲回收不关正在看的对话**（`R/cli-idle-viewing.R`）。页面经 `<id>_page_view`（threadId）、`<id>_page_state`（可见性）、`<id>_page_ping`（心跳）报告；最近 max(60 s, 3 × 心跳周期) 内有心跳、显示着某对话且没有隐藏满 `cli_idle_minutes` 的页面，它的 CLI 即使空闲超时也保留。其余对话照旧回收。`shinyAssistantUI.cli_idle_keep_viewed = FALSE` 关掉这个豁免。
- **回收日志写明对话**：`[CLAUDE] 11:23 closed the idle Claude Code process for "MY_PROJECT · Beta branch deploy…" (31 min idle, 180 MB). The next message resumes it.`（项目文件夹名、对话标题最多 40 字符、空闲分钟数、CLI 进程树 RSS；标题取内存里的会话列表，没有时用会话 id 前 8 位；RSS 读不到时省略）。生命周期日志新增 `cli_idle_close` 行，诊断 `cli_idle_close` 新增 `projectKey` / `sessionKey`（项目路径与会话 id 的 32 位哈希，不写标题）。
- 测试：`tests/testthat/test-stall-recorder.R`、`test-git-async.R`（假 git `sleep 10` 时主循环心跳间隔 ≤ 1 s、缓存值、超时）、`test-cli-idle-viewing.R`；门禁 `verify_main_loop_nonblocking.R` 新增 `git_branch_slow_git_10s` 与 `stall_log_names_blocking_call`。

# shinyAssistantUI 0.5.8.9046

- **回复里的文件夹路径也能点开**。行内代码里以 `/` 结尾的路径（`R/`、`~/pwb_runs/home_swap/old_20261215T104442Z/`），或绝对路径 / `~/` 开头、末段没有扩展名的路径（`/tmp/build`、`~/.config`），作为文件夹候选（`parseDirRef()`，`srcjs/helpers.ts`）。正文不识别；相对路径必须以 `/` 结尾，所以 `and/or`、`1.5`、`e.g` 不受影响；通配符、`$`、`..`、`//`、URL 与单独的 `/`、`./` 都不算。
  - 复用文件引用的批量确认（25 ms 合批、每批 ≤ 32 条、缓存不变，不新增轮询）。R 端先按原规则当文件确认，不是文件再按文件夹确认（`.addin_resolve_reference()` / `.addin_resolve_dir_path()`，`R/addin-context.R`）：只做 stat、不列目录；`~/` 展开；相对路径规范化后必须在项目内；`.ssh`、`.gnupg` 等（`.file_preview_sensitive()` 的目录规则）确认为不可打开。回执 `<id>:file-references` 的文件夹条目带 `kind = "dir"`，在项目内时另带 `projectPath`（相对路径，项目本身为 `""`）；文件条目不变。末段无扩展名但实际是文件的绝对路径（`~/bin/run`）照文件打开。
  - 点击：项目内的文件夹打开右侧抽屉的 Project 标签，逐级展开到该文件夹并滚动、高亮（`store.reveal()`，最多 32 层，只请求尚未加载的层；点文件夹会打开 “Show hidden”，被 git 忽略的文件夹同样处理）；项目外的文件夹在 RStudio Files 面板打开（复用 `<id>_reveal_file` → `on_reveal_file`，`.addin_reveal_file()` 对文件夹直接导航）。悬停卡片写明 “Show in Project tab” 或 “Show in Files pane”。文件夹引用带文件夹图标；确认前保持灰色，与文件一致。
  - 仅当 Files 面板（`on_reveal_file`）或 Project 标签可用时开启（config `dir_reference`），否则页面不发文件夹候选，R 也不确认文件夹。
- 测试：`srcjs/helpers.test.ts`（识别规则与反例）、`srcjs/file-reference.test.ts`（文件夹与文件分开缓存、非法 kind / projectPath）、`srcjs/dir-reference.test.ts`（点击去向）、`srcjs/project-tree.test.ts`（逐级展开、隐藏目录、上限）、`srcjs/components/assistant-ui/dir-reference-ui.test.tsx`（渲染与点击）、`tests/testthat/test-dir-reference.R`；门禁 `verify_project_tab.R` 新增文件夹场景（回复里一个项目内、一个项目外的文件夹都变蓝，`~/.ssh/` 保持灰色、`and/or` 不识别；点项目内的展开 Project 标签并滚到该行；点项目外的经记录器走 Files 面板）。

# shinyAssistantUI 0.5.8.9045

- **隐藏的页面不再被当成离开或“没有响应”**。浏览器会限流隐藏标签页（或隐藏的 Viewer）的计时器，Chrome 最慢一分钟一次，心跳因此变稀。2026-12-15 10:47 一个仍在线的隐藏页面 31 s 没有心跳，被 9039 的幽灵会话规则判为 `silent`，Job 开始请求重显 Viewer，用户回来时页面被刷新。现在页面最后一次 `page_state` 为 hidden 的会话按 max(2 个心跳, 10 分钟) 计算静默（`.new_viewer_restore()` 的 `note_state`，`page_state` 报告也算一次心跳）；完全不发心跳的幽灵会话仍会在 10 分钟后被识别。
  - 页面隐藏时不启动 5 s 无 pong 计时器，隐藏期间排队的计时器到期后忽略；页面重新可见时立即补发一次心跳确认。断线后的探测 fetch 超时不变。
  - 横幅文案改为 “The addin did not answer within 5 s.”，不再断言 R 进程在忙长任务。
  - 被误判为 silent 的页面再发来心跳时，Job 停止请求重显并记 `viewer_restore_stop reason=page_alive`（Job 输出 “The addin page answered again. Stopped asking.”）。原来 `ask()` 发现页面在线就静默返回：不排下一次、也不结束这一轮，重试链停在 try 2（10:59、11:26、11:44 三次），之后页面真的离开也不会再开始新的一轮。
- **Reconnect 和自动重连刷新后回到原对话**。这类刷新不是 Viewer 恢复，Job 没有恢复目标（10:51 那次刷新后落在新对话里）。现在页面刷新前把当前对话、项目和草稿写进 sessionStorage（`aui-reload-view:v1:<key>`，2 分钟内有效，按插件区分），新页面挂载时读取一次；Job 的恢复目标带 `at`（addon 带 Job 的 `now` 换算到页面时钟），两者都有时取较新的。

# shinyAssistantUI 0.5.8.9044

- **回合结束时较大的追加内容不再在主线程解析**。`.request_claude_history_index()` 在主线程直接扩展索引的上限（option `shinyAssistantUI.history_index_background_bytes`）从 16 MiB 降到 4 MiB，与 9042 删除路径的 SDK 解析上限（`shinyAssistantUI.history_sdk_background_bytes`）一致；超过 4 MiB 的追加交给 9042 的后台 worker，reconcile 按原有节奏重试直到索引就绪。读取历史前的 “Reading a large conversation history…” 提示用同一个阈值（新增 `.history_index_background_bytes()`）。
  - 调用方内存里的索引落后超过阈值时，`.history_index_plan()` 同时读 sidecar，较新就用它。worker 只把扩展后的索引写进 sidecar；原来 reconcile 手里的旧副本一直把同一段追加算作待解析，每次请求都另起一个 worker，回合结束的同步永远停在 pending（门禁 8 MiB 追加场景 600 s 超时时发现）。
- **Project 标签的文件名筛选在 `@` 索引首次构建时不再一直显示 0 条**。9042 起冷索引在 worker 里构建，`.project_tree_search()` 先拿到空列表并立即回复；页面每个请求只收第一条回复，之后不会再刷新。现在 `.project_tree_search()` 把 provider 的 `when_ready` 带回，server 等构建结束后再回复一次（构建已结束时立即重读）。
- 工具卡判断能否预览图片改用 `isPreviewImagePath()`（`srcjs/helpers.ts`），不再在 `tool-card-frame.tsx` 里另写一份扩展名规则。
- 门禁 `verify_tool_tile_collapse.R` 的 “each kind has its tone” 对 TodoWrite 的期望改为 `plan`（9005 起即为 plan）。
- 测试：`tests/testthat/test-main-loop-offload.R`（3 MiB 追加同步扩展、8 MiB 追加交给 worker、内存副本过期时用 worker 写的 sidecar）、`tests/testthat/test-project-tree.R`（索引构建中的筛选等构建结束后回复一次）；门禁 `verify_main_loop_nonblocking.R` 新增 `reconcile_after_8MB_append_<size>`（心跳最大间隔 ≤ 1 s）。

# shinyAssistantUI 0.5.8.9043

- **文件类工具卡（Write、Edit、MultiEdit、NotebookEdit、Read 等）不再单独一行显示路径**。原来卡片上方有一行 “↗ 完整路径 👁”，下面才是标题 “Write(rewrite.R) +150 19s >”，两行讲的是同一个文件。现在 “Open in RStudio” 与眼睛（Preview）两个图标按钮放进标题行，在 +N / 耗时与展开箭头之间；完整路径是标题里文件名的悬停提示，点文件名与原来点链接一样打开文件。两个按钮不在展开按钮里面（避免按钮嵌套），点它们不会展开或收起卡片；展开箭头是第二个触发器（不进 Tab 顺序）。窄宽度下文件名先 `truncate`，按钮、+N 与耗时 `shrink-0`、不换行。审批中与失败的卡片同样处理，审批区不变。aria-label 与 `data-open-file`、`data-slot=aui_file_preview_button` 不变。
  - 眼睛的条件不变（后端已确认的文件、有项目、非敏感路径），条件抽成 `usePreviewableFile()`（`file-preview-ui.tsx`），`PreviewFileButton` 与工具卡共用。
  - 图片（png/jpg/jpeg/gif/webp/svg）在可预览时按 0.5.8.9040 的规则改走预览：不显示 Open 按钮，点文件名打开 Files 预览（RStudio 编辑器拒绝二进制文件）；不可预览时仍按原来的方式打开。
  - NotebookEdit 的 `notebook_path` 也算文件路径（`toolFilePath()`），标题显示 notebook 文件名（`toolCallSummary()`）。
- 测试：`srcjs/tool-card-file-inline.test.tsx`；门禁 `verify_tool_card_fixes.R`（完整路径改查文件名的 title；420 px 与 1200 px 下按钮与标题同一行；夹具开启文件确认与预览，点 Open / 文件名 / 眼睛都不切换展开）；`verify_openfile_reveal.R`、`verify_file_preview.R` 选择器不变，各加一项“按钮在标题行里”的检查。

# shinyAssistantUI 0.5.8.9042

- **大会话的删除与历史兜底不再卡住插件主循环**。Job 主循环一卡，Viewer 白屏恢复、心跳、页面服务都会停。此前删除一个没有可用 sidecar 的会话，要先在主线程跑一遍 ClaudeAgentSDK 全量解析收集 tool_use id（84 MB 转录卡 22 s，149 MB 卡 45 s）。
  - 新增 `R/async-worker.R`：`.aui_worker_run()` 在 callr 子进程里运行包内函数，子进程退出时经 poll 连接 + `later::later_fd()` 唤醒主循环（不轮询），超时（默认 180 s，`shinyAssistantUI.history_sdk_max_wait`）杀掉子进程并报告。
  - 删除：sidecar 有效或只需解析不超过 4 MiB 的追加时仍在主线程取 id（约 0.3 s）；否则大于 4 MiB（`shinyAssistantUI.history_sdk_background_bytes`）的转录交给 worker（`.session_tool_use_ids_full()`：在内存里建索引，不写 sidecar；再不行才用 SDK）。删除流程改为异步：`assistantUIServer(on_delete_session=)` 的回调可带 `on_done`，结果经新消息 `<id>:delete-session-result`（`{sessionId, requestId, ok}`）回给页面；config `delete_session_protocol = 1` 时，侧栏该行显示 “Deleting…”（不可点击），确认后才移除，失败时该行恢复并显示 “Delete failed”。不带 `on_done` 的回调照旧同步，返回 `FALSE` 视为失败。
  - 加载器与对账器的 SDK 兜底（索引请求出错、无 finder）：大于 4 MiB 的转录在 worker 里解析，只回最新 200 条（`shinyAssistantUI.history_fallback_messages`）。加载器先发 “history-reading”，worker 结束时由 worker 唤醒并发页面；失败或超时发新状态 “history-read-failed”，页面显示 “Could not read this conversation's history.” 与 Retry。对账器把运行中的 worker 当作索引 pending，失败作为错误（30 s 内不重启）。
- **sidecar 前缀失效时不再在主线程全量重建**（85–150 MB 转录卡 8.6–13.6 s）。`.request_claude_history_index()` 以前只要 sidecar 的 schema/parser 对、文件没变短，就把“新增字节”当作待解析量；前缀被改写（compact、编辑）而大小只变一点时，待解析量很小，于是同步调用 `.load_claude_history_index()`，扩展失败后整份重建。现在先经 `.history_index_plan()` 核对前缀采样哈希与 prefix probe（`.history_index_extendable()`，与扩展用同一判断），不能续建时待解析量按整个 `complete_end` 计算，超过阈值就交给后台 worker。
- **侧栏会话列表冷启动分步扫描**（13 个项目 / 96 个会话冷读 2.3–4.7 s）。`push_sessions()` 在 `.session_list_budgeted()` 里按步运行（每步 0.25 s，`shinyAssistantUI.session_list_tick_secs`；每步至少读一个转录）：到点就停止读转录头尾（已读的留在 memo 里，旧条目保留到下次重读）；`git worktree list` 改用 processx 子进程（`.claude_worktree_paths_async()`，5 s 超时，与 SDK 一致）。未完成的一步按情况排下一步：等 git 时由子进程 stdout 关闭经 `later::later_fd()` 唤醒，读转录超时则在下一轮事件循环继续。只发送完整的列表，扫描期间侧栏保留上一份（首次打开是骨架屏）：发送部分列表会让未扫描项目的行消失，也会让按首份目录匹配的 Viewer 恢复目标落空。扫描进行中再次请求推送时由该扫描负责。公开的 `list_claude_sessions()` 不在预算内，仍同步完整返回。
- **`@` 提及冷建索引交给后台 worker**（3–4k 个文件的项目冷建 1.7–4.3 s，主线程同步 `git ls-files`）。没有缓存时 `.addin_workspace_files_cached()` 直接启动已有的 `.start_addin_workspace_worker`（新增 `poll_connection = TRUE`），先返回空列表并标 `indexing`；provider 的结果带 `indexing` 与 `when_ready()`，server 先回 `:workspace-results`（新字段 `indexing: true`），worker 退出时（`later::later_fd()` 唤醒，不轮询）对同一 requestId 再搜索一次并发送。前端 `@` 菜单在 indexing 且无结果时显示 “Indexing project files…”。Project 标签的筛选在建索引期间标为 incomplete。`background = FALSE` 时仍同步首建。
- **“Load older” 翻页不再每页 readRDS 一次 sidecar**（9–16 MB 的 sidecar 每页 0.2–0.5 s）。加载器在内存里保留最近读过的一个索引，作为 `.request_claude_history_index(cached =)` 的底本（与 sidecar 一样按转录校验，转录增长时原地扩展）；`.history_index_plan()` 在这份副本既不有效也不能扩展时改读 sidecar（后台 worker 可能刚写了新的）。
- 门禁 `tests/verify/verify_main_loop_nonblocking.R`：later 每 100 ms 记一次心跳，逐场景记录心跳最大间隔（合成数据，临时 HOME：约 80 MB 与 150 MB 的转录、13 个 git 小项目各 8 个会话、4000 个文件的 git 项目）。0.5.8.9042 及以后的库要求每个场景 ≤ 1 s（`AUI_GATE_MAX_GAP`）；更早的库走旧的同步调用，只记录数字作“修复前”对照。对账器兜底的判断提成 `.claude_snapshot_fallback()`，门禁可以直接驱动。
- 测试：`tests/testthat/test-main-loop-offload.R`、`tests/testthat/test-session-list-cache.R`、`tests/testthat/test-workspace-cache.R`、`tests/testthat/test-history-load-older.R`；`srcjs/runtime.test.tsx`（删除结果协议、`@` indexing）。

# shinyAssistantUI 0.5.8.9041

- **每轮文件卡补上 git 看不到的命令输出**。命令（Bash）生成的文件如果在 `.gitignore` 忽略的目录里（如 `docs/x.png`），或在一个新的未跟踪目录里（`git status` 只报 `?? newdir/`，原来整条丢掉），卡片里不出现，回复里提到它们时还会落进 “Mentioned, not changed”。现在页面把本轮点名过的路径一起发给 R（工具参数里的路径、Bash 命令文本里带已知扩展名的词、回复里的行内文件引用；只解析文本，不执行命令；最多 200 个）。R 在子进程里（探针，与 `git status` 并行；用 perl，几毫秒启动，没有 perl 时退回 `Rscript --vanilla`，后者在负载下启动要 0.2–0.5 s）对这些路径做 lstat（最多 50 ms，超出即停）；修改时间在本轮开始之后、git 没有列出、`git ls-files` 也不认为是已跟踪文件的，按 “command” 来源加入卡片。新未跟踪目录里的文件标 new 并计行数；被忽略的文件不知道是否原来就有，不给行数。不扫描任何目录，没点名的文件不会出现。页脚注明 “Files git ignores were found by modification time.”。
  - 未跟踪的二进制文件标 binary，不再显示成 +N 行：探针读文件头 8 KB，有 NUL 字节即二进制（只读最近修改过的文件；文本行数只数 ≤ 1 MB 的文件，单次合计 ≤ 16 MB）。
  - 命令检查进行中不显示 “Mentioned, not changed”，避免把本轮其实改过的文件先列为没改。
  - 耗时：200 个项目内文件（NFS，负载 13）探针内 stat 循环 5 ms，连同子进程启动 37–52 ms（首次冷缓存 396 ms，此时 50 ms 预算会截断）。整次检查（负载 13–15）：无候选 213–354 ms，5 个候选 264–391 ms，200 个候选 464–645 ms；门禁里卡片检查 161–201 ms（Rscript 探针时 496–513 ms）。
  - 主线程不做文件 IO：路径换算只做字符串比较（`.turn_files_relative(normalize = FALSE)`）；stat、读文件头、`git ls-files` 都在子进程里，结果经 `later_fd` 回到主循环合并。
- **git status 超时放宽并自动重试**。冷缓存下 `git status` 在负载 10–13 的共享文件系统上要 2.5–2.8 s，接近原来的 3 s 上限，用户会看到 “Changes made by commands were not checked: git status took longer than 3 s”。现在每步上限 10 s（option `shinyAssistantUI.turn_files_git_timeout`；旧的 `shinyAssistantUI.turn_files_timeout` 仍认），超时后用一次性 `later` 在 2 s 后（`shinyAssistantUI.turn_files_retry_secs`）再试一次；重试期间卡片先列出按修改时间找到的文件并显示 “git status is still running”，两次都超时才显示 “git status timed out twice”，Check now 保留。git 命令加 `--no-optional-locks` 与 `-c core.untrackedCache=true`（索引里已有 untracked cache 时才有用；只读调用不会写入它）。`git diff --numstat` 仍在 status 之后只对本轮改过的已跟踪文件运行（与 status 合并或并行要对整个工作树做 diff，改动多时更慢）。页面等待上限改为 45 s。
- **图片的 “Open in RStudio” 改成 “Show in Files pane”**。Files 预览标题栏和行内引用的悬停卡片里，图片（png、jpg、gif、webp、svg）不再提供在编辑器打开（RStudio 报 “File is binary”），改为把 RStudio 的 Files 面板导航到图片所在目录（新参数 `assistantUIServer(on_reveal_file =)`，输入 `<id>_reveal_file`；插件用 `.addin_reveal_file()` → `.addin_files_pane_navigate()`）。rstudioapi 0.19 没有在 Files 面板里选中某个文件的接口（`filesPaneNavigate()` 收到文件路径也只是转到所在目录），所以只导航到目录。
- 测试：`tests/testthat/test-turn-files.R`（临时 git 仓库：忽略目录里的 png、未跟踪新目录、未跟踪二进制、本轮之前的文件、候选与 stat 预算截断、200 个文件的探针耗时、PATH 注入的慢 git：自动重试成功 / 两次超时 / mtime 兜底；服务端转发；Show in Files pane）；`srcjs/turn-files.test.ts`、`srcjs/file-preview-ui.test.tsx`；门禁 `verify_turn_files.R` 新增一轮 Bash 生成被忽略的 `docs/x.png` 和 `newdir/report.csv`，慢 git 改为 2 s × 2 次。

# shinyAssistantUI 0.5.8.9040

- **回复里的图片路径也成为文件引用**。行内代码 `docs/report/x.png` 原来不变蓝、没有眼睛按钮：`parseFileRef()` 的扩展名白名单（`srcjs/helpers.ts`）没有图片。现在加上 png、jpg/jpeg、gif、webp、svg（与 Files 标签能预览的图片类型 `.file_preview_image_types` 一致）。pdf 不加：Files 标签没有 PDF 视图，只会显示 binary。R 端确认（`.addin_resolve_file_path()`）本来就不看扩展名，只查是不是可读的普通文件（`file_test("-f")` + `file.access()`），不读内容，未改。
  - 点图片名打开 Files 标签预览（与眼睛按钮相同），不再调 `rstudioapi::navigateToFile()`：RStudio 的 `documentOpen` 走源码编辑器，服务端 `openDocument` 遇到非文本文件直接报错 “File is binary rather than text so cannot be opened by the source editor”（`SessionSource.cpp`），SVG 则作为 XML 源码打开。图片的悬停卡片不再显示 “Open in RStudio”。不能预览时（没有 Files 标签、项目未知、敏感文件）仍走原来的打开方式。文本文件点击照旧在编辑器打开。
- 测试：`srcjs/helpers.test.ts`、`srcjs/file-preview-ui.test.tsx`；`tests/testthat/test-open-file.R`；门禁 `verify_file_preview_render.R` 增加回复里的 PNG 行内引用（变蓝、有眼睛、点名字后 Files 标签显示该图片且未调用 navigateToFile；Markdown 引用仍在 RStudio 打开）。

# shinyAssistantUI 0.5.8.9039

- **诊断日志的租约与关闭标记按数值读取版本**。严格 JSON 把版本读回成 double，`identical(version, 1L)` 于是拒绝每个租约和关闭标记：过期租约从不回收，它们的日志一直受保护，目录一直超过 50 MB 上限，每个正在关闭的 Job 反而删掉自己的日志。现在按数值比较；日志和租约都已不在的 `.closed` 标记一并清理。
- **诊断写入器遇到保留锁被占用时退避重试，每次停止都报告原因**。保留锁忙不再让写入器永久关闭：行继续排队，按 0.25 s 起翻倍到 8 s 退避，最多重试 60 s。worker 经 `.writer-<token>.state` 报告 busy / failed=<类别>，放弃时退出；主进程据此按对应类别关闭诊断，写一行生命周期日志并打一行 `[ADDIN]`，Settings 显示 busy 或 failed 及原因（`diagnosticsLaunch.writerReason`）。启动失败同样带类别。日志 schema 不变。
- **Job 生命周期日志记录页面、诊断写入器和最后一次刷新**。纯文本生命周期日志新增 page_start / page_end（带打开的页面数）、page_left（带重新显示的延迟和原因）、diagnostics_start（写入器启动结果）与 diagnostics_disabled（每个关闭类别）；消失的 Job 的记录带实例文件最后一次刷新时间（`updated_at`）。`addin_status()` 的近期摘要不列页面行。
- **Job 卡住时页面会说明**。断线后的探测 fetch 5 s 超时（AbortController）后进入新的连接状态 `not_responding`，不再算作 unreachable；WebSocket 仍连着时，心跳 ping 5 s 内没有 pong 也进入该状态（每个 ping 一个一次性计时器，不新建周期计时器），第一个 pong 回来即恢复。横幅的 Restart… 只给说明：卡住的 Job 收不到 Quit，请在 Console 运行 `shinyAssistantUI::addin_status()`、在 Background Jobs 面板停掉该 Job，再从 Addins 菜单重新打开。network-watch 记录 `not_responding` / `responding`（诊断 schema 的 `network_event` 枚举已加）。
- **主会话的看门狗能发现不再应答的 Job**。Viewer 恢复的看门（每 1 s）新增看门狗 `.new_job_watchdog()`（`R/addin-job-watchdog.R`），每 15 s 检查一次：实例文件超过 max(180 s, 3 × 刷新周期) 未刷新，或 Job 自己的 `127.0.0.1` 端口 3 s 内对只有 R 才回答的路径没有应答（非阻塞 socket，在后续 tick 里读取）。判为不应答的 Job 在 Console 只提示一次（附 `addin_status()` 与重启方法），每次状态变化写一条生命周期事件（`job_not_responding` / `job_responding`）；从不停止 Job。进程仍在的卡住 Job 不再让看门结束，页面之后仍能回来。
- **最近没有心跳的页面会话不再挡住 Viewer 恢复**。打开网络心跳时，页面会话只有在 2 个心跳周期内有过 start 或 page_ping 才算打开。最后一个有心跳的页面离开（`page_left` reason `last_page`），或剩下的页面全部静默（`silent`），就像最后一个页面离开一样开始恢复。静默检查是一个待执行的一次性计时器，每次 ping 重新排期，不是周期计时器。`network_heartbeat_secs = 0` 时照旧计数。最后一个有心跳的页面结束时，即使还有已静默的旧会话，reason 也记为 `last_page`（原来记成 `silent`）。
- **network-watch 的存储键按插件模式和用户固定**。键改为插件模式（backend-chat 或 backend-workspace）与用户的哈希（`.network_watch_key()`），新 Job 的页面因此能补报上一个 Job 的页面留下的记录。页面 id 仍随机，每个键的大小上限不变；旧的按进程随机键存的记录不再读取。
- 测试：`tests/testthat/test-diagnostics-lease-version.R`、`tests/testthat/test-diagnostics-writer-retry.R`、`tests/testthat/test-addin-job-lifecycle-log.R`、`tests/testthat/test-addin-job-watchdog.R`、`tests/testthat/test-addin-viewer-restore-ghost.R`、`tests/testthat/test-addin-network-watch.R`、`tests/testthat/test-addin.R`；`srcjs/connection-recovery.test.tsx`、`srcjs/network-watch.test.ts`、`srcjs/diagnostics-settings-addon.test.ts`、`srcjs/components/assistant-ui/settings-controls.test.tsx`；门禁 `verify_whitescreen_watch.R`（Workbench Pod，临时库和 HOME）：保留锁被占用、Job 主循环卡住 20 s（5 s pong 超时后页面显示不应答，看门狗只提示一次，Job 自行恢复）、幽灵会话、固定的 network-watch 键。

# shinyAssistantUI 0.5.8.9038

- **每轮文件卡点 “Show N more” 不再闪**。聊天停在底部时 thread 会跟随底部：卡片变高后，下一次高度校正（ResizeObserver → requestAnimationFrame → `correctScroll()`）把视口滚到新的底部，卡片在长高后约两帧又整体上移（1440 px 实测上移 41 px）。“Show fewer” 收起时浏览器在同一帧内收回滚动范围，所以不闪。现在点 “Show N more” 时停止跟随底部（与向上滚动相同，`stopViewportFollowing()`，`srcjs/viewport-bottom.ts`），卡片顶部位置不变；下一次发送或滚回底部即恢复跟随。
  - 路径中间省略在首次绘制前就算好：`useMiddleEllipsis()` 在 `useLayoutEffect` 里同步测一次内容宽度（与 ResizeObserver 的 contentRect 同一口径）；原来只等 ResizeObserver 的首次回调，其中的 setState 在绘制之后才渲染，新行第一帧显示原路径、第二帧才换成省略后的（窄宽度实测 f1 `R/utils.R` → f2 `…/utils.R`）。同一张卡的所有行共用一个 ResizeObserver（`WidthWatchContext`），之后只在宽度变化时重新测量。文字本身仍有 `truncate` 兜底，不会撑开或换行。
- 测试：`srcjs/file-preview-ui.test.tsx`；门禁 `verify_turn_files.R` 在 1440 px 和一个让新行需要缩短的窄宽度下，点击前后逐帧记录（点击前 + 10 帧）卡片顶部、`scrollTop` 和新行文字/宽度。

# shinyAssistantUI 0.5.8.9037

- **Viewer 全屏按钮的状态改为从 RStudio 实际布局读取**。插件放进 Sidebar 后，用 Sidebar 自带的 Maximize/Restore、Ctrl+Shift+9/0 或 View > Panes 改布局，按钮原来显示的状态会和实际相反。Workbench 里插件页面与 IDE 同源，页面经 `window.frameElement` 找到包住自己的 IDE 窗格（`.windowframe`）和主工作区（`.gwt-SplitLayoutPanel-Workbench`）；窗格宽 ≥ 工作区 95% 且高 ≥ 98% 即为“已放大”。用 IDE 窗口的 ResizeObserver 监听框架、窗格和工作区，只在尺寸变化时判断，不轮询；窗格隐藏（尺寸为 0）时不改状态。点我们的按钮后，标签等布局真的变了才切换，不再按 R 的回执切换。读不到父窗口时（跨源，如没有代理的 standalone RStudio）仍用原来的本地状态。按钮新增 `data-zoom-source`（`layout` / `local`）。
  - 真实 RStudio 2026.10.1（Workbench Pod，窗口 1500 × 950，工作区 1484 × 876）实测窗格尺寸：普通窗格 675 × 570，放大 1481 × 876；窗格自带的纵向 Maximize 675 × 842；中间分隔条拖到最左 1458 × 570；Sidebar 普通 400 × 876，放大 1469 × 876，拖到最宽 970 × 876；Sidebar 在右侧同样。Sidebar 里 `layoutZoomViewer`、`layoutZoomSidebar`、Sidebar 自带 Maximize 结果相同（Sidebar 标题栏按钮随之变成 Restore Sidebar），`layoutEndZoom` 与 Sidebar 自带 Restore 都能还原，所以按钮的命令不变。不用窗格的 CSS 类判断：Sidebar 先自带 Maximize 再 `layoutEndZoom` 后，尺寸已还原但仍带 `windowframe-maximized`。隐藏/再显示 Sidebar 或换左右位置时 Viewer 框架会重建（页面重新加载），重新加载后的页面按当时布局显示。
- 测试：`srcjs/viewer-zoom-addon.test.tsx`（判断规则用实测尺寸：放大、未放大、读不到父窗口；尺寸变化时状态更新；回退到本地状态）；门禁 `verify_viewer_zoom_sync.R`（同源父页面 + iframe 模拟 IDE，改尺寸后断言 aria-label）；真实 RStudio 用例 `case_viewer_zoom_sync.R`（普通窗格与 Sidebar 两种位置，33 项）。

# shinyAssistantUI 0.5.8.9036

- **正在写入的大会话里 “Load older” 不再空手而归**。9023 起 ClaudeAgentSDK 0.3.x 也走转录索引（此前走 SDK 全量解析的兜底路径，旧页来自内存，不受转录增长影响）；旧页游标绑定索引版本（revision 哈希了大小、mtime 和内容采样），而会话还在写入时（回复进行中、终端里的同一会话）每次追加都会换版本，于是加载器把下一页判为过期，回一个空的末页，按钮消失、什么都没加载出来。
  - 游标新增可选字段 `a`：已发送的最早一轮首条记录的 uuid。下一页按这条记录在当前索引里的祖先路径取（`.claude_index_ancestor_positions()`），转录只追加时位置不变，回合进行中、新的压缩边界都不影响；对账器发出的 tail 游标同样带上。没有 `a` 的旧游标仍按原版本判断。
  - 9027 的退避只推迟再起一个后台构建进程：有效的 sidecar 与小追加在退避期间照常同步读取（原来一次 worker 失败后最长 300 s 内所有请求都是 pending，旧页同样变空）。
  - 旧页遇到后台构建：像首页一样等它完成再发送（`shinyAssistantUI.history_older_max_wait`，默认 120 s）；构建失败在退避中、等待超时、转录被改写时，回复带 `error`（`index-failed` / `index-timeout` / `stale`），不再是空的末页。
  - 前端：旧页请求 15 s 未回复时显示 “Older messages are taking longer than expected…” 与 Retry（迟到的页面仍会接收，Plan 193 的做法）；R 报错时显示原因与 Retry（`stale` 为 Reload，重新打开会话）。滚动与跳转分页不会在失败后自动重试。
- 测试：`tests/testthat/test-history-load-older.R`（增长中分页、tail 游标、旧 sidecar 升级、退避、等待/超时、压缩、最早一页、改写）；`srcjs/runtime.test.tsx`。

# shinyAssistantUI 0.5.8.9035

- **Files 标签打开时按插件宽度自动算宽**。每次经 Preview 按钮或眼睛按钮（以及 Project 标签里点文件）打开 Files 标签，抽屉宽度 = clamp(根宽 × 50%, 520, min(根宽 × 60%, 960, 根宽 − 展开的会话栏 − 480))；小于 520 时保持原来的宽度。只在并排模式下生效，覆盖/铺满模式不变。根宽与会话栏宽度用 ResizeObserver 测（会话栏展开/收起时重新找），不在 render 中测量；抽屉关闭时也测，打开的第一帧就是算好的宽度。宽度变化有 180 ms 过渡，拖动时与减少动态效果时不过渡。
  - 在 Files 标签手动拖动只在这次打开期间有效，不写 localStorage；关掉抽屉、再点一次 Preview 或双击分隔条都回到计算宽度。Activity、Context、Project、Artifacts 等标签的宽度逻辑不变。
  - 实测（Chromium）：根宽 840 → 抽屉 378（原宽度）/聊天 462；1000 → 520/480；1280（会话栏 200）→ 600/480；1920 → 960/960；2560 → 960/1600。
- **Files 预览标题栏加下载按钮**（`aria-label="Download file"`，和 Open in RStudio 并排；聊天里的文件卡不加）。R 端 `R/file-download.R`：读取器确认过（`ok = TRUE` + `resolvedPath`）的普通可读文件才发链接；每个会话一个存储，链接由 `session$registerDataObj()` 生成，附 32 位十六进制随机 token（`/dev/urandom`），只在本会话有效，会话结束即失效；每次请求都重新检查路径（目录、不可读、`.file_preview_sensitive()` 一律 404）；文件由 httpuv 从磁盘流式发送（`list(file = , owned = FALSE)`，`Content-Disposition: attachment`），不经 WebSocket、不转 base64、无大小上限。回复里多一个 `downloadUrl` 字段，前端只接受 `session/<token>/dataobj/<name>?…&token=<hex32>` 形状。
  - 前端用 `<a href download>`。真实 RStudio（Workbench Pod 上的 standalone rsession）里 Viewer 框架只有 class/title/src/style，没有 sandbox 属性；在该框架里用真实鼠标点击链接，Chromium 报告 downloadWillBegin + downloadProgress completed，文件名和字节一致，插件页面不跳走。`window.open` 同样能下载，但会多开一个标签页，所以不用。（standalone 没有端口代理，框架是跨源指向 Job 端口；Workbench 经代理同源，限制更少。）
- 测试：`srcjs/files-preview-width.test.tsx`、`srcjs/file-preview-ui.test.tsx`（下载链接）；`tests/testthat/test-file-download.R`；门禁 `verify_preview_width_download.R`（宽度、拖动复位、真实下载与鉴权）；真实 RStudio 用例 `case_file_download.R`。

# shinyAssistantUI 0.5.8.9034

- **Bash 工具卡的结果显示为命令输出，不再是 JSON**。实时回复里 CLI 随 `UserMessage` 发来结构化的 `tool_use_result`（`stdout`、`stderr`、`interrupted`、`isImage`、`bashEditDiff` 等），8 月起 `.claude_user_tool_results()` 优先用它，前端 Bash 卡没有对应视图，于是按 JSON 显示；历史里只有转录的文本，所以只有实时回复是 JSON。与 ClaudeAgentSDK 0.3.1 无关（0.2.5.9002 与 0.3.1 解析 `tool_use_result` 的代码相同）。
  - 前端：Bash 结果用等宽字体显示，stdout 与 stderr 分开，stderr 用浅色；退出码（`Exit code N`）、interrupted、后台任务、图片输出显示成小标签；没有输出显示 “(no output)”。接受字符串、text 块数组和结构化对象三种形状（`srcjs/tool-views/bash-result.ts`）。标题行摘要也认结构化结果。
  - R：Bash 的结构化结果只保留输出字段（`.claude_bash_tool_result()`），stdout + stderr 超过懒加载阈值（`shinyAssistantUI.lazy_tool_result_threshold_bytes`，默认 64 KB）时改用文本，沿用原来的懒加载与截断规则（原来超过 1 MB 时整块被换成 “UI preview omitted”）。Read（文本）、Edit、Write、Grep、Glob、WebFetch、WebSearch 的结构化结果原来也按 JSON 显示（Edit/Write 还带着整份 `originalFile`），现在改用工具结果文本，和历史一致；Edit 行号恢复仍用结构化结果。TaskCreate、Agent、SendMessage 等依赖结构化结果的工具不变。
  - 历史：索引读取转录时只留下 Bash 的 `toolUseResult` 输出字段，重开对话后同样分开显示 stdout 与 stderr；转录里没有该字段时显示文本。
- 测试：`srcjs/tool-views/bash-result.test.ts`、`srcjs/shiny-tool-result.bash.test.tsx`、`srcjs/runtime.test.tsx`、`srcjs/tool-ui/tool-header.test.ts`、`tests/testthat/test-bash-result-view.R`；门禁 `verify_bash_result.R`（假 CLI `fixtures/claude_bash_result.py`，实时一轮 + 从转录重开）。

# shinyAssistantUI 0.5.8.9033

- **每轮 “Changed” 文件卡里的长路径不再把按钮挤出卡片**。项目外的文件显示绝对路径，原来单文件卡是可换行的 flex（9020 引入），路径过长时整行被截在右边，打开抽屉后 “+N −N” 和 “Preview ↗” 被挤出卡片，关掉抽屉时 Preview 掉到下一行。现在文件行是单行：文件名/路径占满剩余宽度（flex-1、min-w-0、不换行），计数和 Preview 不收缩、不换行。
  - 长路径按实际宽度做中间省略（复用 9030 的 `middleEllipsis()`，ResizeObserver 只在宽度变化时测量），保留文件名，悬停显示完整路径；项目内文件仍显示相对路径。多行卡和 “Show N more” 展开的行同样处理；项目外文件不再在名字后重复显示目录。“Mentioned, not changed” 的文件名 chip 不超过行宽。
  - `middleEllipsis()`：绝对路径保留两级根目录时若文件名前一个目录都放不下，改为只留一级根目录（如 `/home/…/memory/notes.md`）。
- 测试：`srcjs/file-preview-ui.test.tsx`（长路径、窄宽度、Show N more）、`srcjs/file-preview-render.test.ts`；门禁 `verify_turn_files.R` 加了项目外长路径文件，在抽屉打开（聊天栏约 700 px）和关闭时检查 Preview 与计数在卡片内、与文件名同一行。

# shinyAssistantUI 0.5.8.9032

- **Files 标签的 CSV/TSV 分批读取**。首屏只读表头和前 100 行；往下滚动到离底部 10 行以内时才读下一批 100 行（不轮询，同一时间只有一个请求）。前端最多保留 5000 行，到上限后显示 “Open in RStudio for the full file”。
  - 协议：沿用 `<id>_file_preview` / `<id>:file-preview`。第一页的 `table` 新增 `nextCursor`（下一行开头的字节偏移）；分页请求带 `op = "page"`、`cursor`，回复 `kind = "page"`、`table`（`rows`、`shown`、`cursor`、`nextCursor`，单行超过 1 MB 时 `tooLong`）。读取函数要声明 `cursor` 参数（插件的已声明），否则回复 `paging_unsupported`；不是记录开头的 cursor 回复 `invalid_cursor`。
  - R 端（`.file_preview_csv_records()`）：从 cursor 定位读取，单批最多 1 MB（从 64 KB 开始按需加倍），只在引号外的换行处切分记录，所以引号里带换行的字段不会被切开；批末不完整的记录不用，cursor 退回到最后一条完整记录之后。去掉了原来“只读开头 2 MB”的限制。总行数仍按 32 MB 以内的换行数统计，算不出时显示 “Showing first N rows”；读到文件末尾后显示实际行数。文件大小在两批之间变化时停止分页并提示重新打开。
  - 前端（`srcjs/csv-preview.ts`）：表格只渲染可见行（行高固定 22 px，上下各留 8 行），表头固定，列宽按表头和第一页定好、滚动时不跳。表格上方的筛选框对已加载的行做大小写不敏感的子串匹配，可选全部列或某一列，输入 150 ms 防抖，显示 “Filtering N loaded rows: M matches.”，还没加载的行不参与。筛选期间滚动不自动读下一批（匹配少时列表一直“在底部”，否则每次滚动都会读），用表格下方的 “Load next 100 rows” 按钮加载。不排序。
  - 性能（vitest 基准，5000 行 × 10 列）：筛选第一键（含建缓存）约 7 ms、之后约 1.4 ms；jsdom 里含渲染每键中位数约 10 ms；4900 行时再加一页约 7 ms（含渲染）。
- 测试：`test-file-preview-render.R`（cursor、跨批引号换行、批末回退、TSV、超过 2 MB 的大文件、非法 cursor）、`test-file-preview.R`（分页请求与旧读取函数）、`srcjs/csv-preview.test.ts`、`srcjs/csv-preview-ui.test.tsx`；门禁 `verify_file_preview_render.R` 加了滚动分页与筛选。

# shinyAssistantUI 0.5.8.9031

- **会话列表缓存的文件戳不再随其他文件变化**。`.session_file_stamps()` 原来对整组 size/mtime 调 `format()`，各元素按共同宽度补位、取同样位数，新增一个文件就会让其他文件的戳变样、全部重新解析（`test-session-list-cache.R` 的 Kiro 用例因此偶发失败）。改为 `sprintf()` 逐个格式化。
- **后台任务通知后的历史预览不再空等**。CLI 在 task-notification 之后自己跑的那一轮，第一条 assistant 行只有 thinking；旧代码也为它启动 idle preview，因为没有可见内容可观察（`.claude_history_message_id()` 为 NULL），只能等快照变化，而之后的 thinking / 元数据行都不改变转换结果，于是一直重读到被下一次 preview 取消（stale，9–22 s、17–30 次读）。现在只有带文本或工具调用的 assistant 行才启动 preview，并以它的 id 作为观察目标；回放真实转录 07:46–07:47 一段：reconcile 7 → 4 次，stale 22.9 s → 无，读与指纹耗时 8.7 s → 4.2 s。
- idle turn 结束时的 reconcile 以本轮最后一条可见 assistant 的 id 为观察目标；本轮没有可见行、也没有后台审批续写时不再要求快照变化。失败的 idle turn 不要求变化。
- 前台：正常结束且已有后台发布的轮次以本轮最后一条可见 assistant 的 id 为观察目标；被中断或报错的轮次不要求快照变化（之前会重读到截止时间）。
- 后台轮次还在进行时，预览超过 2 s 未完成显示 “Claude is working in the background…”，不再显示 “Synchronizing completed Claude history…”（状态 `background-working`；reconciler 新参数 `pending_status`）。
- reconcile 任务内对同一快照对象只算一次指纹（`identical()` 先比，同对象立即返回）；2.8 MB 快照每次读省约 68 ms。缓存只在任务运行期间保留。

# shinyAssistantUI 0.5.8.9030

- **抽屉 Files 标签按文件类型显示**（按确认过的原型 `.claude/artifacts/file-preview-prototype.html`）。视图切换改为 “Rendered / Source / Changes”（原 “Full file / Changes / Rendered”）；Changes 只在这一轮改过的文件上出现。
  - **HTML**：默认 Rendered，放在 `srcdoc` iframe 里，`sandbox=""`，不运行脚本；工具条写 “Scripts off”。点 “Allow scripts” 才加 `allow-scripts`，只对当前文件有效（换文件或再回来都恢复关闭），从不加 `allow-same-origin`。HTML 从不插进插件页面本身。**限制**：页面里的相对资源（同目录的图片、CSS）不解析，加载不到就不显示。
  - **Markdown**：用聊天里的 Markdown 渲染组件；文件里的 HTML 按文本处理，不执行。
  - **图片**（png/jpg/gif/webp/svg）：R 读成 data URI，只放在 `img` 里（SVG 不内联，其中的脚本不运行），棋盘格背景，显示像素尺寸、格式和大小。
  - **CSV/TSV**：表格，表头固定；R 只解析前 2000 行（最多读 2 MB），显示 “Showing first 2,000 of N rows”。总行数在 32 MB 以内的文件按换行数统计（分块读原始字节，不解析）；更大的文件只写 “Showing first 2,000 rows”。引号里带换行的记录会让行数偏多。
  - **超过 2 MB** 的文件不渲染（CSV/TSV 除外：仍从开头 2 MB 里显示前 2000 行）：显示文件大小、源码开头（前 5000 行 / 512 KB）和 “Open in RStudio”。
  - 各类型的读取上限都在 R 端（`.file_preview_read()` 新参数 `max_render_bytes`、`max_csv_rows`、`max_count_bytes`）。回复新增可选字段 `render`（html/markdown/csv）、`large`、`table`（`columns`、`rows`、`shown`、`totalRows`）；协议清单已更新说明。可能存有密钥的文件仍按 `.file_preview_sensitive()` 拒绝读取。
- **放大**：文件头的放大按钮把同一个面板改成 `absolute inset-0`，盖住整个插件；不重新挂载，iframe、当前视图和滚动位置都保留。Esc 或关闭按钮退出，焦点回到放大按钮，抽屉保持打开。抽屉本来就铺满时（窄于 520 px）不显示放大按钮。
- **文件头**：路径按实际宽度从中间省略（保留开头两级和文件名，能放下就补回最后几级目录），宽度变化时由 ResizeObserver 重新测量，不在每次渲染时测量；悬停显示完整路径；复制按钮复制完整路径，剪贴板不可用（如 Viewer 拒绝）时改为选中路径文本并提示按 Ctrl+C。
- 性能：只渲染当前选中的文件；HTML 的 iframe 在同一文件切到 Source/Changes 时保留（隐藏），换文件即释放；不新增轮询；Recent 仍只记路径。源码视图最多排 5000 行，超过 200 K 字符不做语法高亮。
- 测试：`tests/testthat/test-file-preview-render.R`、`srcjs/file-preview-render.test.ts`、`srcjs/file-preview-render-ui.test.tsx`；新门禁 `tests/verify/verify_file_preview_render.R`（不用 CLI，从 Project 标签打开文件），`verify_file_preview.R` 改用新的视图名称。

# shinyAssistantUI 0.5.8.9028

- **本机测试不再连到用户的 RStudio**。在 RStudio 终端里（或由那里启动的代理）跑测试、基准和门禁时，R 进程继承了会话的 IPC 变量，`rstudioapi::isAvailable(child_ok = TRUE)` 为 TRUE，测试里调到的 `navigateToFile()`、`filesPaneNavigate()` 就真的发到了用户 IDE，反复弹出 “Error navigating to /tmp/Rtmp…: No such file or directory”。
  - 新的 `tests/testthat/setup-isolate-ide.R` 在全部单元测试期间清掉 rstudioapi 0.19.0 用来找 IDE 的变量：后台任务 IPC（`RSTUDIOAPI_IPC_REQUESTS_FILE` / `_RESPONSE_FILE` / `_SHARED_SECRET`）、`RSTUDIO_WORKBENCH_JOB`、Workbench RPC（`RS_SERVER_ADDRESS`、`RS_SESSION_RPC_COOKIE`、`PWB_SESSION_RUNTIME_DIR`），以及 `RSTUDIO`、`RS_RPOSTBACK_PATH`、`RSTUDIO_SESSION_STREAM`。`test-ide-isolation.R` 检查清掉后 `isAvailable(child_ok = TRUE)` 为 FALSE、子进程也看不到这些变量。
  - `tests/verify/` 里会启动 R 子进程的脚本都先 source 新的 `ide_isolation.R`（同一组变量）；Workbench Pod 上本来没有这些变量，行为不变。
  - `.addin_files_pane_navigate()` 对不存在的目录（或普通文件）直接返回 FALSE，不发请求；`.addin_open_file()` 调 `navigateToFile()` 前再确认文件仍存在，否则提示 “Unable to locate file”。

# shinyAssistantUI 0.5.8.9027

- **历史索引不再随 SDK 升级失效**。sidecar 的内容只取决于转录字节和本包自己的解析器（`.history_parse_index_line()` / `.history_content_metadata()` 用 jsonlite 直接解码原始 JSONL，不经 ClaudeAgentSDK；SDK 形状的消息只在读页时由 `.read_claude_index_entries()` 生成），所以有效性改为绑定新常量 `.history_index_parser_schema`（解析器输出变化时手动加一），不再要求 `sdk_version` 完全一致；修订号同样不含 SDK 版本。0.5.8.9027 之前写的 sidecar（修订号含 SDK 版本）在旧公式校验通过后就地改标，不重建。95 MB 转录：SDK 0.2.5 → 0.3.1 后第一次加载 7475 ms → 190 ms。
- **删除会话不再全量解析转录**：`.session_tool_use_ids()` 有可用（或可追加扩展）的 sidecar 时，从索引里取最新叶子链上助手消息的 tool_use id（与 SDK 返回的消息同一批记录，95 MB 副本上与 SDK 结果逐个相同），没有 sidecar 才走 SDK。20497 ms → 284 ms。
- **后台建索引失败不再回到主线程同步全量**：worker 失败或起不来时按 5/15/60/300 s（option `shinyAssistantUI.history_index_retry_secs`）退避重试，期间请求直接返回 pending（不读 sidecar），成功后清除记录；同步路径只处理阈值以下的小增量。没有 callr 时改用 processx 起 `Rscript` 子进程；两者都没有才同步建。worker 失败后的那次请求 7479 ms → 14 ms。
- 基准脚本 `tests/verify/benchmark_incremental_r.R <临时库> history`（`BENCH_TRANSCRIPT` 指向只读转录副本，否则用合成转录）。

# shinyAssistantUI 0.5.8.9026

- **会话列表按文件缓存元数据**（`R/session-list-cache.R`）。
  - Claude：`list_claude_sessions()` 改走 `.claude_list_sessions_cached()`，步骤与 `ClaudeAgentSDK::list_sessions(directory)` 相同、调用 SDK 自己的辅助函数，但每个转录文件解析出的元数据按路径 + 大小 + mtime 缓存，只重读新增或变化的文件；git worktree 列表按仓库 `worktrees` 目录的 mtime 缓存（不在仓库根目录时 30 s），不再每次起 `git worktree list`。辅助函数缺失或签名不同（0.2.5–0.3.x 已核对）时退回 SDK 原函数。新测试逐项比对两者结果（新增/修改/删除、`limit`）。
  - Kiro：`list_kiro_sessions()` 的 v1（`cli/<id>.json`）与 v2（`<hash>/<id>/session.json`）头部按路径 + 大小 + mtime 缓存（含规范化后的 cwd 与更新时间），只解析新增或变化的头部；转录是否存在用一次向量化 `file.info`；显示标题按头部与转录大小缓存。
  - 合成数据（3 个项目 × 200 个约 300 KB 的 Claude 会话；Kiro 400 v1 + 400 v2）：Claude 三个项目热调用 3691 ms → 44 ms，单项目 1210 → 15 ms；Kiro 热调用 506 → 58 ms，新增一个会话后 505 → 65 ms 且立即出现。首次调用不变（要读全部文件）。
- 基准脚本 `tests/verify/benchmark_incremental_r.R <临时库> sessions`。

# shinyAssistantUI 0.5.8.9025

- **`@` 文件索引：提交后不再同步全量重建**。以前 git HEAD 一变，第一次 `@` 就在主线程上重跑 `git ls-files` 全目录遍历（本仓约 4–9 s），缓存是一个存所有项目的 rds，每次整读整写。现在：
  - 每个项目一个缓存文件 `cache/workspace-index/ws-<hash>.rds`（新存储键 `workspace_index`），只存排好序的文件列表；旧的 `workspace_cache.rds` 不再读写。
  - HEAD 变化时先用 `git diff --name-status -z` 把两次提交之间的增删套到旧列表上（默认最多 5000 条，option `shinyAssistantUI.workspace_incremental_max`），立即可用；同时在后台 `Rscript` 子进程（processx）里全量重建（补上新的未跟踪/被忽略文件），之后的按键检查子进程是否结束再读结果，没有轮询。只有从没建过索引的项目第一次 `@` 仍同步建。
  - 本仓实测（只读，缓存设在 HEAD~1）：HEAD 变化后第一次 `@` 1952 ms → 750 ms（其中 git diff 冷缓存约 200 ms），下一次按键 297 ms → 27 ms。
- **`@` 搜索每键 < 20 ms（10000 条）**。按索引一次算好小写路径/文件名/深度等列，每键只做 `startsWith`、`grepl(fixed)` 和一个子序列正则（锚定、每步 `[^c]*+c` 不回溯，按 UTF-8 字节匹配），不再逐条用 R 循环做模糊匹配。排序规则不变，新测试用旧实现逐条比对结果。合成 10101 条：每键 466 ms → 7 ms（最慢 690 → 17 ms）。
- 文件夹推导改为按层对去重后的父目录做 `dirname`，结果与原逐文件循环相同；列表形状的索引只在点击文件确认（`peek_index`）时才生成。
- 后台 worker 启动前判断开发加载改为只看 pkgload 是否已加载：原来 `requireNamespace("pkgload")` 在主线程上约 0.8 s（历史索引 worker 同样受益）。
- 基准脚本 `tests/verify/benchmark_incremental_r.R <临时库> workspace`（合成仓库；`BENCH_REAL_REPO` 只读跑真实仓库）。

# shinyAssistantUI 0.5.8.9024

- **长历史下流式输出不再因“本轮改过的文件”重算而卡顿**。回复末尾的文件卡片（`turnSummaries`）和 Files 标签/项目树刷新用的本轮改动（`turnFileChanges`）以前按 messages 数组缓存；但每个流式 chunk 都会生成新数组和新的消息对象，于是每个 chunk 都对已加载的全部消息重算：每个 Edit 跑一遍 LCS 行对比，正文再跑文件名正则，每行的 `turnSummaryFor` 还要倒序扫一遍全部消息。现在：
  - 新模块 `srcjs/turn-segments.ts` 把消息切成轮次，按轮次内容（行 id、各 part 的 text / toolName / toolCallId / args / result / isError / artifact 引用）判定是否不变，不变的轮次返回同一个对象；两处结果都按这个轮次对象缓存（WeakMap），只有变了的轮次（流式时通常是最后一轮）重算。轮次记录最多保留 4096 个。
  - 行对比按工具调用的 args 对象缓存（WeakMap），文件卡片、Files 标签和工具卡共用同一份结果。
  - 每个数组只找一次最后一条助手消息，`turnSummaryFor` 不再每行扫全部消息。
  - 合成数据（1000 条消息、800 个 Edit）：一个 chunk 之后的重算（`turnSummaries` + 每行 `turnSummaryFor` + 最后一轮 `turnFileChanges`）从约 1280 ms 降到约 2.4 ms；首次加载历史的计算量不变。不新增轮询，不改协议。
- 新测试 `srcjs/turn-files-cache.test.ts`：与 0.5.8.9021 的实现（`srcjs/test-support/turn-files-reference.ts`）逐项比对，计数行对比调用次数，覆盖历史替换、向前加载更早一页、编辑后截断，以及 1000 条消息下 < 20 ms 的性能门禁。

# shinyAssistantUI 0.5.8.9023

- **修复：ClaudeAgentSDK 0.3.x 下历史同步每次都全量解析转录**。增量历史索引（Plan 173）的启用检查有版本上限 `< 0.3.0`，SDK 0.3.1 下索引被停用，每次回合结束的同步与历史分页都重新解析整个转录（94 MB 的会话约 20 s，阻塞 Job 主线程）。检查改为以私有 `.find_session_file(session_id, directory)` 的签名为准（前两个参数名必须一致，其余参数须有默认值），去掉上限，保留 0.2.5 下限；结果按 SDK 版本缓存，同步时不再重复反射。0.3.1 下同一会话第二次起每次同步约 0.015 s。
- `tests/verify/verify_addin_session_independence.R` 读诊断文件改走新存储布局（`.aui_storage_path("diagnostics", home = root)`），不再找旧的 `.claude_addin/diagnostics`；子进程显式设置 `SHINYASSISTANTUI_HOME`，不受外部环境变量影响。

# shinyAssistantUI 0.5.8.9022

- **输入框下方的状态行在窄窗口不再重叠**：420 px 时项目文件夹名（如 “demo_app”）会压在右侧的 “MCP” 上。原因是文件夹名不允许收缩，超出了自己的按钮。现在先截断上级路径；文件夹名至少保留约 6rem，单独放不下时才用省略号截断（悬停仍显示完整路径）。MCP 不收缩，费用/token 文字放不下时用省略号截断。窗口窄于约 360 px 时，右侧条目换到第二行。
- `tests/verify/verify_context_view.R` 新增 1280 / 520 / 420 / 360 px 检查：状态行各条目的矩形互不重叠、不超出状态行、文件夹名不超出按钮且至少 60 px 宽；420 px 及以上保持一行。

# shinyAssistantUI 0.5.8.9021

- **上下文用量只有一个入口：输入框里的圆环**（按确认过的原型 `.claude/artifacts/context-prototype.html`）。以前有两个圆环：输入框里的只有悬停提示（读 `usage` 事件），状态行里的才有浮层和抽屉链接（读 `context_view`），两者的阈值也不同（65/85 与 60/85）。现在去掉状态行里的圆环（状态行保留 MCP 与费用/token），输入框圆环点击打开快速浮层，“Open in panel →” 打开抽屉 Context 标签。
  - **状态**：按“已用 ÷ 自动压缩阈值”（关闭自动压缩时按窗口大小）判断，低于 80% 为 Normal，80–95% 为 Warning（沿用性能视图的琥珀色），95% 及以上为 Critical（红色）；Warning / Critical 时圆环旁文字变成“27k left”并带状态图标，浮层里出现 Compact 按钮（走现有 /compact 动作）。一个共用的阈值函数 `contextStatusFor()` 取代原来的两套；没有结构化上下文的后端仍用原来的用量圆环，阈值也改为 80/95。
  - 圆环取 `context_view` 与 `usage` 两者中较新的读数；某个对话第一次收到带上下文 token 的用量时自动读一次 `context_view`（拿到自动压缩阈值），/compact 完成后再读一次。
  - **快速浮层**：状态、已用/窗口与百分比、距自动压缩还剩多少（标 derived）、模型、最大的 3 个类别、费用/轮数/用时。
  - **抽屉 Context 标签**：概览（已用、距自动压缩、Messages、费用）；上下文窗口堆叠条（剩余空间、斜线自动压缩缓冲区、阈值虚线）；类别表；可折叠的 Messages / Memory files / MCP tools 列表；费用与 token 卡片和缓存胶囊（Cache read、Cache write、Uncached input、命中率 derived）；逐轮折线；Refresh 与 `/compact` 按钮。
- **补齐原型需要的数据**：
  - `context_view` 新字段 `mcpTools`：每个 MCP 工具的名称、服务器和 token（CLI 的 `get_context_usage` 本来就有，R 以前只留个数），按 token 从大到小，最多 200 行，名称截到 120 字；`mcpToolCount` 仍是总数。
  - `<id>:usage` 新的可选字段 `inputTokens` / `cacheReadTokens` / `cacheWriteTokens`（原来只发三者之和 `tokens`，`tokens` 保留）；只有后端提供时才发。`on_usage` 回调的新参数排在原有参数之后，按原参数写的回调不受影响。
  - 逐轮历史只在页面上保存：每个对话最多 60 个点，同一个结果发两次（上下文探测前后）时合并为一点；R 端不新增状态。
- 协议清单 `usage` 与 `action-result` 补写说明。新门禁 `tests/verify/verify_context_view.R`（假 CLI `fixtures/claude_context_view.py`：三种用量、带每个 MCP 工具的类别、缓存 token、/compact）；`verify_inspector_context.R` 与 `verify_boot_and_version.R` 改为从输入框圆环进入。

# shinyAssistantUI 0.5.8.9020

- **一轮回复改过的文件看得更全**（按确认过的原型 `.claude/artifacts/turn-files-prototype.html`，长列表只显示前 3 个）。
  - **回复末尾的文件卡片**：1 个文件是一行（“Changed app.R +6 −1 Preview ↗”）；2–3 个文件每个一行，子代理改的放在 “Agent <名字>” 小标题下（Agent 紫色），命令改的放在 “Changed by commands” 下；4 个及以上时标题栏写总数和 +/−（以及“N by agent(s) · N by commands”），按改动行数只显示前 3 个，其余在 “Show N more” 后面，子代理和命令的文件改用标签（如 `test-writer`、`command`）。窄于 520 px 时隐藏目录列。
  - **后台子代理的 Edit / Write / MultiEdit**：来自 LOCAL-018 已经收到的带 `parent_tool_use_id` 的调用，R 从调用参数里算出路径和 +/− 行数（不读文件），随任务日志发给页面；主回合结束后子代理才写的文件也会出现在这一轮的卡片里。前台子代理的调用按父 Agent 调用归组。
  - **命令（Bash）改的文件**：只在这一轮用过 Bash、且项目文件夹是 git 工作树根目录时，回合结束检查一次：子进程跑 `git status --porcelain=v1 -z`（`GIT_OPTIONAL_LOCKS=0`），用 `stat`（不跟随符号链接）只留 mtime 不早于本轮开始（1 s 容差）的文件，去掉 Edit/Write 已列出的，再并行跑 `git diff --numstat HEAD`（相对上次提交的行数）和 `wc -l`（新文件）。全部步骤共用 3 s 时限，由子进程的输出管道唤醒（`later::later_fd`），不阻塞 Shiny、不轮询、不监视文件；只接受项目内的相对路径。超时显示 “Bash ran N commands. Changes made by commands were not checked: git status took longer than 3 s in this project.” 和 “Check now”（同样的有界检查）。找到时卡片底部写 “Command changes found with git status at the end of the turn (0.27 s). Counts are against the last commit.”
  - **回复里的行内文件引用**：点击仍在 RStudio 打开；已确认的引用在悬停或键盘聚焦时显示眼睛按钮，打开右侧 Files 预览（与 0.5.8.9007 相同的规则，可能存有密钥的文件不预览）；指向本轮改过的文件的引用后面有一个小圆点；悬停卡片显示文件名、路径、本轮的 +/− 或 “not changed this turn”、Preview ↗ 与 Open in RStudio。未确认的仍是灰色代码。卡片下方用描边胶囊列出 “Mentioned, not changed” 的文件。
- 新参数 `assistantUIServer(turn_files_checker=)`（插件传 `.turn_files_check`），新输入 `<id>_turn_files`、新消息 `<id>:turn-files`，已写入 `inst/protocol/manifest.json`。
- 新门禁 `tests/verify/verify_turn_files.R`（假 CLI `fixtures/claude_turn_files.py` 在临时 git 项目里自己改文件；PATH 上的假 `git` 记录调用，慢速时睡 5 s）。`verify_file_preview.R` 改为检查前 3 个文件和 “Show 3 more”。

# shinyAssistantUI 0.5.8.9019

- **模型选择器显示 Claude CLI 自己的模型列表**：以前输入框的模型选择器是写死的 Default / Haiku / Sonnet / Opus，描述是 “Switch to <m>”，看不到也选不了 CLI 实际提供的模型。CLI 的 `initialize` 应答本来就带 `models`（`value`、`displayName`、`description`），ClaudeAgentSDK 连接后缓存在 `get_server_info()$models`；现在线程的客户端连上（预热完成或首次发送）时，R 读这份缓存（不额外调用 CLI），整理后随现有消息 `<id>:server-commands` 的新字段 `models` 发给页面，选择器换成 CLI 的列表：标题是 `displayName`，第二行是 `description`，过长截断、悬停看全文；CLI 的 `default` 排第一（CLI 没给 `default` 时保留内置的 Default）。
  - 选中的值原样传给 `set_model`（CLI 认自己的值，例如 `fable`）；R 端接受内置值和 CLI 给出的值。
  - 连接前、或 CLI 没给列表 / 列表格式不对（缺 `value`、非字符串、重复、过长）时，仍用内置列表。
  - 调用方显式传了 `models=`（`make_claude_handler()` / `claude_addin()`）时以调用方为准，不发 CLI 列表。
  - 当前选中的模型不在 CLI 列表里时不悄悄换掉：仍选中它，并标注 “(not offered by the CLI)”。
  - Kiro 后端没有模型列表机制，不变。
- 新增 `srcjs/model-options.ts`（解析与合并）、`tests/testthat/test-claude-cli-models.R`、vitest `srcjs/model-options.test.tsx` 与 runtime 用例；门禁 `tests/verify/verify_cli_models.R`（假 CLI `fixtures/claude_cli_models.py`，initialize 延迟 4 s 带 `models`：连接前后的选项、选择后发出的 `set_model` 值、“not offered” 情形）。协议清单 `server-commands` 补写说明。

# shinyAssistantUI 0.5.8.9017

- **后台活动浮层恢复紧凑**：以前浮层里每个后台 shell 把整条命令（长单行命令、`python3 - <<'EOF' … EOF` 这样的多行 heredoc）当标题，“Recently finished”也逐条列出完整的多行命令，浮层成了一大块。
  - **任务标题只占一行**：优先用任务的描述；shell 的描述往往就是命令，只取第一个非空行（反斜杠续行合并），合并空白，超过 120 字用省略号截断，后面还有内容时也以“…”结尾。完整命令放在悬停提示里，以及抽屉里展开的任务行中。
  - **子代理下的 shell**：每个一行（标题、状态和用时、展开与停止图标同在一行；停止按钮改为方块图标，读屏文字仍是 Stop / Stopping… / Retry Stop）；浮层里每个子代理最多列 3 个，其余显示“+N more”，点击打开抽屉 Activity 标签并定位到该子代理。主会话直接启动的 shell 在浮层里同样是一行。
  - **Recently finished**：浮层里默认折成一行“N finished · Show”；展开后最多 5 行（最新在前），每行只有一行标题和状态，摘要进悬停提示，下面有“Open in panel →”。已展开日志的任务结束后移到这里时，这一节自动展开，日志保持打开。
  - **子代理行**：标题一行；第一行副标题仍是“agent · running · 10m 20s”（或“waiting on N shells”），“latest: …”一行，引用的命令按同样规则缩短。
  - **抽屉 Activity 标签**保留全部细节：子 shell 全部列出；展开标题被缩短过的任务行，先显示完整命令（等宽代码块，超过 6 行时折叠，点“Show all”看全文），再是 0.5.8.9013 的日志或输出。
- 新增 `shortTitle()` / `firstItems()`（`srcjs/task-log-view.ts`）与 `srcjs/activity-compact.test.tsx`（heredoc 取首行、空白合并、省略号、子 shell 上限、Recently finished 折叠、抽屉完整命令）。门禁 `verify_bg_task_logs.R` 的假 CLI 增加子代理启动的 5 个 shell（含多行 heredoc）与 7 个已结束任务，检查 430 px 浮层每行一行高（子代理行 2–3 行）、浮层高度不超过窗口 60%、抽屉显示完整命令；`verify_background_activity.R` 按折叠后的 Recently finished 更新。

# shinyAssistantUI 0.5.8.9015

- **性能视图的 Warning 改为琥珀色**（原为沉稳的蓝色，看起来不像警告）。标记色 `#d99100`（三角图标、小卡片左侧色条、折线末端点、条形填充），胶囊底色 `#fdf0d5`、文字用更深的琥珀 `#8a5300`（对胶囊底色 5.6:1），三角里的感叹号改为深色。琥珀比 Critical 红 `#c62f2f` 亮得多，所以正常视觉（ΔE 22）和红绿色弱模拟（deutan ΔE 17）下都能分开；深一些的橙色在红绿色弱下几乎与红色重合（ΔE 约 2），因此没有采用。三角形图标和文字照旧，不只靠颜色区分。深色调色板（当前暂停使用）同步改为 `#f2b13a`。原型 `.claude/artifacts/performance-prototype.html` C 节同步更新；新增 `srcjs/performance-palette.test.ts` 检查色值、与红色的亮度差和文字对比度。

# shinyAssistantUI 0.5.8.9014

- **性能视图按确认过的原型重做**（`.claude/artifacts/performance-prototype.html`）。
  - **快速弹出框**（点 Performance Orb）：标题栏是 “Performance”、总状态胶囊和 “sampled N s ago”；下面是 Memory / CPU / UI 三块小卡片，各带一条迷你折线和当前值（工作集与上限占比、CPU 核数、帧时间 p95）；底部一行说明当前状态的原因，右边 “Open in panel →” 打开右侧抽屉。没有抽屉的弹窗式部件（modal）把完整视图放在小卡片下面。
  - **抽屉 Performance 标签**：顶部工具条（状态、Chat 活动、采样时间 ⓘ、Refresh），四个概览格（Working set、Plugin PSS/RSS、CPU used、Frame p95，窄时两列）；Memory 卡片有插件守卫条（带 soft / hard 虚线标记）、会话内存（cgroup）按类型分段的条形图、计数胶囊和 “Table view” 表格；Backend CPU 卡片有核数条、限流与 CPU PSI 胶囊、R 事件循环滞后折线（标出最大值）；Browser UI 卡片有帧时间 p95 折线和 60 fps 预算线。原来的说明文字都移进 ⓘ（可聚焦的按钮，`title` + `aria-describedby`）。
  - **状态**：Normal（绿色、圆形对勾）、Warning（沉稳的蓝色、三角形）、Critical（红色、八边形），另有 Unknown（灰色虚线圈）；每种都有图标形状和文字，被标记的小卡片左侧有色条，不只靠颜色区分。映射只用现有状态，不新增阈值：插件守卫 normal → Normal，soft / recovering → Warning，hard → Critical，disabled / unknown / 等待中 → Unknown；后台工作 admission normal → Normal，paused → Warning；浏览器 Orb severity healthy → Normal，warning（有卡顿或长任务）→ Warning。总状态取已知部分里最严重的。会话 cgroup 的 PSI、OOM 计数等只显示，不参与状态（守卫并不依据它们，Plan 147 口径不变）。
  - **数据**：只用页面已经收到的数据，不新增定时器或轮询。迷你折线来自内存里最多 60 个点的有界历史：内存与 CPU 每收到一份后台快照（打开、Refresh）记一个点，重复的快照不记；帧时间借用已有的 1 秒刷新，每秒一个点，重新打开时清空。由其他计数推出的值都标 “(derived)”：File active = 文件页 − 非活跃文件页，Kernel & other = raw total − anon − 文件页；计数缺失或对不上时整段显示 Unavailable，不拼凑。
  - **CPU 核数上限**：memory-monitor 协议升到 **v6**，cpu 对象新增 `quotaUsec`、`periodUsec`，来自 cgroup `cpu.max`（与 `cpu.stat` 同在慢采样里读一行文件）；`max` 表示无配额（quota 为 null、period 有值），读不到时两者都是 null。有配额才显示 “of N cores” 的刻度条，否则隐藏。v2–v5 帧形状不变。
- 新增 `srcjs/performance-model.ts`（状态映射、有界历史、推导值、格式化）、`srcjs/performance-charts.tsx`（内联 SVG 迷你折线、折线图、阈值条，无新依赖）、`srcjs/performance-view.tsx`；vitest 覆盖状态映射、有界历史、推导值与格式化。门禁 `verify_memory_breakdown.R`、`verify_cpu_pressure.R` 改为检查新 DOM（弹出框小卡片、抽屉卡片、cpu.max 刻度、按快照计点的折线、窄屏两列、无横向溢出），设 `AUI_SHOTS=<目录>` 时保存 1280 与 420 px 的弹出框和抽屉截图。

# shinyAssistantUI 0.5.8.9013

- **后台活动的日志更好读**（LOCAL-019，接 0.5.8.9010 的 LOCAL-018）：以前浮层里展开的子代理日志是一个带自己滚动条的灰框，每条命令被截成一行约 25 个字，看不清内容。
  - **浮层**：日志不再有自己的滚动框，只显示最新 5 条（最新的在最后），每条最多折成 2 行；下面写着“N earlier entries”，并有“Open in panel →”（与弹出框标题栏同样的胶囊），点开右侧抽屉的 Activity 标签并自动展开、滚到这个任务。后台 shell 的输出在浮层里只显示最后 8 行，同样有“Open in panel →”。
  - **抽屉 Activity 标签**：显示完整日志（每个任务最多 80 条），每条前面是与工具卡相同的工具类型小图标，每条最多 2 行，点一下显示全文；失败的调用整行用错误色；子代理自己的文字按简短 Markdown 显示。shell 输出仍在抽屉里保留自己的滚动框（最高 320 px），跟随末尾。
  - **任务行标题**：标题最多折成 2 行，鼠标悬停看全文；副标题拆成两行，第一行固定是“agent · running · 1m 30s”，“latest: …”另起一行（太长时截断），状态和用时不再被挤掉。
  - 运行中保持稳定：每条日志按条目缓存，新日志只渲染新增或变化的那一条；浮层高度只随新增行变化，每秒的计时刷新不改变高度。
- 门禁 `tests/verify/verify_bg_task_logs.R` 增加约 430 px 宽浮层检查（没有内层滚动框、≤ 5 条且最新在最后、每条 ≤ 2 行且长命令折行、标题 2 行、计时刷新时高度不变、shell 只显示最后 8 行）和抽屉检查（“Open in panel →”打开抽屉并展开该任务、完整日志、类型图标、失败错误色、Markdown 文字、点开显示全文）；假 CLI `fixtures/claude_bg_task_logs.py` 增加 4 条长命令、长标题与 12 行 shell 输出。

# shinyAssistantUI 0.5.8.9012

- **没有专门视图的工具不再整段显示 JSON**（MCP 工具、Agent、Read 等）：参数按字段显示。短的值（≤ 120 字符且不换行）放在两列的键/值表里；长文本按 Markdown 渲染，超过 6 行或 480 字符时先折叠（渐隐 + Show more）；嵌套对象/数组显示为折叠的 JSON（标出键数/项数），点开才展开。结果能解析为 JSON 对象时同样按字段显示，纯文本结果不变。右上角的 Raw 切换回原始 JSON。已有专门视图的工具（Bash、Edit/Write/MultiEdit、AskUserQuestion、ExitPlanMode、TodoWrite、Grep/Glob、WebSearch/WebFetch、run_r，以及声明了 `argsView` 的工具）保持原样，参数异常时仍回落 JSON；ToolSearch 与 ListAgents 按要求保留 JSON。
- **几个工具有了小视图**：
  - SendMessage：标题显示 “→ 收件人”，正文按 Markdown 显示消息，`summary` 作副标题，重复的回显字段（content、recipient、recipient_kind、type）不再显示；结果缩成一行（delivered / resumed agent），Raw 可看完整结果，标题摘要同样显示这一行。
  - TaskStop / TaskOutput / BashOutput / KillShell / Monitor：显示目标任务 id、说明（Monitor 还有命令）；任务在后台活动里时显示状态，并有 “Show in Activity” 链接打开抽屉的 Activity 标签并滚到该任务行。
  - Skill 显示技能名和参数；CronCreate/CronDelete/CronList 先显示 schedule、id，再显示 prompt；PushNotification 显示 title 与 body。
- **长的用户消息气泡默认折叠**：超过 10 行或 800 字符时只显示前 6 行（渐隐）和 “Show more” / “Show less”。是否折叠只按文字判断，不测量，所以挂载后与悬停时高度都不变，只有点击才会改变（不会再引入 0.5.8.9006 修过的滚轮回跳）。展开状态按消息记在内存里，切换对话后重置。复制、编辑、重发仍用完整文本；历史搜索跳到一条折叠的消息时会自动展开。
- **用户气泡的字号跟随 Assistant text size 设置**：Small 12 px、Medium 14 px，Default 保持原来的 16 px。输入框仍固定 16 px（输入区不随回复字号缩放）。
- 新门禁 `tests/verify/verify_tool_fields_bubbles.R`（SendMessage 卡、带嵌套参数的 MCP 类工具、长消息折叠/展开、悬停高度不变、200 行历史滚轮上滚内容回跳为 0）；`verify_assistant_text_settings.R` 改为检查用户气泡跟随字号，`verify_tool_views.R` 的未知工具改查字段视图。

# shinyAssistantUI 0.5.8.9011

- **右侧抽屉新增 Project 标签**（在 Files 前面）：显示当前对话项目文件夹的文件树。Workspace 用该对话的项目，Chat 用当前工作目录；对话没有项目时只显示一句说明。
  - 点文件在 Files 标签里预览（沿用 0.5.8.9003 的文件预览）；每行右侧的按钮在 RStudio 打开。可能存有密钥的文件（与预览相同的规则：`.Renviron`、`.env*`、`id_*`、`*.pem` 等）照常列出，带锁形标记，不能预览。
  - 按层读取：展开一个文件夹才请求这一层，R 只列名字和类型、大小（不读内容）；文件夹在前，名字不区分大小写排序；一层超过 2000 项时底部显示“Show more”分页续取。路径必须在项目内（规范化后检查前缀），指向项目外的符号链接列出但不跟进。
  - 默认隐藏：`@` 提及索引跳过的那些依赖/缓存目录（`.git`、`node_modules`、`renv/library`、`renv/staging`、`packrat/lib`、`.Rproj.user`、`.venv`、`venv`、`__pycache__`、`.quarto`、`_freeze` 等；`_freeze` 虽常被提交，但内容是 Quarto 生成的大量 JSON，与索引保持一致）、以点开头的项（`.gitignore`、`.Rbuildignore`、`.Rprofile`、`.Renviron`、`.github` 等项目文件除外），以及 git 仓库里被 `.gitignore` 忽略的项（每层一次 `git check-ignore --stdin`，2 秒超时，出错就不过滤）。每层末尾显示被隐藏的数量；标题栏的 “Show hidden & ignored” 全部显示，被忽略的项变淡。
  - 文件名筛选框复用 `@` 提及的项目文件索引（git 仓库用 `git ls-files`，按 HEAD 缓存），结果为平铺列表并附所在目录，最多 100 条；索引到达上限（1 万个文件）或非 git 目录的遍历超时时提示 “Results incomplete”。
  - 只渲染可见的行（固定行高的窗口化），3000 项的文件夹也只有几十个 DOM 行；展开状态按项目保存在内存里，切换标签后保留。不轮询：标题栏有 Refresh；一轮回复结束时，只重新读取本轮改动的文件所在的、已经展开的文件夹（新文件夹显示在最近的已展开上级里）。
  - Project 与 Files、Artifacts 一样是宽标签，共用同一个可拖动宽度。Kiro 后端同样可用。新参数 `assistantUIServer(project_tree_reader=)`（需同时提供 `file_preview_reader`），新输入 `<id>_project_tree`、新消息 `<id>:project-tree`，已写入 `inst/protocol/manifest.json`。
- 新门禁 `tests/verify/verify_project_tab.R`（合成 git 项目：5000 多个文件、一个 3000 项的文件夹、`node_modules`、被忽略的日志、密钥文件、指向项目外的链接；复用 `fixtures/claude_file_preview.py`）。

# shinyAssistantUI 0.5.8.9010

- **后台活动里能看实时日志**（LOCAL-018）：输入框下方的后台活动浮层和右侧抽屉的 Activity 标签里，每个后台任务行右侧多了一个展开箭头。
  - **后台 shell**：展开后显示命令输出的末尾（最多 400 行 / 64 KB，去掉终端颜色码），运行中约每 1.5 秒刷新一次；收起、页面隐藏或命令结束后不再请求。结束的 shell 在“Recently finished”里也能展开，看到完整输出和 `[exited with code N]`。
  - **后台子代理**：展开后是一份小日志：每次工具调用一行（工具名 + 简短参数，如命令或文件路径），运行中转圈，成功打勾，失败打叉并显示错误的第一行；子代理自己的文字也按顺序列在里面（每个任务最多保留 80 条）。
  - 数据来源：真实 CLI 2.1.346 在后台 Bash 的工具结果里给出输出文件路径（`backgroundOutputPath`，结束时 `task_notification` 的 `output_file` 再给一次），R 只读 CLI 为该任务给出的 `tasks/<任务 id>.output`，不接受页面传来的路径，也不读符号链接（子代理的输出文件是指向转录的链接）。子代理的工具调用来自 CLI 已经转发的带 `parent_tool_use_id` 的消息，R 不额外保存。
  - 新消息 `<id>:task-output`、新输入 `<id>_task_output`，`<id>:task` 新增 kind `log`；已写入 `inst/protocol/manifest.json`。Kiro 后端没有这个功能，箭头只出现在子代理行。
- **修复：后台子代理在活动栏里被当成 shell**（显示成“shell · local_agent”，计数也算进 shells）。Claude 后端把任务事件经页面分发器转发时，开始事件没有 `status`，按位置补参数把 `task_type` 填进了 `status`；现在分发器按名字传全部字段。
- 新门禁 `tests/verify/verify_bg_task_logs.R`（假 CLI `fixtures/claude_bg_task_logs.py` 按真实帧顺序回放）。

# shinyAssistantUI 0.5.8.9009

- **修复：Files 预览里 Markdown 表格每个单元格各占一行**。语法高亮把表格行标成 `token table` 等 class，正好与 Tailwind 的 `.table`（`display: table`）和 Bootstrap 的 `.table` 同名，每个单元格变成独立方块、一个行号下竖排一串。现在所有高亮片段一律按行内文字显示（颜色仍来自高亮主题），任何语言的每一行源码都只占一行，过长时才折行；对话里的代码块同样受益。门禁 `verify_file_preview.R` 的 README.md 加了一个中英混排表格和一行长文本，逐行检查高度。
- **侧栏和右侧抽屉可以拖动调宽**：会话列表右边缘、抽屉左边缘各有一条拖动条（悬停时显示一条蓝线）。侧栏 200–420 px；抽屉最窄 320 px，最宽为整行的 60%，并且始终给对话区留至少 360 px。双击拖动条恢复默认宽度，聚焦后左右方向键每次 16 px。宽度按面板记在浏览器里，刷新后保留；抽屉的 Artifacts / Files 与其他标签各记各的宽度。抽屉浮在对话上方（窄于 840 px）或侧栏收起时没有拖动条。拖动时只重绘面板本身。新门禁 `tests/verify/verify_panel_resize.R`（真实鼠标拖动、上下限、对话区宽度、双击、方向键、刷新、窄屏）。

# shinyAssistantUI 0.5.8.9008

- **修复：右侧 Files 预览里文字挤在一起**。带语法高亮时（尤其是 Markdown），一行被拆成很多高亮片段，每段各占一个网格格子，行号、粗体、行内代码互相错位、乱换行。现在行号固定在左侧，一行内容连续排版，过长时整行折行。门禁 `verify_file_preview.R` 新增一个中英混排的 Markdown 文件检查。

# shinyAssistantUI 0.5.8.9007

- **Workspace 里其他项目的文件也能预览**：一个对话常会改别的项目的文件（例如在 shinyAssistantUI 的对话里改 ClaudeAgentSDK 的 `cran-comments.md`），以前“Preview ↗”和眼睛按钮会说“在项目目录之外，不能预览”，而“Open in RStudio”却能打开。现在只要文件引用已确认就能预览。可能存有密钥的文件（`.Renviron`、`.bashrc`、`.env*`、`id_*`、`*.pem`/`*.key`、`.git-credentials`、`credentials*.json`、`~/.ssh` 等目录下的文件）一律不读，提示改在 RStudio 打开。
- **文件预览的界面文字统一为英文**（Files changed in this turn、Preview ↗、Full file / Changes / Rendered、Open in RStudio、错误提示等），与插件其他部分一致。

# shinyAssistantUI 0.5.8.9006

- **滚轮滚动不再回缩**：鼠标停在消息上滚动时，经过的较早回复会显示或收起下方的复制 / 重新生成按钮栏，以前这会让那一行高度变化 30 px，内容逆着滚轮跳一下。现在较早回复的按钮栏浮在与下一条消息之间的空隙里，空隙固定预留 30 px（原来 24 px，紧凑模式原来 8 px），悬停时高度不变。最新一条回复的按钮栏不变。Pod 上 200 / 1000 条历史的滚轮测量：内容逆向跳动从 2 次（60 px）降到 0。

# shinyAssistantUI 0.5.8.9005

- **调用链展开后有缩进和竖线**：子代理的工具卡每层缩进 16 px，每一层都有一条 1 px 浅色竖线从上级图标正下方往下延伸；合并的 `Tool ×N` 展开后，子条目再缩进一级，挂在组头图标下的竖线上。多层嵌套时能一眼看出哪些步骤属于哪个子代理、哪一组。
- **新图标按用途上色**：后台进程类（TaskStop / KillShell、BashOutput / TaskOutput、Monitor）和 worktree 用 Bash 的石板灰；SendMessage、ListAgents、Workflow 用 Agent 的紫；Skill 用 MCP 的绿；ToolSearch 用 Read 的蓝；Artifact、DesignSync 用 Web 的青；计划模式与任务清单（含 TodoWrite）新加一种偏灰的青蓝。AskUserQuestion、PushNotification、Cron* 保持默认灰。

# shinyAssistantUI 0.5.8.9004

- **更多内置工具有了自己的图标**：ToolSearch、TaskStop / KillShell、Monitor、BashOutput / TaskOutput、SendMessage、ListAgents、Skill、AskUserQuestion、Enter/ExitPlanMode、Enter/ExitWorktree、Cron*、PushNotification、Workflow、DesignSync、Artifact、TaskCreate/Update/List 以前都画成扳手，现在各有图标（方块颜色仍按类别）。合并的 `Tool ×N` 行同样生效。认不出的工具仍是扳手。
- 新门禁 `tests/verify/verify_bg_subagent_approval.R`（假 CLI 按真实 CLI 2.1.346 的帧顺序回放）：主回合结束后，后台子代理的权限请求在页面上直接可见，点 Approve 后 CLI 收到 allow。

# shinyAssistantUI 0.5.8.9003

- **在右侧抽屉里预览文件**：Read / Edit / Write 工具卡标题右侧多了一个眼睛按钮，点开后右侧抽屉出现 **Files** 标签：带行号和语法高亮的完整内容，本轮改过的行有浅蓝底；可切到“本轮改动”看红绿对比（直接由工具调用的参数算出，不读磁盘历史）；“在 RStudio 打开 ↗”跳到编辑器；底部“最近查看”最多 4 个文件，点一下切换。只有确认在项目目录里的文件才有眼睛按钮，项目外的文件不能预览。
- **回复末尾列出“本轮改动的文件”**：一轮回复结束后（运行中不显示），回复下方列出这一轮 Edit / Write 成功的文件：文件类型方块、文件名、所在目录、增删行数（新文件显示“新建 +N”）和“预览 ↗”按钮（直接打开改动对比）。超过 5 个文件时折叠为“还有 N 个文件”。从历史里重新打开对话时同样显示。
- **点文件名照旧在 RStudio 打开**：工具卡和回复里的文件名、路径的点击行为不变。
- `.html` 文件多一个“渲染”视图，在沙箱 iframe 里显示（不运行页面里的脚本），默认仍显示源码；图片直接显示；二进制文件或超过 512 KB 的文件只给提示和“在 RStudio 打开”。文本超过 5000 行时只显示前 5000 行并注明。

# shinyAssistantUI 0.5.8.9002

- **重新登录后插件也能自己回到 Viewer**：Workbench 要求重新登录时，插件第一次把页面放回 Viewer 的请求可能在登录完成前就丢了，以前会一直停在 Connection refused，只能从 Addins 菜单重开。现在插件页面离开后 4 秒（原来 6 秒）第一次放回，之后如果页面还没回来，按 15 秒、30 秒、60 秒、之后每 60 秒再试，最多 2 小时（`options(shinyAssistantUI.viewer_restore_retry_max_secs = )` 可调，0 为不限）。页面回来、Viewer 里有了别的内容（图、应用、另一个插件）或点了 Quit 就停止。
- **Background Jobs 面板写清每一步**：每行带 UTC 时间，例如 `[ADDIN] 14:48:32 Asked RStudio to show the addin (try 1). Next try in 15 s if it does not come back.`、`Not back yet. Asked again (try 3). Next try in 60 s.`、`The addin page is back after 41 min (try 43).`，停止时写明原因。Job 生命周期日志也记下每次请求、回来和停止。
- **`logs/viewer.log` 记录插件自己的显示**：插件放回 Viewer 的每一次（以及因 Viewer 里有别的内容而跳过的）都写一行，排查白屏时能看到插件到底有没有去放。

# shinyAssistantUI 0.5.8.9001

（下面这条修复也单独作为补丁版 0.5.8.1 发布。）

- **两个插件不再互相抢 Viewer**：先开 Claude Code Chat、再开 Kiro Chat（或反过来）时，后开的插件页面会把前一个挤出 Viewer；以前前一个插件的自动恢复会把自己放回来，后一个又放回来，两边不停刷新。现在每个插件分别记录自己最后一次显示的时间，被另一个插件替换后不再自动恢复；从 Addins 菜单重新打开哪一个，Viewer 就留给哪一个。Viewer 真被清空（白屏）时，最后显示的那个插件照常恢复。

# shinyAssistantUI 0.5.8

面向用户的更新摘要（0.5.7 之后的全部开发版）。

## Kiro 后端与上手

- 新增 **Kiro Chat** 和 **Kiro Workspace** 两个插件入口，使用 `kiro-cli acp`；会话与终端里的 kiro-cli 共享，历史直接从会话文件显示。
- Kiro 默认使用新引擎（v3），旧版 kiro-cli 会提示升级；找不到 kiro-cli 时可以一键安装，没有 Kiro API key 时给出设置入口。
- 随包附带 claude-kiro 安装器，在 Settings 里随时打开；保存 key 后自动重连 Kiro 代理。
- Kiro 页面的文案不再提 Claude；Kiro 也有 MCP 标签。

## 页面断开，后台不中断

- 插件以 Background Job 运行时，Viewer 被清空、页面刷新或断开，正在进行的回复继续在后台执行；重新打开页面会接回这条回复，显示运行中和 Stop。
- 中途被打断的会话（例如 R 会话重启）能接着做：点提示条或输入“继续”。
- 断线后自动重连；重启 R 后重新打开插件，能接上仍在运行的后台 Job。
- 后台任务请求批准时，审批卡片在新页面上照常可用；回复结束后才到的审批也能正常批准或拒绝，不会再“点了没反应”。

## Viewer 白屏自动恢复

- Workbench 或 RStudio 把 Viewer 清空时，插件约 6 秒后自动重新显示，直接回到原来的对话，输入框里没发出去的草稿也会带回来。
- 恢复和打开时先显示加载画面（“Starting…” / “Restoring your conversation…”），不再是一片空白；超过 30 秒仍未加载出来时给出提示。
- 记录白屏前后的网络情况（断网、连接断开、往返延迟），排查时可用 `shinyAssistantUI:::.addin_network_report()` 查看。
- 插件运行中包被重装时，页面不再白屏，顶部提示“已更新”，点 Quit 后从 Addins 菜单重新打开即可用上新版本。
- 想彻底关闭插件请用左上角的 **Quit addin**。

## 推荐：把插件放进 RStudio Sidebar

- RStudio 2026.10 及以上：在命令面板（Ctrl+Shift+P）运行 **Show/Hide Sidebar**，在空的 Sidebar 里点 **Configure Panes…**（或 **Tools → Global Options → Pane Layout**），在 Sidebar 一列勾选 **Viewer** 并确定。插件就会显示在全高度的侧边栏里，Console 保持空闲；这是一次性的 RStudio 布局设置。Viewer 全屏按钮在 Sidebar 中同样可用。

## 工具卡与界面

- 工具卡标题改成 Claude Code CLI 的写法，右侧显示结果摘要（行数、增删行、退出码、搜索结果数）；连续的同一工具合并成“工具 ×N”一行。
- 每类工具的图标放在浅色小方块里：命令行灰、读文件蓝、改写文件靛蓝、网页天蓝、子代理紫、MCP 青绿；运行中显示转圈，失败时右上角红点。
- 展开和收起工具卡、思考过程不再闪烁。
- 新增右侧检查器抽屉：Activity、MCP、Context、Performance、子代理实时输出、Artifacts 都在这里；状态行的小图标弹出摘要，弹出框顶部的蓝色 “Open in panel →” 打开抽屉。
- 输入框下方的后台活动栏用浅色小块显示各类任务的状态，失败数标红。
- Settings 改为分类设置页，底部显示当前版本和所在库；Quit 确认框里也显示版本。
- 网页搜索与抓取的工具卡显示摘要；修复插件里的间距和字号被 Bootstrap 改掉。

## 侧栏与历史

- 侧栏同一个对话不再显示成两条；切换项目或新建对话不再堆出空的 “New chat” 行。
- 历史搜索可以跳到命中的消息；切换到很大的会话不再一片空白，超大历史分页加载更快。

## 性能与资源

- 空闲的插件 Job 几乎不再占 CPU（每分钟约 12 秒降到约 0.1 秒）；原因是 Shiny 的事件循环把秒当毫秒用，已在插件 Job 里修正并报告上游（rstudio/shiny#4498）。
- 空闲 30 分钟的 Claude Code 进程自动关闭，下次发消息时自动接上；关闭时不再留下孤儿进程。
- Performance 面板增加 CPU 与卡顿监控；大工具卡和含大量内容的历史不再卡顿。

## 诊断与运维

- 新增 `addin_status()`：查看插件 Job 的状态、端口、版本和最近的启停记录；在别的 Workbench 会话或 Pod 里查看时，不再把正在运行的 Job 误判为已退出。
- Background Job 面板启动时打印一行版本、模式和所在库。
- 存储目录统一为 `~/.shinyassistantui/`，旧目录自动迁移且保留不删。

## 修复

- 修复恢复会话时误报 “did not produce a user-visible response”；回复结束后输入框上方不再残留 “Initializing…”。
- 修复 Quit 确认框被挡住、窄窗口下提示条和工具条重叠；深色系统主题下保持浅色、可读。
- 修复机器繁忙时诊断日志静默关闭。
- 随包的 claude-kiro 安装器不再包含任何绝对路径。

逐条的开发版记录见下方 0.5.7.9001 – 0.5.7.9056 各节。

# shinyAssistantUI 0.5.7.9056

- **空闲的插件 Job 几乎不再占 CPU**：一个开着页面、什么都不做的插件 Job，原来每分钟要用约 12 秒 CPU，现在约 0.1–0.2 秒（同一台机器同一分钟对比）。两处原因：
  - shiny 的主循环把 `later::next_op_secs()`（秒）当成毫秒传给 `httpuv::service()`，只要有 later 定时器在排队（内存守卫每 5 秒、实例刷新每 60 秒），每轮只等 1–5 毫秒，一分钟空转约 25,000 次。shiny 1.8.1、1.14.0、1.15.0.9000 都是这样。插件的 Background Job 现在只在自己的进程里修正这个单位，并且只认这几种已知写法，别的写法一律不动；option `shinyAssistantUI.fix_shiny_service_timeout = FALSE` 可关闭。
  - run_r 审查服务原来每 100 毫秒轮询一次 nanonext 套接字，现在改成收到请求时由 nanonext 回调（旧版 nanonext 仍退回轮询）。
- **后台任务的审批不再“点了没反应”**：一个审批如果在它所属的回复结束时还在等（比如前台回复结束后，后台任务才请求批准），以前回复结束时会把这个审批悄悄丢掉：卡片还在，点批准/拒绝却没有任何效果，任务一直等下去。现在回复结束后审批仍然有效，可以照常批准或拒绝；之后归档、删除对话或关闭页面，也会把它结算为拒绝。另外，对话归档或删除之后、页面关闭之后才到达的审批会立刻按拒绝处理，不再无人应答地挂起；页面断开但回复保持运行时（Job 方式），这类审批交给下一个打开的页面。`test-cross-session-concurrency.R` 里两个时好时坏的测试就是这个问题，现在在 4 路并发下连跑 16 次全部通过。
- **默认展开的工具结果不再被合并收起**：工具结果自己要求默认展开时（`defaultOpen = TRUE`，例如 HTML 报告），不再被并进折叠的“工具 ×N”一行里，每个结果各自显示。
- **共享库可以显示自己的名字**：Job 版本行和 Settings 里的库标签，除了 option / 环境变量之外，也会读取已安装包目录下的 `LIBRARY_LABEL` 文件（第一行，最多 40 个字符）。发布脚本装进共享库后写入一行（如 `Stable shared`）即可，仓库里不需要写任何库路径。优先级：option / 环境变量 > `LIBRARY_LABEL` 文件 > Home library > other library。
- **门禁更新**（只改门禁，不改插件行为）：`verify_write_markdown`、`verify_styles`、`verify_performance_observability`、`verify_addin_runtime_refresh`、`verify_kiro_cli_version`、`verify_run_r_review`、`verify_markdown`、`verify_openfile_cwd_prefix` 等按现行行为更新，理由写在各自的改动旁。

# shinyAssistantUI 0.5.7.9055

- **打开和恢复时先显示加载画面**：插件页面一到就显示加载画面（转圈 + 一行字），不再先白屏几秒等插件脚本跑完。平时写 “Starting…”，连上 R 后写 “Loading conversations…”；白屏后被自动放回 Viewer 的页面写 “Restoring your conversation…”，插件挂载后接着显示历史骨架，直到原来的对话加载出来（最长 8 秒）。超过 30 秒还没加载出来，或者连接断了，加载画面会换成提示“如果一直不变，请从 Addins 菜单重新打开”，不会一直转圈。只改了插件页面：插件页面上的脚本改为延迟执行（`defer`），公开的 `assistantUIOutput()` 不变。
- **显示当前版本**：插件的 Background Job 启动后，在 “Listening on …” 下面打印一行，例如 `[ADDIN] shinyAssistantUI 0.5.7.9055 · Claude Code Workspace · Home library`；Settings 底部有同样一行浅灰字和复制按钮，Quit 确认框里也会显示。只显示库的标签，不显示路径：用户库显示 “Home library”，其他库显示 “other library”；共享库的名字可用 option `shinyAssistantUI.library_labels`（如 `c("Stable shared" = "<库路径>")`）或环境变量 `SHINYASSISTANTUI_LIBRARY_LABELS`（`"Dev shared=<路径>;Stable shared=<路径>"`）设置。
- **Edit / Write 改成靛蓝**：工具卡里 Edit / Write 的小方块从琥珀色改成靛蓝底（`#ECEEFE` / `#4338CA`），和其他冷色调更协调。为了和靛蓝分得开，Agent（子代理）的紫色往紫红方向挪了一点（`#F4E8FD` / `#8E35C9`）。
- **“Open in panel →” 统一放到弹出框顶部**：Background activity、MCP servers、Context usage、Performance 四个快速弹出框都用同一个固定标题栏，左边标题，右边是蓝字浅蓝底的 “Open in panel →” 小胶囊；只有下面的内容滚动。

# shinyAssistantUI 0.5.7.9054

- **Viewer 白屏恢复再快一些**：插件页面离开 Viewer 后的等待从 10 秒缩短到 6 秒（主会话仍每 1 秒检查一次）。门禁里测得：连接正常时 Viewer 被清空，约 6 秒后插件请求重新显示，约 8 秒后新页面在 Viewer 里显示（含页面加载）。option `shinyAssistantUI.viewer_restore_grace_secs` 仍可调。
- **白屏前后的网络诊断**（仅插件的 Background Job 方式）：为了确认白屏是不是网络波动引起的，页面现在会记录：
  - 浏览器断网 / 恢复联网的时刻；
  - 插件连接（WebSocket）断开的时刻和关闭代码，以及重新连上时断了多久；
  - 每 15 秒一次心跳的往返延迟（option `shinyAssistantUI.network_heartbeat_secs`，0 关闭），以及页面离开前最后一次心跳是多久以前。
  这些先存在浏览器本地；白屏时旧页面直接被清掉来不及上报，恢复后的新页面会把它们补报进诊断（`network_event`、`heartbeat_summary`，补报的记录带 `delayMs`，真实时刻 = ts − delayMs），页面会话结束行（`page_session` end）也带上最后一次心跳的摘要。只记时间、次数和关闭代码，不记地址或内容。
  下次白屏后可在 R 里运行 `shinyAssistantUI:::.addin_network_report()`，列出最近一次页面离开前后 60 秒内的网络记录。

# shinyAssistantUI 0.5.7.9053

- **Viewer 白屏恢复更快**：插件页面离开 Viewer 后，等待从 20 秒缩短到 10 秒，主会话检查从每 2 秒改为每 1 秒，从白屏到恢复大约 12–16 秒。可用 option `shinyAssistantUI.viewer_restore_grace_secs` 调整等待时间。
- **恢复后回到原来的对话**：页面切换对话或输入草稿时会告诉插件的 Background Job；Job 把页面放回 Viewer 后，新页面直接打开原来的对话（Workspace 里同时切到它的项目），加载历史，输入框里还没发出的草稿也会回来；如果这个对话的回复还在后台跑，照常显示运行中和 Stop。对话已被删除或归档时照旧打开新对话（草稿放进新对话）。RStudio 自己恢复的页面、从 Addins 菜单打开的页面行为不变。
- **修复：在别的 Workbench 会话或 Pod 里查看插件状态，会把正在运行的插件 Job 误记为已退出**。插件按进程号判断 Job 是否活着，但另一个容器看不到这个进程，于是写了一条 `vanished` 并删掉 Job 的状态文件（最长 60 秒后才会恢复），这期间从 Addins 菜单打开可能起第二个 Job。现在状态文件记录所在主机，别的主机不再判断、记录或删除；`addin_status()` 显示 “on another host”。
- 包检查：代码里的非 ASCII 字符改为 `\u` 转义；`methods`、`stats` 写进 Imports，`digest` 写进 Suggests；不再用 `:::` 调用本包函数；补齐 `make_claude_handler(backend_provider=)` 与 `assistantUIServer(a2ui_action_handler=, a2ui_error_handler=, keep_runs_on_disconnect=)` 的文档；新增 `cran-comments.md` 说明 C 代码里 `_exit` 的用途。

# shinyAssistantUI 0.5.7.9052

- **修复：插件运行中重装包后 Viewer 白屏**。插件的 Background Job 运行时，如果有人重装了 shinyAssistantUI（例如 `R CMD INSTALL` 装进同一个库），旧 Job 再打开页面时找不到页面资源（`Couldn't normalize path in addResourcePath`），Viewer 一直白屏，Quit 按钮也点不到，只能去 Background Jobs 面板手动停止。现在 Job 启动时把页面资源复制一份，从自己的副本提供页面，重装期间和之后新打开的页面照常显示。
- **包被重装时页面顶部提示**：Job 每分钟（以及每个新页面连上时）检查安装目录。正在重装时显示 “shinyAssistantUI is being reinstalled …”，装好后显示 “shinyAssistantUI was updated to X; this window still runs Y …”，带 Quit 按钮；不会自动重启，正在进行的回复由你决定何时结束。Job 输出和生命周期日志各记一条（`event=package_changed`）。
- 包被重装且页面资源副本不可用时，Viewer 自动恢复不再反复重开一个注定打不开的页面，Job 输出里提示停止后从 Addins 菜单重新打开。
- 已知限制：Job 里还没用过的 R 函数，在包被替换后第一次调用时仍可能报 “lazy-load database is corrupt”。看到提示条后尽快 Quit 并重新打开即可。

# shinyAssistantUI 0.5.7.9051

- **修复：侧栏多出空的 “New chat” 行**。插件打开时自带一个空对话，此前在它还空着时点项目旁的 “New chat”，或者切到别的对话，空对话都会留在侧栏里，越积越多（例如 Workspace 里切换项目再切回后多出一行）。现在：当前对话还空着时点 “New chat” 直接沿用它，不再新加一行；离开一个从未发过消息的空对话时，它的行会被去掉。已经写了草稿、带附件、改过名字、改过权限模式或模型，或者已经发过消息的对话都会保留。

# shinyAssistantUI 0.5.7.9050

- **工具卡图标换成浅色小方块**：每行开头的类型图标放进 24px 的圆角浅色方块，按类型着色：命令行石板灰、读文件与代码搜索蓝、编辑/写入琥珀、网页与搜索天蓝、子代理紫、MCP 青绿、其他灰，和输入框下方活动栏的浅色小块同一色系。工具名加粗，参数改为浅灰等宽字。连续同一工具合并的 “工具 ×N” 行用同样的方块。
- 工具正在运行时，方块里的图标换成转圈；失败的工具在方块右上角显示红点（合并行里有任何一次失败也显示）。取消的工具不显示红点。
- **修复：展开或收起工具卡、思考过程时的闪烁**。原来的动画从“自动高度”开始，浏览器无法逐帧过渡：展开时内容先空着再一下子撑开，收起时先保持原高度、约 0.1 秒后整块消失，下面的内容跟着跳。现在高度按实际尺寸逐帧变化，内容不再带模糊效果。

# shinyAssistantUI 0.5.7.9049

- **修复：侧栏里同一个对话显示成两条**。新建对话发出第一条消息后，如果页面没刷新而会话列表又被推送了一次（例如 Workspace 里切换项目再切回来），侧栏会出现两条内容相同、名字不同的对话：一条是第一条消息的开头，另一条是 AI 生成的标题。现在它们合并为一条，显示 AI 标题；正在进行的回复、已显示的消息、草稿和当前选中的对话都不受影响，继续对话仍在同一个会话里。
- 用刚新建的对话做归档、取消归档和删除，现在作用在它对应的会话上：归档在重新打开插件后仍然有效，删除会真正删掉磁盘上的会话记录（此前用新建对话删除可能删不到、之后又冒出来）。

# shinyAssistantUI 0.5.7.9048

- **重开页面能接回仍在后台运行的回复**：Background Job 方式下页面刷新、白屏或 Viewer 被清空后，正在进行的回复会在后台继续（0.5.7.9044 起）。现在重新打开这个对话时，它会显示为“正在回复”，Stop 按钮可用（点了会真正中断 Claude Code）；之后产生的文字、工具调用等实时显示在新页面上，回复结束时再用完整历史校正一次，最终文字不会重复。
- 这个回复还没结束时在同一个对话里再发消息，提示改为“上一条回复仍在后台运行，请等它结束或按 Stop 后再发送”，不再只说已有回复在运行。
- **网页搜索与抓取的工具卡显示摘要**：WebSearch 显示结果条数和最多 3 个来源域名（如 “8 results · example.org, docs.example.com”），连续多次搜索合并成 “WebSearch ×4” 时显示总条数；WebFetch 显示目标域名，失败时附状态码。只显示域名，不显示网址里的查询参数；结果格式认不出时不显示。

# shinyAssistantUI 0.5.7.9047

- **后台活动栏改成浅色小块**：输入框下方的摘要（如 “1 shell running · 1 just finished”）每种状态显示为一个浅色底圆角小块，文字用同色系深色：运行中浅蓝底（块内带缓慢呼吸的圆点）、等待审批浅琥珀底、失败浅红底、刚结束浅灰底。各块形状一致，窄窗口自动换行；文字与底色对比度都在 4.5:1 以上，颜色不受宿主页面样式影响。

# shinyAssistantUI 0.5.7.9046

- **工具卡标题改成 Claude Code CLI 的写法**：去掉每行开头的 “Used tool:”，标题直接是 `工具(参数)`，参数用等宽字体、过长时截断（鼠标悬停看全）；前面加一个线条图标区分工具类型（终端、文件、编辑、搜索、网页、代码搜索、子代理、待办、MCP），MCP 工具显示为 `服务器 · 工具`。
- **标题右侧显示结果摘要**：Bash 显示退出码（非 0 时红色），Read 显示读了几行，Edit / Write 显示增删行数，其余工具不显示，拿不到可靠数据时也不显示。耗时仍在最右边。
- **连续的同一工具合并成一行**：例如连续 4 次网页搜索显示为 “WebSearch ×4 · 3.4s”，点开看每一次；中间夹了别的工具就分开；ToolSearch 这类内部步骤并入相邻的那一组。合并行收起时，正在运行、等待审批、已有审批结果（✓ Approved 或 ✕ Denied）或出错的那一条仍然显示在下面，不会被藏起来；子代理里的调用按原来的层级缩进。
- 修复：实时回复中失败的工具调用（is_error）此前没有被当作失败，现在卡片标题与合并行都会标出失败；展开后的结果显示保持不变。

# shinyAssistantUI 0.5.7.9045

- **新增 `shinyAssistantUI::addin_status()`**：Viewer 白了也能在 Console 里看清插件状态。它列出正在运行的插件后台 Job：进程是否还在、自己的端口能否应答（只检查插件自己的端口，从不连接 RStudio 的端口）、它下面的 Claude Code 进程以及各自空闲了多久；还显示最近的启动和退出记录，以及这个 R 会话最近几次往 Viewer 放了什么（只记录地址和端口）。插件页面空白时，先运行它看原因，再从 Addins 菜单重新打开。
- **后台 Job 留下完整的启停记录**：分到端口时就记录（`port_allocated`）；退出时记录原因（正常、Quit、出错、被中止，或者事后发现进程已不在 `vanished`）、退出码或信号、运行时长，出错时附一句简短的错误摘要（不含密钥）。
- **Viewer 调用记录**：打开过插件的 R 会话里，每一次往 Viewer 放内容（插件自己的和其他的）都记一行到 `logs/viewer.log`（最近约 500 行），只记录目标的主机和端口，用来查明“Viewer 指向了一个没人监听的端口”这种白屏是谁造成的。
- **空闲的 Claude Code 进程自动关闭**：一个对话 30 分钟没有活动，就关掉它的 Claude Code 进程以节省内存；下次在这个对话里发消息会自动恢复会话。正在回复、有后台任务、有待审批、页面断开后仍在跑的回复都不会被关。可用 option `shinyAssistantUI.cli_idle_minutes` 调整（0 表示不关）。
- **关闭 Claude Code 进程时不再留下孤儿进程**：以前 CLI 被强制结束时，它启动的 MCP 服务器、后台命令可能残留；现在会一并结束。
- **重启 R 后重新打开插件，能接上仍在运行的后台 Job**：只要那个 Job 还活着、自己的端口能应答，就直接复用；否则清理掉旧记录，不会沿用旧地址。
- 页面离开的诊断记录增加离开时页面是否可见、距最后一次操作多久。

# shinyAssistantUI 0.5.7.9044

- **页面断开后，后台回复不再中断**：用 Background Job 启动的插件，页面因为白屏、刷新、Viewer 被清空等原因断开时，正在进行的回复不再被取消，Claude Code 会继续做完。重新打开插件并打开这个对话：回复已结束则直接看到完整结果；还没结束则先看到已有内容，结束时整段刷新。断开期间如果有工具在等你审批，会一直等着，不会被自动拒绝；重新打开后审批卡片会再次出现，批准后继续。只有点 Stop 或 Quit addin 才会中断。普通嵌入的组件保持原样（关页面即停止）；Kiro 后端暂保持原行为。
- 修复：没有任何工具调用的对话，回复结束后的历史同步会失败（内部索引在无工具结果时报错）。

# shinyAssistantUI 0.5.7.9043

- **Viewer 被清空时插件也会自己回来**：9041 只在 IDE 页面整个重新加载时恢复。实际遇到的白屏还有另一种：Workbench 没有重新加载页面，只是把 Viewer 清空了（右键检查只剩空的 body，刷新 Viewer 也没用），这种情况以前不会恢复。现在插件页面不管因为什么离开（Quit 除外），20 秒内没有页面重新连上，就会被放回 Viewer。如果这期间你在 Viewer 里打开了别的内容（例如显示一个图表组件或另一个 Shiny 应用），插件不会把它挤掉。注意：手动清掉 Viewer 里的插件页面后，它也会在 20 秒后回来；要彻底关闭请用 Quit addin。
- **活动栏只把失败数标红**：有任务失败时，输入框下方的摘要不再整行变红；“N running” 保持蓝色加粗，只有 “N failed” 是红色，“waiting for approval” 是琥珀色，“just finished” 是灰色。

# shinyAssistantUI 0.5.7.9042

- **右侧面板也有开关按钮了**：插件右上角新增一个按钮（和左侧边栏的开关对称），点一下打开右侧检查器面板，回到上次看的标签页（第一次是 Activity）；面板打开时用它自己的关闭按钮收起。
- **Quit addin 按钮移到左上角最左边**：侧栏展开时在侧栏顶部最左，侧栏收起时在主面板顶部最左；确认框贴着按钮弹出并完整显示。
- **后台任务状态更醒目**：输入框下方那行按状态上色——有任务在运行时是蓝色加粗并带一个缓慢呼吸的圆点；有审批在等你时是琥珀色并写明 “waiting for approval”；一分钟内有任务失败时是红色并写出失败数；只剩刚结束的任务时恢复灰色。正常运行不会用红色。系统设置了“减少动态效果”时圆点不闪。
- **任务很多时也能直接打开面板**：后台任务浮层顶部固定一行标题和 **Open in panel →**，下面的任务列表单独滚动，不会再把按钮挤出视野。

# shinyAssistantUI 0.5.7.9041

- **IDE 重新加载后 Viewer 白屏，插件会自己回来**：刷新 Workbench 页面或重新登录后，RStudio 有时不会把插件重新放回 Viewer，Viewer 一片白，但后台 Job 仍在运行（以前只能从 Addins 菜单再打开）。现在插件页面在 IDE 页面卸载时通知后台；若 20 秒内没有页面重新连上，后台请 RStudio 主会话把插件重新显示到 Viewer（后台 Job 本身无法控制 Viewer，所以由打开它的主会话来做；主会话正在运行代码时会等空闲再显示）。只关闭或替换 Viewer 里的插件页、在 Viewer 里看别的内容时不会抢回；Quit addin 之后也不会。
- **修复：机器繁忙时诊断日志静默关闭**：诊断写入进程启动后插件只等 2 秒，负载高时仅加载包就需要 2–3 秒，导致开启了诊断却没有日志。现在最多等 10 秒（可用 option `shinyAssistantUI.diagnostics_ready_timeout` 调整），只在开启诊断时才会等待。

# shinyAssistantUI 0.5.7.9040

- **Kiro 也有 MCP 标签了**：用 Kiro Chat / Kiro Workspace 时，输入框下方状态行同样显示 **MCP 已连接/总数**，有服务器连不上时变琥珀色；浮层列出每个服务器的状态和失败原因，**Open in panel →** 进入检查器的 MCP 标签，可以对单个服务器 **Reconnect**（通过 Kiro 的 `_kiro/mcp/resetServer`，先显示“Reconnecting…”，连上后变回 Connected）。Kiro 没有启用/停用 MCP 服务器的接口，所以 Kiro 下不显示 Enable/Disable（改 kiro-cli 的 MCP 配置会影响终端里的 kiro-cli）。只把服务器名称、状态、工具数和失败原因发到浏览器；失败原因会截短并去掉网址和像令牌的字符串，服务器的命令、环境变量不会离开 R。

# shinyAssistantUI 0.5.7.9039

- **修复插件里的间距和字号被 Bootstrap 悄悄改掉**：RStudio 插件页面用的 Bootstrap 自带一套和本插件同名的间距类（如 `ms-5`、`px-3`、`p-4`），3–5 档尺寸更大且强制生效，导致列表缩进约 80 px（聊天回复和 Artifacts 里的项目符号列表都偏右）、部分边距偏大、检查器标签和部分按钮文字是 16 px 而不是 12 px。现在插件内统一以自身尺寸为准：列表缩进 20 px，检查器标签 12 px。
- 公开仓库不再包含内部主机地址：README 里的内部链接改为文字说明；随包的 claude-kiro 安装器副本不再包含团队内部的快速上手文档（安装器本身不受影响）。

# shinyAssistantUI 0.5.7.9038

- **检查器新增 MCP 标签（UI 重构第三步）**：输入框下方状态行出现 **MCP 3/4**（已连接/已启用；有服务器失败时变琥珀色，每轮回答结束后自动刷新）。点开浮层看各服务器状态与失败原因，**Open in panel →** 进右侧检查器的 MCP 标签，可对单个服务器 **Reconnect**、**Enable / Disable**，不用再重开会话。服务器配置（可能含令牌）不会发到浏览器。目前仅 Claude 后端。
- **子代理实时输出（第四步）**：子代理（Agent 工具）自己写的文字现在会实时转发到检查器的 Activity 标签：每个子代理显示 “Output · 3s ago — 最后一行”，点开看完整内容，结束后在 Recently finished 里保留。这些文字不会混进聊天。
- **Context 标签（第五步）**：状态行新增上下文圆环和百分比（来自本轮用量）；浮层显示已用/上限和按类别的堆叠条，检查器 Context 标签列出各类别（系统提示、工具、消息、空闲等）、消息构成、记忆文件（只显示文件名）和自动压缩阈值。
- **Artifacts 并入检查器（第六步）**：不再单独占用右侧 45% 的面板；新 artifact 会打开检查器的 Artifacts 标签（比其他标签宽），多个 artifact 可切换，× 关闭。状态行的 **N artifacts** 可随时重新打开。状态行的各个入口统一为同一字号和样式。

# shinyAssistantUI 0.5.7.9037

- **设置改为分类设置页（UI 重构第二步）**：Settings 不再是侧栏里一长串控件，而是一个居中的设置窗口：左侧是分类目录（Permissions / Model / R and RStudio / Appearance / Diagnostics，只显示有内容的分类），点分类跳到对应位置，滚动时目录高亮跟随；窄窗口时目录变成顶部标签。设置页只放偏好；原来的 “Memory monitor” 实时内存信息移到右侧检查器的 Performance 标签，设置里保留一个 **Open the Performance panel →** 链接。Performance 标签新增守护阈值一行（PSS/RSS 的 soft/hard 上限）。

# shinyAssistantUI 0.5.7.9036

- **右侧检查器抽屉（第一步）**：后台活动和性能信息有了一个可以边聊边看的地方。点输入框下方的活动栏或右下角的 Orb，在小浮层里点 **Open in panel →**，右侧会打开检查器，顶部有 Activity / Performance 标签页。插件够宽（≥ 840 px）时抽屉和聊天区并排、输入框照常可用，打开或关闭时正在读的那一行不会跳动；窄窗口（如 RStudio Viewer 面板）时抽屉浮在聊天区上方，很窄时铺满整个插件。按 Esc 或 × 关闭。

# shinyAssistantUI 0.5.7.9035

- **断线后自动恢复**：离开电脑很久（休眠、网络切换、代理断开空闲连接）后，插件页面与后台的连接会断开，之前只会变灰、什么都点不了。现在页面顶部提示 “Connection to the addin was lost”，回到页面时自动确认后台是否还在，在就重新加载页面并恢复会话（历史、后台任务、审批都由服务端恢复）；后台已停止时提示从 Addins 菜单重新打开。也可以点 **Reconnect** 手动重连。Quit addin 不会触发重连；5 分钟内最多自动重载 3 次。
- **诊断日志记录断线时长**：断线后重新加载时写入一条 `connection_gap`（时长、断线时页面是否可见、恢复方式，不含任何内容）。顺带修复：Shiny 的连接/断线事件经 jQuery 派发，原生监听从未收到，诊断里的 `shiny_connected`/`shiny_disconnected` 以前从未被记录。
- 注：Viewer 面板整页变成纯白（IDE 自身重载后没恢复 Viewer 内容）时页面内代码无法介入，从 Addins 菜单重新打开即可，会复用仍在运行的后台。
- **修复 Quit 确认框被挡住**：侧栏展开时，Quit addin 的确认框被侧栏边界裁掉、按钮点不到。现在确认框浮在最上层、定位在按钮下方并限制在窗口内。
- **思考块整体跟随字号**：选 Medium / Small 时，思考块的外框内边距、标题行高度、展开内容的缩进和段落间距都按比例缩小（之前只有文字变小）；Default 档外观不变。
- **存储目录更干净**：全新用户首次打开插件就直接使用 `~/.shinyassistantui`，不再先建一个 `~/.claude_addin`；设置了 `SHINYASSISTANTUI_HOME` 且它不在 HOME 下时，不会再读取或改写那个 HOME 的 `~/.claude_addin`（之前测试环境会改写其中的 MIGRATED.txt）。

# shinyAssistantUI 0.5.7.9034

- **切换到大会话不再一片空白**：打开很大的历史会话（例如 300 MB 以上的记录）时，若 R 正忙（同时有回复在跑、首次建索引），历史可能超过 15 秒才返回。之前浏览器到 15 秒就放弃这次请求、页面留白，迟到的历史也被丢掉，只能切走再切回来。现在超时后显示 “History is taking longer than expected…” 和 **Retry**，迟到的历史到达后自动显示；大会话在开始读取前就会告诉浏览器延长等待。
- 没有 `~/.bashrc` 的用户打开 Kiro 插件时不再出现 `cannot open file ... .bashrc` 警告。

# shinyAssistantUI 0.5.7.9033

- **Quit addin**：用 Background Job 启动插件时，关掉 Viewer 只关页面，后台 Job 会继续运行（再次打开可秒开复用，后台子代理和长任务也能跑完）。现在全屏按钮旁新增电源按钮 **Quit addin**（侧栏折叠后同样可见），确认后真正结束后台 Job；确认框会写明还有几个回复在进行、几个后台任务在运行。退出后页面显示 “The addin has stopped”，从 Addins 菜单重新打开即可。Kiro 代理按原设计继续常驻（与终端 claude-kiro 共用）。
- **输入框下方显示项目绝对路径**：和 git 分支在同一行，路径用绿色加粗（类似终端提示符），文件夹名始终可见、上级路径过长时截断；鼠标悬停看完整路径，点击复制。Workspace 模式显示当前会话所属项目。git 分支也略加粗。
- **修复回复结束后输入框上方残留 “Initializing…”**：Claude Code 每开始一个回合（包括后台任务完成后自己唤醒的回合）都会发一条 init 消息，插件之前把它当作常驻状态显示。现在它和 Thinking… 一样只在回合进行中显示。
- **思考块跟随 Assistant text size**：思考块的标题行和展开后的内容原来固定 14 px，现在和工具卡一起按 Default / Medium / Small 缩放（14 / 12 / 11 px）。
- **窄窗口下提示条不再一个词一行**：Kiro proxy、claude-kiro、kiro-cli、中断续接提示条在窄窗口里正文保持可读宽度，按钮换到下一行。

# shinyAssistantUI 0.5.7.9032

- **中途被打断的会话能接着做**：Claude Code 进程在一轮中途结束（例如会话被杀）后，再打开这个会话，输入框上方会提示 “The previous reply stopped at 12:31 before it finished (last step: Bash)”。点 **Continue from where it stopped**，或直接输入“继续 / continue”，才会让 Claude 从中断处接着做（会告诉它这是意外中断、不要重复已完成的工具调用）；发别的消息或点 Dismiss 则不续接。只想看历史时不会自动开始运行。
- **修复恢复会话时误报 “did not produce a user-visible response”**：恢复中途被杀的会话时，Claude Code 会先跑一个自己的内部回合，插件之前把它当成了用户这一轮的结束，随即补发 “Please provide the final user-visible response”。现在会等真正的回复。
- **后台活动栏**：后台子代理和 shell 不再一张张卡片堆在消息区下方，改为输入框下方一行汇总（如 “2 agents · 3 shells running”），点击在输入框上方展开详情：子代理开的 shell 缩进在它下面，子代理在等自己的 shell 时显示 “waiting on 2 shells”，每项可单独 Stop，下面列出最近完成的任务和摘要。用 SendMessage 继续已停止的子代理时，它会重新显示为运行中（之前会看不到）。
- **思考过程和工具调用之间不再多出一行空白**：思考块后面紧跟工具卡时，间距和“工具卡 → 思考块”一致；后面是正文时保留原来的间隔。原因是 Bootstrap 自带的同名 `.mb-4`（带 `!important`）把思考块下边距撑到了 24 px。
- **Settings 重新排版**：每一项都是“标题 → 一行说明 → 占满整行的控件”，复选框统一为“勾选框 + 标题 + 说明”，并按 Permissions / Model / R and RStudio / Appearance / Diagnostics 分组（没有内容的分组自动隐藏）。Kiro 后端的 “claude-kiro setup” 不再挤在一行里把说明文字折成好几行。“Show Claude edits in RStudio”“Enable R console tool”“Automatically start copilot-api” 补上了说明。

# shinyAssistantUI 0.5.7.9031

- **前端依赖升级（只升补丁/小版本，界面与功能不变）**：`@assistant-ui/react` 0.15.38（core 0.3.38、store 0.3.25、tap 0.9.27）、`react-lexical` 0.2.25、`react-generative-ui` 0.1.12、`@base-ui/react` 1.9.0、tailwindcss 4.3.5 等。按回归清单与优化清单逐项对比：升级前通过的浏览器门禁全部仍通过，前端测试 979/979。Lexical、React、Vite 的大一点的升级单独进行。

# shinyAssistantUI 0.5.7.9030

- **审批框不再被挤出视野**：审批卡下面还在不断追加内容时（并行的子代理、其他工具卡），跟随到底部会把 Approve / Deny 推到顶部、藏在置顶的“当前提问”栏下面，用户得往回翻才能找到。现在有审批等待时，跟随只滚到“审批框刚好在置顶栏下方”为止，下面的新内容由 ↓ 按钮提示；做出决定后恢复正常跟随。真实 Claude 的“卡片先出现、随后转为审批”也同样可靠显示。用户主动往上翻时不受影响。

# shinyAssistantUI 0.5.7.9029

- **Kiro Chat 帮新用户装好 kiro-cli**：没装 kiro-cli 时，打开 Kiro Chat 就提示 “Kiro CLI (kiro-cli) is not installed.” 并提供 **Install kiro-cli**。点击后先确认（显示要执行的官方命令 `curl -fsSL https://cli.kiro.dev/install | bash`，并提示会修改 `~/.bashrc`、向 `~/.local/bin` 添加文件），确认后在后台安装，装好即可聊天，不用刷新。可用 `options(shinyAssistantUI.kiro_cli_install_command = "")` 关闭安装按钮（只显示说明）。
- **找得到 `~/.local/bin` 里的 kiro-cli**：R 会话的 PATH 里没有 `~/.local/bin` 时（常见于会话启动后才安装），插件也能找到 kiro-cli，不再误报 “not found”。
- **没有 Kiro API key 时给出入口**：Kiro 返回 “Authentication required” 时，提示条显示 **Set Kiro API key**，打开包内安装器的第 2 部分填写 key；保存后插件自动重启 Kiro，重发消息即可。聊天里的错误也附上了这一步提示。

# shinyAssistantUI 0.5.7.9028

- **claude-kiro 安装器（随包副本同步团队版本）**：
  - “Install / repair / upgrade” 某一步失败时不再中止，继续执行其余步骤，最后列出未完成的步骤。此前例如 Claude Code 下载失败或 `~/.claude.json` 损坏会让 claude-kiro 永远停在旧版本，那一行一直显示感叹号。
  - 判断 claude-kiro 是否最新改用 `sha256sum`（前置检查已保证存在），不再依赖未必安装的 `cmp`。
  - 第 2 部分：已有 Kiro API key 时只显示“已保存”，填写表单收起，点 “Replace it with a new key…” 才展开，避免误以为还需要填 key。

# shinyAssistantUI 0.5.7.9027

- **Kiro Chat 能用 `~/.bashrc` 里的 Kiro API key**：R 会话的环境里没有 `KIRO_API_KEY` 时（例如 key 是在 Workbench 会话启动后才用安装器写进 `~/.bashrc` 的），插件启动 `kiro-cli acp` 时按 claude-kiro 的同一规则从 `~/.bashrc` 读取 key 传给 kiro-cli（最后一行生效，只认字面值，不记录、不显示），不再报 “Authentication required. Not logged in”。环境里已有 key 或调用方在 `options$env` 中指定时不变。
- `make_kiro_handler(env = )` 也接受函数，每次启动 ACP 进程时调用。

# shinyAssistantUI 0.5.7.9026

- **claude-kiro 安装器不再中途关闭**：装好 claude-kiro 后，插件不再丢掉安装器进程，安装器保持打开，用户可以继续在第 2 步粘贴 Kiro API key（此前安装器会在粘贴 key 时被回收，页面“没有反应”，key 也没保存）。插件页面刷新也不会关闭它。
- **保存 key 后自动重连 Kiro 代理**：安装器打开期间，claude-kiro 装好或 `~/.bashrc` / `~/.Renviron` 中的 key 变化时自动重试 Kiro 代理，不需要再点 Retry。
- **随时可以打开安装器**：Settings 中 Model backend 为 Kiro 时常驻 “claude-kiro setup” 按钮（安装、升级、设置 API key、端到端测试）；Kiro 代理未就绪时，状态栏 Retry 旁新增 “Open setup”。

# shinyAssistantUI 0.5.7.9025

- **Performance Orb 不再压住发送按钮**：输入框伸到右下角时（窄 Viewer，或 Kiro / Claude 页面有对话后），Orb 自动移到输入框上方；宽布局仍在右下角。
- **Viewer 全屏按钮**：插件在 RStudio Viewer 窗格中时，侧栏顶部折叠按钮旁新增 “Fullscreen / Exit fullscreen”，等同 RStudio 的 Zoom Viewer（Ctrl+Shift+9）与 Show All Panes（Ctrl+Shift+0）；Viewer 放在 Sidebar 时同样有效。浏览器、对话框模式和普通 Shiny 应用中不显示。

# shinyAssistantUI 0.5.7.9024

- **深色时保持浅色、可读**：系统 / RStudio / 宿主 bslib 为深色时，聊天界面（插件与通用 widget）仍为浅色，输入框与工具结果文字清晰。`assistantUIServer(dark_mode = TRUE / "auto")` 暂时也显示浅色（每个 R 会话提示一次），完整深色主题之后再提供。
- **Kiro 文案不再提 Claude**：Kiro 审批卡显示 “Deny & tell Kiro…”，启动/等待提示、checklist、run_r 审核等也按后端显示 Kiro。
- **窄窗口工具条不重叠**：RStudio Viewer 约 420 px 宽且侧栏展开时，输入框下方的权限 / 模型等控件自动换行，不再互相压住。
- **测试可单进程跑完**：修复多个测试遗留的后台定时器，`devtools::test()` 不再卡在 plugin-boundary 测试（不影响插件本身）。

# shinyAssistantUI 0.5.7.9023

- **大工具卡不再卡顿**：Write/Edit 卡仍默认展开，但超长内容按 200 行分块、滚到附近才渲染（5,000 行的 Write 历史卡主线程从 44.6 s 降到 0.35 s）；超过 64 KB 的工具参数与 html/表格/图片结果只先发预览、展开时再取；HTML 结果只在视口附近挂载 iframe。
- **重内容历史秒开**：打开大量长消息的会话时先显示最新一轮，较早的消息在空闲时自下而上补齐；冷开最长卡顿 2.8 s → 约 0.2 s。
- **CPU 与卡顿监控**：Performance Orb 新增 “Backend CPU”（cgroup CPU 压力与 R 事件循环延迟）；CPU 紧张或刚卡顿时只暂停后台预热，不影响前台对话。
- **搜索跳转**：在侧栏搜索结果中打开会话会滚到匹配的那条消息并高亮，找不到时最多再加载 4 页。
- **Kiro 更快、更稳**：固定使用最新 v3 引擎；修复首轮白等 20 s（新会话 Stop 出现从约 28 s 降到约 7 s）；插件启动时后台预热；“Starting Kiro…”阶段可取消；历史直接读转录文件（54 MB 会话约 0.8 s 打开），只在继续对话时才加载会话；侧栏不再显示 UUID，空会话隐藏，标题取首条提问。
- **kiro-cli 版本要求与升级提示**：Kiro Chat 需要支持 v3 引擎的 kiro-cli（≥ 3.0，`acp --agent-engine`）；旧版本时不开始对话，显示“需要支持 v3 的 kiro-cli（当前 x.y）”和“Upgrade kiro-cli”，旧会话历史仍可查看。支持时每天最多后台检查一次更新，有新版时提示“kiro-cli b 可用（当前 a）”，可升级或“以后再说”（按版本记住）。升级先确认，再在后台运行 `kiro-cli update`；成功后重启插件内的 Kiro 进程，失败时显示原因和终端命令。

# shinyAssistantUI 0.5.7.9022

- **统一存储目录 `~/.shinyassistantui/`**：插件的设置、项目收藏、会话映射、归档、Job 日志、诊断和缓存集中到一个父文件夹，按 `shared/`、`claude/`、`kiro/` 分开。新版本先兼容旧的 `~/.claude_addin`，插件启动后在后台自动迁移（逐项复制并校验、不覆盖、可续跑），旧目录原样保留并留下 `MIGRATED.txt`；下次打开插件时切到新目录。其他通道的旧版本继续写旧目录时，新版本启动会把会话映射、归档、项目等按并集合并过来。后台 Job 日志保留 30 天、最多 200 个。删除 `~/.shinyassistantui/layout.json` 即回到旧布局。
- **超大会话**：每轮结束后仍可继续 “Load older”；首次为大会话建索引时显示 “Indexing large conversation history…”，建好后历史自动出现，不再提示重开。
- **Kiro**：注入的 run_r / AskUserForm 固定在 Kiro 工具列表里，模型可直接调用（不再先“加载工具”）；只有 Kiro 真正发出权限请求时才显示审批按钮（修复审批后整轮挂起）；权限模式（每次询问 / 全部信任）切换生效并按用户保存。
- **修复**：`/compact` 期间输入框仍可编辑。

# shinyAssistantUI 0.5.7.9021

- **Kiro Chat / Kiro Workspace 插件入口**：与 Claude Code Chat 共用同一外壳（侧栏历史、工作目录、设置、run_r、AskUserForm、后台 Job），后端为 `kiro-cli acp`。侧栏与终端 kiro-cli 共享 `~/.kiro/sessions/cli` 中属于当前项目的会话，打开历史用 `session/load` 回放；权限模式为“每次询问 / 全部信任”；Claude 专属控件（模型、context 环、compact 等）在 Kiro 中隐藏。Kiro 额度等错误会显示具体原因。
- **后端解耦**：插件外壳通过 S3 后端适配器访问后端（设置、会话、slash、MCP、后台 Job 记录）；成员出错不再静默，写入诊断后按原方式降级。旧的 `.claude_bg_*` 后台 Job 记录仍可复用。
- **消息间距**：工具卡之间 2px，用户消息前后 24px（Compact 8px），审批结果仍单独一行；复制/重试栏只在最后一轮末尾显示，鼠标移到之前的轮次时临时展开。
- **超大会话历史**：历史索引改为增量更新，回合结束的核对只读新增部分；首次为大文件建索引在后台进程进行并提示 “Indexing large conversation history…”。300 MB 会话追加一轮后核对约 1 秒，不再卡住插件。
- **修复**：`/compact` 期间输入框仍可编辑；`make_claude_handler()` 重连时丢弃调用方的 `cli_path` 等选项；Kiro 中 Stop 后工具卡不收尾、审批卡参数为空、回复混入下一轮更新。

# shinyAssistantUI 0.5.7.9020

- **Claude addin 默认使用 Kiro 模型**：通过 `claude-kiro --ensure-proxy` 非阻塞启动本地 kiro.rs 代理；Settings → Model backend 可切回即将停用的 copilot-api。未安装或版本过旧时，提示可打开包内附带的安装器完成安装或升级。
- **Kiro ACP handler**：新增 `make_kiro_handler()`，通过 `kiro-cli acp` 为 `assistantUIServer()` 提供 Agent Client Protocol 后端。
- **coro 开发版兼容**：适配异步关闭顺序及测试中的 coroutine source，保持当前 coro 开发版可用。

# shinyAssistantUI 0.5.7.9019

- **切换文件夹一次生效**：插件从后台 Job 打开 RStudio 目录选择框时，rstudioapi 默认只等 10 秒；选得慢就超时、不切换，而晚到的结果会被下一次点击读到，所以要点两次。现在目录选择框和“导出支持包”文件框都等待最长 10 分钟，并在打开前清掉上次遗留的结果。
- **插件默认更紧凑**：新安装的 addin 默认文字为 Small、输入框为 Compact（已保存的设置不变；无效值回落到新默认）。Compact 时消息之间的间距从 24px 缩到 8px。普通 widget 的默认值不变。

# shinyAssistantUI 0.5.7.9018

- **AskUserForm 宽度与 AskUserQuestion 一致**：表单不再限制为 40rem，和问题卡片一样占满聊天消息区，未分组字段的输入框也占满宽度（只作用于 AskUserForm 表面）。
- **长表单按钮不再盖住输入框**：按钮行粘在聊天输入框上方，表单还在可视区域下方时不再浮在输入框之上；输入框高度变化（或输入框稍后才出现）时位置同步更新。
- **AskUserForm 表单定义文件**：新增 `form_file`（.json 文件，含 title/submit_label/fields，最大 64 KB；只读取项目或 `~/.claude` 目录内的普通文件，符号链接按真实位置判断）和 `defaults`（按字段名预填；字符串、数字或 true/false，数组只用于多选，null 保留文件里的默认值；用户原样提交的预填值会作为答案返回给 Claude）。skill 可以自带表单定义，Claude 只传预填值。未知字段名、文件缺失或格式错误会直接返回给 Claude，不弹表单。不再要求必须传 `title`/`fields`。
- **AskUserForm 路径字段**：新增 `type: "path"`，可设 `kind`（any/file/dir）、`must_exist`（默认 true；为 false 时要求父目录存在）和 `extensions`。提交时由 R 只检查文件元数据（不读内容），要求以 `/`、`~` 或 `~/` 开头（不接受 `~user`），设了 `extensions` 时目标必须是文件，返回去掉末尾斜杠的规范路径。AskUserForm 很长时，按钮行固定在可视区域底部、聊天输入框上方（只作用于 AskUserForm 表面）。
- **AskUserForm 分组布局**：字段可设 `section`（同名字段放进一张带标题的卡片，卡片出现在该组第一个字段的位置）和 `width: "half"`（同组相邻的两个半宽字段并排一行，窄视图下自动换行；落单的半宽字段仍占整行）。A2UI 表面里的 Card 现在有边框。
- **AskUserForm 字段选项**：新增 `placeholder`；数字字段 `min`/`max`/`step`；文本字段 `pattern`（POSIX 扩展正则；为保证匹配耗时与输入长度成线性，不接受反向引用和 `\A`、`\z` 等 PCRE 专有写法；正则最长 200 字符，最多 19 个 `|`，`{n}` 最大 50 且嵌套展开不超过 100，带正则的答案最长 500 字符）和 `pattern_hint`；单选字段 `allow_other`（额外的“其他值”输入框）。这些检查在提交时由 R 执行，不通过时在表单内提示。超过 8 个选项的单选自动显示为下拉框。

# shinyAssistantUI 0.5.7.9017

- **assistant-ui 升级**：`@assistant-ui/react` 0.15.23 → 0.15.37、`react-generative-ui` 0.0.22 → 0.1.11（新增传递依赖 `@assistant-ui/generative-ui` 0.0.12）、`react-lexical` 0.2.15 → 0.2.24、`react-markdown` 0.14.18 → 0.14.26、`react-devtools` 1.2.22 → 1.2.27，精确锁定；`radix-ui` 随之升到 1.8.1。依赖快照为 `dependency-snapshots/js-0.5.7.9017.json`。
- **单一滚动 owner**：新版 assistant-ui 把粘性 footer 高度计入"已在底部"。滚动到底按钮与审批卡自动滚动改为使用本线程自己的原生底部判断（与流式跟随相同的 8 px 容差），按钮点击恢复同一跟随状态；不再依赖上游 `isAtBottom`。
- **ResizeObserver 推迟补丁迁移**：上游把视口内容观察移到 `@assistant-ui/store` 的 `observeContentResize`；Plan 145 的单帧合并补丁改为作用于该模块，形状变化时构建失败。
- **询问默认用表单**：UI 优先提示词和 AskUserForm 工具描述改为：一次问 3 个及以上问题、需要多选、超过 4 个选项，或需要文本、数字、日期、必填项时用 AskUserForm，并列出完整选项；AskUserQuestion 只用于 1–2 道、每道不超过 4 个选项的单选题（例如确认）。删除了 AskUserQuestion 支持 `kind` text/number 的说明，当前 CLI 未向模型开放这些题型。
- **AskUserForm 不再重复弹出、长 run_r 不再重复执行**：nanonext REQ socket 默认每 60 秒重发未应答的请求。表单或输出审阅等待超过 60 秒时，每次重发都会再显示一份（实测 12 份后报“Too many forms”），运行超过 60 秒的 run_r 代码会被执行第二次。所有 REQ socket 现在关闭自动重发；表单和审阅服务对同一 `request_id` 只显示一次。run_r 单次执行仍有 60 秒等待上限：超时后代码可能仍在 R 会话里运行，返回给 Claude 的错误现在明确说明这一点，并要求不要自动重跑。
- **Follow-up 建议 chip 点击可靠发送**：调度器在许可空闲时同步取得许可再启动 run，不再等待一个已完成的 promise 回合；此前点击建议 chip 后 run 会卡住，直到下一次客户端输入。排队中的 run 仍按 FIFO 等待。
- **长结果懒加载贴底修复**：在工具结果底部继续加载下一块时，若下一块到达与加载结束发生在同一次渲染，此前会失去贴底；现在该次渲染仍遵守贴底状态，回收旧块后继续向下滚动保持在逻辑底部。
- 自动续写时，工具卡在新版中保持挂载（稳定 part key），展开状态与滚动位置不受影响。

# shinyAssistantUI 0.5.7.9016

- **UI 优先询问**：Claude Code addin 在系统提示末尾（不覆盖原有内容）加入规则：需要用户输入、决定、确认或在方案中选择时，优先用 AskUserQuestion（1-4 个简短问题，支持 text/number）或 AskUserForm（多个参数、日期、长文本、超过 4 个选项或必填项），只有卡片无法表达时才用纯文本提问；表单未提交时不得继续执行。表单服务不可用时只提示 AskUserQuestion。真实 Claude CLI 对照实验中，加入规则后两个测试场景都通过界面卡片询问（基线有一个场景用纯文本提问）。

- **AskUserForm（Claude addin，真正的 A2UI 交互）**：Claude 可调用 MCP 工具 `mcp__ui__AskUserForm`（参数与结果契约与 codeagent 的 AskUserForm 一致：`title`、最多 20 个 `fields`，类型 text/textarea/number/select/multiselect/checkbox/date，支持 `default`/`required`/`help`；结果为 `{"submitted": true|false, "values": {...}}`）。表单由服务端生成 A2UI surface，经当前 run 的 `on_a2ui` 显示在对话中，用户提交/取消通过 A2UI action 回传；服务端按声明校验必填、数字、日期与选项，错误显示在表单内，成功后表单变为只读摘要。Stop、10 分钟超时、该 run 结束、浏览器断开或关闭时一律以“未提交”返回。每个对话最多 12 个未完成表单；只有拥有该 run 的浏览器会话可以作答。仅当 addin 自己成功安装表单服务时才把该工具加入免审批列表，已有名为 `ui` 的 MCP server 时不覆盖并关闭此功能。A2UI surface 新增作用域样式；stdio MCP 配置增加 CLI 工具超时，避免长时间审阅/表单被截断。

- **AskUserQuestion 新题型兼容（Claude Code 2.1.3xx）**：交互卡与历史摘要支持顶部 `title`、每题 `description`、`kind = "text"`（多行文本框与 placeholder）和 `kind = "number"`（数字输入、单位、`min`/`max`/`step`/`defaultValue`，越界或不符合步长时禁用提交）。答案仍以问题文字为键、值为字符串，SDK 与审批回传不变。显式带 `kind` 的问题按 CLI schema 严格校验；不带 `kind` 的旧格式保持原行为。历史中逗号拼接的多选答案按 CLI 语法正确高亮。选择题使用 `fieldset`/`legend` 分组，数字错误关联到输入框。
- **run_r 回传完整中间输出**：`run_r` MCP 与 Run in Console 现在像 R console 一样逐个顶层表达式执行：每个可见值都会自动打印，`message`/`warning` 保持实际顺序；出错时保留之前已打印的输出，停止后续表达式，并在多表达式代码中标出出错行与代码。语法错误以 `Parse error:` 返回且不执行任何代码。MCP 错误结果同时包含部分输出与错误。
- **run_r 输出审阅（默认开启）**：Claude Code addin 中 `run_r` 执行完成后，输出先显示在输入框上方的审阅卡片中；用户可“Send output”、编辑后“Send edited output”或“Don't send”，只有确认的文本才会返回给 Claude。拒绝、10 分钟超时、Stop、无已连接浏览器、端点不可用或回复异常时一律不回传输出，并告知 Claude 代码已运行、不要为取得输出而重跑。其它对话的待审阅项会提示数量，页面重载后自动恢复。Run in Console 的结果在自动作为消息发送前也经过同一审阅。Settings 中可关闭“Review R output before sending to Claude”，该选择保存在 `~/.claude_addin/run_r_output_review.json`（缺失或损坏时视为开启），不改变 settings v2 文件，因此旧版本仍可读取原设置。审阅只控制回传，不控制执行；执行前审批保持不变。
- **实验 A2UI over Shiny**：在现有 Shiny WebSocket 与 `ExternalStoreRuntime` 上接入经过审查的 A2UI v0.9/v0.9.1 子集，支持 surface create/update/delete、数据绑定、动作、严格双端校验、逐线程 sequence/event ledger、gap recovery、checkpoint 与 installed-package Chromium 门禁；不引入或宣称完整 AG-UI runtime、HTTP/SSE、A2UI v1.0、远程 catalog 或动态组件代码。
- **标准 present history**：新写入使用 assistant-ui synthetic `present` tool part 与 `artifact.a2ui`，项目 marker 保存在 `artifact.shinyA2ui`；旧 `generative-ui + a2ui` 历史永久双读。恢复以 snapshot/checkpoint 为 authority，不信任派生 args；delete-all tombstone、older-page、超过 240 消息的 surface pin、client/server/none persistence 均有回归覆盖，synthetic present 不作为真实 backend tool 回传。
- **AG-UI A2UI activity adapter**：handler 新增 `on_ag_ui_activity()`，server controller 新增 `send_ag_ui_activity()`，接受标准 `ACTIVITY_SNAPSHOT` / `activityType="a2ui-surface"` / `content.a2ui_operations`。按 message bucket 实现 replace、`replace=false`、last-bucket-wins 与 repeated-create reset，并原子复用现有 A2UI authority、eventId/recovery/action 安全边界；这只是 activity event 入口，不是通用 AG-UI client/server/runtime。
- **A2UI 安全收口**：真实 Image renderer 强制 `referrerPolicy="no-referrer"`；canonical marker 精确字段校验；本地 `openUrl` 仅允许无凭据 HTTP(S) 并使用 `noopener,noreferrer`。后台只能原子替换或删除已有 surface；任何完整 activity projection 若会新建 surface，仍要求 matching active run，不能借 stale bucket 绕过。

# shinyAssistantUI 0.5.7.9005

- **AskUserQuestion 提交后可靠收起**：提交或跳过答案时，先保存工具卡的收起状态，再分发审批更新；消息更新导致卡片重新挂载时也不再遗失收起动作，之后仍可手动展开查看答案。普通工具的展开策略不变，审批决策仍不代表工具执行完成。

# shinyAssistantUI 0.5.7.9004

- **顶部 Question 与历史阅读位置一致**：滚到第一条消息上方的留白时，当前问题条显示首个问题，不再回退到最后一轮；重新打开历史也采用同一规则。保留虚拟化和缓存高度定位，不增加逐消息 DOM 扫描或输入时重算。

# shinyAssistantUI 0.5.7.9003

- **历史会话冷连接不再阻塞其它会话**：前台连接改为等待 SDK 的单个异步初始化结果；另一个历史会话首次启动 CLI 时，已有会话仍可持续更新和处理 Shiny 事件。保留每线程 FIFO、全局并发上限、单 reader、审批和原性能边界。连接中 Stop 会取消自己的初始化，不发送用户消息，也不因取消而回退到全新会话；正常恢复失败的兼容回退及严格恢复限制不变。需要 ClaudeAgentSDK `>= 0.2.5.9001`，更新后须重启已有 Job。

# shinyAssistantUI 0.5.7.9002

- **冷历史与后来到达的审批**：只读历史绑定也建立当前浏览器的审批等待通道。全新浏览器尚未发起前台请求时，可接收已知线程的无 runId 后台工具事件；不创建伪前台 run，不猜测缺失 threadId，不接收旧浏览器的 run-scoped 帧。历史 owner 交接清除旧浏览器的 run 标记并失效旧同步作业，但保留已确认的后台任务来源。用户测试快照 `0.5.7.9001` 保持不变。

# shinyAssistantUI 0.5.7.9001

- **长任务不再被后台总时长误杀**：健康 CLI 的静默、长工具和审批没有两分钟硬截止；等待阈值只提示状态。子 Agent 的 parented 消息不会占住一个不存在的顶层 Result。审批期间由同一 owner 低频接收控制回包和 Task 状态，聊天/工具帧暂存，不新增竞争 stdout reader。
- **取消和失败后的安全交接**：中断先消费旧 Result 再放行下一轮；有界 drain、进程退出或 compact 截止仍无终态时退役旧连接，不自动重放工具。关闭/删除会结算等待者和过期审批；配置重连则等待仍在运行的后台 Task。已确认终态后的回调失败不再触发第二次中断。
- **错误回复与迟写历史恢复**：匹配轮次的权威历史在 error 后仍能恢复，错误提示保留；本地 Stop、旧轮次、新输入和删除保护不放宽。终态同步先释放短窗口等待，再最多追补 30 秒，覆盖先落盘用户消息、后落盘回复；通知后释放完成回调，不长期留住整个 turn。发送失败不会把旧历史标成未发送问题的回复。
- **Task Stop 真实反馈**：控制拒绝或未收到终态时允许重试，ACK 只表示请求已确认；迟到回执不能覆盖新请求或真实终态。断连明确显示状态不可继续追踪，不伪造工具已停止。后台审批归属仅从结构化调用和活跃 Task 继承，完成后撤销。
- **后台审批跨线程恢复**：历史刷新和主动快照保留仍待用户决策的审批卡，按准确 tool-call ID 合并而不重复工具；同一浏览器重新读取历史不再误使审批失效。真实 UI owner 更换仍会取消旧审批并进入安全 drain。后台 UserMessage 的真实工具结果现在也能回传；前端记录“用户已提交决策”，不把它冒充执行完成。
- **配套 SDK**：需要 ClaudeAgentSDK `>= 0.2.5.9000` 的存活查询、EOF 尾帧和异步 Stop 支持。更新两包后须重启已有 addin Background Job；本开发版本不代表共享通道已发布。保留单完成 promise、单 timer、正常前台 32 条/8ms 批次、JIT、深栈与权限保护。

# shinyAssistantUI 0.5.7.9000

- **codeagent 首块延迟与后端清理**：本地适配器把同步状态和回调移出大协程，与上游 codeagent 的共享小流式驱动配合降低每轮编译开销；不关闭 JIT、深栈、Shield 或引用保护。ellmer/codeagent 在 stream 创建或终态回调抛错时也会释放本轮引用，并等待 iterator 异步关闭后才完成。Shiny session 关闭仅取消自己的注册请求，不清空其他会话复用的 ellmer 历史。remote 增加有界批次、完整 UTF-8/JSONL 分帧、审批 promise 和定时器清理；连接/回调错误明确结算，不再失败后又报告正常完成。worker 仅空闲时 sleep，不再逐回调固定等待。remote 的独立 `libpath` 仍由调用方选择，上游 codeagent 也需更新才能获得对应优化。高频流仍受 ellmer 内部逐片段协程成本影响，并非所有吞吐门禁都已通过。
- **Claude 慢流与长等待内存**：前台改为每轮只 await 一个完成 promise，保留单 consumer 与 32 条/8ms 批次，用单个 `later` timer 调度空队列等待及批次让出；审批时暂停，结束时释放引用，迟到回调不再继续调度。保留 Shiny promise domain、默认深栈、JIT 与原审批/取消/历史协议。延迟的 context usage 发布器只保留已求值的用量快照，不再额外留住已结束的整个 turn。公共 timer 取消助手改为调用 `later` 返回的取消函数，真正移除 guard、usage deadline 等待执行回调，不再吞掉错误的内部取消调用。新增慢流、长静默及迟到/不回复 usage 的真实 SDK/Chromium 门禁。
- **Claude SDK handler 内存与延迟**：保留统一 handler 和既有功能，将同步消息处理移出大型 `coro` 状态机，降低 Shiny 默认异步深栈捕获导致的分配与驻留高水位；不关闭深栈调试或 JIT。前台按最多 32 条/8ms 消费并让出事件循环，移除逐消息固定 10ms 等待，审批和 Result 边界立即暂停，继续逐条检查取消。普通完整文本快照不再重复构造流式过滤器，可能含协议标记或代码围栏的内容仍走原守卫。真实 SDK 的历史工具恢复、审批、停止、并发线程及内存/延迟门禁覆盖这条生产路径；安装后须重启已有 addin Background Job 才能加载新实现。
- **Performance 快照与诊断修复**：修复 full GC settle 后周期采样停止的问题，忙碌、恢复和暂时无法采样的路径也会继续观测。面板分别显示 Refresh 回应时间、进程实际采样时间及年龄，并标注树/session 缓存的原采样时间；点击 Refresh 不会伪造新采样时间，也不会额外触发 GC。修复默认 R 16 KiB 事件上限被前端旧 8 KiB 校验拒绝，恢复真实前端日志；长任务由单一采集器共享给日志和浮球，未采集/不支持不再冒充零。帧统计限定最近 600 帧，全局内存日志仅按实际接收端去重。快速开关、重复刷新和发送失败重试保持同一未确认请求，失败后按钮仍可重试。时间字段使用内存 addon v3，新版客户端/服务端仍兼容 v2 无时间快照。
- **长历史消息虚拟化**：超过 60 条消息时只挂载视口附近、最新尾部及正在编辑/聚焦的消息，减少打字时被唤醒的消息组件；已测高度与消息 ID 锚点共同保持翻页、变高和缩放时的阅读位置。输入不再订阅整份消息数组，顶部 Question 仍按完整消息顺序定位。修复 JS 挂载覆盖 `assistantUIOutput(height=...)` 导致视口被长历史撑高的问题。历史保留上限与 R↔JS 协议不变；浏览器 Ctrl+F 和跨消息拖选仅覆盖当前已挂载的内容。
- **长历史输入状态隔离**：移除已过期的 tap 全局开发模式补丁，并在构建时定点稳定 store 的事件上下文，避免每次输入重算全部历史消息资源；消息自身更新与事件分发保持实时。兼容补丁对上游模块形状做严格校验，依赖升级后不匹配时显式中止构建。
- **默认本地诊断与 Performance Orb**：Claude addin 默认显示可关闭的性能浮球，并默认将严格隐私白名单内的内存 guard、运行阶段和前端摘要写入 `~/.claude_addin/diagnostics`；日志全局限制为 50 MiB/7 天，支持安全导出，Settings 可关闭且重启 Background Job 后生效。普通 `assistantUIServer()` 继续默认不启用 diagnostics。
- **Background Job 内存与生命周期保护**：复用同一次现有 sampler observation 显示 process PSS/RSS、session cgroup 和阈值；折叠时不向浏览器持续推样本。Background Job 从项目外中立目录启动，固定主 session 的 package/library identity，并增加 owner-scoped cleanup、bounded history 与大 tool result 按需加载。
- **AskUserQuestion 与窄面板兼容**：支持 Claude Code 新增的 option `preview` 字段，以有界纯文本预览安全呈现；其他未知字段仍严格拒绝。Thread viewport 不再产生 RStudio Viewer 底部全局横向滚动条，代码块和表格仍保留各自局部横向滚动。
- **内存留存诊断更可定位**：不增加 sampler、timer 或 GC，复用现有 `smaps_rollup`/cgroup sample 和 hard-guard full GC，记录 private dirty、anonymous、cgroup pressure events、post-GC R heap 以及 SDK client/queue/消息与 payload bytes 聚合计数；不记录聊天内容、路径或 ID。Streaming text 与 tool JSON delta 改为分块累积，避免每个 delta 重复制完整前缀造成 O(n²) 内存分配；transcript reconciler 不再长期保留完整历史 snapshot 和 raw serialization，只保存 64 字符 SHA-256；idle coordinator 也不再阻止 hard episode 的既有 GC。Orb 增加用户可操作的 session headroom 和按需 **Refresh** 按钮；每次点击只请求一个最新 backend sample，内部计数仅写入本地 diagnostics。
- **Memory guard 不再在 cgroup 充足时锁死聊天**：process PSS/RSS 超过 soft/hard 阈值仍会触发 GC、Orb 警告并暂停 warmup/proactive/auto-continue；显式 foreground、compact、resume、reload 仅在 session cgroup 达到 90% 或剩余不超过 1 GiB（cgroup 不可用时保持保守）才拒绝。`hard_idle` 会继续采样并可按 hysteresis 自动恢复。
- **Orb 新增 addin 进程树内存**：此前 `PSS · RSS` 只统计 Background Job R 进程自身，SDK 拉起的 Claude Code CLI 子进程不计入，用户只能在"几百 MB 的 RSS"和"几 GiB 的 session cgroup"之间猜测差额归属。现新增 `Process tree`（R 进程 + 其递归子进程的 RSS 之和及进程数），与 cgroup 同频节流采样并复用同一次 observation，不新增 sampler、timer 或轮询；任一 `/proc` 读取失败即回落为 `Unavailable`，绝不阻塞聊天。进程间共享页按进程各计一次，因此该值是上界。**guard 阈值仍只评估单进程**，守卫行为不变。
- **修复 usage probe 永久挂起导致 full GC 从不执行**：callback 模式下 probe 以 `timeout_ms = Inf` 发出，若 SDK 两个回调都不触发（CLI 子进程无响应、传输中断、消息丢失），`in_flight` 会永久为 `TRUE`。现场诊断日志中该标志在 addin **完全空闲**（`activeTurnCount = 0`）时仍连续挂起 26 分钟，使 `busy_snapshot()` 恒为忙，`begin_settle()` 每次直接返回——1295 次采样中 full GC **一次都没执行**，guard 永久停在 `hard`。现在 `probe_loop` 上挂独立兜底定时器（默认 30 秒），逾期强制结算；交给 SDK 的 `timeout_ms` 保持 `Inf` 不变，慢而仍活的 probe 依旧能完成并发布。`settle()` 原有的 `sequence` 守卫使迟到的真回调无害，正常结算时定时器被取消。
- **pending usage probe 不再有资格阻断 GC**：`busy` 此前一个标志同时决定采样节奏和能否 GC。usage probe 是等待 CLI 回应的 IPC 往返而非 R 计算，现仅影响采样节奏；真正的 R 工作（active turn、compact、model switch、coordinator）照旧推迟 full GC。未携带新字段的旧 snapshot 保持原语义，向后兼容。

- **assistant-ui 核心依赖对齐**：`@assistant-ui/react` 升至 0.15.17，Lexical/Markdown
  适配包分别升至 0.2.11/0.14.13，Lexical 核心统一为 0.49.0；React 仍保持 19.2.7。
  A2UI/AG-UI 可选包未引入，后续按独立 PoC 评估。

- **RStudio Claude edits 可配置**：Settings 新增默认开启的 **Show Claude edits in RStudio**。
  关闭后不再向 RStudio `sourceMarkers()` 发布新的 “Claude edits”，也不再自动打开编辑后的
  文件；聊天 diff、`diffStartLine` metadata、历史恢复与已有 markers 均不受影响。
- **用量圆环保持稳定**：Claude 尚未回报真实 context usage 时显示不猜测数值的 `—` 占位环，
  收到 `contextTokens/contextWindow` 后原位更新，避免首次回执前或 widget 恢复期间整块消失。

- **消息分支操作不再丢数据**：Refresh 会重用当前 runtime 中该用户轮次已有的 quote 与可重放附件；若历史二进制内容已被剥离则明确拒绝重跑，不伪造缺失数据。Edit 会在最新线程快照上原子校验原消息与 parent，清除旧 queue，且不会覆盖其他线程同时到达的 chunk。
- **Feedback 按后端能力显示**：仅当 `on_feedback` 是可调用回调时暴露正/负反馈按钮并转发选择；未配置回调的 widget 不再显示无效操作。
- **LaTeX 与金额可同时安全渲染**：启用 LaTeX 时使用 assistant-ui 官方 `preprocess` 契约归一化 `\\(...\\)`、`\\[...\\]` 和自定义 math delimiters，并保护 `$5`/`$10` 等货币文本及 inline code。
- **`/context` 保持异步且诊断准确**：按已加载 namespace（而非磁盘上可能已更新的副本）判断 ClaudeAgentSDK；不兼容时要求 `>= 0.2.5` 与重启 R。完整 library path 仅写服务器日志，不回显到浏览器。
- **Model 切换超时恢复**：SDK 精确报告 `Control request timeout: set_model` 时，在同一 client
  和 pending request 仍有效的前提下透明幂等重试一次；普通拒绝、stale acknowledgement 与
  client replacement 仍保持失败语义和旧 model。
- **Workbench 返回不再被 session 扫描阻塞**：Claude Chat/Workspace 等 React 组件完成挂载并
  发出 `sessions_ready` 后才首次扫描历史 session，避免共享存储或多项目枚举卡住 Shiny 首个
  reactive flush。历史仍按 50 条分页，折叠的大 tool result 继续只在展开时加载。

# shinyAssistantUI 0.5.6

- **Tool result 内存边界与历史按需加载**：折叠的历史 tool result 只保留轻量元数据，展开时
  才按关联请求加载完整内容；缓存、压缩、working-directory 控件与 AskUserQuestion 恢复路径
  均补齐释放和交互守卫。长会话 soak、GC pause、OOM、installed-package Chromium 以及历史
  tool UI 回归共同覆盖，避免大结果长期驻留浏览器与 R session。
- **Git branch、历史冷浏览与审批生命周期**：composer footer 显示当前项目 Git branch，并在
  workspace/run/cancel 边界按原项目快照刷新。浏览历史不再启动 backend，首次继续发送时才
  lazy resume 对应 Claude session。前台结束后的关联后台审批保留最小路由，脱离 run 的审批
  自动 deny/interrupt；archive、delete 与 session end 会回收遗留审批，terminal Result 在
  关联审批后等待 transcript 真正推进再释放。
- **可靠的 model acknowledgement**：model 选择按 thread/request 关联，只在 Claude SDK 成功
  确认后提交 canonical value；拒绝、过期回执和 client 替换均保留旧 model。健康冷启动回执
  实测可越过旧 5 秒边界，因此 acknowledgement deadline 调整为 30 秒，并通过真实 Chromium
  `Default → Sonnet → Default`、立即发送和零 console/runtime/network error 验证。
- **可复现 JavaScript release 基线**：版本化快照记录 Node/npm、直接依赖的 declared/resolved
  版本与 integrity、lockfile/package 数量，以及 manifest 和完整 production web tree 的
  SHA-256。release tag、`package-lock.json` 与已提交 `inst/www` 共同构成回滚依据；重建必须使用
  `npm ci`，避免 `latest` 或 semver range 在未来解析到不同版本。

- **并行 Agent 输出隔离与及时顶层交付**：parented 子 Agent 的 text/thinking 不再混入
  顶层回复，两个并行 Agent 的卡片、nested tool、完成状态与最终顶层总结保持清晰顺序；
  无 partial `text_delta` 的完整顶层 `AssistantMessage` 在真实到达时立即过滤、去重并交付，
  不再额外等待后续 `ResultMessage`。Agent 自身结果仍遵循 SDK 的完成粒度，不伪造逐字流式。
- **Checklist 与流式自动跟随修复**：任务状态统一归一化，完成项显示 `✓` 与删除线，活动/
  完成 checklist 均可用 `×` 精确关闭；新 turn 从旧历史发送时立即跳到最新内容，持续流式增长
  保持跟随，用户主动上滚后不再被拉回，点击既有唯一向下箭头可恢复跟随。
- **终态状态与 tool-only 消息收口**：`thinking_tokens`/`requesting` 只在真实 active run 中
  显示，done/error/cancel 后的晚到事件不会复活状态行，其他后台 status 保持可用。纯工具
  assistant message 不再显示无正文可操作的 Copy/Refresh/Export footer，也不保留其大块补偿
  间距；含正文及 mixed text+tool 消息继续保留完整操作条。
- **长时间工具与 Agent 活动心跳**：Bash、grep、find 及 Agent 工具在等待结果期间现在持续
  显示明确的 running/working 文案、spinner/shimmer 和逐秒 elapsed；多个并发工具中较早的
  pending 卡片也不再因消息位置被误显示为已完成。真实 Task 事件卡即使没有后续
  `TaskProgressMessage` 也会继续更新 elapsed，完成后立即停止前端时钟。实现仅复用/补充
  mounted-running 组件的低频视觉心跳，不新增 R timer、后端 polling、网络请求、stdout
  reader 或伪造进度。

- **Claude addin 冷启动体验**：Chat 与 Workspace 现在都在界面挂载后默认预热初始
  Claude CLI，并持续显示明确的 warming indicator 直到 initialize 完成；首条消息直接
  复用已连接 client。通用 `assistantUIServer()` 仍保持 `prewarm = FALSE`，且用户可在
  addin 中显式设为 `FALSE` 以恢复按需连接。同步删除旧 in-process `run_r` MCP 的预热
  stall 警告；当前 external stdio MCP 无需该限制。
- **Manual approval 断线恢复**：若 Claude CLI 在等待 Approve/Deny 时断开，permission
  response 不再抛出原始 `Not connected` 或错误持久化为 Approved。未执行的工具会收到明确
  结果，失效 client 被安全退役，已有 session 映射保留，下一轮以原 SID 重新连接。
- **Claude 请求阶段与取消语义**：新增 submitting、model switch、cold connect、consumer
  acquire、sending、awaiting model、streaming 和 finalizing 等真实阶段及队列位置；queued /
  connecting 可取消，model pending/rejection 可见，并通过服务端与前端单调守卫、cancel
  tombstone 和 send 前 cancellation gates 保证取消后不再发送。空闲轮询按
  100 → 200 → 400 → 500ms 退避，已打开的主动回合仍持续快速协调到 Result。

- **通用 Tool Result Auto Renderer**：result 区直接复用项目自研的 `JsonHighlighter` /
  `SyntaxHighlighter`。对象、数组和完整 JSON container 字符串使用主题感知的 Prism
  彩色格式；普通文本、JSON scalar、损坏 JSON、error 及显式 result type 保持原语义。
  WebSearch 形状结果已通过 installed-package 浏览器验证，未新增专属 UI 或伪造 result
  streaming。

- **低风险性能基线仪表**：Claude coordinator 提供只读 poll/message 指标，handler
  提供不发送到浏览器的 performance snapshot；显式授权的测量脚本覆盖 1/5/10/25
  threads。25-thread 实测保持低 R CPU/RSS 与约 1ms heartbeat，并确认子进程清理；仪表
  不新增 timer、poll、network、stdout reader 或 client retention。

# shinyAssistantUI 0.5.5

- **修复工具后 thinking-only 导致续接中断**：工具完成但缺少最终回复时，原有
  tool-postlude 续接若仍只产生 thinking，现在会再进行一次独立的 generic 续接，
  明确要求输出用户可见的最终回复。普通 thinking-only 回合最多恢复一次，工具路径
  最多按 `tool-postlude → generic` 恢复两次；generic 仍无可见文本或恢复回合再次留下
  未解决的工具边界时会确定性终止，不会无限重试。两个续接 prompt 均作为正常可见
  用户消息进入队列。新增 R 状态机、连续前端队列及 Home installed-package Chromium
  回归验证，覆盖三回合顺序、可见续接气泡、最终回复与零 console/runtime error。

# shinyAssistantUI 0.5.4

- **修复 AskUserQuestion 严重回归**：当 Claude 的 `PermissionRequestMessage`
  只携带空或部分 `tool_input` 时，后端现在会按同一 `tool_use_id` 恢复已经完整
  流式到达的参数，并让 permission 快照按顶层字段覆盖。问题、选项和自定义回答卡
  不再退化为 “Unable to display these questions”；提交答案、实时记录和历史恢复保持
  一致。新增真实事件顺序的协议回归测试，以及 installed-package Chromium 验证，
  累计监测整个交互过程未出现无效卡并要求零 console/runtime error。

# shinyAssistantUI 0.5.3

- **Multi-project Claude Workspace (Plans 81–86)**: the new **Claude Workspace**
  addin keeps project-scoped histories and concurrent runs in one chat surface. Projects are
  grouped into independent folders with per-project New Chat controls, collapse-all, bounded
  inner scrolling, activity-based startup order, and natural-sorted Favorites. Workspace
  registry membership is separate from persistent Favorites, newly selected folders move to the
  front, zero-history projects remain usable, and history loading/deletion resolves against the
  session's owning project.

- **Assistant and tool text sizing (Plans 87 and 89)**: Settings now offers explicit **Small**
  (12px), **Medium** (14px), and **Default** (16px) assistant text levels. Tool cards scale with
  the selected level while user messages, the composer, and surrounding UI remain unchanged.
  Legacy preferences normalize safely, and the Settings panel stays scrollable with a sticky
  header in short Viewer panes.

- **Transparent continuation and stable tool cards (Plan 88)**: when Claude successfully finishes
  tools but omits a final user-visible response, the runtime performs one bounded, visible
  continuation instead of leaving the turn stranded. Expanded tool cards and their Markdown,
  table, diff, and result scroll positions now survive streaming remounts.

- **Stable Edit diff line numbers (Plan 90)**: Edit cards retain their real source line through
  live Manual, Auto-edit, Bypass, and YOLO flows and through restored history. Auto-executed edits
  recover from Claude's authoritative pre-edit `originalFile` snapshot, while history uses a
  minimal metadata sidecar. Unknown or ambiguous locations no longer display a misleading line
  1 gutter; CRLF, duplicate blocks, `replaceAll`, errors, and parallel tool results are handled
  conservatively.

# shinyAssistantUI 0.5.2

- **Project-prefixed file links (Plan 62)**: when the add-in is already rooted at a
  project such as `DemoProj`, clicking a Claude prose link like `DemoProj/report.md` now safely resolves
  to the project-root file instead of silently trying `DemoProj/DemoProj/report.md`. A real nested
  `DemoProj/DemoProj/report.md` still wins when it exists, and fallback candidates cannot escape the
  current working directory.

- **Write Markdown table layout (Plan 61)**: Markdown tables shown in expanded `Write`
  tool arguments now keep each source row intact instead of placing every pipe and cell on its
  own line. Prism token spans are locally isolated from same-named Tailwind layout utilities
  (notably `.table`), preserving syntax highlighting in both live and restored tool cards.

- **AskUserQuestion custom answers + readable card (Plan 60)**: selecting a preset and then
  typing an **Other** answer now correctly submits the custom text instead of the stale preset.
  Other is an explicit radio/checkbox: single-choice answers are mutually exclusive, while
  multi-choice answers may combine presets with custom text. The tool's expanded arguments now
  show readable questions, Single/Multiple choice badges, and option descriptions instead of raw
  `questions` JSON; malformed payloads still fall back to JSON for debugging.

# shinyAssistantUI 0.5.1

- **文件引用点击打开 / file-reference opening (Plan 58)**: bare filenames in assistant prose
  such as `dm.R` now resolve to the most recent matching `file_path`/`path` from the current
  thread's tool calls, so a file under `<cwd>/subfolder/` opens without a filesystem scan.
  A read-only fallback may reuse an already-hot `@mention` workspace index, but clicking never
  builds a cold index; cold, missing, ambiguous, or stale matches stay silent. Per-click RStudio
  API calls drop from three to two by reusing the addin's startup availability check, while the
  current-editor guard remains. Markdown chips and tool-card links immediately show English
  **Opening…** feedback during IDE/network latency.

- **修复:切换工作目录卡顿 (Plan 57)**: switching the working directory (or model / permission
  mode / thinking / autorun / run_r) no longer freezes the addin for ~10s. The old CLI clients'
  teardown (each `interrupt`+`wait`+`kill`+`wait`, up to ~5s per subprocess) ran synchronously on
  the R event loop; it's now deferred to `later` — the client registry is cleared synchronously
  (so the new directory reconnects cleanly) while the old subprocesses are disconnected in the
  background. Click → refresh is now immediate. Session-end teardown stays synchronous.

- **上传 PDF 与 Excel / PDF & Excel upload (Plan 56)**: attach or drag-drop a **PDF** — it's sent
  to Claude as a native **document block**, so Claude reads its text *and* visuals (no server-side
  parsing, no poppler) — or an **Excel** `.xlsx/.xls`, parsed server-side with `readxl` into a
  markdown table (per sheet, row/col-capped; backend-agnostic). Text files
  (`.md/.csv/.txt/.json/…`) already worked. New `FileAttachmentAdapter` base64-encodes files with
  **no client-side parsing** (bundle unchanged); `readxl`/`writexl` added to Suggests. Word/PPT are
  intentionally deferred (poor ROI — see Plan 56).
- **动态 follow-up 建议 / dynamic suggestions (Plan 48B)**: handlers can push "next step" chips
  at any time via the new `on_suggestions(list(...))` callback (strings or `list(prompt=, text=)`);
  they render as clickable chips **below the latest reply** (not just the welcome screen) once the
  turn finishes, and clicking one sends it immediately. Cleared automatically at the next user turn.
  New `:suggestions` channel + `ThreadFollowupSuggestions` (reads `thread.suggestions`).
- **划词引用 / Quote (Plan 48A)**: select text in an assistant reply and a floating **Quote**
  toolbar appears; clicking it quotes that text into the composer (shown as a preview). Your
  follow-up is sent in the **same conversation** with the quoted text prepended as a markdown
  blockquote, so the model has focused context — no manual copy-paste, no new session. Built on
  `@assistant-ui/react` primitives (`SelectionToolbar` / `ComposerQuotePreview` / `QuoteBlock`);
  the quote rides at `message.metadata.custom.quote` and is injected backend-agnostically
  (Claude / ellmer / codeagent) via a blockquote prefix.

# shinyAssistantUI 0.5.0

## codeagent backend

- **Out-of-process backend (Plan 52 A/B)**: `make_codeagent_remote_handler()` runs codeagent in a
  separate R worker process pinned to a new-curl library, so the MAIN Shiny process never loads
  codeagent/ellmer/curl (safe inside sessions with a legacy `curl`, e.g. a large project). Streaming + tool
  display + the permission approval card are marshaled over a socket; approve/deny works across the
  process boundary and the worker is torn down on session end. `callr` added to Suggests.
- **Permission bridge (Plan 51 Phase B)**: `make_codeagent_handler(permission_mode=)` now bridges
  codeagent's central permission gate to the in-app approval card — sensitive tools (write/execute)
  prompt for Approve/Deny while reads auto-allow. Approve/deny only (the gate cannot rewrite tool
  input). `examples/27` switched from `bypass` to `default`.

## Composer

- **Slash-command argument hints**: the slash menu shows argument hints (e.g. `/skill [arg]`), and
  after selecting a command an inline ghost hint appears in the composer (rendered via a safe CSS
  `::after`, so nothing is injected into the editable value).
- **Trailing space after slash-command completion**: completing a skill/command inserts a trailing
  space so you can type the argument immediately and Enter sends. Deterministic actions
  (`/clear`, `/compact`, …) are not affected.

## Attachments / images

- **Paste & drag-drop images** into the composer as attachments (Ctrl/Cmd+V or drop).
- **Image attachments are downscaled** (max ~1280px edge, kept well under the CLI's stdin line
  limit) so large screenshots no longer hang the `claude` CLI.
- **Image-only messages fixed** (message with an image and no text): previously it crashed
  (`ClaudeSDKClient` has no `send_with_images()`), deadlocked on an empty text content block,
  showed an empty text bubble, and was silently dropped by the submit guard (no cold-start, no
  reply). All fixed — image-only sends omit the empty text block and still reach the handler.
- Text-file attachments continue to inline their content into the outgoing message.

# shinyAssistantUI 0.4.0

## Generative UI (Plan 47) — all opt-in, no new hard dependencies

- **R-driven Data UI**: `on_data_ui(name, data)` streams a `data-<name>` message part rendered by a
  small in-repo component table (`table` / `stat` / `flow`) — analysis results (tables, metrics,
  flow diagrams) appear inline in the conversation. The previously-orphaned `FlowCanvas` is now a
  real `flow` component.
- **Generative-UI primitive**: `on_generative_ui(spec)` renders a `{root:{component,props,children}}`
  layout via `MessagePrimitive.GenerativeUI` against a consumer component allowlist (the security
  boundary). Uses `@assistant-ui/react` core — no extra dependency.
- **Interactive parameter form**: a `PromptUser` tool UI (radio/select/slider/text/checkbox) collects
  input and returns it via a new generic `updated_input` approval-transport path.
- **Artifact panel real rendering**: markdown artifacts now render as Markdown (headings/tables/
  lists/highlighted code) and code artifacts are syntax-highlighted (honoring `lang`) — previously
  raw `<pre>`.
- **`plot_data_uri(expr, width, height, res)`**: capture a base/ggplot2/lattice plot to a PNG
  `data:` URI for `on_image()`, so charts show inline via R's own plotting.

## codeagent backend (Plan 51, phase A)

- **`make_codeagent_handler(client_factory, ...)`**: drive the chat with a full
  [codeagent](https://github.com/kaipingyang/codeagent) agent (harness: self-heal, compaction,
  skills/hooks, tools) instead of a bare ellmer chat. `codeagent` is a **Suggests** (guarded) — it is
  never loaded unless you opt into this backend, so the Claude addin / bare install stay lean. Phase A
  = streaming + typed tool-display forwarding + background client pre-warm (no white-screen cold start);
  permission gating is a follow-up.

## Fixes

- **Real-time auto-scroll**: the viewport lagged 200–2000px behind during rapid streaming (tool
  chains / approvals not visible in real time) because `content-visibility:auto` +
  `contain-intrinsic-size` on message roots corrupted `scrollHeight`, which the built-in autoScroll
  depends on. Removed that CSS — the viewport now tracks the bottom in real time.
- **`assistant_theme()` doc-contract crash**: the roxygen falsely promised HSL-component output +
  bare-`"217 91% 60%"` passthrough; corrected to match actual behavior, and `.color_to_css()` now
  errors clearly (pointing at `hsl(...)`) instead of a cryptic `col2rgb` crash.
- **Session-load crash** on JSONL lines lacking a `type` field (`NULL == "user"` → length-zero error);
  now uses `identical()` on both branches.

## Config

- **`warming_label`** and **`welcome_message`** (`assistantUIServer()`): backend-agnostic English
  defaults ("Starting…" / "How can I help you today?"), overridable per app.

# shinyAssistantUI 0.3.1

## Bug fixes

- **Context-usage ring now reflects current context occupancy, not cumulative
  throughput.** The ring previously summed `input_tokens + cache_read_input_tokens +
  cache_creation_input_tokens` from each turn's `ResultMessage`, but cache reads accumulate
  across a turn's tool iterations (~3×) — so the ring could read ~92% while `/context` reported
  ~31% for the same session. It now reads the same source as `/context`
  (`ClaudeSDKClient$get_context_usage()`), shows the true current occupancy against the model's
  real window (`rawMaxTokens`), and refreshes silently *after* the turn completes (deferred via
  `later`, so it never delays "done" or blocks typing). When `get_context_usage()` is
  unavailable, the ring shows nothing rather than a misleading fallback number. The cost/usage
  footer continues to show cumulative tokens (that metric is intentionally cumulative).

# shinyAssistantUI 0.3.0

A large release consolidating the 0.2.2.900x development line.

## Foundation

- **Migrated the vendored UI layer from radix-ui to base-ui** and aligned to
  `@assistant-ui/react` 0.15.1. The source tree is radix-free (radix-ui remains only a transitive
  dependency of `@assistant-ui/react`'s own primitives).
- **Removed the `htmlwidgets` dependency**: the widget now registers as a native Shiny output
  binding (`assistantUIOutput()` + `renderAssistantUI()` sending `{inputId, config}`). KaTeX is
  bundled locally (no CDN font reflow).

## Permissions & Settings (addin)

- **Two-tier permission-mode switching**: de-escalation (to a stricter mode) hot-switches instantly;
  escalation (to a more permissive mode) and the pseudo modes (Strict/YOLO) reconnect so the mode is
  applied at connect (runtime escalation is not honored by the CLI).
- **Settings panel repurposed** to persistent preferences: new-conversation default mode + risky-mode
  visibility (hide Bypass/YOLO), instead of duplicating the composer's live mode switch.
- UI preferences now live in a single human-readable `~/.claude_addin/addin_settings.json`
  (migrated once from the old per-preference `.rds` files).

## Composer & UX

- **Composer height preset** (Comfortable default / Compact flat single-row inline, ~shinychat).
- Official `@assistant-ui` ModelSelector inline in the composer.
- Approval cards auto-scroll into view during continuous approvals; large tool cards follow the
  viewport (0.15.1 message containment).
- Switching the working directory reloads that project's local skills/commands (slash menu hot-update).
- `run_r` MCP tool can be toggled off in Settings.

## Fixes

- Run-in-console now captures `cat()`/`print()` stdout (was "(no visible output)").
- Delete-confirmation dialog dismisses immediately on confirm.
- History sessions restore per-tool approval/deny state; deleting a session prunes its decisions.
- Devtools excluded from the production bundle (smaller build).

Internal: `R CMD check` clean (0 error/warning/note).

# shinyAssistantUI 0.2.2.9022 (dev branch)

- Compact composer: input is now first (far-left, flex-1) with controls on the right, so the caret
  starts at the far left (was pushed to center by the left-side controls).


- Compact composer keeps all controls (attachment, permission mode, model selector, usage ring) inline
  on the single flat row (earlier they were dropped/moved).
- Approval cards now auto-scroll into view when they appear during continuous approvals (the turn is
  suspended so assistant-ui's stream auto-scroll did not fire).


- addin UI preferences (default permission mode, mode visibility, composer height, run_r toggle) are
  now stored in a single human-readable ~/.claude_addin/addin_settings.json (was 4 separate .rds).
  Old .rds prefs are migrated once on startup and removed (transparent for existing users). Data files
  (session_map, archived, tool_decisions, ...) stay RDS.
- Deleting a history session now also prunes that session's tool-approval decisions (no orphan
  entries accumulating in tool_decisions.rds).


- Switching working directory now reloads that project's local skills/commands and hot-updates the
  slash menu (previously skills were read once at startup, so a switched-to project's .claude skills
  were not picked up). New ctrl$send_commands() + :commands message path.

# shinyAssistantUI 0.2.2.9018 (dev branch)

## Bug fixes & compact flat composer

- New-conversation default mode now reflected on new chats (composer fell back to the static
  page-load value; now uses the live default; unswitched threads follow the current default).
- Delete-confirmation dialog now dismisses immediately on "Delete permanently" (was staying open
  until an outside click, because the delete is async).
- Auto-scroll during tool calls fixed: backported 0.15.1 message containment (contain-intrinsic-size
  auto_24px->auto_200px moved to the message root), so large tool cards/approval boxes below the fold
  are measured correctly and the viewport follows them.
- Compact composer height is now a genuinely flat single-row inline layout (input + send on one row,
  ~shinychat), ~40%% shorter than Comfortable.


## Settings & permission-mode UX (Plan 45)

- Permission-mode switching is now two-tier: de-escalation (to a stricter mode) hot-switches
  instantly; escalation (to a more permissive mode) and the pseudo modes (Strict/YOLO) reconnect so
  the mode is applied at connect (runtime escalation is not honored by the CLI). Safe by construction.
- Settings panel repurposed (no longer duplicates the composer's live mode switch): new-conversation
  default mode + risky-mode visibility (hide Bypass/YOLO), both persisted.
- Composer height preset (Comfortable default / Compact flat single-line, ~shinychat); auto-grow kept.
- run_r MCP tool can be toggled off in Settings (drops it from the connection on reconnect).
- All new prefs persist under ~/.claude_addin/.


## Bug fix

- **Switching permission mode to Bypass (or Auto-edit) had no effect on the live session** — it kept
  prompting for every tool. Cause: real-mode switches used the runtime `set_permission_mode` control
  request, but Claude Code will not hot-*escalate* to a more permissive mode mid-session (accepted
  but not applied). Fix: permission-mode changes now `reset_clients()` so the next message reconnects
  with the mode applied at connect time (`--permission-mode`), which is always honored — same as the
  askAll/yolo/thinking paths. Verified with a real CLI test (`verify_permission_mode.R`): default
  prompts for Bash, bypassPermissions does not. Note: switching disconnects the current client, so
  if you switch while an approval card is pending, resend the message.

# shinyAssistantUI 0.2.2.9015 (dev branch)

## UX

- Moved the ModelSelector into the composer bottom action row (next to the permission-mode
  selector), instead of above the composer. /model still opens it (controlled popover).

# shinyAssistantUI 0.2.2.9014 (dev branch)

## Bug fixes (real-machine feedback)

- **Run-in-console captured no output**: `.addin_run_r_capture` only returned the visible value, so
  `cat()`/`print()` output (which goes to stdout) was lost — Claude saw "(no visible output)" and
  retried, appearing one step behind. Now wraps eval in `capture.output()` (via an env box to avoid
  `<<-` scoping) so stdout, the visible value, messages and warnings are all captured.
- **Run-in-console separator too long**: the `── Claude ran in console ──` header used `cli::rule`,
  which spans the full console width. Now a fixed-width cyan separator.
- **History session lost approval/deny state**: tool cards showed "✓ Approved / ✕ Denied" live but
  not after reopening a session. Decisions are now persisted server-side (`tool_decisions.rds`,
  keyed by the CLI tool_use id which is stable across reloads), re-emitted by
  `.claude_msgs_to_thread` as `artifact.approvalResult`, and read back by `useToolCard`. Verified
  headlessly (`verify_session_decisions.R`).

# shinyAssistantUI 0.2.2.9013 (dev branch)

## Source is now radix-free (matches upstream 0.15.1 ui/ layer)

- Migrated the last live radix import: thread-list delete-confirmation AlertDialog -> base-ui Dialog.
- Removed 27 unused leftover shadcn scaffold files (accordion/tabs/select/menubar/dropdown-menu/
  context-menu/hover-card/checkbox/slider/switch/progress/scroll-area/radio-group/toggle/
  toggle-group/combobox/textarea/input-group/aspect-ratio/breadcrumb/button-group/form/item/
  navigation-menu/alert-dialog/direction + assistant-ui/badge) that upstream 0.15.1 does not ship
  and nothing referenced. No srcjs file imports "radix-ui" anymore.
- radix-ui stays a dependency because @assistant-ui/react 0.15.1 uses it internally for its own
  primitives (ActionBarMore/ThreadListItemMore/AssistantModal/Composer) - matches upstream.


## Follow-ups: devtools prod-exclusion, official ModelSelector, upstream-delta review

- devtools excluded from the prod bundle via `__AUI_DEVTOOLS__` build define (default off; -201KB).
- Adopted official `@assistant-ui` ModelSelector (base-ui) in place of the custom ModelPickerDialog
  (inline combobox trigger, controlled by /model). Needs real-machine UX review.
- Reviewed every heavy component's upstream 0.14.26->0.15.1 delta: markdown-text unchanged; fixed
  context-display to the base-ui tooltip (asChild->render + TooltipProvider); thread/thread-list/
  diff-viewer/syntax-highlighter deltas are minor CSS/perf/optional-feature/alternative-impl and
  their asChild usages are on assistant-ui npm primitives (still supported) — deferred as low-value.


## radix -> base-ui foundation migration (Plan 44, dev)

- Migrated the vendored UI primitives from radix-ui to **base-ui** (-ui/react), tracking
  assistant-ui 0.15.x: tooltip, collapsible, button, dialog, avatar, badge, separator, label,
  input, skeleton. Synced the assistant-ui components that depend on them (tooltip-icon-button,
  tool-group, tool-fallback, reasoning, attachment) to their 0.15.1 templates.
- Fixes real drift: the `asChild`->`render` prop change (restored data-*/onClick forwarding, e.g.
  the Run-in-Console button) and `data-[state=open/closed]`->`data-open/closed` (restored
  collapsible/arrow animations). Trimmed orphan primitives/components (model-selector, mcp-config,
  flow-expand, sidebar, command, popover, sheet).
- Verified: tsc 0 + 242 vitest + 26/26 example gallery + verify_markdown/token_usage/tool_approval/
  tool_card_fixes/askquestion/latex/agent_state/edit/strict_mode (0 console errors). thread/
  thread-list/markdown-text/context-display already correct on base-ui (data-attrs match 0.15.1);
  full template re-sync of those heavy-custom components deferred (high-risk, low-value).


## Sync-0.15 P2: react-devtools (dev-only, opt-in)

- Wired official `@assistant-ui/react-devtools@1.2.11` as a dev aid, opt-in via `?aui-devtools=1`
  URL param (or config.devtools). Off by default. NOTE: adds ~200KB to the IIFE bundle even when
  off (single-bundle can't tree-shake it) — exclude via a build define before the 0.3.0 merge.


## Sync-0.15 P2: bump @assistant-ui/react 0.15.0 -> 0.15.1 (latest)

- Bumped to `@assistant-ui/react@0.15.1` (GitHub main) — a safe patch: only mermaid/shiki
  templates + useToolCallElapsed internals changed (none of our used components differ between
  0.15.0 and 0.15.1). react-lexical 0.2.7 / react-markdown 0.14.8 dedupe cleanly (no peer
  conflict). Reference source assistant-ui-src also on 0.15.1. build + tsc 0 + 242 vitest +
  verify_markdown/tool_approval green.


## Sync-0.15 P2 (start): tool-group -> 0.15.0

- Synced `tool-group.tsx` to its 0.15.0 template (clean overwrite; no local customization).
  Fixes drift where our copy used the old `data-[state=open/closed]` Tailwind selectors while
  0.15.0 primitives emit `data-open`/`data-closed` (collapsible rotate/animate would silently
  not match). P2 continues per-component (reasoning, tool-fallback, thread-list, thread, ...).


## Sync-0.15 P1: trim unused vendored components (dev)

- Refreshed the reference source `assistant-ui-src` from 0.14.26 to `@assistant-ui/react@0.15.0`.
- Deleted 18 unused vendored official components (accordion, tabs, select, image, quote, sources,
  voice, assistant-modal/sidebar, threadlist-sidebar, directive-text, dot-matrix, flow,
  heat-graph, mermaid-diagram, message-timing, number-roll, follow-up-suggestions). They were
  imported by nothing (0 refs) and remain in the official 0.15.0 registry — re-vendor fresh when
  a feature needs them. (model-selector kept pending a keep-vs-official decision.)
  tsc 0 errors + 242 vitest + verify_markdown/askquestion green.


## Cleanup (dev)

- Deleted `AssistantUI.legacy.tsx` (2311 lines) — the pre-registry-migration UI backup, not
  imported by the build entry or any test (dead since the "vendored official Thread" migration).
- Simplified `applyEdit`/`onEdit`: dropped the vestigial `aborted` path (since applyEdit now
  always appends on a not-found parentId, it never aborted) — returns the updated array directly.


## Fix: accurate context-usage ring (dev)

- The composer context-usage ring was wrong: it used a hard-coded 200k window and summed
  input+output+cache tokens (double-counting). Now:
  - **Window is per-model**: the CLI reports the model (e.g. `claude-sonnet-4.6[1m]`); a `[1m]`
    tag → 1,000,000, else 200,000. Sent via on_usage(context_window=) and used by the ring
    (falls back to the static config only until the first usage arrives).
  - **Count = input + cache_read + cache_creation** (the disjoint input-side total = current
    context), **excluding output**. Now matches Claude Code's `/context` (e.g. 59.2k / 1.0M = 6%).
- (Also fixed another coro `x <- if(...)` that had silently broken on_usage.)


## Fix: Deny now stops the agent (dev)

- Plain **Deny** on a tool approval now interrupts the agent (`deny_tool(interrupt = TRUE)`),
  so Claude actually stops instead of continuing / repeatedly re-requesting approval via other
  tools. **Deny & tell Claude2026** (with a message) keeps `interrupt = FALSE` so Claude adjusts
  per your guidance (its purpose). Use plain Deny or Stop to halt.
- Verified end-to-end (real Claude, forced approvals): plain Deny -> 2717 Denied + no new approval
  card / no re-ask loop, file not written.


## Fixes (dev)

- **Edit -> Update no-op**: `applyEdit` used to silently drop the whole edit when the edited
  message's `parentId` was not found in the current message list (can happen in the addin after
  history load / tool-call turns due to id-scheme differences), so nothing was sent to the
  backend. It now appends the edited message and resends instead of aborting — edit always
  triggers a re-run.
- **Addin usage ring**: the RStudio addin now enables `show_usage = TRUE`, `context_window =
  200000`, `usage_style = "ring"`, so the context-usage ring shows below the composer
  (fed by make_claude_handler's on_usage). Verified end-to-end with real Claude.


## Fix: single-suggestion always-allow (dev)

- When a tool approval offers only ONE "always allow" suggestion, show it as a direct button
  (`data-approval-always-single`) instead of the dropdown + checkbox + apply flow (which is
  needless friction for a single option). Multi-suggestion still uses the dropdown.


## Component form: htmlwidget -> Shiny output binding (P1, dev)

- Migrated the mount from an htmlwidget to a native Shiny `OutputBinding` + `htmlDependency`
  (shinychat-style). `assistantUIOutput()` is now a plain `<div class="assistantUI
  assistantUI-output">` with the bundled JS/CSS attached as a dependency; `renderAssistantUI()`
  uses `shiny::createRenderFunction` to send `{inputId, config}` to the binding, which mounts
  React. All streaming/interaction still flows over sendCustomMessage / setInputValue (unchanged).
- Dropped the `htmlwidgets` dependency. KaTeX is now a local htmlDependency attached in
  `assistantUIOutput` (inert when no math renders). Verified: 242 vitest + headless
  verify_markdown/token_usage/latex/agent_state/askquestion/edit (0 console errors each).


## Official per-tool render registry (P2, dev)

- Introduced an official per-tool UI dispatch: `tool-ui/registry.tsx` maps tool names to
  `ToolCallMessagePartComponent`s at the message render site (the non-deprecated "inline tool
  render override" pattern; replaces the deprecated makeAssistantToolUI/useAssistantToolUI).
- Extracted a shared `ToolCardFrame` + `useToolCard` (chrome/args/result/approval-gating/depth/
  decision) so `ShinyToolFallback` and per-tool UIs compose it instead of one monolith.
- Migrated **AskUserQuestion** to its own registry entry (`AskUserQuestionToolUI`) as the first
  generative-ui pilot; transport unchanged (approve_tool(updated_input=answers)). Verified:
  240 vitest + headless verify_askquestion + verify_tool_approval (0 console errors).

# shinyAssistantUI 0.2.2

Stable release consolidating the 0.2.1.900x development line: upgrade to `@assistant-ui/react`
0.15.0, opt-in token-usage indicator, agent shared state (`on_state()`), LaTeX math, and the
RStudio addin enabling LaTeX by default. Highlights below.

## LaTeX math (Plan 34) — now bundled locally, no flicker

- New `assistantUIServer(latex = TRUE)` renders `$...$` (inline) and `$$...$$` (display) math
  via remark-math + rehype-katex. The RStudio Claude Code addin enables it by default (Claude
  output is often math-heavy).
- **KaTeX CSS + woff2 fonts are bundled in the package** (`inst/www/katex/`, attached via a
  local `htmlDependency` only when `latex = TRUE`) instead of a CDN — works offline and, together
  with proactive font preloading at mount, fixes the "formula resizes for a few seconds"
  (font-swap reflow) seen when opening history with many formulas.

## Edit-flow verification

- Added headless regression tests for edit-a-user-message -> Update (generic `verify_edit.R`
  and real-Claude `verify_claude_edit.R`), confirming the edited message re-triggers the backend.
  Note: in v0.15 the user action bar auto-hides the edit pencil until you hover the bubble.

## Agent shared state (Plan 36)

- Handlers can push arbitrary per-thread state to the UI via a new `on_state(list(...))`
  callback (e.g. `on_state(list(progress = i/n, current = file))` while looping over files).
  Front-end `useShinyAgentState()` subscribes; a built-in `ShinyAgentProgress` bar renders
  above the composer when `progress` is numeric. State is per-thread and session-scoped
  (STATE_SNAPSHOT-style full replacement).


## Fix

- Restore the `make_claude_handler()` export. An internal helper had been placed between
  its roxygen block and definition, so a docs regeneration reattached `@export` to the
  helper and dropped `make_claude_handler` from NAMESPACE. Moved the helper above the block.


## Token usage display (Plan 33)

- New opt-in token-usage indicator in the composer bar: `assistantUIServer(show_usage = TRUE,
  context_window = 200000, usage_style = c("ring","bar","text"))`. Renders a colour-coded ring/
  bar/text (green<65%, amber 65-85%, red>85%) with a tooltip breakdown, fed by the live
  `on_usage` token count vs the model context window. Rewired the previously-orphaned
  `context-display.tsx` off `-ui/react-ai-sdk` (a no-op under the Shiny runtime) to
  `useShinyConfig().usage`.


## Cleanup (Plan 37)

- Removed the orphaned `shiki-highlighter.tsx` (depended on the uninstalled `react-shiki`;
  incompatible with the IIFE build). Annotated `mcp-config.tsx` as an orphaned future-MCP UI.
  (The npm dependency cleanup landed with the 0.15.0 upgrade above.)


## Upgrade to @assistant-ui/react 0.15.0

- Upgraded `@assistant-ui/react` 0.14.27 → **0.15.0** (and `@assistant-ui/react-lexical` →
  0.2.7, `@assistant-ui/react-markdown` → 0.14.8, `@lexical/*` → 0.48.0 to match). Migrated the
  removed/renamed APIs: `useThreadListItem()` → `useAuiState(s => s.threadListItem.*)`;
  `aui.composer()` → `aui.composer` (property). Dropped the legacy-only deps
  `@assistant-ui/react-ui` and `@assistant-ui/react-syntax-highlighter`, and promoted native
  `react-syntax-highlighter` to a direct dependency (it was previously only transitive).
  Full test suite (240 vitest) + headless composer/approval verifies pass with 0 console errors.

# shinyAssistantUI 0.2.1

RStudio Claude Code addin enhancements (additive; requires `ClaudeAgentSDK >= 0.2.2`
for the agentic R tool).

## AskUserQuestion — interactive question card

- Claude Code's **AskUserQuestion** tool (used e.g. during planning when it needs your input)
  is now an **interactive card** instead of a silent JSON approval: each question shows its
  header + options as **radio** (single-select) or **checkboxes** (multi-select) plus a
  free-text **"Other"** box and a **Skip**. Your answers are sent back to Claude via the
  permission channel (`approve_tool(updated_input=…)`), with the exact schema reverse-engineered
  against the CLI: `answers` is a record keyed by each question's text, value = the chosen
  option label (string) or, for multi-select, an array of labels.

## History: real tool results (not "Session ended")

- When re-opening a past Claude session, tool cards now show the **actual tool result**
  (matched from the transcript's `tool_result` blocks by `tool_use_id`) instead of a
  placeholder `"Session ended"`, and carry the real **error state** — so a **denied** tool
  shows its red "User denied…" result and a **successful** one shows its output. Tool calls
  with no recorded result (session truly cut off mid-run) still fall back to `"Session ended"`.

## Permission modes: Strict first + new YOLO

- **Strict** is now the **first** option in the permission-mode selector.
- New **YOLO** mode — truly never prompts. Unlike **Bypass** (which keeps the stdio
  permission-prompt channel wired for the approval card and so can still ask, e.g. for
  out-of-working-directory access), YOLO runs with `bypassPermissions` **and drops
  `--permission-prompt-tool` entirely**, matching the CLI's `--dangerously-skip-permissions`
  (no prompt channel → nothing to ask). Switching into/out of YOLO reconnects the session.
  Use only in fully trusted environments.

## Approval card: multi-select "Always allow"

- The per-suggestion "Always allow …" buttons are now collected under a single
  **"Always allow… ▾"** control that opens a checkbox list, so you can **select several rules
  at once** (e.g. *Always allow this folder* **and** *Always allow edits*) and apply them
  together with one **"Approve & remember (N)"** click. Previously each suggestion was a
  separate single-click button, making it impossible to pick more than one. Multiple
  `PermissionUpdate`s are sent in a single `approve_tool()` call. Plain **Approve** / **Deny** /
  **Deny & tell Claude…** are unchanged.

## Tool card display

- **Edit / MultiEdit / Write** tool cards now **expand by default** so the diff / new content
  is visible without a click.
- The clickable **file-path** shown on file tools (`Read`/`Edit`/`Write`/…) is no longer
  truncated — the **full path** is displayed (wraps if long), so a collapsed card still shows
  where the change lands.

## "Strict" permission mode — ask before every tool

- New **Strict** option in the permission-mode selector: prompts for approval on **every**
  tool call (not just edits/risky commands), so nothing runs without your say-so. Implemented
  by injecting `{"permissions":{"ask":["*"]}}` into the session settings, which keeps the full
  approval card (permission suggestions, "Always allow …", "Deny & tell Claude…") intact —
  pair it with "Always allow" to whitelist safe tools as you go. Switching into or out of
  Strict reconnects the session (like the thinking/model controls).

## Tool card display fixes

- **Tool title** now shows a meaningful argument (file name for `Edit`/`Write`/`Read`,
  command for `Bash`, etc.) instead of whatever key happened to be first — fixes titles like
  `Edit(false)` (a leading boolean `replace_all`) now showing `Edit(app.R)`.
- **Edit diff line numbers** now reflect the **real file line numbers** instead of always
  starting at 1: the server locates `old_string` in the file and passes the start line, so
  the on-screen diff matches what you see when you open the file. (Single `Edit`; `MultiEdit`
  keeps 1-based numbering for now.)

## `assistant_tool_view()` — declare a tool's argument rendering from R

- New exported helper `assistant_tool_view(kind, field, lang, ...)` builds the `argsView`
  tool-call annotation, so **R-authored tools** (ellmer tools — forwarded automatically by
  `make_ellmer_handler()` — and any custom `handler` calling `on_tool_call(annotations = ...)`)
  can declare how their arguments render (`code` block with a language, or a `diff`) instead
  of the raw-JSON fallback. Pure metadata (no `ellmer`/`curl` dependency; `ellmer` stays in
  Suggests). Fixed built-in tools keep their client-side rules; this is the server-side
  extension point for tools whose semantics only the author knows.

## Tool cards: rich argument rendering

- Tool-call cards render their **arguments** by tool semantics instead of raw JSON:
  **Bash** → shell code block, **Write** → code block (language by file extension),
  **run_r** (`mcp__r_session__run_r`) → **R code block**, **Edit/MultiEdit** → diff,
  **TodoWrite** → a status **checklist**, and **Grep / Glob / WebSearch / WebFetch** →
  a compact **query summary** (labelled fields; URLs as links). Unknown tools keep the
  JSON fallback (no regression). Text tool **results** (e.g. `run_r` / Bash output) render
  as a monospace **console** block, not JSON.
- Extensible & decoupled: a pure `resolveToolView()` (16 unit tests) maps a tool call to a
  `ToolView` (`diff` | `code` | `todos` | `query` | `json`); a dumb `ToolArgsView` renders
  it by reusing existing diff/code/JSON components. Any MCP tool can declare its own view
  from R via `on_tool_call(annotations = list(argsView = list(kind = "code",
  field = "code", lang = "r")))` — the server-side extension point.

## Tool approval: "Always allow" + deny-with-feedback

- The approval card now surfaces Claude Code's **permission suggestions** as
  **"Always allow …"** buttons (e.g. *Always allow edits*, *Always allow this folder*,
  *Always allow Bash(git status:\*)*). Clicking one approves the call **and** adds the
  suggested permission rule / directory / mode for the session, so matching future calls
  are not re-prompted. Handler now maps `setMode` suggestions (in addition to the existing
  `addRules` / `addDirectories`).
- New **"Deny & tell Claude…"** action: reveals a text box (placeholder *"Tell Claude what
  to do differently"*, echoing Claude Code's own prompt) so a denial can carry a free-text
  reason back to Claude (via `deny_tool(message=…)`) instead of a bare refusal.
- Plain **Allow** / **Deny** remain; when the backend sends no suggestions the card is
  unchanged.

## Markdown / rendering polish

- Pinned top **"Question"** bar is now a **scroll-spy**: as you scroll up through the
  history it shows the user prompt of the turn currently in view (not always the
  latest), matching the Claude Code CLI; scrolling back to the bottom shows the
  latest prompt again.

- Unlabeled / `unknown` fenced code blocks now render (and are labelled) as
  **markdown** instead of being forced to **R** — no more mislabelling plain
  text/output as R code. (`ClaudeAgentSDK`-independent.)
- Inline `` `code` `` is now **blue** (blue text + light-blue background), matching
  the Claude Code CLI, instead of the muted gray. Applies in the addin /
  non-Bootstrap hosts; Bootstrap-based embeds still have Bootstrap's `code` style
  win (a known bslib scoping conflict — the addin uses `assistantUIPage()` which
  suppresses Bootstrap).

## New features

- **Run in Console** — R code blocks show a ▶ button that runs the snippet in your
  live R session (`.GlobalEnv`), echoing it to the console; the captured output is
  fed back to Claude automatically.
- **Agentic `run_r`** — Claude can write R and run it in your live session via an
  external stdio MCP server (`inst/mcp/run_r_server.R`, curl-free), routed over
  nanonext to the main-session env-server. Gated by the approval card; a per-session
  **"Auto-run R"** toggle can auto-approve.
- **Console echo styling** — Claude-run code is shown classic-R-console style: a cyan
  rule header, blue `> `/`+ ` prompts, `prettycode` syntax highlighting, red errors.
- **Full-width chat by default** — the conversation now fills the pane (like the CLI /
  VS Code) instead of a centered 44rem column; opt back into a fixed column with
  `assistantUIServer(thread_max_width = "44rem")`.

## Fixes

- Route `run_r` as an external **stdio** MCP server (not in-process `type="sdk"`),
  eliminating a ~55s first-message stall the CLI exhibits for in-process servers when
  the connection idles before the first message.
- env-server no longer throws `nanonext::context(): Object closed` on addin
  restart/reconnect (stale poll loop self-terminates; closed-socket poll is safe).

# shinyAssistantUI 0.2.0

Major release: migrated to the official `@assistant-ui/react` registry model and
aligned the UI with modern ClaudeAgentSDK capabilities, while keeping full v0.1.0
feature parity.

## Stack migration

- Rebuilt on **`@assistant-ui/react` 0.14.26** + **Tailwind v4** (`@tailwindcss/vite`,
  oklch `@theme` tokens), vendoring the official registry components (`Thread`,
  `ToolFallback`, `ThreadList`, composer, etc.) into `srcjs/`.
- New root uses the official `<Thread>` driven by a Shiny `ExternalStoreRuntime`; R
  still communicates via `session$sendCustomMessage()` + `input$*` (unchanged bridge
  protocol).
- Theme layer redone for Tailwind v4 tokens: `assistant_theme()` colors inject scoped
  `--primary`/etc. CSS variables (any R color format), each widget independently themed.

## New ClaudeAgentSDK-aligned features

- **RStudio addin (`claude_addin()`)** — an "Claude Code Chat" addin (Addins menu, or call
  `claude_addin()`) opens the chat in the RStudio Viewer/dialog, rooted at the current project
  so Claude's agentic tools (Read/Edit/Bash/Grep) act on your files. The active editor file +
  selection are injected as context via `SystemPromptPreset(append=)` (appended to Claude
  Code's preset, not overriding it), so you can just ask "explain this" / "refactor the
  selection". Edits/shell commands are approval-gated (`permission_mode = "default"`). Degrades
  to the browser when run outside RStudio.

- **Slash control actions** (client-side, not sent to the AI), dispatched by
  `make_claude_handler`'s auto-wired `action_handler`: `/model` (set_model),
  `/permissions` (set_permission_mode), `/context` (get_context_usage), `/compact`
  (streaming `send("/compact")` with progress), `/mcp` (get_mcp_status), `/resume`,
  `/clear`, plus `fork`/`tag`/`stoptask`. Results feed back into the action bubble.
- **Cost / usage footer** — `total_cost_usd`, tokens, turns, duration from `ResultMessage`.
- **Subagent / Task progress cards** — `TaskStarted/Progress/Notification/Updated`, with a
  per-task **Stop** button (`stop_task`).
- **Rate-limit banner**, **system status line**, and **CLI command auto-discovery**
  (`get_server_info` populates the slash palette).
- **Server-tool cards** — parses `server_tool_use` / `advisor_tool_result` (stream path),
  with a server-tool badge. (Forward-looking; dormant on backends that don't emit these.)
- **Approval card** shows `PermissionRequestMessage` `title` / `display_name` /
  `description`; permission-rule / add-directory suggestions supported.
- **Per-thread cold-start indicator** — surfaces the `claude` CLI subprocess connect on a
  thread's first message; rendered inline, cleared once connected.
- **`prewarm = FALSE`** (opt-in) — when enabled, pre-connects the initial thread's client at
  mount so its first message isn't slowed by the cold start. Off by default so app startup
  never blocks on a backend connection (the default lazy connect happens on first message).
- Tool cards restore the v0.1.0 look on top of the official `ToolFallback`:
  `toolName(arg-summary)` title, per-tool icon (`annotations.icon`), sub-agent nesting
  indent — all additive, keeping the official chrome.

## Feature parity carried over from 0.1.0

- Tool approval (side-channel), rich tool-result types (table / code / markdown / image /
  file / sandboxed HTML), native source & image message parts, artifacts side panel,
  message queue, timestamps, thread-list sidebar, modal mode, inline thread rename, slash
  command palette, and `@mention` tool discovery.

## Bug fixes

- **React #31 crash on open** when loading history containing `file_path` tools — a
  session-load `argsText` built with `jsonlite::toJSON()` (a `json`-classed value) was
  emitted by Shiny as raw JSON (an object), which `ToolFallback.Args` rendered as a React
  child. Now `as.character()`'d.
- **Sidebar "..." menu opened off-screen** under React 18 — the vendored `Button` lacked
  `forwardRef`, so radix could not measure the popover anchor. Now forwards its ref.
- **Duplicate tool cards on approval** — the streaming tool_use card (keyed by tool_use_id)
  and the permission card (keyed by request_id) did not merge. The approval path now uses
  `tool_use_id` for the card and `request_id` only for `approve_tool`/`deny_tool`.
- Tool cards render their args again and default to open (web-search etc. now show as
  proper cards, not a bare "Used tool:" line).

# shinyAssistantUI 0.1.0

- Initial release: `@assistant-ui/react` wrapped as a Shiny htmlwidget with streaming
  output, slash commands, attachments, and tool-call display; backend-agnostic
  (ClaudeAgentSDK, ellmer, or any R backend).
