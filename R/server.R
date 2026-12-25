
# Assistant text-size canonical values keep the historical `medium` = Default
# contract. `compact` is the new visible Medium tier; legacy `large` falls back
# to Default so persisted Plan 87 preferences remain valid without exposing Large.
.normalize_assistant_text_size <- function(value) {
  if (is.null(value) || !length(value)) return(NULL)
  value <- as.character(value)[[1L]]
  if (is.na(value) || !nzchar(value)) return(NULL)
  if (identical(value, "large")) return("medium")
  if (value %in% c("small", "compact", "medium")) value else NULL
}

#' Assistant UI Server Module
#'
#' Handles the server-side logic for an [assistantUIOutput()] widget: receives
#' user messages, calls a backend handler, and streams responses back to the UI.
#'
#' @param id The module ID matching the `outputId` passed to [assistantUIOutput()].
#' @param handler A function with signature
#'   `function(message, thread_id, on_chunk, on_done, on_error,
#'              on_tool_call, on_tool_result, is_reload)` where:
#'   * `message` — character string of the user's message.
#'   * `thread_id` — character string identifying the current thread (for
#'     multi-turn conversation routing).
#'   * `on_chunk(text)` — call repeatedly to stream response tokens.
#'   * `on_done()` — call once when the response is complete.
#'   * `on_error(msg)` — call to surface an error in the UI.
#'   * `on_tool_call(tool_call_id, tool_name, args, annotations)` — show a
#'     tool call card. `args` should be a named list. `annotations` is an
#'     optional named list controlling card appearance and result rendering.
#'     Recognized keys:
#'     * `icon` — lucide icon name (`"search"`, `"database"`, `"code"`, …)
#'     * `title` — display name shown in the card header
#'     * `requiresApproval` — `TRUE` to show Approve/Deny buttons
#'     * `resultType` — how to render the result from `on_tool_result()`:
#'       `"auto"` (default, JSON/text in `<pre>`), `"markdown"`,
#'       `"table"`, `"code"`, `"image"`, `"file"`, `"html"`
#'     * `resultLang` — language for `resultType = "code"` (e.g. `"r"`,
#'       `"python"`, `"sql"`; default `"text"`)
#'     * `resultFilename` — filename for `resultType = "file"` download
#'       button (e.g. `"results.csv"`; default `"download"`)
#'   * `on_tool_result(tool_call_id, result, is_error = FALSE)` — update the
#'     tool card with the result.
#'     - `resultType = "table"`: pass `jsonlite::toJSON(df, auto_unbox = FALSE)`
#'     - `resultType = "file"`: pass base64 data URL
#'       (`paste0("data:text/csv;base64,", jsonlite::base64_enc(chartr(...)))`)
#'     - `resultType = "html"`: pass HTML string (rendered via
#'       `dangerouslySetInnerHTML`; only use with trusted tool output)
#'   * `attachments` — list of named lists, one per file the user attached.
#'     Each element has `type` (`"image"`, `"text"`, or `"file"`), `name`
#'     (filename), `data` (data-URL string for images, plain text for text
#'     files, base64 for other files), and optionally `contentType` (MIME
#'     type). Empty list `list()` when no attachments are present.
#'   * `is_reload` — `TRUE` when the user clicked "regenerate"; the handler
#'     receives the same `message` text and can remove the previous assistant
#'     turn from the LLM history before re-running.
#'   * `is_cancelled` — zero-argument function that returns `TRUE` once the
#'     user has clicked the stop button. Poll this inside your streaming loop
#'     to implement true server-side cancellation:
#'     ```r
#'     for (chunk in stream) {
#'       if (is_cancelled()) break
#'       on_chunk(chunk)
#'     }
#'     on_done()
#'     ```
#'     For [ClaudeAgentSDK](https://github.com/kaipingyang/ClaudeAgentSDK),
#'     call `client$interrupt()` when `is_cancelled()` returns `TRUE`.
#'   * `wait_for_approval` — `function(tool_call_id)` that returns a
#'     `promises::promise` which resolves to `TRUE` (approved) or `FALSE`
#'     (denied) once the user clicks Approve/Deny in the tool card UI.
#'     Use inside a `coro::async` `on_tool_request` callback to pause
#'     the stream until human approval:
#'     ```r
#'     chat$on_tool_request(coro::async(function(request) {
#'       on_tool_call(request@id, request@name, request@arguments,
#'                   list(requiresApproval = TRUE))
#'       approved <- coro::await(wait_for_approval(request@id))
#'       if (!approved) ellmer::tool_reject("User denied the tool call.")
#'     }))
#'     ```
#'
#'   * `register_cancel` — `function(fn)` that stores a cancel callback for
#'     the current thread. Call once before starting the stream with a function
#'     that performs true HTTP cancellation (e.g.
#'     `register_cancel(function() ctrl$cancel("Interrupted"))`).  When the
#'     user clicks Stop, `assistantUIServer` calls `fn()` immediately so the
#'     in-flight HTTP request is closed rather than silently drained.
#'
#'   All parameters except `message`, `on_chunk`, `on_done`, and `on_error`
#'   are optional: handlers that omit them continue to work unchanged.
#'
#'   The handler may return a promise (from `promises` or `coro`) for async
#'   streaming; errors from the promise are automatically forwarded via
#'   `on_error`.
#' @param show_thread_list Logical. If `TRUE`, a thread list sidebar is shown
#'   inside the widget for switching between conversations. Default `FALSE`
#'   (backward-compatible).
#' @param persistence Where thread history is persisted. `"client"` (default)
#'   restores and synchronizes browser `localStorage`; `"server"` treats
#'   `send_sessions()` snapshots as authoritative and never accesses
#'   `localStorage`; `"none"` keeps state only for the current page lifetime and
#'   likewise never accesses `localStorage`.
#' @param suggestions List of starter suggestion bubbles shown before the first
#'   message. Each element is a list with `prompt` (required, the text sent on
#'   click) and optional `text` (display label, defaults to `prompt`).
#' @param commands List of slash-command definitions. Each element is a list
#'   with `name` (e.g. `"summarize"`), `description`, `prompt` (the message
#'   sent when the command is submitted), and optional `category` (group label
#'   shown as a section header, such as `"Personal Skills"` or `"Project
#'   Skills"`).
#' @param action_items List of action-type slash-command items. Unlike
#'   `commands`, these do not send a message to the AI — instead, clicking them
#'   fires `on_action(id)` on the R side, allowing arbitrary server logic.
#'   Each element is a list with `section` (group label), `id` (unique string
#'   passed to `on_action`), optional `command` (the slash name shown and matched
#'   for exact direct input; defaults to `id`), `label`, and optional
#'   `description`. Example:
#'   ```r
#'   action_items = list(
#'     list(section = "Model",   id = "thinking-on",  label = "Enable thinking"),
#'     list(section = "Support", id = "view-docs",    label = "View help docs",
#'          description = "Open documentation")
#'   )
#'   ```
#' @param on_action `function(id)` called when the user clicks an item from
#'   `action_items`. `id` is the string from the item definition. Use this to
#'   trigger server-side logic (e.g. toggle a setting, open a URL, call
#'   `clear()`). `NULL` (default) means no handler is registered.
#' @param tools List of tool definitions for the \@ mention menu. Each element
#'   is a list with `name` and `description`. Typically mirrors the tools
#'   registered with ellmer.
#' @param ide_context_provider Optional zero-argument function sampled for every
#'   new user submission. It may return active file/selection metadata; selection
#'   text remains on the R side and is never sent to the browser.
#' @param workspace_search_provider Optional function accepting `query`, `kinds`,
#'   and `limit`, returning literal file/folder mention entries. Supplying it
#'   advertises the workspace mention capability.
#' @param code_theme Character string selecting the syntax-highlighting theme
#'   for code blocks. Available light themes: `"one-light"` (default),
#'   `"ghcolors"`, `"vs"`, `"solarized-light"`. Available dark themes:
#'   `"vsc-dark-plus"`, `"dracula"`, `"nord"`, `"night-owl"`, `"one-dark"`.
#' @param warming_label Optional character; cold-start indicator text (English).
#'   Defaults to a generic "Starting…". e.g. "Starting codeagent…".
#' @param welcome_message Optional character; empty-state greeting. Defaults to
#'   "How can I help you today?".
#' @param strings Optional named list for overriding UI text (tooltips, labels,
#'   placeholders). `NULL` (default) keeps all built-in English strings. Example
#'   for a customized UI:
#'   ```r
#'   strings = list(
#'     assistantMessage = list(
#'       copy   = list(tooltip = "Copy text"),
#'       reload = list(tooltip = "Regenerate answer")
#'     ),
#'     editComposer = list(
#'       send   = list(label = "Send now"),
#'       cancel = list(label = "Cancel")
#'     )
#'   )
#'   ```
#'
#' @param assistant_avatar Named list controlling the assistant's avatar.
#'   Fields: `fallback` (1–2 character string or emoji shown when no image is
#'   set), `src` (URL to an image), `alt` (alt text). Defaults to
#'   `list(fallback = "AI")`. Example with custom image:
#'   ```r
#'   assistant_avatar = list(src = "https://example.com/logo.png", fallback = "AI")
#'   ```
#' @param on_session_load Optional `function(session_id, thread_id, send_thread)`
#'   called when the frontend requests messages for a historical session thread.
#' @param on_feedback Optional `function(message_id, type)` called when the user
#'   clicks a positive or negative feedback button (`type` is `"positive"` or
#'   `"negative"`).
#' @param modal Logical. If `TRUE`, renders the chat as a floating modal bubble
#'   instead of an inline panel.
#' @param thread_max_width Optional CSS length capping the chat content width
#'   (e.g. `"44rem"`, `"800px"`). Default `NULL` = **full width** (fills the
#'   pane, like the Claude Code CLI / VS Code). Pass a length to center the
#'   conversation in a fixed-width column (assistant-ui's classic readable
#'   layout). Applies to messages, composer and the pinned-question bar together.
#' @param prewarm Logical (default `FALSE`). If `TRUE` and the `handler` exposes a
#'   `warmup` attribute (e.g. [make_claude_handler()]), pre-connect the initial
#'   thread's client on mount so the **first** message on that thread isn't slowed
#'   by the cold start (ClaudeSDKClient spawning the `claude` CLI subprocess).
#'   Historical session browsing is transcript-only and never enters the warmup
#'   queue; the first explicit send on a historical thread lazily connects and
#'   resumes its saved backend session. A brief cold-start indicator is shown
#'   while connecting. Newly created blank threads remain lazy unless they are
#'   the initial thread covered by this one-shot option.
#'   **Left `FALSE` by default on purpose**: enabling it makes app startup attempt
#'   a backend connection at mount, so a slow/unreachable backend would stall the
#'   open (the default lazy connect only happens on the first message). Turn on
#'   only when the backend is reliably available at load.
#' @param on_rename Optional `function(thread_id, title)` called when the user
#'   renames a thread in the sidebar. The new title is already persisted
#'   client-side (localStorage); use this to sync server-side session stores.
#' @param on_open_file Optional `function(path, line = NULL)` called when the
#'   user clicks a file reference in a tool card or confirmed inline code, or after the assistant edits a
#'   file (the most recent successful edit of a run is revealed). The Claude
#'   addin wires this to `rstudioapi::navigateToFile()`; leave `NULL` (default)
#'   in browser contexts where no editor is available.
#'   An optional `focus` argument is `TRUE` for an explicit click and `FALSE`
#'   for automatic edit reveal. Return `FALSE` (or a promise resolving to it)
#'   to report failure; other completed return values preserve legacy success.
#' @param file_reference_resolver Optional `function(path, thread_id = NULL,
#'   project = NULL)` returning an existing openable path or `NULL`. Used for
#'   cooperatively scheduled confirmation batches before inline file references become clickable.
#'   Defaults to checking explicit paths or paths relative to `working_dir` when
#'   `on_open_file` is supplied. The Claude addin also uses its warm workspace index.
#'   It must not read file contents or build a recursive index.
#'   Folder candidates in inline code (ending in `/`, or absolute / `~/` without an
#'   extension) go through the same resolver; a folder result is sent with
#'   `kind = "dir"` (and its project-relative path when inside the project) only
#'   when `on_reveal_file` or the Project tab can show it. The default also
#'   confirms folders by stat (relative ones inside `working_dir`, never
#'   credential folders such as `.ssh`).
#' @param file_preview_reader Optional `function(path, thread_id = NULL, project = NULL, cursor = NULL)`
#'   returning a list describing a file for the inspector's Files tab (`ok`, `kind`
#'   (`"text"`, `"image"`, `"binary"`, `"too_large"`), `content`, `lines`,
#'   `truncated`, `dataUri`, or `error`; optionally `render` (`"html"`,
#'   `"markdown"`, `"csv"`), `large` (over the render limit: shown as source) and,
#'   for CSV, `table` (`columns`, `rows`, `shown`, `totalRows`, `nextCursor`)). A
#'   reader that declares `cursor` also returns later CSV pages: called with the
#'   `nextCursor` of an earlier reply, it returns `kind = "page"` and `table`
#'   (`rows`, `shown`, `cursor`, `nextCursor`). When supplied,
#'   tool cards show a preview button next to confirmed file paths. The Claude
#'   addin reads project files only. When the reader returns `ok = TRUE` with a
#'   `resolvedPath` that is a readable regular file (not one that commonly holds
#'   credentials), the reply also carries `downloadUrl`: a link, valid only in
#'   this Shiny session, that streams the file from disk (the Files tab's
#'   Download button).
#' @param document_preview Logical. When `TRUE` (and `file_preview_reader` returns
#'   `kind = "document"` replies, as `.file_preview_read(documents = TRUE)` does),
#'   the Files tab shows RTF, DOCX, DOC and PDF files: a PDF view in the page
#'   (PDF.js), page images (pdftools), and HTML (LibreOffice). Conversions run in
#'   a child R process when a view is opened and are cached. Default `FALSE`.
#' @param html_preview Logical. When `TRUE` (with `file_preview_reader`), a
#'   rendered HTML file in the Files tab is served from its own folder through the
#'   running httpuv server, so relative CSS, images, fonts and links work. Pages
#'   run sandboxed (scripts on, opaque origin) unless the user trusts the folder;
#'   dotfiles, credential files and symlinks are never served. Falls back to the
#'   inline (srcdoc) preview when the server object is unavailable. Default `FALSE`.
#' @param project_tree_reader Optional `function(op, path = "", cursor = NULL,
#'   show_hidden = FALSE, query = NULL, thread_id = NULL, project = NULL)` for the
#'   inspector's Project tab. `op = "list"` returns one directory level of the
#'   project (`ok`, `root`, `entries` (each `name`, `path`, `type`, and flags such as
#'   `sensitive`), `total`, `nextCursor`, `hiddenCount`); `op = "search"` returns
#'   files whose names match `query` (`entries`, `incomplete`, `truncated`). Used
#'   only together with `file_preview_reader` (the tab previews files through the
#'   Files tab). The Claude and Kiro addins list folders inside the project only.
#' @param turn_files_checker Optional `function(since, exclude = character(),
#'   thread_id = NULL, project = NULL, on_done)` that finds files commands changed
#'   in a turn. It must not block: it calls `on_done(result)` once, later, with
#'   `ok`, `status` (`"ok"`, `"timeout"`, `"not_git"`, `"error"`), `files` (each
#'   `path` relative to the project, `added`, `removed`, `created`, `binary`) and
#'   `elapsedMs`, and returns a function that cancels the check. The page asks once
#'   when a turn that used Bash ends (and again on "Check now"). The Claude addin
#'   runs `git status` in a child process with a 10 s budget and one retry. When the
#'   checker also declares `candidates` it receives the paths the turn named (at most
#'   200); when it declares `on_partial` it may call that before `on_done` with
#'   `partial = TRUE` and the files found so far (the page shows them while it waits).
#' @param on_reveal_file Optional `function(path, thread_id = NULL, project = NULL)`
#'   called when the user asks to show a file in the IDE's file browser (the Files
#'   preview offers it for images, which an editor cannot open). The Claude addin
#'   navigates RStudio's Files pane to the file's folder. It also receives inline
#'   folder references outside the project (the addin shows that folder). Return
#'   `FALSE` to report failure.
#' @param on_run_in_console Optional `function(code)` called when the user clicks
#'   "Run in Console" on an R code block. The Claude addin wires this to
#'   `rstudioapi::sendToConsole(code, execute = TRUE)` so the code runs in the user's
#'   live R session (visible, with their objects/packages/plots). When supplied, R code
#'   blocks show a run button. Leave `NULL` (default) outside RStudio.
#' @param on_archive_session Optional `function(session_id, archived)` called when
#'   the user archives (`archived = TRUE`) or unarchives (`FALSE`) a session in the
#'   sidebar. Use it to persist a server-authoritative soft-hide list so archived
#'   sessions stay hidden across reopens (the Claude addin stores this per project).
#' @param on_delete_session Optional `function(session_id)` called when the user
#'   confirms deleting a session. This is destructive: the Claude addin wires it to
#'   `ClaudeAgentSDK::delete_session()`, permanently removing the transcript from
#'   disk. The UI requires an explicit confirmation before invoking it. A
#'   callback with an `on_done` argument may finish later: call `on_done(TRUE)`
#'   or `on_done(FALSE)` once; the conversation leaves the sidebar after that
#'   (it shows "Deleting…" meanwhile). Without `on_done`, a `FALSE` return value
#'   reports a failure.
#' @param theme Optional named list of theme tokens to recolor the widget, e.g.#'   from [assistant_theme()]. Colors may be hex/named/`rgb()` strings and are
#'   converted to assistant-ui's HSL-component format. Applied as scoped CSS
#'   variables on this widget only (multiple widgets can have different themes).
#'   Example: `theme = assistant_theme(primary = "#2563eb")`.
#' @param dark_mode Dark color scheme control: `FALSE` (light, default), `TRUE`,
#'   or `"auto"`. **Dark mode is temporarily disabled**: the built-in dark palette
#'   left the composer and tool results unreadable, so `TRUE` and `"auto"` currently
#'   render the light theme (with a one-time warning per R session) and the widget
#'   stays light even when the OS/browser or a host bslib page is dark. The argument
#'   is kept so apps need no change when a complete dark theme returns. A custom
#'   `theme` still overrides individual tokens.
#' @param show_timestamps Logical. If `TRUE`, each user/assistant message shows
#'   its send time (HH:MM), derived from the message id. Defaults to `FALSE`.
#'
#'   * `on_session_load` — `function(session_id, thread_id, send_thread)` called
#'     when the frontend requests historical messages for a session thread. Used
#'     with `send_sessions()` (in the return value) to populate the sidebar with
#'     Claude Code sessions and lazy-load their messages on click.
#'     * `session_id` — the Claude session UUID
#'     * `thread_id` — the UI thread ID (equals `session_id` for imported threads)
#'     * `send_thread(messages)` — call with a list of `ThreadMessageLike` objects
#'       (each a named list with `id`, `role`, `content` fields) to populate the
#'       thread.
#'
#' @param on_edits Optional `function(edits)` called when the assistant proposes
#'   file edits (used by the addin to show edit markers). Returning exactly
#'   `FALSE` also suppresses the automatic reveal of the last edited file;
#'   metadata and chat diff payloads are unaffected.
#' @param workspace_mode Logical. When `TRUE`, enables project-aware thread
#'   metadata and navigation. Incoming requests may supply an optional `project`
#'   snapshot; handlers, history callbacks, and thread-aware providers receive it
#'   only when their formals declare `project` (or `...`), preserving existing
#'   callback signatures. Defaults to `FALSE`.
#' @param working_dir Optional initial working directory shown in the
#'   working-directory picker (addin).
#' @param git_branch Optional initial Git branch label shown below the composer.
#'   Use `NULL` for non-Git directories so no branch element is rendered.
#' @param git_branch_provider Optional function accepting `project` and returning
#'   its current branch label, or `NULL` outside Git. It is sampled after run
#'   completion, error, and cancellation so the composer metadata stays current.
#' @param native_picker Logical; whether a native directory chooser is available
#'   (RStudio addin).
#' @param on_pick_working_dir Optional `function()` invoked to open the native
#'   working-directory picker.
#' @param on_set_working_dir Optional `function(path)` called when the working
#'   directory changes.
#' @param projects Optional character vector of saved working-directory favorites.
#' @param on_save_project Optional `function()` to save the current directory as a
#'   favorite.
#' @param on_remove_project Optional `function(path)` to remove a saved favorite.
#' @param files_pane_follow Optional logical initial state of the "Files pane
#'   follows working dir" toggle (`NULL` hides it).
#' @param on_toggle_files_pane_follow Optional `function(value)` called when that
#'   toggle changes.
#' @param auto_run Optional logical initial state of the auto-approve `run_r`
#'   toggle (`NULL` hides it).
#' @param on_toggle_auto_run Optional `function(value)` called when the auto-run
#'   toggle changes.
#' @param default_permission_mode Optional character; default permission mode for
#'   new conversations (addin preference, persisted).
#' @param on_set_default_permission_mode Optional `function(mode)` called when the
#'   default-mode preference changes.
#' @param mode_visibility Optional named list `list(showBypass=, showYolo=)`
#'   controlling which risky modes appear in the mode selector.
#' @param on_set_mode_visibility Optional `function(value)` called when mode
#'   visibility changes.
#' @param composer_density Optional character `"comfortable"` (default) or
#'   `"compact"` composer height preset.
#' @param on_set_composer_density Optional `function(value)` called when the
#'   composer height preset changes.
#' @param assistant_text_size Optional character `"small"`, `"compact"`
#'   (Medium), or `"medium"` (Default) assistant response/tool text-size preset.
#'   The legacy value `"large"` is accepted and normalized to Default.
#' @param on_set_assistant_text_size Optional `function(value)` called when the
#'   assistant response text-size preset changes.
#' @param run_r_enabled Optional logical initial state of the `run_r` MCP tool
#'   toggle (`NULL` hides it).
#' @param on_toggle_run_r Optional `function(value)` called when the `run_r`
#'   toggle changes.
#' @param show_claude_edits_in_rstudio Optional logical initial state of the
#'   addin's RStudio edit-presentation toggle (`NULL` hides it). When disabled,
#'   the addin neither publishes edit markers nor automatically reveals edited files.
#' @param on_toggle_claude_edits_in_rstudio Optional `function(value)` called
#'   when the RStudio edit-presentation toggle changes.
#' @param show_usage Logical (default `FALSE`); show the token-usage indicator.
#' @param context_window Optional integer context-window size for the usage
#'   indicator.
#' @param usage_style Character; usage indicator style, one of `"ring"`, `"bar"`,
#'   `"text"`.
#' @param latex Logical (default `FALSE`); enable KaTeX math rendering.
#' @param allow_warmup Logical (default `TRUE`); allow per-thread cold-start
#'   warmup of the handler. Warmups are deduplicated, limited to one at a time,
#'   deferred while any foreground run is active or queued, and cancelled when
#'   the Shiny session ends. A `warmup` may return a promise (with an optional
#'   `cancel` attribute); the next warmup starts after it settles, and opening
#'   another conversation or ending the session calls `cancel`.
#'   [make_claude_handler()] connects asynchronously.
#' @param max_concurrent_runs Positive integer global limit for runs in different
#'   threads (default `1`, clamped to `8`). The requested limit is honored only
#'   when `handler` explicitly declares
#'   `attr(handler, "supports_concurrent_threads") <- TRUE`; all other handlers
#'   remain globally serial for backward compatibility. Invocations within one
#'   thread are always strict FIFO and never overlap.
#' @param diagnostics Optional diagnostics configuration. `NULL` (the default)
#'   disables telemetry for generic widgets; `TRUE` or a validated named list
#'   enables bounded privacy-filtered diagnostics.
#' @param a2ui_action_handler Optional function called with a validated A2UI
#'   user action (a button or form in an A2UI surface rendered in the chat).
#'   `NULL` (the default) ignores A2UI actions.
#' @param a2ui_error_handler Optional function called when the browser reports
#'   that an A2UI surface failed to render. `NULL` (the default) ignores these
#'   reports.
#' @param keep_runs_on_disconnect Logical (default `FALSE`). When `TRUE` and the
#'   handler supports it, a reply that is running when the page goes away (the
#'   page is reloaded or the Viewer is cleared) keeps running; a page opened
#'   later shows it. Only Stop or ending the app cancels it. Handlers that do not
#'   support it keep the previous behaviour (the reply is cancelled).
#' @return A list with a `clear()` function that creates a new thread in the UI,
#'   `send_tool_call()` / `send_tool_result()` for manual tool card control, and
#'   `send_sessions(sessions)` for injecting a list of historical session stubs
#'   into the sidebar (each element: named list with `id`, `title`, `preview`,
#'   `createdAt` fields).
#' @export
assistantUIServer <- function(id, handler,
                              show_thread_list  = FALSE,
                              persistence       = c("client", "server", "none"),
                              suggestions       = list(),
                              commands          = list(),
                              tools             = list(),
                              action_items      = list(),
                              ide_context_provider = NULL,
                              workspace_search_provider = NULL,
                              on_action         = NULL,
                              a2ui_action_handler = NULL,
                              a2ui_error_handler = NULL,
                              on_session_load   = NULL,
                              on_feedback       = NULL,
                              on_rename         = NULL,
                              on_open_file      = NULL,
                              on_run_in_console = NULL,
                              on_edits          = NULL,
                              on_archive_session = NULL,
                              on_delete_session = NULL,
                              workspace_mode    = FALSE,
                              working_dir       = NULL,
                              git_branch        = NULL,
                              git_branch_provider = NULL,
                              native_picker     = FALSE,
                              on_pick_working_dir = NULL,
                              on_set_working_dir  = NULL,
                              projects          = NULL,
                              on_save_project   = NULL,
                              on_remove_project = NULL,
                              files_pane_follow = NULL,
                              on_toggle_files_pane_follow = NULL,
                              auto_run = NULL,
                              on_toggle_auto_run = NULL,
                              default_permission_mode = NULL,
                              on_set_default_permission_mode = NULL,
                              mode_visibility = NULL,
                              on_set_mode_visibility = NULL,
                              composer_density = NULL,
                              on_set_composer_density = NULL,
                              assistant_text_size = NULL,
                              on_set_assistant_text_size = NULL,
                              run_r_enabled = NULL,
                              on_toggle_run_r = NULL,
                              show_claude_edits_in_rstudio = NULL,
                              on_toggle_claude_edits_in_rstudio = NULL,
                              thread_max_width = NULL,
                              show_usage        = FALSE,
                              context_window    = NULL,
                              usage_style       = c("ring", "bar", "text"),
                              latex             = FALSE,
                              code_theme        = "one-light",
                              strings           = NULL,
                              warming_label     = NULL,
                              welcome_message   = NULL,
                              assistant_avatar  = list(fallback = "AI"),
                              theme             = NULL,
                              dark_mode         = FALSE,
                              show_timestamps   = FALSE,
                              modal             = FALSE,
                              prewarm           = FALSE,
                              allow_warmup      = TRUE,
                              max_concurrent_runs = 1L,
                              diagnostics       = NULL,
                              file_reference_resolver = NULL,
                              keep_runs_on_disconnect = FALSE,
                              file_preview_reader = NULL,
                              project_tree_reader = NULL,
                              turn_files_checker = NULL,
                              on_reveal_file = NULL,
                              document_preview = FALSE,
                              html_preview = FALSE) {
  force(show_thread_list); force(suggestions); force(commands)
  persistence <- tryCatch(
    match.arg(persistence),
    error = function(e) stop(
      "`persistence` must be one of \"client\", \"server\", or \"none\".",
      call. = FALSE
    )
  )
  force(tools); force(action_items); force(on_action); force(on_session_load)
  force(a2ui_action_handler)
  force(a2ui_error_handler)
  if (!is.null(a2ui_action_handler) && !is.function(a2ui_action_handler)) {
    stop("`a2ui_action_handler` must be a function or NULL.", call. = FALSE)
  }
  if (!is.null(a2ui_error_handler) && !is.function(a2ui_error_handler)) {
    stop("`a2ui_error_handler` must be a function or NULL.", call. = FALSE)
  }
  force(ide_context_provider); force(workspace_search_provider)
  force(on_feedback); force(modal)
  force(on_rename)
  force(on_open_file)
  force(file_reference_resolver)
  force(file_preview_reader)
  if (!is.null(file_preview_reader) && !is.function(file_preview_reader)) {
    stop("`file_preview_reader` must be a function or NULL.", call. = FALSE)
  }
  document_preview <- isTRUE(document_preview)
  html_preview <- isTRUE(html_preview)
  force(project_tree_reader)
  if (!is.null(project_tree_reader) && !is.function(project_tree_reader)) {
    stop("`project_tree_reader` must be a function or NULL.", call. = FALSE)
  }
  force(turn_files_checker)
  force(on_reveal_file)
  if (!is.null(on_reveal_file) && !is.function(on_reveal_file)) {
    stop("`on_reveal_file` must be a function or NULL.", call. = FALSE)
  }
  if (!is.null(turn_files_checker) && !is.function(turn_files_checker)) {
    stop("`turn_files_checker` must be a function or NULL.", call. = FALSE)
  }
  if (!is.null(file_reference_resolver) && !is.function(file_reference_resolver)) {
    stop("`file_reference_resolver` must be a function or NULL.", call. = FALSE)
  }
  # 0.5.8.9046: inline folder references need somewhere to show the folder.
  dir_references <- is.function(on_open_file) && (is.function(on_reveal_file) ||
    (is.function(project_tree_reader) && is.function(file_preview_reader)))
  force(on_archive_session)
  force(on_delete_session); force(workspace_mode)
  # 若 handler 暴露了内置动作分发器(如 make_claude_handler 的 ClaudeSDKClient 控制操作)
  # 且用户未自定义 on_action,则自动接线,使 /model、/clear 等客户端动作开箱即用。
  # 只有该 dispatcher 实际生效时才发布配套 capability；否则 UI 会把 permission
  # action 发送给不相关的自定义回调并永久 pending。
  .handler_action <- attr(handler, "action_handler")
  .uses_handler_action <- !is.null(.handler_action) &&
    (is.null(on_action) || identical(on_action, .handler_action))
  if (is.null(on_action) && !is.null(.handler_action)) on_action <- .handler_action
  .ui_capabilities <- if (.uses_handler_action) attr(handler, "ui_capabilities") else NULL
  if (is.null(.ui_capabilities)) .ui_capabilities <- list()
  # Host-owned optional UI addons are opaque to the generic server. The server
  # only transports their initial JSON-safe config; lifecycle and protocol stay
  # with the host integration that attached them to the handler.
  .ui_addons <- attr(handler, "ui_addons")
  if (!is.list(.ui_addons) || !length(.ui_addons)) .ui_addons <- NULL
  if (is.function(ide_context_provider) || is.function(workspace_search_provider)) {
    .ui_capabilities$contract_version <- 1L
  }
  if (is.function(ide_context_provider)) {
    .ui_capabilities$ide_context <- list(
      submit = TRUE, preview = TRUE, selection_visibility = TRUE
    )
  }
  if (is.function(workspace_search_provider)) {
    .ui_capabilities$workspace_mentions <- list(
      search = TRUE, kinds = c("file", "folder"), line_ranges = TRUE, literal = TRUE
    )
  }
  if (!length(.ui_capabilities)) .ui_capabilities <- NULL
  force(code_theme); force(strings); force(assistant_avatar)
  force(warming_label); force(welcome_message)
  force(theme); force(dark_mode)
  force(show_timestamps)
  requested_concurrency <- .normalize_max_concurrent_runs(max_concurrent_runs)
  effective_concurrency <- .effective_max_concurrent_runs(handler, requested_concurrency)
  session  <- shiny::getDefaultReactiveDomain()
  input_id <- paste0(id, "_input")
  session_token <- tryCatch(as.character(session$token %||% "")[[1L]], error = function(e) "")
  if (!nzchar(session_token)) {
    session_token <- sub("^<environment: (.*)>$", "\\1", format(session))
  }
  ui_owner <- paste0(input_id, ":", session_token)
  handler_attach_ui_owner <- attr(handler, "attach_ui_owner")
  handler_detach_ui_owner <- attr(handler, "detach_ui_owner")
  # Plan 203: a Background Job keeps a running reply when the page goes away
  # (Viewer cleared, page reloaded); only Stop or Quit end it. Needs a handler
  # that supports it; otherwise closing the page cancels as before.
  keep_runs_on_disconnect <- isTRUE(keep_runs_on_disconnect) &&
    isTRUE(attr(handler, "keep_runs_on_disconnect")) &&
    is.function(handler_detach_ui_owner) &&
    "keep_active" %in% names(formals(handler_detach_ui_owner))
  handler_adopt_pending_approval <- attr(handler, "adopt_pending_approval")
  handler_cancel_kept_turn <- attr(handler, "cancel_kept_turn")
  handler_thread_running <- attr(handler, "thread_running")
  handler_thread_background_turn <- attr(handler, "thread_background_turn")
  # LOCAL-018: background shell output tails, read on request.
  handler_task_output <- attr(handler, "task_output")

  diagnostics_service <- attr(handler, "diagnostics_service")
  if (!is.list(diagnostics_service) ||
      !all(c("emit", "ingest_frontend_batch", "bind_session", "snapshot") %in% names(diagnostics_service))) {
    diagnostics_service <- NULL
  }
  diagnostics_owned <- is.null(diagnostics_service)
  diagnostics_config <- if (diagnostics_owned) {
    .normalize_diagnostics_config(diagnostics)
  } else {
    .normalize_diagnostics_config(TRUE, sample_uniform = function() 0)
  }
  diagnostics_context <- NULL
  diagnostics_writer <- NULL
  diagnostics_active <- FALSE
  diagnostics_closing <- FALSE
  diagnostics_unbind <- NULL
  telemetry_observer <- NULL
  if (!diagnostics_owned) {
    diagnostics_active <- identical(
      tryCatch(diagnostics_service$snapshot()$state, error = function(error) "failed"),
      "started"
    )
    if (diagnostics_active) {
      diagnostics_unbind <- tryCatch(diagnostics_service$bind_session(), error = function(error) NULL)
      diagnostics_writer <- list(
        write_event = function(source, event, metrics = list(), ...) {
          diagnostics_service$emit(event, metrics)
        },
        ingest_frontend_batch = diagnostics_service$ingest_frontend_batch,
        stop_timer = function() TRUE,
        close = function() TRUE,
        snapshot = diagnostics_service$snapshot
      )
    }
  } else if (isTRUE(diagnostics_config$enabled)) {
    started <- .start_diagnostics_writer(diagnostics_config)
    diagnostics_context <- started$context
    diagnostics_writer <- started$writer
    diagnostics_active <- identical(started$state, "started")
  }
  diagnostics_emit <- function(event, metrics = list(), thread_id = NULL,
                               run_id = NULL, source = "backend",
                               flush_now = FALSE) {
    if (!diagnostics_active || diagnostics_closing || is.null(diagnostics_writer)) {
      return(invisible(FALSE))
    }
    tryCatch(
      diagnostics_writer$write_event(
        source, event, metrics,
        thread_id = thread_id, run_id = run_id, flush_now = flush_now
      ),
      error = function(error) FALSE
    )
  }
  if (diagnostics_active && diagnostics_owned) {
    diagnostics_emit("diagnostics_start", list(success = TRUE))
  }

  lazy_tool_results <- .new_lazy_tool_result_store()
  # OPT-005 (Plan 179): large arguments and html/table/image results are fetched
  # whole on demand; separate quota and larger chunks than progressive results.
  lazy_full_threshold <- suppressWarnings(as.numeric(getOption(
    "shinyAssistantUI.lazy_tool_full_threshold_bytes", 64 * 1024
  ))[[1L]])
  if (!is.finite(lazy_full_threshold) || lazy_full_threshold < 1) lazy_full_threshold <- 64 * 1024
  lazy_tool_full <- .new_lazy_tool_result_store(
    root = tempfile("shinyAssistantUI-tool-full-"), prefix = "full-",
    threshold_bytes = lazy_full_threshold, chunk_bytes = 256 * 1024
  )
  lazy_store_for_handle <- function(handle) {
    if (startsWith(handle, "full-")) lazy_tool_full else lazy_tool_results
  }
  tool_delta_bytes <- new.env(parent = emptyenv())
  tool_result_annotations <- new.env(parent = emptyenv())
  tool_result_key <- function(thread_id, tool_call_id) {
    paste0(thread_id, "\u001f", tool_call_id)
  }
  prepare_lazy_history_results <- function(messages, thread_id) {
    if (!is.list(messages) || !is.character(thread_id) || length(thread_id) != 1L ||
        is.na(thread_id) || !nzchar(thread_id)) return(messages)
    for (message_index in seq_along(messages)) {
      message <- messages[[message_index]]
      if (!is.list(message) || !is.list(message$content)) next
      for (part_index in seq_along(message$content)) {
        part <- message$content[[part_index]]
        if (!is.list(part)) next
        message$content[[part_index]] <- .prepare_lazy_tool_part(
          part, thread_id, input_id, lazy_tool_results, lazy_tool_full
        )
      }
      messages[[message_index]] <- message
    }
    messages
  }
  normalize_continuation_kind <- function(value) {
    valid <- c("tool-postlude", "generic", "minimal")
    if (is.null(value) || length(value) != 1L || is.na(value[[1L]])) return(NULL)
    value <- as.character(value[[1L]])
    if (value %in% valid) value else NULL
  }

  # dark_mode 归一化:TRUE/FALSE/"auto"
  if (is.logical(dark_mode)) dark_mode <- isTRUE(dark_mode)
  else if (!identical(dark_mode, "auto"))
    stop("`dark_mode` must be TRUE, FALSE, or \"auto\".")
  # OPT-018 (Plan 186): the built-in dark palette is incomplete (unreadable composer
  # and tool results), so dark is temporarily disabled: TRUE and "auto" render light.
  dark_mode <- .aui_resolve_dark_mode(dark_mode)

  config <- list(
    show_thread_list = show_thread_list,
    persistence      = persistence,
    suggestions      = suggestions,
    commands         = commands,
    tools            = tools,
    action_items     = action_items,
    code_theme       = code_theme,
    dark_mode        = dark_mode,
    show_timestamps  = show_timestamps,
    feedback_enabled = is.function(on_feedback),
    modal            = modal,
    workspace_mode   = isTRUE(workspace_mode),
    run_state_protocol = 1L,
    max_concurrent_runs = effective_concurrency
  )
  normalized_theme <- .normalize_theme(theme)
  if (!is.null(.ui_addons))       config$addons           <- .ui_addons
  config$a2ui <- list(
      transportVersion = 1L,
      protocolVersion = "v0.9",
      wireVersions = list("v0.9.1", "v0.9"),
      mimeType = "application/a2ui+json",
      supportedCatalogIds = list("urn:shinyassistantui:a2ui:catalog:v1"),
      acceptedCatalogIds = list(
        "urn:shinyassistantui:a2ui:catalog:v1",
        "https://a2ui.org/specification/v0_9_1/catalogs/basic/catalog.json",
        "https://a2ui.org/specification/v0_9/catalogs/basic/catalog.json"
      ),
      supportedComponents = as.list(c(
        "Text", "Image", "Icon", "Row", "Column", "List", "Card", "Divider",
        "Button", "TextField", "CheckBox", "ChoicePicker", "DateTimeInput", "Slider"
      )),
      supportedLocalFunctions = list("openUrl"),
      validationChecks = FALSE,
      sendDataModel = FALSE,
      schemaVersion = 1L,
      experimental = TRUE
    )
  if (!is.null(normalized_theme))  config$theme            <- normalized_theme
  if (!is.null(strings))          config$strings          <- strings
  if (!is.null(warming_label))    config$warming_label    <- as.character(warming_label)[[1L]]
  if (!is.null(welcome_message))  config$welcome_message  <- as.character(welcome_message)[[1L]]
  if (!is.null(assistant_avatar)) config$assistant_avatar <- assistant_avatar
  if (!is.null(.ui_capabilities)) config$ui_capabilities  <- .ui_capabilities
  # 工作目录选择器（addin）：初始目录 + 是否有原生目录选择弹窗（RStudio）。
  if (!is.null(working_dir)) {
    config$working_dir   <- as.character(working_dir)[[1L]]
    config$native_picker <- isTRUE(native_picker)
    if (!is.null(git_branch) && length(git_branch) &&
        !is.na(git_branch[[1L]]) && nzchar(as.character(git_branch[[1L]]))) {
      config$git_branch <- as.character(git_branch[[1L]])
    }
  }
  # 工作目录收藏夹初始列表（addin）。
  if (!is.null(projects)) config$projects <- as.list(as.character(projects))
  # Files 面板跟随开关初始态（addin/RStudio；NULL = 不显示该开关）。
  if (!is.null(files_pane_follow)) config$files_pane_follow <- isTRUE(files_pane_follow)
  # 角度 B:自动批准 run_r 开关(仅当能力存在,即 on_toggle_auto_run 提供时暴露)。
  if (!is.null(auto_run)) config$auto_run <- isTRUE(auto_run)
  # Settings 偏好(Plan 45):新会话默认权限模式 + 危险模式可见性(隐藏 Bypass/YOLO)。
  # 仅当 addin 提供对应回调时暴露(非 addin 用法 config 不含 → 前端行为不变)。
  if (!is.null(default_permission_mode))
    config$default_permission_mode <- as.character(default_permission_mode)[[1L]]
  if (!is.null(mode_visibility))
    config$mode_visibility <- list(
      showBypass = isTRUE(mode_visibility$showBypass %||% mode_visibility$show_bypass),
      showYolo   = isTRUE(mode_visibility$showYolo   %||% mode_visibility$show_yolo)
    )
  # Plan 45:输入框高度预设(comfortable/compact)。
  if (!is.null(composer_density))
    config$composer_density <- as.character(composer_density)[[1L]]
  # Plan 89: Small/Medium/Default assistant + tool typography. Keep legacy
  # `medium` as Default and normalize old `large` to Default.
  if (!is.null(assistant_text_size)) {
    normalized_text_size <- .normalize_assistant_text_size(assistant_text_size)
    if (is.null(normalized_text_size)) {
      stop(
        "`assistant_text_size` must be \"small\", \"compact\" (Medium), or \"medium\" (Default).",
        call. = FALSE
      )
    }
    config$assistant_text_size <- normalized_text_size
  }
  # Plan 45:run_r MCP 开关(仅当 run_r 可用,即 on_toggle_run_r 提供时暴露)。
  if (!is.null(run_r_enabled)) config$run_r_enabled <- isTRUE(run_r_enabled)
  # Addin-only RStudio marker preference. NULL means the host has no capability.
  if (!is.null(show_claude_edits_in_rstudio))
    config$show_claude_edits_in_rstudio <- isTRUE(show_claude_edits_in_rstudio)
  # 对话内容最大宽度(Plan 23)。NULL = 满宽(默认,像 CLI/VS Code);传 CSS 长度(如
  # "44rem"/"800px")= 居中限宽。前端缺省解析为 "none"(满宽)。
  if (!is.null(thread_max_width)) {
    config$thread_max_width <- as.character(thread_max_width)[[1L]]
  }
  # Token 用量显示(Plan 33,opt-in)。context_window 由调用方按模型给(Claude 200k 等)。
  if (isTRUE(show_usage) && !is.null(context_window)) {
    config$show_usage     <- TRUE
    config$context_window <- as.integer(context_window)[[1L]]
    config$usage_style    <- match.arg(usage_style)
  }
  # LaTeX 数学(Plan 34,opt-in)。开启后前端加载 KaTeX CSS(CDN)并启用 remark-math/rehype-katex。
  if (isTRUE(latex)) config$latex <- TRUE
  # R console 交互（addin/RStudio）：提供 on_run_in_console 时,前端在 R 代码块上显示"Run in Console"。
  if (is.function(on_run_in_console)) config$console_run <- TRUE
  if (is.function(on_open_file)) {
    config$file_open <- TRUE
    config$file_open_protocol <- 1L
    config$file_reference_protocol <- 1L
    # 0.5.8.9046: folder references, when the Files pane or the Project tab can show them.
    if (dir_references) config$dir_reference <- TRUE
  }
  # 0.5.8.9041: images in the Files preview offer "Show in Files pane" instead of an editor.
  if (is.function(on_reveal_file)) config$file_reveal <- TRUE
  # 0.5.8.9003: the Files tab of the inspector reads file content through this reader.
  if (is.function(file_preview_reader)) config$file_preview_protocol <- .file_preview_config(file_preview_reader)
  # 0.5.8.9050: the eye on a folder reference lists the folder in the Files tab
  # (op = "list" on the file-preview channel, `.dir_list_read()`).
  dir_listing <- isTRUE(config$dir_reference) && is.function(file_preview_reader)
  if (dir_listing) config$dir_list_protocol <- 1L
  # 0.5.9.9014: RTF / DOCX / DOC / PDF views in the Files tab (op = "document").
  documents_on <- document_preview && is.function(file_preview_reader)
  if (documents_on) {
    pdfjs <- .document_pdfjs_config()
    config$document_preview <- c(list(protocol = 1L), if (!is.null(pdfjs)) list(pdfjs = pdfjs))
  }
  # 0.5.9.9016: HTML files are served from their folder (R/html-preview.R).
  if (html_preview && is.function(file_preview_reader)) config$html_preview <- list(protocol = 1L)
  # 0.5.8.9011: the Project tab lists project folders; it previews through the Files tab.
  config$project_tree_protocol <- .project_tree_config(project_tree_reader, file_preview_reader)
  # 0.5.8.9042: the page waits for `<id>:delete-session-result` before removing
  # a deleted conversation (the delete may take seconds off the main loop).
  if (is.function(on_delete_session)) config$delete_session_protocol <- 1L
  # 0.5.8.9020: files changed by commands (Bash) in a turn, checked with git once.
  config$turn_files_protocol <- .turn_files_config(turn_files_checker)
  if (is.function(handler_task_output)) config$task_output_protocol <- 1L
  if (diagnostics_active) {
    config$diagnostics <- list(
      version = 2L,
      enabled = TRUE,
      schema = 1L,
      batchMax = diagnostics_config$frontend_batch_max,
      queueMax = diagnostics_config$frontend_queue_max,
      batchMaxBytes = diagnostics_config$frontend_batch_max_bytes,
      eventMaxBytes = diagnostics_config$event_max_bytes
    )
  }

  session$output[[id]] <- renderAssistantUI(
    config   = config,
    outputId = id
  )

  if (diagnostics_active) {
    telemetry_observer <- shiny::observeEvent(
      session$input[[paste0(input_id, "_telemetry")]],
      {
        if (diagnostics_closing) return()
        batch <- session$input[[paste0(input_id, "_telemetry")]]
        tryCatch(
          diagnostics_writer$ingest_frontend_batch(batch),
          error = function(error) FALSE
        )
      },
      ignoreNULL = TRUE,
      ignoreInit = TRUE
    )
  }

  # 每线程 active run ID：取消只能触碰与请求 runId 匹配的当前 owner。
  active_run_ids <- new.env(parent = emptyenv())
  # 每线程 cancel 标志（仅当前 active run 可读写）。
  cancel_flags <- new.env(parent = emptyenv())
  # 每线程注册的 cancel 函数（仅当前 active run 可调用）。
  cancel_fns <- new.env(parent = emptyenv())
  # Run-scoped project snapshots keep cancellation refreshes correlated even if
  # the visible workspace changes while a run is settling.
  run_projects <- new.env(parent = emptyenv())
  a2ui_transport <- .new_a2ui_transport(
    session, input_id, ui_owner, a2ui_action_handler
  )
  forget_run_project <- function(run_id) {
    if (!is.null(run_id) && exists(run_id, envir = run_projects, inherits = FALSE)) {
      rm(list = run_id, envir = run_projects)
    }
    invisible(NULL)
  }
  run_scheduler <- NULL
  cancel_warmup <- function(thread_id) invisible(FALSE)
  run_states <- new.env(parent = emptyenv())
  # 0.5.9.9003: submit time per run id, for the `send_timing` queuedMs.
  run_submitted_at <- new.env(parent = emptyenv())
  terminal_run_phases <- c("complete", "error", "cancelled")
  send_run_state <- function(thread_id, run_id, phase, queue_position = NULL,
                             stage = NULL) {
    if (is.null(run_id) || !nzchar(run_id %||% "")) return(invisible(FALSE))
    previous <- get0(run_id, envir = run_states, inherits = FALSE)
    if (!is.null(previous) && previous$phase %in% terminal_run_phases) {
      return(invisible(FALSE))
    }
    if (!is.null(previous) && identical(previous$phase, "running") &&
        phase %in% c("queued", "connecting")) {
      return(invisible(FALSE))
    }
    if (!is.null(previous) && identical(previous$stage, "finalizing") &&
        identical(stage, "streaming")) {
      return(invisible(FALSE))
    }
    normalized_queue <- if (is.null(queue_position)) NULL else as.integer(queue_position)
    if (!is.null(previous) && identical(previous$phase, phase) &&
        identical(previous$stage, stage) &&
        identical(previous$queue_position, normalized_queue)) {
      return(invisible(TRUE))
    }
    assign(run_id, list(
      thread_id = thread_id, phase = phase, stage = stage,
      queue_position = normalized_queue
    ), envir = run_states)
    payload <- list(threadId = thread_id, runId = run_id, phase = phase)
    if (!is.null(stage)) payload$stage <- stage
    if (!is.null(normalized_queue)) payload$queuePosition <- normalized_queue
    session$sendCustomMessage(paste0(input_id, ":run-state"), payload)
    invisible(TRUE)
  }

  refresh_git_branch <- function(project = NULL) {
    if (!is.function(git_branch_provider)) return(invisible(FALSE))
    target <- project %||% working_dir
    if (is.null(target) || !length(target) || is.na(target[[1L]]) ||
        !nzchar(as.character(target[[1L]]))) return(invisible(FALSE))
    target <- as.character(target[[1L]])
    branch <- tryCatch(
      .call_compatible_callback(git_branch_provider, list(project = target)),
      error = function(e) NULL
    )
    if (!is.null(branch) && length(branch) && !is.na(branch[[1L]]) &&
        nzchar(as.character(branch[[1L]]))) branch <- as.character(branch[[1L]])
    else branch <- NULL
    session$sendCustomMessage(
      paste0(input_id, ":git-branch"),
      list(project = target, branch = branch)
    )
    invisible(TRUE)
  }

  # ── 消息回调工厂（按 thread_id 构建，消息携带 threadId 供 JS 路由）──────────
  # 旧版：静态回调，所有 thread 共用一个 callbacks slot，切 thread 时旧 handler
  # 的 onDone 会错误清掉新 thread 的 running 状态，旧消息也可能串入新 thread。
  # 新版：每次 ExtendedTask 启动时动态构建，消息携带 threadId，JS 按 threadId 路由。
  make_callbacks <- function(thread_id, run_id = NULL, project = NULL, queued_ms = 0) {
    # 任务 D：per-run 编辑揭示 tracker——run 结束只揭示最近一次成功编辑的文件。
    edit_reveal <- .new_edit_reveal_tracker()
    settled <- FALSE
    mark_running <- function() {
      if (settled) return(invisible(FALSE))
      send_run_state(thread_id, run_id, "running", stage = "streaming")
    }
    settle_run <- function(phase) {
      if (settled) return(invisible(FALSE))
      accepted <- send_run_state(thread_id, run_id, phase)
      settled <<- TRUE
      invisible(accepted)
    }
    on_diagnostics <- function(event, metrics = list()) {
      # 0.5.9.9003: the handler cannot see the scheduler queue; fill it in here.
      if (identical(event, "send_timing") && "queuedMs" %in% names(metrics)) {
        metrics$queuedMs <- queued_ms
      }
      diagnostics_emit(event, metrics, thread_id = thread_id, run_id = run_id)
    }
    # Global observations use the sink identity, not the per-run wrapper identity.
    attr(on_diagnostics, "diagnostics_sink") <- if (!diagnostics_owned) {
      diagnostics_service$emit
    } else {
      diagnostics_writer$write_event
    }
    list(
      on_diagnostics = on_diagnostics,
      on_run_phase = function(stage) {
        if (settled) return(invisible(FALSE))
        phase <- if (stage %in% c("streaming", "finalizing")) "running" else "connecting"
        send_run_state(thread_id, run_id, phase, stage = stage)
      },
      on_chunk = function(text) {
        mark_running()
        session$sendCustomMessage(paste0(input_id, ":chunk"),
                                  list(text = text, threadId = thread_id))
      },
      on_done = function(suggestions = list()) {
        if (!settle_run("complete")) return(invisible(NULL))
        diagnostics_emit("turn_done", list(success = TRUE), thread_id, run_id)
        refresh_git_branch(project)
        forget_run_project(run_id)
        reveal_path <- edit_reveal$flush()
        # 本轮所有成功编辑 → on_edits。始终 take 以清空累积；callback 显式
        # 返回 FALSE 时，host 选择隐藏整套 IDE edit presentation（markers + 自动 reveal）。
        run_edits <- edit_reveal$take_edits()
        reveal_edits <- TRUE
        if (!is.null(on_edits) && length(run_edits)) {
          edit_result <- tryCatch(.call_compatible_callback(on_edits, list(
            edits = run_edits,
            thread_id = thread_id,
            project = project
          )), error = function(e) NULL)
          if (identical(edit_result, FALSE)) reveal_edits <- FALSE
        }
        if (isTRUE(reveal_edits) && !is.null(on_open_file) && !is.null(reveal_path)) {
          tryCatch(.call_compatible_callback(on_open_file, list(
            path = reveal_path,
            line = NULL,
            thread_id = thread_id,
            project = project,
            focus = FALSE
          )), error = function(e) NULL)
        }
        session$sendCustomMessage(paste0(input_id, ":done"),
                                  list(suggestions = suggestions, threadId = thread_id,
                                       runId = run_id))
      },
      # Plan 48B: handler 可随时推送 follow-up 建议(不必等 on_done),渲染在最新回复下方。
      # suggestions = 字符列表 或 list(list(prompt=, text=))；前端归一化。
      on_suggestions = function(suggestions = list()) {
        session$sendCustomMessage(paste0(input_id, ":suggestions"),
                                  list(suggestions = suggestions, threadId = thread_id))
      },
      on_error_fn = function(msg) {
        if (!settle_run("error")) return(invisible(NULL))
        diagnostics_emit(
          "turn_error", list(success = FALSE, reason_category = "closed"),
          thread_id, run_id
        )
        refresh_git_branch(project)
        forget_run_project(run_id)
        session$sendCustomMessage(paste0(input_id, ":error"),
                                  list(message = msg, threadId = thread_id,
                                       runId = run_id))
      },
      on_auto_continue = function(notice, prompt, kind = NULL) {
        payload <- list(
          notice = notice, prompt = prompt, threadId = thread_id,
          runId = run_id
        )
        kind <- normalize_continuation_kind(kind)
        if (!is.null(kind)) payload$kind <- kind
        session$sendCustomMessage(
          paste0(input_id, ":auto-continue"),
          payload
        )
      },
      on_tool_call = function(tool_call_id, tool_name, args = list(), annotations = list()) {
        mark_running()
        # 注入 inputId，使前端审批 UI 能定位到本 widget 实例的 approval handler
        # （多 widget 同页时模块级单例会串台，靠 inputId 路由隔离）。
        annotations$inputId <- input_id
        annotations$threadId <- thread_id
        assign(
          tool_result_key(thread_id, tool_call_id),
          annotations,
          envir = tool_result_annotations
        )
        # Edit 工具：算 old_string 在文件里的真实起始行 → 前端 diff 显示真实行号(非从 1)。
        # 仅单个 Edit;MultiEdit 多段不同起始行,暂不注入(前端退回 1-based)。
        if (identical(tool_name, "Edit") && is.null(annotations$diffStartLine)) {
          sl <- tryCatch(
            .tool_edit_start_line(
              args$file_path, args$old_string, project %||% working_dir
            ),
            error = function(e) NULL
          )
          if (!is.null(sl)) annotations$diffStartLine <- sl
        }
        metadata_recorder <- attr(handler, "record_tool_metadata")
        if (is.function(metadata_recorder)) {
          tryCatch(
            .call_compatible_callback(metadata_recorder, list(
              tool_call_id = tool_call_id,
              tool_name = tool_name,
              annotations = annotations,
              thread_id = thread_id,
              project = project %||% working_dir
            )),
            error = function(e) NULL
          )
        }
        edit_reveal$note_call(tool_call_id, tool_name, args)
        args_text <- as.character(jsonlite::toJSON(args, auto_unbox = TRUE, pretty = FALSE))
        delta_key <- tool_result_key(thread_id, tool_call_id)
        if (exists(delta_key, envir = tool_delta_bytes, inherits = FALSE)) {
          rm(list = delta_key, envir = tool_delta_bytes)
        }
        # OPT-005: everything above (metadata, diff start line, edit reveal) used the
        # complete args; the browser gets a bounded preview plus a lazy descriptor.
        lazy_args <- if (is.list(args) && !.lazy_tool_args_exempt(tool_name)) .lazy_tool_args_part(
          args, args_text, lazy_tool_full, thread_id, tool_call_id
        ) else NULL
        ui_args <- args
        if (!is.null(lazy_args)) {
          ui_args <- lazy_args$args
          args_text <- lazy_args$argsText
          annotations$lazyArgs <- lazy_args$descriptor
        }
        session$sendCustomMessage(
          paste0(input_id, ":tool-call"),
          list(
            toolCallId  = tool_call_id,
            toolName    = tool_name,
            args        = ui_args,
            argsText    = args_text,
            annotations = annotations,
            threadId    = thread_id
          )
        )
      },
      on_tool_call_start = function(tool_call_id, tool_name, annotations = list()) {
        mark_running()
        annotations$inputId <- input_id
        annotations$threadId <- thread_id
        assign(
          tool_result_key(thread_id, tool_call_id),
          annotations,
          envir = tool_result_annotations
        )
        session$sendCustomMessage(
          paste0(input_id, ":tool-call-start"),
          list(
            toolCallId  = tool_call_id,
            toolName    = tool_name,
            annotations = annotations,
            threadId    = thread_id
          )
        )
      },
      on_tool_call_delta = function(tool_call_id, delta) {
        mark_running()
        # OPT-005: stop forwarding input_json_delta once the streamed preview reaches
        # the lazy threshold; the final tool-call replaces it with preview + descriptor.
        delta_key <- tool_result_key(thread_id, tool_call_id)
        sent <- get0(delta_key, envir = tool_delta_bytes, inherits = FALSE) %||% 0
        if (sent > lazy_full_threshold) return(invisible(NULL))
        delta_bytes <- if (is.character(delta) && length(delta) == 1L && !is.na(delta)) {
          nchar(delta, type = "bytes")
        } else 0
        assign(delta_key, sent + delta_bytes, envir = tool_delta_bytes)
        session$sendCustomMessage(
          paste0(input_id, ":tool-call-delta"),
          list(toolCallId = tool_call_id, delta = delta, threadId = thread_id)
        )
      },
      on_tool_result = function(tool_call_id, result, is_error = FALSE) {
        mark_running()
        edit_reveal$note_result(tool_call_id, is_error)
        annotation_key <- tool_result_key(thread_id, tool_call_id)
        annotations <- get0(annotation_key, envir = tool_result_annotations, inherits = FALSE)
        if (exists(annotation_key, envir = tool_result_annotations, inherits = FALSE)) {
          rm(list = annotation_key, envir = tool_result_annotations)
        }
        result_type <- as.character(annotations$resultType %||% "auto")[[1L]]
        progressive_type <- !(result_type %in% c("html", "image", "file", "table"))
        source_bytes <- tryCatch(
          .claude_tool_result_source_bytes(result),
          error = function(e) NA_real_
        )
        ui_result <- tryCatch(
          .claude_ui_tool_result(result),
          error = function(e) "[UI preview unavailable because the tool result could not be bounded safely.]"
        )
        descriptor <- if (progressive_type) {
          tryCatch(
            lazy_tool_results$put(
              ui_result, thread_id, tool_call_id, source_bytes = source_bytes
            ),
            error = function(e) NULL
          )
        } else .lazy_tool_full_result(
          ui_result, result_type, lazy_tool_full, thread_id, tool_call_id,
          source_bytes = source_bytes
        )
        session$sendCustomMessage(
          paste0(input_id, ":tool-result"),
          list(
            toolCallId = tool_call_id,
            result = descriptor %||% ui_result,
            isError = is_error,
            threadId = thread_id
          )
        )
      },
      on_thinking = function(text) {
        mark_running()
        session$sendCustomMessage(paste0(input_id, ":thinking"),
                                  list(text = text, threadId = thread_id))
      },
      on_source = function(url, title = NULL, id = NULL) {
        mark_running()
        session$sendCustomMessage(paste0(input_id, ":source"),
                                  list(url = url, title = title, id = id, threadId = thread_id))
      },
      on_image = function(image) {
        mark_running()
        session$sendCustomMessage(paste0(input_id, ":image"),
                                  list(image = image, threadId = thread_id))
      },
      # Plan 47 A0 — Data UI:把一个具名数据事件下发为当前 assistant 消息的一个
      # `data-<name>` part(前端 DATA_UI_BY_NAME[name] 渲染)。`data` 为任意 R 列表
      # (经 Shiny 序列化);表格/流程图用 gui_table()/gui_flow() 构造更省心。
      on_data_ui = function(name, data = NULL) {
        mark_running()
        session$sendCustomMessage(paste0(input_id, ":data-ui"),
                                  list(name = name, data = data, threadId = thread_id))
      },
      # Plan 47 A1 — Generative-UI primitive:下发一个 {root:{component,props,children}} 布局
      # spec 为当前消息的 generative-ui part(前端用 shinyAllowlist 渲染,未知组件走 Fallback)。
      on_generative_ui = function(spec) {
        mark_running()
        session$sendCustomMessage(paste0(input_id, ":generative-ui"),
                                  list(spec = spec, threadId = thread_id))
      },
      on_a2ui = function(operations, event_id = NULL, sequence = NULL) {
        mark_running()
        a2ui_transport$send(
          thread_id, run_id, operations,
          event_id = event_id, sequence = sequence
        )
      },
      on_ag_ui_activity = function(event, event_id = NULL, sequence = NULL) {
        mark_running()
        a2ui_transport$send_activity(
          thread_id, run_id, event,
          event_id = event_id, sequence = sequence,
          allow_new_surfaces = identical(
            get0(thread_id, envir = active_run_ids, inherits = FALSE), run_id
          )
        )
      },
      on_artifact = function(id, title, content, type = "markdown", lang = NULL) {
        mark_running()
        session$sendCustomMessage(paste0(input_id, ":artifact"),
                                  list(id = id, title = title, type = type,
                                       content = content, lang = lang, threadId = thread_id))
      },
      # ── ClaudeAgentSDK 能力对齐 ────────────────────────────────────────────
      # Persistent/proactive SDK events are not owned by the foreground run.
      # Keep these closures alive after the handler returns, but never mutate run
      # state: the browser reconciles the full transcript independently.
      on_proactive_messages = function(messages, revision, after_run_id = NULL) {
        # OPT-012: a bounded tail of a huge transcript carries the loader
        # cursor for its older units; full snapshots carry none.
        history_page <- attr(messages, "history_page", exact = TRUE)
        attr(messages, "history_page") <- NULL
        messages <- prepare_lazy_history_results(messages, thread_id)
        payload <- list(
          version = 1L,
          operation = "replace",
          threadId = thread_id,
          revision = as.integer(revision),
          afterRunId = after_run_id,
          messages = messages
        )
        if (is.list(history_page) && isTRUE(history_page$has_more) &&
            is.character(history_page$cursor) && length(history_page$cursor) == 1L &&
            !is.na(history_page$cursor) && nzchar(history_page$cursor)) {
          payload$cursor <- history_page$cursor
          payload$hasMore <- TRUE
        }
        session$sendCustomMessage(paste0(input_id, ":proactive-messages"), payload)
        # 0.5.9.9002: one diagnostics row per snapshot sent (the page records
        # whether it showed it); thread hash and count only.
        diagnostics_emit("history_snapshot", .history_snapshot_metrics(
          "backend", "sent", thread_id, length(messages)
        ), thread_id)
      },
      on_proactive_task = function(task_id, kind, description = NULL, status = NULL,
                                   tool_name = NULL, summary = NULL, ...) {
        session$sendCustomMessage(
          paste0(input_id, ":task"),
          .task_message_payload(task_id, kind, description, status, tool_name, summary,
                                thread_id, run_id = NULL, ...)
        )
      },
      on_proactive_rate_limit = function(status = NULL, resets_at = NULL,
                                         utilization = NULL, type = NULL) {
        session$sendCustomMessage(
          paste0(input_id, ":rate-limit"),
          list(status = status, resetsAt = resets_at, utilization = utilization,
               type = type, threadId = thread_id)
        )
      },
      on_proactive_status = function(status, text = NULL) {
        session$sendCustomMessage(
          paste0(input_id, ":status"),
          list(status = status, text = text, threadId = thread_id)
        )
      },
      # 0.5.9.9008: permission requests waiting behind the shown approval card
      # (lightweight entries: requestId, toolCallId, toolName, agentId, agentLabel).
      on_approval_queue = function(entries = list()) {
        session$sendCustomMessage(
          paste0(input_id, ":approval-queue"),
          list(threadId = thread_id, entries = unname(as.list(entries %||% list())))
        )
      },
      # 0.5.9.9009: a turn the CLI started by itself runs (TRUE) or ended (FALSE).
      on_background_run = function(running = FALSE) {
        session$sendCustomMessage(
          paste0(input_id, ":background-run"),
          list(threadId = thread_id, running = isTRUE(running), source = "cli")
        )
      },
      # #1 成本/用量:ResultMessage 的 total_cost_usd / tokens / turns / duration。
      # 0.5.8.9021: optional input / cache-read / cache-write split of `tokens`
      # (inputTokens, cacheReadTokens, cacheWriteTokens; omitted when unknown).
      on_usage = function(cost_usd = NULL, tokens = NULL, context_tokens = NULL, turns = NULL,
                          duration_ms = NULL, model = NULL, context_window = NULL,
                          input_tokens = NULL, cache_read_tokens = NULL,
                          cache_write_tokens = NULL) {
        payload <- list(costUsd = cost_usd, tokens = tokens,
                        contextTokens = context_tokens, turns = turns,
                        durationMs = duration_ms, model = model,
                        contextWindow = context_window,
                        threadId = thread_id)
        split <- list(inputTokens = input_tokens, cacheReadTokens = cache_read_tokens,
                      cacheWriteTokens = cache_write_tokens)
        split <- Filter(Negate(is.null), split)
        if (length(split)) payload <- c(payload, split)
        session$sendCustomMessage(paste0(input_id, ":usage"), payload)
      },
      # #2 子agent/Task 进度:kind = "started" | "progress" | "notification"。
      on_task = function(task_id, kind, description = NULL, status = NULL,
                         tool_name = NULL, summary = NULL, ...) {
        session$sendCustomMessage(
          paste0(input_id, ":task"),
          .task_message_payload(task_id, kind, description, status, tool_name, summary,
                                thread_id, run_id = run_id, ...)
        )
      },
      # #3 限流告警。
      on_rate_limit = function(status = NULL, resets_at = NULL, utilization = NULL, type = NULL) {
        session$sendCustomMessage(paste0(input_id, ":rate-limit"),
                                  list(status = status, resetsAt = resets_at,
                                       utilization = utilization, type = type,
                                       threadId = thread_id))
      },
      # #4 系统状态行:subtype = status/thinking_tokens/init 等。
      on_status = function(status, text = NULL) {
        session$sendCustomMessage(paste0(input_id, ":status"),
                                  list(status = status, text = text, threadId = thread_id))
      },
      # #5 命令自动发现:get_server_info() 拉到的 CLI slash 命令 + output styles。
      # 0.5.8.9019: `models` (optional) = the CLI's model list as picker options
      # (value/label/description); omitted when the backend has none to offer.
      on_commands = function(commands = list(), output_styles = list(), models = NULL) {
        payload <- list(commands = commands, outputStyles = output_styles,
                        threadId = thread_id)
        if (length(models)) payload$models <- models
        session$sendCustomMessage(paste0(input_id, ":server-commands"), payload)
      },
      # 每线程冷启动指示:client 首次连接(spawn CLI 子进程)期间 active=TRUE。
      on_warming = function(active, resuming = FALSE) {
        if (isTRUE(active)) {
          send_run_state(thread_id, run_id, "connecting", stage = "cold-connect")
        }
        session$sendCustomMessage(paste0(input_id, ":warming"),
                                  list(active = isTRUE(active), resuming = isTRUE(resuming),
                                       threadId = thread_id))
      },
      # Agent 共享状态(Plan 36):handler 调 on_state(list) 推送任意 per-thread 状态快照,
      # 前端 useShinyAgentState() 订阅。
      on_state = function(state) {
        session$sendCustomMessage(paste0(input_id, ":state-snapshot"),
                                  list(state = state, threadId = thread_id))
      }
    )
  }

  # Deferred explicit submissions reserve their IDE context immediately. The
  # browser stores only an opaque submission id; file and selection text remain
  # on the R side and are consumed exactly once.
  reserved_ide_contexts <- new.env(parent = emptyenv())
  if (is.function(ide_context_provider)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_reserve_submission")]], {
      msg <- session$input[[paste0(input_id, "_reserve_submission")]]
      submission_id <- as.character(msg$submissionId %||% "")
      if (!nzchar(submission_id)) return()
      assign(
        submission_id,
        .read_ide_context(
          ide_context_provider,
          selection_visible = !identical(msg$selectionVisible, FALSE),
          thread_id = msg$threadId,
          project = msg$project
        ),
        envir = reserved_ide_contexts
      )
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  shiny::observeEvent(session$input[[paste0(input_id, "_cancel_reserved_submissions")]], {
    msg <- session$input[[paste0(input_id, "_cancel_reserved_submissions")]]
    ids <- as.character(msg$submissionIds %||% character())
    ids <- intersect(ids[nzchar(ids)], ls(reserved_ide_contexts, all.names = TRUE))
    if (length(ids)) rm(list = ids, envir = reserved_ide_contexts)
  }, ignoreNULL = TRUE, ignoreInit = TRUE)

  # ── IDE context / workspace mention RPC ─────────────────────────────────────
  # Preview responses contain metadata only. The selection body is sampled again
  # at submit time and is never round-tripped through the browser.
  if (is.function(ide_context_provider)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_ide_context_refresh")]], {
      msg <- session$input[[paste0(input_id, "_ide_context_refresh")]]
      if (is.null(msg)) return()
      context <- .read_ide_context(
        ide_context_provider,
        selection_visible = TRUE,
        thread_id = msg$threadId,
        project = msg$project
      )
      payload <- .ide_context_metadata(context) %||% list()
      payload$requestId <- msg$requestId
      payload$threadId <- msg$threadId
      session$sendCustomMessage(paste0(input_id, ":ide-context"), payload)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # 工作目录选择器：UI 请求原生弹窗 / 手输路径 → 交回调（addin 负责切目录+重连+重推）。
  if (is.function(on_pick_working_dir)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_pick_working_dir")]], {
      tryCatch(on_pick_working_dir(), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_set_working_dir)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_set_working_dir")]], {
      msg <- session$input[[paste0(input_id, "_set_working_dir")]]
      if (is.null(msg)) return()
      path <- if (is.list(msg)) msg$path else msg
      tryCatch(on_set_working_dir(as.character(path %||% "")), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # 收藏夹：保存当前目录 / 删除某收藏（addin 持久化 + 回推列表）。
  if (is.function(on_save_project)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_save_project")]], {
      tryCatch(on_save_project(), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_remove_project)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_remove_project")]], {
      msg <- session$input[[paste0(input_id, "_remove_project")]]
      if (is.null(msg)) return()
      path <- if (is.list(msg)) msg$path else msg
      tryCatch(on_remove_project(as.character(path %||% "")), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # Files 面板跟随开关切换（addin 持久化偏好）。
  if (is.function(on_toggle_files_pane_follow)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_files_pane_follow")]], {
      msg <- session$input[[paste0(input_id, "_files_pane_follow")]]
      if (is.null(msg)) return()
      value <- if (is.list(msg)) msg$value else msg
      tryCatch(on_toggle_files_pane_follow(isTRUE(value)), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # 角度 B:自动批准 run_r 开关切换 → 委派给 addin(set_autorun → reset_clients)。
  if (is.function(on_toggle_auto_run)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_auto_run_enabled")]], {
      msg <- session$input[[paste0(input_id, "_auto_run_enabled")]]
      if (is.null(msg)) return()
      value <- if (is.list(msg)) msg$value else msg
      tryCatch(on_toggle_auto_run(isTRUE(value)), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # Plan 45:Settings 偏好回调 —— 新会话默认模式 / 危险模式可见性。
  if (is.function(on_set_default_permission_mode)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_default_permission_mode")]], {
      msg <- session$input[[paste0(input_id, "_default_permission_mode")]]
      if (is.null(msg)) return()
      value <- if (is.list(msg)) msg$value else msg
      tryCatch(on_set_default_permission_mode(as.character(value)), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_set_mode_visibility)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_mode_visibility")]], {
      msg <- session$input[[paste0(input_id, "_mode_visibility")]]
      if (is.null(msg)) return()
      tryCatch(on_set_mode_visibility(list(
        showBypass = isTRUE(msg$showBypass), showYolo = isTRUE(msg$showYolo)
      )), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_set_composer_density)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_composer_density")]], {
      msg <- session$input[[paste0(input_id, "_composer_density")]]
      if (is.null(msg)) return()
      value <- if (is.list(msg)) msg$value else msg
      tryCatch(on_set_composer_density(as.character(value)), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_set_assistant_text_size)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_assistant_text_size")]], {
      msg <- session$input[[paste0(input_id, "_assistant_text_size")]]
      if (is.null(msg)) return()
      value <- .normalize_assistant_text_size(if (is.list(msg)) msg$value else msg)
      if (is.null(value)) return()
      tryCatch(on_set_assistant_text_size(value), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_toggle_run_r)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_run_r_enabled")]], {
      msg <- session$input[[paste0(input_id, "_run_r_enabled")]]
      if (is.null(msg)) return()
      value <- if (is.list(msg)) msg$value else msg
      tryCatch(on_toggle_run_r(isTRUE(value)), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_toggle_claude_edits_in_rstudio)) {
    shiny::observeEvent(
      session$input[[paste0(input_id, "_show_claude_edits_in_rstudio")]],
      {
        msg <- session$input[[paste0(input_id, "_show_claude_edits_in_rstudio")]]
        if (is.null(msg)) return()
        value <- if (is.list(msg)) msg$value else msg
        tryCatch(
          on_toggle_claude_edits_in_rstudio(isTRUE(value)),
          error = function(e) NULL
        )
      },
      ignoreNULL = TRUE,
      ignoreInit = TRUE
    )
  }
  if (is.function(workspace_search_provider)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_workspace_search")]], {
      msg <- session$input[[paste0(input_id, "_workspace_search")]]
      if (is.null(msg)) return()
      limit <- suppressWarnings(as.integer(msg$limit %||% 50L))
      if (is.na(limit)) limit <- 50L
      args <- list(
        query = as.character(msg$query %||% ""),
        kinds = as.character(msg$kinds %||% c("file", "folder")),
        limit = max(1L, min(100L, limit)),
        thread_id = msg$threadId,
        project = msg$project
      )
      search <- function() tryCatch(
        .call_compatible_callback(workspace_search_provider, args),
        error = function(e) list()
      )
      # 0.5.8.9042: results marked `indexing` (the file index is still being
      # built off the main loop) are sent at once and again, for the same
      # request, when the provider's `when_ready` callback fires.
      send_results <- function(items) {
        indexing <- isTRUE(attr(items, "indexing"))
        when_ready <- attr(items, "when_ready")
        items <- items %||% list()
        attributes(items) <- NULL
        payload <- list(requestId = msg$requestId, threadId = msg$threadId,
                        items = items %||% list())
        if (indexing) payload$indexing <- TRUE
        tryCatch(session$sendCustomMessage(paste0(input_id, ":workspace-results"), payload),
                 error = function(e) NULL)
        if (indexing && is.function(when_ready)) {
          tryCatch(when_ready(function() {
            if (isTRUE(tryCatch(session$isClosed(), error = function(e) FALSE))) return(invisible(NULL))
            again <- search()
            # Ask once more at most: a list still building is shown as it is.
            if (isTRUE(attr(again, "indexing"))) attr(again, "when_ready") <- NULL
            send_results(again)
          }), error = function(e) NULL)
        }
        invisible(NULL)
      }
      send_results(search())
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # ── tool 审批 ────────────────────────────────────────────────────────────────
  # wait_for_approval 用 observeEvent 驱动。
  # 关键：handler 必须通过 ExtendedTask 启动（见下方 stream_task），
  # 只有 ExtendedTask 才允许 Shiny reactive flush 在 coro::await 挂起期间运行；
  # 直接从 observeEvent 里启动 handler 则不会触发 reactive flush，导致审批 observer 死锁。
  # 每个 resolver 记录所属 thread_id，使 cancel 只否决本线程的挂起审批（多线程隔离）。
  approval_resolvers <- new.env(parent = emptyenv())
  # 9056: threads archived or deleted on this page. An approval that
  # only registers after that (a background task of the thread asking late) is
  # refused at once instead of waiting for a card nobody will see.
  closed_threads <- new.env(parent = emptyenv())

  shiny::observeEvent(session$input[[paste0(input_id, "_tool_approval")]], {
    msg <- session$input[[paste0(input_id, "_tool_approval")]]
    if (is.null(msg)) return()
    tid <- msg$toolCallId
    entry <- get0(tid, envir = approval_resolvers)
    if (!is.null(entry)) {
      rm(list = tid, envir = approval_resolvers)
      entry$fn(msg)  # 传回完整 msg，handler 自行解析
    }
  }, ignoreNULL = TRUE, ignoreInit = TRUE)

  # 工厂：绑定 thread_id + run_id，返回该 run 专用的 wait_for_approval。
  make_wait_for_approval <- function(thread_id, run_id) {
    force(thread_id)
    force(run_id)
    function(tool_call_id) {
      entry <- NULL
      pending <- promises::promise(function(resolve, reject) {
        refuse <- function() resolve(list(approved = FALSE, expired = TRUE, toolCallId = tool_call_id))
        if (isTRUE(session_finalized)) {
          # 9056: the page is gone. Kept replies hand it to the next page;
          # otherwise nobody can answer it.
          adopted <- keep_runs_on_disconnect && is.function(handler_adopt_pending_approval) &&
            isTRUE(tryCatch(handler_adopt_pending_approval(thread_id, tool_call_id, resolve),
                            error = function(e) FALSE))
          if (!adopted) refuse()
          return(invisible(NULL))
        }
        if (!is.null(thread_id) && exists(thread_id, envir = closed_threads, inherits = FALSE)) {
          refuse()
          return(invisible(NULL))
        }
        previous <- get0(tool_call_id, approval_resolvers, inherits = FALSE)
        if (!is.null(previous)) previous$fn(list(approved = FALSE, expired = TRUE))
        entry <<- list(fn = resolve, thread = thread_id, run = run_id)
        assign(tool_call_id, entry, envir = approval_resolvers)
      })
      attr(pending, "cancel") <- function() {
        if (is.null(entry)) return(invisible(FALSE))  # refused or adopted at once (9056)
        # Compare the resolver, not the entry: a finished run detaches the entry
        # (run = NULL, 9056) but it is still this promise's.
        current <- get0(tool_call_id, approval_resolvers, inherits = FALSE)
        if (is.null(current) || !identical(current$fn, entry$fn)) {
          return(invisible(FALSE))
        }
        rm(list = tool_call_id, envir = approval_resolvers)
        entry$fn(list(approved = FALSE, expired = TRUE, toolCallId = tool_call_id))
        invisible(TRUE)
      }
      pending
    }
  }

  # action_items 点击 → 通知 on_action 回调
  if (!is.null(on_action)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_action")]], {
      msg <- session$input[[paste0(input_id, "_action")]]
      if (is.null(msg)) return()
      tid <- msg$threadId
      # 向 UI 回传动作结果。requestId/actionId 用于并发关联；value 为可选 canonical 状态。
      send_action_result <- function(message, status = "ok", value = NULL) {
        session$sendCustomMessage(
          paste0(input_id, ":action-result"),
          list(threadId = tid, requestId = msg$requestId, actionId = msg$id,
               message = message, status = status, value = value)
        )
      }
      all_args <- list(
        id = msg$id,
        thread_id = tid,
        project = msg$project,
        send_action_result = send_action_result
      )
      .call_compatible_callback(on_action, all_args)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # 反馈按钮（👍/👎）→ on_feedback 回调
  if (!is.null(on_feedback)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_feedback")]], {
      fb <- session$input[[paste0(input_id, "_feedback")]]
      if (is.null(fb)) return()
      on_feedback(fb$messageId, fb$type)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # 线程重命名 → on_rename 回调（前端已本地持久化标题;此回调供 server 端
  # session 存储同步,如更新 SQLite 里的 session title）
  if (!is.null(on_rename)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_rename")]], {
      rn <- session$input[[paste0(input_id, "_rename")]]
      if (is.null(rn)) return()
      .call_compatible_callback(on_rename, list(
        thread_id = rn$threadId,
        title = rn$title,
        project = rn$project
      ))
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # 0.5.8.9041: "Show in Files pane" (images): `<id>_reveal_file` -> on_reveal_file.
  if (is.function(on_reveal_file)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_reveal_file")]], {
      msg <- session$input[[paste0(input_id, "_reveal_file")]]
      ok_string <- function(value) {
        is.character(value) && length(value) == 1L && !is.na(value) && nzchar(value) &&
          nchar(value, type = "bytes") <= 4096L && !grepl("[\r\n]", value)
      }
      if (!is.list(msg) || !ok_string(msg$path) ||
          (!is.null(msg$threadId) && !ok_string(msg$threadId)) ||
          (!is.null(msg$project) && !ok_string(msg$project))) {
        warning("Invalid reveal-file request.", call. = FALSE)
        return()
      }
      result <- tryCatch(
        .call_compatible_callback(on_reveal_file, list(
          path = msg$path, thread_id = msg$threadId, project = msg$project %||% working_dir)),
        error = function(e) FALSE)
      if (identical(result, FALSE) && !session_finalized) {
        shiny::showNotification(paste0("Unable to show ", basename(msg$path), " in the Files pane."),
                                type = "warning", session = session)
      }
      invisible(NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # 点击文件引用 → on_open_file 回调（addin 用 rstudioapi::navigateToFile 在编辑器打开）。
  file_reference_queue <- NULL
  if (is.function(on_open_file)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_open_file")]], {
      of <- session$input[[paste0(input_id, "_open_file")]]
      if (is.null(of)) return()
      acknowledged <- is.list(of) && !is.null(of$requestId)
      if (!is.list(of) || !valid_reference_string(of$path) ||
          (acknowledged && (!identical(of$version, 1L) ||
                           !valid_reference_string(of$requestId) ||
                           !valid_reference_string(of$threadId)))) {
        warning("Invalid file-open request.", call. = FALSE)
        return()
      }
      line <- suppressWarnings(as.integer(of$line))
      if (length(line) != 1L || is.na(line)) line <- NULL
      complete <- function(result) {
        if (!session_finalized && acknowledged) {
          session$sendCustomMessage(paste0(input_id, ":file-open-result"), list(
            version = 1L, requestId = of$requestId, threadId = of$threadId,
            ok = !identical(result, FALSE)
          ))
        }
        invisible(NULL)
      }
      failed <- function(error) {
        if (session_finalized) return(invisible(NULL))
        detail <- "File navigation failed."
        if (inherits(error, "condition")) detail <- conditionMessage(error)
        else if (is.character(error) && length(error) == 1L && !is.na(error)) detail <- error
        shiny::showNotification(paste0("Unable to open file: ", detail), type = "error", session = session)
        complete(FALSE)
      }
      tryCatch({
        result <- .call_compatible_callback(on_open_file, list(
          path = of$path, line = line, thread_id = of$threadId, project = of$project, focus = TRUE
        ))
        if (promises::is.promise(result)) {
          promises::then(result, onFulfilled = complete, onRejected = failed)
        } else complete(result)
      }, error = failed)
      invisible(NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  if (is.function(on_open_file)) {
    resolve_file_reference <- file_reference_resolver
    if (is.null(resolve_file_reference)) {
      resolve_file_reference <- function(path, project = NULL) {
        .addin_resolve_reference(path, project %||% working_dir %||% getwd())
      }
    }
    valid_reference_string <- function(value) {
      is.character(value) && length(value) == 1L && !is.na(value) &&
        nzchar(value) && nchar(value, type = "bytes") <= 4096L &&
        !grepl("[\r\n]", value)
    }
    file_reference_queue <- .new_file_reference_queue(
      resolve = function(path, request) shiny::withReactiveDomain(session, shiny::isolate({
        resolved <- .call_compatible_callback(resolve_file_reference, list(
          path = path, thread_id = request$threadId, project = request$project
        ))
        if (!is.null(resolved) && !valid_reference_string(resolved)) {
          stop("Invalid file-reference resolver result.", call. = FALSE)
        }
        # 0.5.8.9046: a folder candidate confirmed as a folder carries kind = "dir" and,
        # inside the project, its project-relative path (the page opens the Project tab).
        if (!is.null(resolved) && .addin_dir_ref_shape(path) && isTRUE(dir.exists(resolved))) {
          if (!dir_references) return(NULL)
          if (.file_preview_sensitive(paste0(sub("/+$", "", resolved), "/"))) return(NULL)
          entry <- list(resolvedPath = resolved, kind = "dir")
          rel <- .dir_reference_project_path(resolved, request$project %||% working_dir)
          if (!is.null(rel)) entry$projectPath <- rel
          return(entry)
        }
        resolved
      })),
      deliver = function(request, files) {
        session$sendCustomMessage(paste0(input_id, ":file-references"), list(
          version = 1L, requestId = request$requestId, threadId = request$threadId, files = files
        ))
      },
      on_error = function(error) shiny::withReactiveDomain(session, {
        shiny::showNotification(paste0("Unable to check file reference: ", conditionMessage(error)),
                                type = "error")
      })
    )
    shiny::observeEvent(session$input[[paste0(input_id, "_resolve_files")]], {
      msg <- session$input[[paste0(input_id, "_resolve_files")]]
      if (is.null(msg)) return()
      if (!is.list(msg) || !identical(msg$version, 1L) ||
          !valid_reference_string(msg$requestId) || !valid_reference_string(msg$threadId) ||
          !(is.list(msg$paths) || is.character(msg$paths)) ||
          length(msg$paths) < 1L || length(msg$paths) > 32L ||
          !all(vapply(msg$paths, valid_reference_string, logical(1))) ||
          (!is.null(msg$project) && !valid_reference_string(msg$project))) {
        warning("Invalid file-reference request.", call. = FALSE)
        return()
      }
      file_reference_queue$submit(msg)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # 0.5.8.9003 (LOCAL-016): the Files tab asks for a file's content. One reply per
  # requestId; a reader error is sent back as `read_failed`, never swallowed.
  file_download <- NULL
  if (is.function(file_preview_reader)) {
    # 0.5.8.9035: a confirmed preview also gets a session-only download link.
    file_download <- .file_download_binding(session, paste0(input_id, "-file-download"))
    documents <- if (documents_on) .document_binding(session, paste0(input_id, "-file-document")) else NULL
    if (!is.null(documents)) session$onSessionEnded(function() documents$close())
    html_mounts <- if (html_preview) .html_preview_binding(session, input_id) else NULL
    preview_string <- function(value) {
      is.character(value) && length(value) == 1L && !is.na(value) && nzchar(value) &&
        nchar(value, type = "bytes") <= 4096L && !grepl("[\r\n]", value)
    }
    shiny::observeEvent(session$input[[paste0(input_id, "_file_preview")]], {
      msg <- session$input[[paste0(input_id, "_file_preview")]]
      if (!is.list(msg) || !identical(as.integer(msg$version), 1L) ||
          !preview_string(msg$requestId) || !preview_string(msg$threadId) ||
          !preview_string(msg$path) || (!is.null(msg$project) && !preview_string(msg$project))) {
        warning("Invalid file-preview request.", call. = FALSE)
        return()
      }
      # 0.5.8.9050: `op = "list"` asks for one level of a folder (`.dir_list_read()`).
      if (identical(msg$op, "list")) {
        result <- if (!dir_listing) list(ok = FALSE, error = "unavailable") else tryCatch(
          .dir_list_read(msg$path, msg$project %||% working_dir),
          error = function(e) list(ok = FALSE, error = "list_failed", detail = conditionMessage(e))
        )
        if (session_finalized) return()
        session$sendCustomMessage(paste0(input_id, ":file-preview"), c(
          list(version = 1L, requestId = msg$requestId, threadId = msg$threadId, path = msg$path),
          result[setdiff(names(result), c("version", "requestId", "threadId", "path"))]
        ))
        return()
      }
      # 0.5.9.9014: `op = "document"` asks for one converted view of a document the
      # preview confirmed (`documentId` from that reply); answered when ready.
      if (identical(msg$op, "document")) {
        reply <- function(result) {
          if (session_finalized) return(invisible(NULL))
          session$sendCustomMessage(paste0(input_id, ":file-preview"), c(
            list(version = 1L, requestId = msg$requestId, threadId = msg$threadId, path = msg$path),
            result[setdiff(names(result), c("version", "requestId", "threadId", "path"))]
          ))
          invisible(NULL)
        }
        page_no <- suppressWarnings(as.integer(msg$page %||% 1L))
        if (is.null(documents) || !is.character(msg$view) || length(msg$view) != 1L ||
            !msg$view %in% c("pdf", "pages", "html") || length(page_no) != 1L || is.na(page_no) ||
            page_no < 1L || page_no > 99999L) {
          return(reply(list(ok = FALSE, error = "unavailable")))
        }
        tryCatch(documents$convert(msg$documentId, msg$view, page_no, reply),
                 error = function(e) reply(list(ok = FALSE, error = "convert_failed", detail = conditionMessage(e))))
        return()
      }
      # 0.5.8.9032: `op = "page"` asks for the CSV/TSV rows after byte offset `cursor`.
      page <- identical(msg$op, "page")
      if ((!is.null(msg$op) && !page) ||
          (page && (!is.numeric(msg$cursor) || length(msg$cursor) != 1L || !is.finite(msg$cursor) ||
                    msg$cursor < 1 || msg$cursor != floor(msg$cursor)))) {
        warning("Invalid file-preview request.", call. = FALSE)
        return()
      }
      args <- list(path = msg$path, thread_id = msg$threadId, project = msg$project %||% working_dir)
      if (page) args$cursor <- as.numeric(msg$cursor)
      reader_formals <- names(formals(file_preview_reader))
      result <- if (page && !any(c("cursor", "...") %in% reader_formals)) {
        list(ok = FALSE, error = "paging_unsupported")
      } else tryCatch(
        .call_compatible_callback(file_preview_reader, args),
        error = function(e) list(ok = FALSE, error = "read_failed", detail = conditionMessage(e))
      )
      if (!is.list(result)) result <- list(ok = FALSE, error = "read_failed", detail = "Invalid reader result.")
      if (session_finalized) return()
      result$downloadUrl <- NULL
      if (!page && !is.null(file_download) && isTRUE(result$ok) && is.character(result$resolvedPath)) {
        result$downloadUrl <- tryCatch(file_download$link(result$resolvedPath), error = function(e) NULL)
      }
      if (!is.null(html_mounts) && identical(result$render, "html") && is.character(result$resolvedPath)) {
        result$html <- tryCatch(html_mounts$mount(result$resolvedPath), error = function(e) NULL)
      }
      if (identical(result$kind, "document")) {
        id <- if (!is.null(documents) && is.character(result$resolvedPath))
          tryCatch(documents$grant(result$resolvedPath), error = function(e) NULL)
        if (is.null(id)) {
          # Documents off here: plain source (RTF) or nothing.
          result$kind <- if (is.character(result$content)) "text" else "binary"
          result$document <- NULL
        } else result$document$id <- id
      }
      session$sendCustomMessage(paste0(input_id, ":file-preview"), c(
        list(version = 1L, requestId = msg$requestId, threadId = msg$threadId, path = msg$path),
        result[setdiff(names(result), c("version", "requestId", "threadId", "path"))]
      ))
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # 0.5.8.9011: the Project tab asks for one directory level ("list") or a filename
  # filter ("search"). One reply per requestId; a lister error is sent back as
  # `list_failed`, never swallowed.
  if (is.function(project_tree_reader) && is.function(file_preview_reader)) {
    tree_string <- function(value, max = 4096L, empty = FALSE) {
      is.character(value) && length(value) == 1L && !is.na(value) && (empty || nzchar(value)) &&
        nchar(value, type = "bytes") <= max && !grepl("[\r\n]", value)
    }
    shiny::observeEvent(session$input[[paste0(input_id, "_project_tree")]], {
      msg <- session$input[[paste0(input_id, "_project_tree")]]
      if (!is.list(msg) || !identical(as.integer(msg$version), 1L) ||
          !tree_string(msg$requestId, 256L) || !tree_string(msg$threadId, 256L) ||
          !(identical(msg$op, "list") || identical(msg$op, "search")) ||
          (!is.null(msg$path) && !tree_string(msg$path, empty = TRUE)) ||
          (!is.null(msg$query) && !tree_string(msg$query, 200L, empty = TRUE)) ||
          (!is.null(msg$cursor) && !(is.numeric(msg$cursor) && length(msg$cursor) == 1L &&
                                     is.finite(msg$cursor) && msg$cursor >= 0)) ||
          (!is.null(msg$showHidden) && !(is.logical(msg$showHidden) && length(msg$showHidden) == 1L)) ||
          (!is.null(msg$project) && !tree_string(msg$project))) {
        warning("Invalid project-tree request.", call. = FALSE)
        return()
      }
      read_tree <- function() tryCatch(
        .call_compatible_callback(project_tree_reader, list(
          op = msg$op, path = msg$path %||% "", cursor = msg$cursor,
          show_hidden = isTRUE(msg$showHidden), query = msg$query,
          thread_id = msg$threadId, project = msg$project %||% working_dir
        )),
        error = function(e) list(ok = FALSE, error = "list_failed", detail = conditionMessage(e))
      )
      reply <- function(result) {
        if (!is.list(result)) result <- list(ok = FALSE, error = "list_failed", detail = "Invalid lister result.")
        if (session_finalized) return(invisible(NULL))
        attr(result, "when_ready") <- NULL
        session$sendCustomMessage(paste0(input_id, ":project-tree"), c(
          list(version = 1L, requestId = msg$requestId, threadId = msg$threadId, op = msg$op),
          result[setdiff(names(result), c("version", "requestId", "threadId", "op"))]
        ))
        invisible(NULL)
      }
      result <- read_tree()
      # 0.5.8.9044: a filename filter that found the index still building
      # (0.5.8.9042 builds it in a worker) answers once, when the build ends.
      when_ready <- if (is.list(result)) attr(result, "when_ready") else NULL
      if (is.function(when_ready)) {
        waiting <- tryCatch(when_ready(function() {
          if (session_finalized) return(invisible(NULL))
          reply(read_tree())
        }), error = function(e) FALSE)
        if (isTRUE(waiting)) return()
        # FALSE: the build already ended, so the index can be read now.
        result <- read_tree()
      }
      reply(result)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # 0.5.8.9020: when a turn that used Bash ends (or on "Check now") the page asks
  # which files commands changed. The checker answers later (child processes);
  # one check per thread at a time, all cancelled when the session ends.
  turn_files_cancels <- new.env(parent = emptyenv())
  if (is.function(turn_files_checker)) {
    turn_string <- function(value, max = 4096L) {
      is.character(value) && length(value) == 1L && !is.na(value) && nzchar(value) &&
        nchar(value, type = "bytes") <= max && !grepl("[\r\n]", value)
    }
    shiny::observeEvent(session$input[[paste0(input_id, "_turn_files")]], {
      msg <- session$input[[paste0(input_id, "_turn_files")]]
      exclude <- if (is.list(msg) && !is.null(msg$exclude)) msg$exclude else list()
      candidates <- if (is.list(msg) && !is.null(msg$candidates)) msg$candidates else list()
      if (!is.list(msg) || !identical(as.integer(msg$version), 1L) ||
          !turn_string(msg$requestId, 256L) || !turn_string(msg$threadId, 256L) ||
          !(is.numeric(msg$elapsedMs) && length(msg$elapsedMs) == 1L &&
            is.finite(msg$elapsedMs) && msg$elapsedMs >= 0 && msg$elapsedMs <= 7 * 86400000) ||
          !(is.list(exclude) || is.character(exclude)) || length(exclude) > 200L ||
          !all(vapply(exclude, turn_string, logical(1))) ||
          !(is.list(candidates) || is.character(candidates)) || length(candidates) > 200L ||
          !all(vapply(candidates, turn_string, logical(1))) ||
          (!is.null(msg$project) && !turn_string(msg$project))) {
        warning("Invalid turn-files request.", call. = FALSE)
        return()
      }
      thread_id <- msg$threadId
      request_id <- msg$requestId
      previous <- turn_files_cancels[[thread_id]]
      if (is.function(previous)) tryCatch(previous(), error = function(e) NULL)
      since <- as.numeric(Sys.time()) - msg$elapsedMs / 1000
      send <- function(result) {
        partial <- is.list(result) && isTRUE(result$partial)
        if (!partial && exists(thread_id, envir = turn_files_cancels, inherits = FALSE) &&
            identical(turn_files_cancels[[thread_id]], cancel)) rm(list = thread_id, envir = turn_files_cancels)
        if (partial && !identical(turn_files_cancels[[thread_id]], cancel)) return(invisible(NULL))
        if (session_finalized) return(invisible(NULL))
        if (!is.list(result)) result <- list(ok = FALSE, status = "error", detail = "Invalid checker result.")
        session$sendCustomMessage(paste0(input_id, ":turn-files"), c(
          list(version = 1L, requestId = request_id, threadId = thread_id),
          result[setdiff(names(result), c("version", "requestId", "threadId"))]
        ))
        invisible(NULL)
      }
      cancel <- NULL
      # 0.5.8.9041: the turn's named paths and the partial callback go only to a
      # checker that declares them.
      checker_formals <- names(formals(turn_files_checker))
      extra <- list()
      if (any(c("candidates", "...") %in% checker_formals)) extra$candidates <- as.character(unlist(candidates))
      if (any(c("on_partial", "...") %in% checker_formals)) extra$on_partial <- function(result) {
        send(c(result, list(partial = TRUE)))
      }
      cancel <- tryCatch(
        do.call(turn_files_checker, c(list(
          since = since, exclude = as.character(unlist(exclude)),
          thread_id = thread_id, project = msg$project %||% working_dir,
          on_done = send), extra)),
        error = function(e) {
          send(list(ok = FALSE, status = "error", detail = conditionMessage(e)))
          NULL
        }
      )
      if (is.function(cancel)) turn_files_cancels[[thread_id]] <- cancel
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # LOCAL-018: while a background shell row is open the page asks for the end of
  # its output (about every 1.5 s, page-driven). The handler reads only the file
  # the CLI named for that task; the page never sends a path.
  if (is.function(handler_task_output)) {
    task_output_string <- function(value, max = 256L) {
      is.character(value) && length(value) == 1L && !is.na(value) && nzchar(value) &&
        nchar(value, type = "bytes") <= max && !grepl("[\r\n]", value)
    }
    task_output_number <- function(value) {
      is.null(value) || (is.numeric(value) && length(value) == 1L && is.finite(value) && value >= 0)
    }
    shiny::observeEvent(session$input[[paste0(input_id, "_task_output")]], {
      msg <- session$input[[paste0(input_id, "_task_output")]]
      if (!is.list(msg) || !identical(as.integer(msg$version), 1L) ||
          !task_output_string(msg$requestId) || !task_output_string(msg$threadId) ||
          !task_output_string(msg$taskId, 64L) ||
          !task_output_number(msg$knownSize) || !task_output_number(msg$knownMtime)) {
        warning("Invalid task-output request.", call. = FALSE)
        return()
      }
      result <- tryCatch(
        handler_task_output(msg$threadId, msg$taskId, known_size = msg$knownSize,
                            known_mtime = msg$knownMtime),
        error = function(e) list(ok = FALSE, error = "read_failed")
      )
      if (!is.list(result)) result <- list(ok = FALSE, error = "read_failed")
      if (session_finalized) return()
      session$sendCustomMessage(paste0(input_id, ":task-output"), c(
        list(version = 1L, requestId = msg$requestId, threadId = msg$threadId, taskId = msg$taskId),
        result[setdiff(names(result), c("version", "requestId", "threadId", "taskId"))]
      ))
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }
  # 代码块"Run in Console" → 在用户的活 R 会话执行,并把捕获结果回传前端(喂给 Claude)。
  if (is.function(on_run_in_console)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_run_in_console")]], {
      msg <- session$input[[paste0(input_id, "_run_in_console")]]
      if (is.null(msg)) return()
      code <- if (is.list(msg)) msg$code else msg
      code <- as.character(code %||% "")
      if (!nzchar(code)) return()
      res <- tryCatch(
        .call_compatible_callback(on_run_in_console, list(
          code = code,
          thread_id = msg$threadId,
          project = msg$project
        )),
        error = function(e) list(ok = FALSE, output = "", error = conditionMessage(e))
      )
      if (is.list(res)) {
        session$sendCustomMessage(paste0(input_id, ":console-result"), list(
          code   = code,
          ok     = isTRUE(res$ok),
          output = as.character(res$output %||% ""),
          error  = as.character(res$error %||% ""),
          threadId = msg$threadId,
          project = msg$project
        ))
      }
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  cancel_pending_approvals <- function(tid = NULL, run_id = NULL) {
    for (key in ls(approval_resolvers)) {
      entry <- get0(key, envir = approval_resolvers)
      if (is.null(entry) ||
          (!is.null(tid) && !identical(entry$thread, tid)) ||
          (!is.null(run_id) && !identical(entry$run, run_id))) next
      rm(list = key, envir = approval_resolvers)
      tryCatch(
        entry$fn(list(approved = FALSE, toolCallId = key)),
        error = function(e) NULL
      )
    }
    invisible(NULL)
  }

  cancel_thread_work <- function(tid, run_id = NULL) {
    if (!is.null(run_scheduler)) run_scheduler$cancel(tid, run_id)
    # Approval for a foreground-created background task can arrive after the
    # foreground run has settled. Archive/delete must still release that idle
    # owner even though there is no active run to cancel anymore.
    cancel_pending_approvals(tid, run_id)

    active_run_id <- get0(tid, envir = active_run_ids)
    cancels_active <- !is.null(active_run_id) &&
      (is.null(run_id) || identical(run_id, active_run_id))
    if (!cancels_active) return(invisible(NULL))

    assign(tid, TRUE, envir = cancel_flags)
    cancel_fn <- get0(tid, envir = cancel_fns)
    if (!is.null(cancel_fn)) {
      rm(list = tid, envir = cancel_fns)
      tryCatch(cancel_fn(), error = function(e) NULL)
    }
    invisible(NULL)
  }

  # 方案B：Archive 软隐藏（可恢复，持久化在服务端）。
  if (!is.null(on_archive_session)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_archive_session")]], {
      ev <- session$input[[paste0(input_id, "_archive_session")]]
      if (is.null(ev) || is.null(ev$sessionId) || !nzchar(ev$sessionId)) return()
      if (isTRUE(ev$archived)) {
        cancel_warmup(ev$sessionId)
        cancel_thread_work(ev$sessionId)
        assign(ev$sessionId, TRUE, envir = closed_threads)
      } else if (exists(ev$sessionId, envir = closed_threads, inherits = FALSE)) {
        rm(list = ev$sessionId, envir = closed_threads)
      }
      tryCatch(.call_compatible_callback(on_archive_session, list(
        session_id = ev$sessionId,
        archived = isTRUE(ev$archived),
        project = ev$project
      )), error = function(e) NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # 方案B：Delete 真删磁盘 transcript（不可逆，前端已二次确认）。
  if (!is.null(on_delete_session)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_delete_session")]], {
      ev <- session$input[[paste0(input_id, "_delete_session")]]
      if (is.null(ev) || is.null(ev$sessionId) || !nzchar(ev$sessionId)) return()
      cancel_warmup(ev$sessionId)
      cancel_thread_work(ev$sessionId)
      if (!is.null(run_scheduler)) run_scheduler$cancel_thread(ev$sessionId)
      assign(ev$sessionId, TRUE, envir = closed_threads)
      # 0.5.8.9042: one result per request. A callback that takes `on_done`
      # answers later (its work runs off the main loop); others answer now
      # (FALSE means it failed).
      replied <- FALSE
      reply <- function(ok) {
        if (replied) return(invisible(NULL))
        replied <<- TRUE
        tryCatch(session$sendCustomMessage(
          paste0(input_id, ":delete-session-result"),
          list(sessionId = ev$sessionId, requestId = ev$requestId, ok = isTRUE(ok))
        ), error = function(e) NULL)
        invisible(NULL)
      }
      async <- "on_done" %in% names(formals(on_delete_session))
      args <- list(session_id = ev$sessionId, project = ev$project)
      if (async) args$on_done <- reply
      result <- tryCatch(.call_compatible_callback(on_delete_session, args),
                         error = function(e) structure(FALSE, failed = TRUE))
      if (!async || isTRUE(attr(result, "failed"))) reply(!identical(as.vector(result), FALSE))
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  # 独立 observer 监听 cancel 信号。
  shiny::observeEvent(session$input[[paste0(input_id, "_cancel")]], {
    msg <- session$input[[paste0(input_id, "_cancel")]]
    if (is.null(msg)) return()
    tid <- msg$threadId %||% "default"
    # Plan 203: a reply kept running after its page left belongs to no page; Stop
    # from the page now showing the thread ends it.
    if (is.null(get0(tid, envir = active_run_ids, inherits = FALSE)) &&
        is.function(handler_cancel_kept_turn)) {
      tryCatch(handler_cancel_kept_turn(tid), error = function(e) FALSE)
    }
    cancel_thread_work(tid, msg$runId %||% NULL)
  }, ignoreNULL = TRUE, ignoreInit = TRUE)

  # ── Per-thread ExtendedTask + bounded global scheduler ─────────────────────
  # One ExtendedTask per thread preserves native same-thread FIFO. The scheduler
  # permit queue lets different threads progress cooperatively up to the effective
  # limit (forced to 1 for handlers without the explicit concurrency capability).
  execute_run <- function(thread_id, run_id, msg_text, is_reload, attachments,
                          ide_context, project = NULL, continuation_kind = NULL,
                          resume_interrupted = FALSE) {
    run_project <- project %||% working_dir
    if (!is.null(run_id) && !is.null(run_project) && length(run_project) &&
        !is.na(run_project[[1L]]) && nzchar(as.character(run_project[[1L]]))) {
      assign(run_id, as.character(run_project[[1L]]), envir = run_projects)
    }
    # This invocation owns the thread-level cancellation resources until its
    # returned promise settles. Queued/stale run IDs must not touch that owner.
    # 9056: a new run on an archived thread reopens it for approvals.
    if (exists(thread_id, envir = closed_threads, inherits = FALSE)) rm(list = thread_id, envir = closed_threads)
    assign(thread_id, run_id, envir = active_run_ids)
    assign(thread_id, FALSE, envir = cancel_flags)
    if (exists(thread_id, envir = cancel_fns, inherits = FALSE)) {
      rm(list = thread_id, envir = cancel_fns)
    }
    queued_ms <- 0
    submitted_at <- if (is.null(run_id)) NULL else get0(run_id, envir = run_submitted_at, inherits = FALSE)
    if (!is.null(submitted_at)) {
      rm(list = run_id, envir = run_submitted_at)
      queued_ms <- .send_timing_ms(submitted_at, proc.time()[["elapsed"]])
    }
    cbs <- make_callbacks(thread_id, run_id, project, queued_ms = queued_ms)
    diagnostics_emit(
      "turn_admitted", list(active_turns = length(ls(active_run_ids))),
      thread_id, run_id
    )
    is_cancelled <- function() {
      identical(get0(thread_id, envir = active_run_ids), run_id) &&
        isTRUE(get0(thread_id, envir = cancel_flags))
    }
    register_cancel <- function(fn) {
      if (identical(get0(thread_id, envir = active_run_ids), run_id)) {
        assign(thread_id, fn, envir = cancel_fns)
      }
      invisible(NULL)
    }
    wait_for_approval <- make_wait_for_approval(thread_id, run_id)

    all_args <- list(
      message           = msg_text,
      thread_id         = thread_id,
      run_id            = run_id,
      on_chunk          = cbs$on_chunk,
      on_done           = cbs$on_done,
      on_error          = cbs$on_error_fn,
      on_auto_continue  = cbs$on_auto_continue,
      on_tool_call      = cbs$on_tool_call,
      on_tool_call_start = cbs$on_tool_call_start,
      on_tool_call_delta = cbs$on_tool_call_delta,
      on_tool_result    = cbs$on_tool_result,
      on_thinking       = cbs$on_thinking,
      on_source         = cbs$on_source,
      on_image          = cbs$on_image,
      on_data_ui        = cbs$on_data_ui,
      on_generative_ui  = cbs$on_generative_ui,
      on_a2ui           = cbs$on_a2ui,
      on_ag_ui_activity = cbs$on_ag_ui_activity,
      on_artifact       = cbs$on_artifact,
      on_usage          = cbs$on_usage,
      on_task           = cbs$on_task,
      on_rate_limit     = cbs$on_rate_limit,
      on_status         = cbs$on_status,
      on_proactive_messages = cbs$on_proactive_messages,
      on_proactive_task = cbs$on_proactive_task,
      on_proactive_rate_limit = cbs$on_proactive_rate_limit,
      on_proactive_status = cbs$on_proactive_status,
      on_warming        = cbs$on_warming,
      on_run_phase      = cbs$on_run_phase,
      on_diagnostics    = cbs$on_diagnostics,
      on_approval_queue = cbs$on_approval_queue,
      on_background_run = cbs$on_background_run,
      on_state          = cbs$on_state,
      on_commands       = cbs$on_commands,
      on_suggestions    = cbs$on_suggestions,
      attachments       = attachments,
      is_reload         = is_reload,
      is_cancelled      = is_cancelled,
      wait_for_approval = wait_for_approval,
      register_cancel   = register_cancel,
      ide_context       = ide_context,
      project           = project,
      continuation_kind = continuation_kind,
      resume_interrupted = isTRUE(resume_interrupted)
    )
    handler_params <- names(formals(handler))
    if ("ui_owner" %in% handler_params ||
        ("..." %in% handler_params && is.function(handler_attach_ui_owner))) {
      all_args$ui_owner <- ui_owner
    }
    call_args <- if ("..." %in% handler_params) all_args
                 else all_args[names(all_args) %in% handler_params]

    result <- tryCatch(
      do.call(handler, call_args),
      error = function(e) { cbs$on_error_fn(conditionMessage(e)); NULL }
    )
    settled <- if (inherits(result, "promise")) {
      promises::catch(result, function(e) { cbs$on_error_fn(conditionMessage(e)); NULL })
    } else {
      promises::promise_resolve(NULL)
    }
    release_run_ownership <- function(value = NULL) {
      if (exists(run_id, envir = run_states, inherits = FALSE)) {
        rm(list = run_id, envir = run_states)
      }
      if (identical(get0(thread_id, envir = active_run_ids), run_id)) {
        rm(list = thread_id, envir = active_run_ids)
        if (exists(thread_id, envir = cancel_flags, inherits = FALSE)) {
          rm(list = thread_id, envir = cancel_flags)
        }
        if (exists(thread_id, envir = cancel_fns, inherits = FALSE)) {
          rm(list = thread_id, envir = cancel_fns)
        }
      }
      # 9056: an approval still waiting when the run ends belongs to
      # work that outlives it (a background task). Keep it answerable and let
      # Stop of a later run leave it alone: detach it from this run instead of
      # dropping the resolver (which left the approval waiting forever).
      for (key in ls(approval_resolvers)) {
        entry <- get0(key, envir = approval_resolvers)
        if (!is.null(entry) && identical(entry$run, run_id)) {
          entry$run <- NULL
          assign(key, entry, envir = approval_resolvers)
        }
      }
      value
    }
    promises::then(
      settled,
      onFulfilled = release_run_ownership,
      onRejected = function(error) {
        release_run_ownership()
        stop(error)
      }
    )
  }

  run_scheduler <- .new_thread_run_scheduler(
    run = execute_run,
    max_concurrent = effective_concurrency,
    on_state = function(thread_id, run_id, phase, queue_position = NULL) {
      send_run_state(thread_id, run_id, phase, queue_position)
    },
    on_cancelled_settled = function(thread_id, run_id) {
      diagnostics_emit(
        "turn_cancelled", list(success = TRUE), thread_id, run_id
      )
      refresh_git_branch(get0(run_id, envir = run_projects, inherits = FALSE))
      forget_run_project(run_id)
      if (exists(run_id, envir = run_states, inherits = FALSE)) {
        rm(list = run_id, envir = run_states)
      }
      if (exists(run_id, envir = run_submitted_at, inherits = FALSE)) {
        rm(list = run_id, envir = run_submitted_at)
      }
      session$sendCustomMessage(
        paste0(input_id, ":done"),
        list(suggestions = list(), threadId = thread_id, runId = run_id,
             cancelled = TRUE)
      )
    }
  )
  # Session cleanup is consolidated after all resources are defined.

  # ── sessions ready 握手：JS handler 注册后补发 sessions ────────────────────
  # React 18 createRoot().render() 是异步的，Shiny 首次 flush 时 :sessions
  # handler 尚未注册，消息被静默丢弃。JS ready 信号到达后，用缓存的 sessions 补发。
  pending_sessions <- NULL

  # Optional warm-ahead is reserved for the explicitly selected blank thread.
  # History traversal never enters this queue; sending lazily resumes instead.
  .warmup_fn <- attr(handler, "warmup")
  # Handlers that own external resources (e.g. make_codeagent_remote_handler's
  # worker processes) may expose a `teardown` attribute; stop them on session end.
  .teardown_fn <- attr(handler, "teardown")
  warmup_states <- new.env(parent = emptyenv())
  warmup_projects <- new.env(parent = emptyenv())
  warmup_queue <- character()
  warmup_active <- FALSE
  warmup_current_thread <- NULL
  warmup_closed <- FALSE
  warmup_timer <- NULL
  warmup_yield_timer <- NULL
  # 0.5.8.9053: a handler warmup may return a promise (Claude connects the CLI
  # with connect_async). The pump waits for it before the next warmup; its
  # "cancel" attribute stops the connection on cancel_warmup() and teardown.
  warmup_cancel <- NULL
  warmup_serial <- 0L

  schedule_warmup_pump <- NULL
  pump_warmups <- NULL
  schedule_warmup_pump <- function(delay = 0) {
    if (warmup_closed || warmup_active || !length(warmup_queue) ||
        !is.null(warmup_timer)) return(invisible(FALSE))
    warmup_timer <<- later::later(function() {
      warmup_timer <<- NULL
      pump_warmups()
    }, delay)
    invisible(TRUE)
  }
  pump_warmups <- function() {
    if (warmup_closed || warmup_active || !length(warmup_queue)) {
      return(invisible(FALSE))
    }
    # Warm-ahead is deliberately lower priority than every foreground run,
    # including permit waiters. Recheck on a short timer rather than competing
    # with an active stream for the single R event loop.
    if (run_scheduler$is_busy()) {
      schedule_warmup_pump(0.05)
      return(invisible(FALSE))
    }

    thread_id <- warmup_queue[[1L]]
    warmup_queue <<- warmup_queue[-1L]
    if (!identical(get0(thread_id, envir = warmup_states, inherits = FALSE), "queued")) {
      schedule_warmup_pump()
      return(invisible(FALSE))
    }
    assign(thread_id, "warming", envir = warmup_states)
    project <- get0(thread_id, envir = warmup_projects, inherits = FALSE)
    warmup_active <<- TRUE
    warmup_current_thread <<- thread_id
    cbs <- make_callbacks(thread_id, project = project)
    # Historical warmup restores an existing conversation, hence resuming=TRUE.
    tryCatch(cbs$on_warming(TRUE, TRUE), error = function(e) NULL)
    # Yield so the indicator can flush before the SDK's synchronous connect.
    warmup_yield_timer <<- later::later(function() {
      warmup_yield_timer <<- NULL
      if (warmup_closed) {
        warmup_active <<- FALSE
        warmup_current_thread <<- NULL
        return(invisible(NULL))
      }
      # A foreground submit may have arrived during the yield window. Put this
      # warmup back at the head rather than delaying or blocking that run.
      if (run_scheduler$is_busy()) {
        tryCatch(cbs$on_warming(FALSE), error = function(e) NULL)
        assign(thread_id, "queued", envir = warmup_states)
        warmup_queue <<- c(thread_id, warmup_queue)
        warmup_active <<- FALSE
        warmup_current_thread <<- NULL
        schedule_warmup_pump(0.05)
        return(invisible(NULL))
      }
      warmup_serial <<- warmup_serial + 1L
      serial <- warmup_serial
      settle <- function(succeeded) {
        # A cancelled or torn-down warmup was already settled by its canceller.
        if (!identical(warmup_serial, serial) || !identical(warmup_current_thread, thread_id)) {
          return(invisible(NULL))
        }
        warmup_cancel <<- NULL
        tryCatch(cbs$on_warming(FALSE), error = function(e) NULL)
        warmup_active <<- FALSE
        warmup_current_thread <<- NULL
        if (isTRUE(succeeded)) {
          assign(thread_id, "warmed", envir = warmup_states)
        } else if (exists(thread_id, envir = warmup_states, inherits = FALSE)) {
          rm(list = thread_id, envir = warmup_states)
        }
        if (exists(thread_id, envir = warmup_projects, inherits = FALSE)) {
          rm(list = thread_id, envir = warmup_projects)
        }
        schedule_warmup_pump()
        invisible(NULL)
      }
      result <- tryCatch(
        .call_compatible_callback(.warmup_fn, list(
          thread_id = thread_id,
          project = project,
          on_commands = cbs$on_commands
        )),
        interrupt = function(e) e,
        error = function(e) e
      )
      if (inherits(result, "condition")) return(settle(FALSE))
      if (!inherits(result, "promise")) return(settle(TRUE))
      cancel <- attr(result, "cancel", exact = TRUE)
      warmup_cancel <<- if (is.function(cancel)) cancel else function() invisible(FALSE)
      promises::then(
        result,
        function(value) settle(TRUE),
        function(error) settle(FALSE)
      )
      invisible(NULL)
    }, 0.05)
    invisible(TRUE)
  }
  schedule_warmup <- function(thread_id, project = NULL, delay = 0) {
    # Host integrations may disable warm-ahead through allow_warmup. The addin's
    # run_r tool now uses an external stdio MCP server and needs no special gate.
    if (!isTRUE(allow_warmup) || warmup_closed) return(invisible(FALSE))
    if (!is.function(.warmup_fn) || is.null(thread_id) ||
        !nzchar(thread_id %||% "")) return(invisible(FALSE))
    if (!is.null(project) && length(project) && nzchar(as.character(project[[1L]]))) {
      assign(thread_id, as.character(project[[1L]]), envir = warmup_projects)
    }
    state <- get0(thread_id, envir = warmup_states, inherits = FALSE)
    if (!is.null(state) && state %in% c("queued", "warming", "warmed")) {
      return(invisible(FALSE))
    }

    assign(thread_id, "queued", envir = warmup_states)
    warmup_queue <<- c(warmup_queue, thread_id)
    schedule_warmup_pump(delay)
    invisible(TRUE)
  }
  cancel_warmup <- function(thread_id) {
    if (is.null(thread_id) || !nzchar(thread_id %||% "")) return(invisible(FALSE))
    state <- get0(thread_id, envir = warmup_states, inherits = FALSE)
    if (is.null(state) || identical(state, "warmed")) return(invisible(FALSE))

    warmup_queue <<- warmup_queue[warmup_queue != thread_id]
    if (is.function(warmup_timer)) {
      warmup_timer()
      warmup_timer <<- NULL
    }
    if (identical(warmup_current_thread, thread_id) &&
        (is.function(warmup_yield_timer) || is.function(warmup_cancel))) {
      if (is.function(warmup_yield_timer)) warmup_yield_timer()
      warmup_yield_timer <<- NULL
      cancel <- warmup_cancel
      warmup_cancel <<- NULL
      # The serial bump makes the promise's later settle a no-op.
      warmup_serial <<- warmup_serial + 1L
      warmup_active <<- FALSE
      warmup_current_thread <<- NULL
      if (is.function(cancel)) tryCatch(cancel(), error = function(e) NULL)
      tryCatch(make_callbacks(thread_id)$on_warming(FALSE), error = function(e) NULL)
    }
    if (exists(thread_id, envir = warmup_states, inherits = FALSE)) {
      rm(list = thread_id, envir = warmup_states)
    }
    if (exists(thread_id, envir = warmup_projects, inherits = FALSE)) {
      rm(list = thread_id, envir = warmup_projects)
    }
    schedule_warmup_pump()
    invisible(TRUE)
  }
  # Warmup timers are cancelled by the consolidated session finalizer.

  shiny::observeEvent(session$input[[paste0(input_id, "_sessions_ready")]], {
    if (!is.null(pending_sessions)) {
      session$sendCustomMessage(paste0(input_id, ":sessions"), pending_sessions)
    }
  }, ignoreNULL = TRUE, ignoreInit = TRUE)

  shiny::observeEvent(session$input[[input_id]], {
    msg <- session$input[[input_id]]
    if (is.null(msg)) return()
    # History requests have no text field and never enter stream_task.
    is_initial_history <- identical(msg$type, "load_session")
    is_older_history <- identical(msg$type, "load_session_page")
    is_history_request <- is_initial_history || is_older_history
    # Drop truly-empty submits, but NOT image-only messages: an attachment with no
    # text (e.g. a pasted/dragged screenshot) is a valid message and must still reach
    # the handler (otherwise it's silently dropped — no cold-start, no reply).
    if (!is_history_request &&
        !nzchar(trimws(msg$text %||% "")) &&
        length(msg$attachments %||% list()) == 0) return()

    # 0.5.8.9053: opening another conversation stops a warmup still connecting
    # (unless a send joined it); the user left that thread.
    if (is_initial_history && !is.null(warmup_current_thread) &&
        !identical(warmup_current_thread, msg$threadId)) {
      cancel_warmup(warmup_current_thread)
    }
    if (is_history_request && !is.null(on_session_load)) {
      if (is.function(handler_attach_ui_owner)) {
        history_callbacks <- make_callbacks(msg$threadId, NULL, msg$project)
        history_callbacks$wait_for_approval <- make_wait_for_approval(msg$threadId, NULL)
        # Plan 207: a reply kept running in the background (its own page left)
        # ends on this page. It was never a run here, so end it by thread.
        history_thread <- msg$threadId
        history_callbacks$on_done <- function(suggestions = list()) {
          session$sendCustomMessage(paste0(input_id, ":done"),
                                    list(suggestions = suggestions, threadId = history_thread))
        }
        history_callbacks$on_error_fn <- function(msg) {
          session$sendCustomMessage(paste0(input_id, ":error"),
                                    list(message = msg, threadId = history_thread))
        }
        history_callbacks$on_error <- history_callbacks$on_error_fn
        tryCatch(
          handler_attach_ui_owner(
            msg$threadId, ui_owner, history_callbacks,
            run_id = NULL, history_only = TRUE
          ),
          error = function(error) FALSE
        )
      }
      kept_running <- is.function(handler_thread_running) &&
        isTRUE(tryCatch(handler_thread_running(msg$threadId), error = function(e) FALSE))
      # A turn the CLI started by itself (e.g. after a Monitor event) is running
      # too: its history must not read as interrupted.
      background_turn <- is.function(handler_thread_background_turn) &&
        isTRUE(tryCatch(handler_thread_background_turn(msg$threadId), error = function(e) FALSE))
      if (kept_running && is_initial_history) {
        diagnostics_emit("run_state", list(phase = "reattached"), msg$threadId, NULL)
      }
      send_thread <- function(messages, cursor = NULL, has_more = FALSE,
                              a2ui_checkpoint = NULL, error = NULL) {
        # Plan 203: the reply is still running in the background, so the last
        # tool call has not "stopped": no interrupted-turn notice.
        if ((kept_running || background_turn) && length(messages)) {
          messages <- .mark_last_still_running(messages)
        }
        messages <- prepare_lazy_history_results(messages, msg$threadId)
        if (!is_older_history && !is.null(a2ui_checkpoint)) {
          restored <- a2ui_transport$restore_authority(msg$threadId, messages, a2ui_checkpoint)
          if (!isTRUE(restored)) a2ui_checkpoint <- NULL
        }
        payload <- list(
          threadId = msg$threadId,
          requestId = msg$requestId,
          messages = messages,
          cursor = cursor,
          hasMore = isTRUE(has_more),
          prepend = is_older_history
        )
        if (!is.null(a2ui_checkpoint)) payload$a2uiCheckpoint <- a2ui_checkpoint
        # 0.5.8.9036: why an older page could not be read (the page shows it with Retry).
        if (is_older_history && is.character(error) && length(error) == 1L &&
            !is.na(error) && nzchar(error)) payload$error <- error
        session$sendCustomMessage(
          paste0(input_id, ":load-thread"),
          payload
        )
        # Plan 207: after the history, tell the page the reply is still running
        # here, so it shows it as running (with Stop) and streams the rest in.
        if (!is_older_history && is.function(handler_thread_running) &&
            isTRUE(tryCatch(handler_thread_running(msg$threadId), error = function(e) FALSE))) {
          session$sendCustomMessage(paste0(input_id, ":background-run"),
                                    list(threadId = msg$threadId, running = TRUE))
        } else if (!is_older_history && is.function(handler_thread_background_turn) &&
                   isTRUE(tryCatch(handler_thread_background_turn(msg$threadId),
                                   error = function(e) FALSE))) {
          # 0.5.9.9009: the CLI is working on a turn it started by itself; the
          # handler sends its end (on_background_run) to this page.
          session$sendCustomMessage(paste0(input_id, ":background-run"),
                                    list(threadId = msg$threadId, running = TRUE, source = "cli"))
        }
        # History browsing is transcript-only. The saved session mapping remains
        # available, and the first explicit send lazily resumes through get_client().
      }
      .call_history_callback(on_session_load, list(
        session_id = msg$sessionId,
        thread_id = msg$threadId,
        project = msg$project,
        send_thread = send_thread,
        # Optional: loaders that declare it may report a background index
        # build ("history-indexing"). The browser shows its indexing placeholder
        # and keeps this request (requestId) open; `send_thread` may be called
        # later, when the build finishes (OPT-012).
        on_status = function(status, text = NULL) {
          session$sendCustomMessage(
            paste0(input_id, ":status"),
            list(status = status, text = text, threadId = msg$threadId)
          )
        },
        cursor = if (is_older_history) msg$cursor else NULL,
        limit = msg$limit %||% 50L
      ))
      return()
    }

    thread_id <- msg$threadId %||% "default"
    is_reload <- identical(msg$type, "reload")
    selection_visible <- !identical(msg$ideContext$selectionVisible, FALSE)
    submission_id <- as.character(msg$submissionId %||% "")
    has_reserved_context <- FALSE
    reserved_context <- NULL
    if (nzchar(submission_id) &&
        exists(submission_id, envir = reserved_ide_contexts, inherits = FALSE)) {
      has_reserved_context <- TRUE
      reserved_context <- get(submission_id, envir = reserved_ide_contexts, inherits = FALSE)
      rm(list = submission_id, envir = reserved_ide_contexts)
    }
    # Reload never receives current selection. A deferred explicit submit
    # consumes the snapshot captured at click time (including an empty snapshot);
    # ordinary submits keep the existing observer-time immutable sampling.
    ide_context <- if (is_reload) NULL
      else if (has_reserved_context) reserved_context
      else if (is.function(ide_context_provider))
        .read_ide_context(
          ide_context_provider,
          selection_visible,
          thread_id = thread_id,
          project = msg$project
        )
      else NULL

    # 划词引用：首次发送与 reload 都使用该 turn 自带的原始 quote；reload 不采样
    # 当前 IDE selection，但必须保留原 turn 的引用上下文。
    user_text <- msg$text
    quote <- msg$quote
    if (is.list(quote) && nzchar(trimws(quote$text %||% "")))
      user_text <- .prepend_quote(user_text, quote$text)

    incoming_run_id <- msg$runId %||% NULL
    incoming_project <- msg$project %||% working_dir
    if (!is.null(incoming_run_id) && !is.null(incoming_project) &&
        length(incoming_project) && !is.na(incoming_project[[1L]]) &&
        nzchar(as.character(incoming_project[[1L]]))) {
      assign(
        incoming_run_id, as.character(incoming_project[[1L]]),
        envir = run_projects
      )
    }
    if (is.character(incoming_run_id) && length(incoming_run_id) == 1L &&
        !is.na(incoming_run_id) && nzchar(incoming_run_id)) {
      assign(incoming_run_id, proc.time()[["elapsed"]], envir = run_submitted_at)
    }
    run_scheduler$invoke(
      thread_id,
      incoming_run_id,
      user_text,
      is_reload,
      msg$attachments %||% list(),
      ide_context,
      msg$project,
      normalize_continuation_kind(msg$continuationKind),
      isTRUE(msg$resumeInterrupted)
    )
  }, ignoreNULL = TRUE, ignoreInit = TRUE)

  shiny::observeEvent(session$input[[paste0(input_id, "_a2ui_recovery")]], {
    a2ui_transport$recover(session$input[[paste0(input_id, "_a2ui_recovery")]])
  }, ignoreNULL = TRUE, ignoreInit = TRUE)

  shiny::observeEvent(session$input[[paste0(input_id, "_a2ui_action")]], {
    a2ui_transport$handle_action(session$input[[paste0(input_id, "_a2ui_action")]])
  }, ignoreNULL = TRUE, ignoreInit = TRUE)

  shiny::observeEvent(session$input[[paste0(input_id, "_a2ui_error")]], {
    .a2ui_handle_renderer_error(
      a2ui_error_handler,
      session$input[[paste0(input_id, "_a2ui_error")]],
      a2ui_transport$has_surface
    )
  }, ignoreNULL = TRUE, ignoreInit = TRUE)

  shiny::observeEvent(session$input[[paste0(input_id, "_a2ui_restore")]], {
    # Browser/client restore is intentionally untrusted. Server authority is
    # established only by send_thread(..., a2ui_checkpoint=).
    invisible(NULL)
  }, ignoreNULL = TRUE, ignoreInit = TRUE)

  # Initial blank-thread warmup remains opt-in and one-shot. History loads are
  # deliberately transcript-only and rely on lazy resume when the user sends.
  if (isTRUE(prewarm) && is.function(.warmup_fn)) {
    shiny::observeEvent(session$input[[paste0(input_id, "_warmup")]], {
      msg <- session$input[[paste0(input_id, "_warmup")]]
      tid <- if (is.list(msg)) msg$threadId else NULL
      schedule_warmup(tid, if (is.list(msg)) msg$project else NULL, delay = 0.1)
    }, once = TRUE, ignoreNULL = TRUE, ignoreInit = TRUE)
    # 0.5.9.9015: the page sends `<id>_prewarm` the first time the user clicks
    # or types in the composer of a loaded history conversation (once per
    # conversation per page). The CLI then connects and resumes in the
    # background, so the first Send reuses it. Same queue and guards as the
    # initial warmup (lower priority than any run, memory guard, idempotent per
    # thread); idle reclaim closes it like any other client.
    shiny::observeEvent(session$input[[paste0(input_id, "_prewarm")]], {
      msg <- session$input[[paste0(input_id, "_prewarm")]]
      tid <- if (is.list(msg)) msg$threadId else NULL
      if (!is.character(tid) || length(tid) != 1L || is.na(tid) || !nzchar(tid)) return()
      if (is.function(handler_thread_running) &&
          isTRUE(tryCatch(handler_thread_running(tid), error = function(e) FALSE))) return()
      schedule_warmup(tid, if (is.list(msg)) msg$project else NULL)
    }, ignoreNULL = TRUE, ignoreInit = TRUE)
  }

  shiny::observeEvent(session$input[[paste0(input_id, "_tool_result_chunk")]], {
    msg <- session$input[[paste0(input_id, "_tool_result_chunk")]]
    scalar_chr <- function(value) {
      if (!is.character(value) || length(value) != 1L || is.na(value) || !nzchar(value)) NULL
      else value
    }
    request_id <- scalar_chr(msg$requestId)
    handle <- scalar_chr(msg$handle)
    thread_id <- scalar_chr(msg$threadId)
    tool_call_id <- scalar_chr(msg$toolCallId)
    if (is.null(request_id) || is.null(handle) || is.null(thread_id) || is.null(tool_call_id)) {
      return()
    }
    chunk <- tryCatch(
      lazy_store_for_handle(handle)$read_chunk(
        handle = handle,
        generation = msg$generation,
        thread_id = thread_id,
        tool_call_id = tool_call_id,
        offset = msg$offset,
        max_bytes = msg$maxBytes
      ),
      error = function(e) NULL
    )
    response <- list(
      handle = handle,
      generation = msg$generation,
      threadId = thread_id,
      toolCallId = tool_call_id,
      requestId = request_id,
      offset = msg$offset
    )
    if (is.null(chunk)) {
      response$error <- "Tool result chunk is unavailable or stale."
    } else {
      response$text <- chunk$text
      response$nextOffset <- chunk$nextOffset
      response$done <- chunk$done
    }
    session$sendCustomMessage(paste0(input_id, ":tool-result-chunk"), response)
  }, ignoreNULL = TRUE, ignoreInit = TRUE)

  # One ordered, idempotent session finalizer owns every session resource.
  handler_cleanup <- attr(handler, "cleanup")
  session_finalized <- FALSE
  teardown_session <- function() {
    for (name in ls(turn_files_cancels)) {
      cancel <- turn_files_cancels[[name]]
      if (is.function(cancel)) tryCatch(cancel(), error = function(e) NULL)
    }
    if (session_finalized) return(invisible(FALSE))
    session_finalized <<- TRUE
    diagnostics_closing <<- TRUE
    if (!is.null(file_download)) tryCatch(file_download$close(), error = function(error) NULL)
    if (!is.null(file_reference_queue)) {
      tryCatch(file_reference_queue$close(), error = function(error) message(
        "[shinyAssistantUI] File reference cleanup failed: ", conditionMessage(error)
      ))
    }

    if (!is.null(telemetry_observer)) {
      tryCatch(telemetry_observer$destroy(), error = function(error) NULL)
      telemetry_observer <<- NULL
    }
    if (!is.null(diagnostics_writer)) {
      tryCatch(diagnostics_writer$stop_timer(), error = function(error) NULL)
    }
    tryCatch(run_scheduler$close(), error = function(error) NULL)
    warmup_closed <<- TRUE
    warmup_queue <<- character()
    if (is.function(warmup_timer)) tryCatch(warmup_timer(), error = function(error) NULL)
    if (is.function(warmup_yield_timer)) {
      tryCatch(warmup_yield_timer(), error = function(error) NULL)
    }
    warmup_timer <<- NULL
    warmup_yield_timer <<- NULL
    if (is.function(warmup_cancel)) {
      cancel <- warmup_cancel
      warmup_cancel <<- NULL
      warmup_serial <<- warmup_serial + 1L
      tryCatch(cancel(), error = function(error) NULL)
    }
    kept_threads <- character()
    if (keep_runs_on_disconnect) {
      # Plan 203: hand running replies over instead of cancelling them.
      kept_threads <- ls(active_run_ids, all.names = TRUE)
      for (thread_id in kept_threads) {
        diagnostics_emit("run_state", list(phase = "detached"), thread_id,
                         get0(thread_id, envir = active_run_ids, inherits = FALSE))
      }
      if (length(kept_threads)) rm(list = kept_threads, envir = cancel_fns)
    } else {
      for (thread_id in ls(active_run_ids, all.names = TRUE)) {
        assign(thread_id, TRUE, envir = cancel_flags)
      }
    }
    cancellations <- if (keep_runs_on_disconnect) list() else as.list(cancel_fns, all.names = TRUE)
    if (length(cancellations)) rm(list = names(cancellations), envir = cancel_fns)
    for (cancel in cancellations) {
      tryCatch(
        suspendInterrupts(cancel()),
        interrupt = function(error) message(
          "[shinyAssistantUI] Session cancellation interrupted: ", conditionMessage(error)
        ),
        error = function(error) message(
          "[shinyAssistantUI] Session cancellation failed: ", conditionMessage(error)
        )
      )
    }
    if (is.function(.teardown_fn)) {
      tryCatch(.teardown_fn(), error = function(error) NULL)
    }

    if (diagnostics_active && diagnostics_owned && !is.null(diagnostics_writer)) {
      tryCatch(diagnostics_writer$write_event(
        "backend", "cleanup_start", list(cleanup_state = "start"),
        flush_now = TRUE
      ), error = function(error) NULL)
    }
    if (keep_runs_on_disconnect) {
      .run_handler_cleanup(function() handler_detach_ui_owner(ui_owner, keep_active = TRUE))
      # Approvals this page was asked for wait for the next page instead of being
      # refused; the handler shows them again there.
      for (key in ls(approval_resolvers)) {
        entry <- get0(key, envir = approval_resolvers)
        adopted <- !is.null(entry) && entry$thread %in% kept_threads &&
          is.function(handler_adopt_pending_approval) &&
          isTRUE(tryCatch(handler_adopt_pending_approval(entry$thread, key, entry$fn),
                          error = function(e) FALSE))
        if (adopted) rm(list = key, envir = approval_resolvers)
      }
    }
    cancel_pending_approvals()
    lazy_tool_results$cleanup()
    lazy_tool_full$cleanup()
    if (keep_runs_on_disconnect) {
      NULL  # already detached above, keeping running replies
    } else if (is.function(handler_detach_ui_owner)) {
      .run_handler_cleanup(function() handler_detach_ui_owner(ui_owner))
    } else if (is.function(handler_cleanup)) {
      .run_handler_cleanup(handler_cleanup)
    }
    if (diagnostics_active && diagnostics_owned && !is.null(diagnostics_writer)) {
      tryCatch(diagnostics_writer$write_event(
        "backend", "cleanup_end", list(cleanup_state = "end"),
        flush_now = TRUE
      ), error = function(error) NULL)
      tryCatch(diagnostics_writer$close(), error = function(error) NULL)
    }
    if (is.function(diagnostics_unbind)) {
      tryCatch(diagnostics_unbind(), error = function(error) NULL)
      diagnostics_unbind <<- NULL
    }
    invisible(TRUE)
  }
  session$onSessionEnded(teardown_session)

  invisible(list(
    clear = function() {
      session$sendCustomMessage(paste0(input_id, ":clear"), list())
    },
    send_a2ui = function(operations, thread_id = "default", run_id,
                         event_id = NULL, sequence = NULL) {
      a2ui_transport$send(thread_id, run_id, operations, event_id, sequence)
    },
    send_ag_ui_activity = function(event, thread_id = "default", run_id,
                                    event_id = NULL, sequence = NULL) {
      active_match <- identical(
        get0(thread_id, envir = active_run_ids, inherits = FALSE), run_id
      )
      a2ui_transport$send_activity(
        thread_id, run_id, event, event_id, sequence,
        allow_new_surfaces = active_match
      )
    },
    a2ui_checkpoint = function(thread_id = "default") {
      a2ui_transport$checkpoint(thread_id)
    },
    a2ui_capabilities = function() config$a2ui %||% NULL,
    # 注意：thread_id 默认 "default"。若用户已新建/切换线程（id 为随机生成值），
    # 必须显式传入当前 thread_id，否则消息路由到不存在的 "default" 线程被静默丢弃。
    send_tool_call = function(tool_call_id, tool_name, args = list(), thread_id = "default") {
      cbs <- make_callbacks(thread_id)
      cbs$on_tool_call(tool_call_id, tool_name, args)
    },
    send_tool_result = function(tool_call_id, result, is_error = FALSE, thread_id = "default") {
      cbs <- make_callbacks(thread_id)
      cbs$on_tool_result(tool_call_id, result, is_error)
    },
    send_sessions = function(sessions) {
      pending_sessions <<- sessions
      session$sendCustomMessage(paste0(input_id, ":sessions"), sessions)
    },
    # 本地 skills / commands 热更新(切换工作目录后重载新项目 .claude 的 skills)。
    send_commands = function(commands) {
      session$sendCustomMessage(paste0(input_id, ":commands"),
                                list(commands = commands))
    },
    # 推送当前工作目录 + 最近目录列表给 UI（切目录时先发这个，再重推 sessions）。
    send_working_dir = function(dir, recent = list()) {
      session$sendCustomMessage(paste0(input_id, ":working-dir"),
                                list(dir = dir, recent = recent))
    },
    send_git_branch = function(project, branch = NULL) {
      session$sendCustomMessage(
        paste0(input_id, ":git-branch"),
        list(project = project, branch = branch)
      )
    },
    # 推送工作目录收藏夹列表给 UI。
    send_projects = function(projects) {
      session$sendCustomMessage(paste0(input_id, ":projects"),
                                list(projects = as.list(as.character(projects))))
    }
  ))
}

# Normalize old addin field names and the versioned provider contract into a
# single server-side shape. Browser policy may hide selection text, while active
# file metadata remains available.
.normalize_ide_context <- function(context, selection_visible = TRUE) {
  if (is.null(context) || !is.list(context)) return(NULL)
  scalar_chr <- function(x) {
    if (is.null(x) || !length(x) || is.na(x[[1L]]) || !nzchar(as.character(x[[1L]]))) NULL
    else as.character(x[[1L]])
  }
  scalar_int <- function(x) {
    value <- suppressWarnings(as.integer(x %||% NA_integer_))
    if (!length(value) || is.na(value[[1L]])) NULL else value[[1L]]
  }
  active_file <- scalar_chr(context$active_file %||% context$activeFile %||% context$path)
  relative_path <- scalar_chr(context$relative_path %||% context$relativePath %||% context$rel)
  selection_text <- scalar_chr(context$selection_text %||% context$selectionText %||% context$selection)
  cursor_text <- scalar_chr(context$cursor_text %||% context$cursorText)
  if (!isTRUE(selection_visible)) { selection_text <- NULL; cursor_text <- NULL }  # 眼睛关 → 一并不发
  normalized <- list(
    active_file = active_file,
    relative_path = relative_path,
    selection_text = selection_text,
    start_line = scalar_int(context$start_line %||% context$startLine %||% context$first_line),
    end_line = scalar_int(context$end_line %||% context$endLine %||% context$last_line),
    cursor_text = cursor_text,
    cursor_line = scalar_int(context$cursor_line %||% context$cursorLine),
    cursor_start = scalar_int(context$cursor_start %||% context$cursorStart),
    cursor_end = scalar_int(context$cursor_end %||% context$cursorEnd),
    selection_visible = isTRUE(selection_visible),
    document_version = context$document_version %||% context$documentVersion
  )
  if (all(vapply(normalized[c("active_file", "relative_path", "selection_text")], is.null, logical(1))))
    return(NULL)
  normalized
}

.read_ide_context <- function(provider, selection_visible = TRUE,
                              thread_id = NULL, project = NULL) {
  if (!is.function(provider)) return(NULL)
  raw <- tryCatch(
    .call_thread_provider(provider, thread_id, project),
    error = function(e) NULL
  )
  .normalize_ide_context(raw, selection_visible = selection_visible)
}

.ide_context_metadata <- function(context) {
  if (is.null(context)) return(NULL)
  text <- context$selection_text
  list(
    activeFile = context$active_file,
    relativePath = context$relative_path,
    startLine = context$start_line,
    endLine = context$end_line,
    hasSelection = !is.null(text) && nzchar(text),
    selectionChars = if (is.null(text)) 0L else nchar(text),
    selectionVisible = isTRUE(context$selection_visible),
    documentVersion = context$document_version
  )
}

# Run backend cleanup to completion even when RStudio's Viewer Stop has already
# queued a user interrupt. processx::process$wait() is interruptible, so merely
# catching `error` is insufficient (`interrupt` does not inherit from `error`).
.run_handler_cleanup <- function(cleanup) {
  if (!is.function(cleanup)) return(invisible(NULL))
  tryCatch(
    suspendInterrupts(cleanup()),
    interrupt = function(e) NULL,
    error = function(e) NULL
  )
  invisible(NULL)
}

# NULL-coalescing helper. Intentionally kept separate from the copy in
# handlers.R: the backend layer (handlers.R + ellmer_store.R) is designed to be
# extractable into a standalone package (see .claude/plans/02-runtime-extraction.md),
# so the widget layer keeps its own copy to stay self-sufficient post-split.
`%||%` <- function(x, y) if (is.null(x)) y else x

# OPT-018 (Plan 186): dark mode is temporarily disabled. Every accepted
# `dark_mode` value resolves to light; asking for dark warns once per R session.
.aui_dark_mode_state <- new.env(parent = emptyenv())
.aui_dark_mode_state$warned <- FALSE

.aui_resolve_dark_mode <- function(dark_mode) {
  if (!identical(dark_mode, FALSE) && !isTRUE(.aui_dark_mode_state$warned)) {
    .aui_dark_mode_state$warned <- TRUE
    warning(
      "`dark_mode` is temporarily disabled; the widget renders the light theme ",
      "(the dark palette left the composer and tool results unreadable).",
      call. = FALSE
    )
  }
  FALSE
}

# `<id>:task` payload. Plan 191 adds the task tree (`parentTaskId`,
# `ownedBySubagent`, `taskType`, `subagentType`) and `tasks` for kind
# "snapshot" (the CLI's list of everything running in the background).
.task_message_payload <- function(task_id, kind, description = NULL, status = NULL,
                                  tool_name = NULL, summary = NULL, thread_id = NULL,
                                  run_id = NULL, task_type = NULL, parent_task_id = NULL,
                                  owned_by_subagent = NULL, subagent_type = NULL,
                                  tasks = NULL, tool_use_id = NULL, text = NULL,
                                  entries = NULL, ...) {
  payload <- list(taskId = task_id, kind = kind, description = description,
                  status = status, toolName = tool_name, summary = summary,
                  threadId = thread_id, runId = run_id)
  if (!is.null(task_type)) payload$taskType <- task_type
  if (!is.null(parent_task_id)) payload$parentTaskId <- parent_task_id
  if (isTRUE(owned_by_subagent)) payload$ownedBySubagent <- TRUE
  if (!is.null(subagent_type)) payload$subagentType <- subagent_type
  if (!is.null(tool_use_id)) payload$toolUseId <- tool_use_id
  if (identical(kind, "output") && is.character(text) && length(text) == 1L) payload$text <- text
  if (identical(kind, "log") && is.list(entries)) payload$entries <- unname(entries)
  if (identical(kind, "snapshot")) payload$tasks <- if (is.list(tasks)) unname(tasks) else list()
  payload
}

# Plan 203: while a reply is still running in the background, its history does
# not "stop" at a tool call: mark the last message so the browser shows no
# interrupted-turn notice (and drop the stop time).
.mark_last_still_running <- function(messages) {
  if (!is.list(messages) || !length(messages)) return(messages)
  last <- messages[[length(messages)]]
  if (!is.list(last)) return(messages)
  custom <- if (is.list(last$metadata) && is.list(last$metadata$custom)) last$metadata$custom else list()
  custom$endedAt <- NULL
  custom$stillRunning <- TRUE
  if (!is.list(last$metadata)) last$metadata <- list()
  last$metadata$custom <- custom
  messages[[length(messages)]] <- last
  messages
}
