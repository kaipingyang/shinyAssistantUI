# Gate (0.5.9.9015): CLI cold connect.
#
# Part 1 (R, no browser): a Claude CLI connection that resumes a session (fake CLI
# answering initialize after AUI_SLOW_INIT_SECS, default 1.5) starts in the same tick
# as the first history page of a large synthetic conversation (AUI_GATE_MB, default
# 120 MB, sidecar already built). A later heartbeat every 50 ms records the largest
# gap while the connection initializes (a foreground send waits on it). "before" = no deferral and the old readRDS
# sidecar read; "after" = this version. After: the gap stays under 0.5 s, the
# connection settles within the init delay + 0.5 s, and the page still arrives.
#
# Part 2 (headless Chromium): an app with prewarm on and two history conversations.
# Opening a conversation starts no CLI; the first click/keystroke in its composer
# starts exactly one (more clicks and keys do not); the Send afterwards gets its
# reply without waiting for initialize again, and its send_timing row says
# reusedClient=true, prewarmed=true. A conversation sent without a prior click is
# timed for comparison.
#
# Everything lives in a temporary HOME / CLAUDE_CONFIG_DIR; no provider, nothing run.
#   AUI_VERIFY_LIB=<temp lib> Rscript tests/verify/verify_cli_cold_connect.R
#   Optional: AUI_GATE_PART=1|2, AUI_GATE_MB, AUI_SLOW_INIT_SECS.
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
`%||%` <- function(x, y) if (is.null(x) || !length(x)) y else x
lib <- Sys.getenv("AUI_VERIFY_LIB")
if (nzchar(lib)) .libPaths(c(lib, .libPaths()))
part <- Sys.getenv("AUI_GATE_PART", "")
init_secs <- as.numeric(Sys.getenv("AUI_SLOW_INIT_SECS", "1.5"))
gate_mb <- as.numeric(Sys.getenv("AUI_GATE_MB", "120"))
source_root <- normalizePath(".")
fixture <- file.path(source_root, "tests", "verify", "fixtures", "claude_slow_init.py")
stopifnot(file.exists(fixture), nzchar(Sys.which("python3")))

suppressPackageStartupMessages({
  library(later); library(shinyAssistantUI); loadNamespace("ClaudeAgentSDK")
})
if (nzchar(lib)) stopifnot(startsWith(find.package("shinyAssistantUI"), normalizePath(lib)))
cat(sprintf("[gate] shinyAssistantUI %s at %s\n", format(packageVersion("shinyAssistantUI")),
            find.package("shinyAssistantUI")))
ns <- asNamespace("shinyAssistantUI")
fail <- character()
chk <- function(name, ok, detail = "") {
  ok <- isTRUE(ok); cat(sprintf("[%s] %-62s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) fail <<- c(fail, name)
}

root <- tempfile("cold-gate-home-"); dir.create(root, mode = "0700")
config <- file.path(root, "claude-config")
Sys.setenv(HOME = root, CLAUDE_CONFIG_DIR = config, AUI_SLOW_INIT_SECS = format(init_secs),
           SHINYASSISTANTUI_HOME = file.path(root, ".shinyassistantui"),
           CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1")
# The CLI wrapper logs every start (one line per process) and runs the fixture.
cli_dir <- file.path(root, "bin"); dir.create(cli_dir)
cli <- file.path(cli_dir, "claude")
writeLines(c("#!/bin/sh", sprintf("echo start >> '%s'", file.path(root, "cli-starts.log")),
             sprintf("exec python3 '%s' \"$@\"", fixture)), cli)
Sys.chmod(cli, "0755")
cli_starts <- function() {
  path <- file.path(root, "cli-starts.log")
  if (file.exists(path)) length(readLines(path, warn = FALSE)) else 0L
}

json <- function(x) as.character(jsonlite::toJSON(x, auto_unbox = TRUE, null = "null"))
write_history <- function(path, sid, cwd, mb, tag) {
  payload <- paste(rep("synthetic tool output line for the cold-connect gate", 300), collapse = "\n")
  con <- file(path, open = "wb"); on.exit(close(con), add = TRUE)
  written <- 0; n <- 0L; parent <- NULL
  repeat {
    n <- n + 1L
    common <- list(sessionId = sid, cwd = cwd, timestamp = "2026-12-20T00:00:00.000Z",
                   isSidechain = FALSE, userType = "external")
    id <- function(p) sprintf("%s%07d-0000-4000-8000-000000000000", p, n)
    tool <- sprintf("toolu_cold_%07d", n)
    lines <- c(
      json(c(list(type = "user", uuid = id("a"), parentUuid = parent,
                  message = list(role = "user", content = paste("Question", n))), common)),
      json(c(list(type = "assistant", uuid = id("b"), parentUuid = id("a"), message = list(
        role = "assistant", content = list(list(type = "tool_use", id = tool, name = "Bash",
                                                input = list(command = paste("echo", n)))))), common)),
      json(c(list(type = "user", uuid = id("c"), parentUuid = id("b"), message = list(
        role = "user", content = list(list(type = "tool_result", tool_use_id = tool,
                                           content = if (mb > 0) payload else "ok",
                                           is_error = FALSE)))), common)),
      json(c(list(type = "assistant", uuid = id("d"), parentUuid = id("c"), message = list(
        role = "assistant", content = list(list(type = "text", text = paste0(tag, " ", n))))), common))
    )
    bytes <- charToRaw(enc2utf8(paste0(paste(lines, collapse = "\n"), "\n")))
    writeBin(bytes, con)
    written <- written + length(bytes)
    parent <- id("d")
    if (written >= mb * 1024^2) break
  }
  invisible(path)
}

# ── Part 1 ────────────────────────────────────────────────────────────────────
if (part %in% c("", "1")) {
  project <- file.path(root, "work", "big"); dir.create(project, recursive = TRUE)
  sid <- "66666666-6666-4666-8666-666666666666"
  pdir <- ClaudeAgentSDK:::.get_project_dir(project); dir.create(pdir, recursive = TRUE)
  transcript <- file.path(pdir, paste0(sid, ".jsonl"))
  write_history(transcript, sid, project, gate_mb, "BIG_HISTORY")
  cap <- ns$.claude_history_index_capability(); stopifnot(isTRUE(cap$ok))
  index <- ns$.load_claude_history_index(transcript, sdk_version = cap$version)
  sidecar <- ns$.claude_history_sidecar_path(transcript, ns$.claude_history_cache_root())
  stopifnot(startsWith(normalizePath(sidecar), normalizePath(root)))
  cat(sprintf("[gate] transcript %.0f MB, %d records, sidecar %.1f MB\n",
              file.size(transcript) / 1024^2, length(index$entries), file.size(sidecar) / 1024^2))
  rm(index); invisible(gc(FALSE))

  hb <- new.env(); hb$t <- numeric(); hb$on <- FALSE
  beat <- function() { hb$t <- c(hb$t, as.numeric(Sys.time())); if (hb$on) later::later(beat, 0.05) }
  spin <- function(secs) { until <- as.numeric(Sys.time()) + secs
    while (as.numeric(Sys.time()) < until) later::run_now(0.01) }
  new_reader <- ns$.read_history_sidecar_bytes
  run_case <- function(label, defer_secs, reader, with_page = TRUE) {
    options(shinyAssistantUI.history_defer_connect_secs = defer_secs)
    assignInNamespace(".read_history_sidecar_bytes", reader, ns = "shinyAssistantUI")
    on.exit(assignInNamespace(".read_history_sidecar_bytes", new_reader, ns = "shinyAssistantUI"))
    map <- file.path(root, paste0("map-", label, ".rds"))
    thread <- paste0("thread-", label)
    ns$.update_claude_session_map(map, thread, sid)
    handler <- make_claude_handler(
      options = ClaudeAgentSDK::ClaudeAgentOptions(
        cwd = project, cli_path = cli, permission_mode = "default",
        permission_prompt_tool_name = "stdio", include_partial_messages = TRUE),
      session_map_path = map, memory_guard_config = list(enabled = FALSE))
    loader <- make_claude_session_loader(map)
    st <- new.env()
    invisible(gc(FALSE))
    hb$t <- numeric(); hb$on <- TRUE; later::later(beat, 0); spin(0.3)
    t0 <- as.numeric(Sys.time())
    later::later(function() {
      w0 <- as.numeric(Sys.time())
      # A foreground send: the connect is what the user waits for.
      args <- list(
        message = "hello", thread_id = thread, attachments = list(), is_reload = FALSE,
        project = project,
        on_chunk = function(text) NULL, on_thinking = function(text) NULL,
        on_tool_call = function(...) NULL, on_tool_result = function(...) NULL,
        is_cancelled = function() FALSE,
        wait_for_approval = function(...) promises::promise_resolve(list(approved = FALSE)),
        on_done = function(...) st$done <- as.numeric(Sys.time()),
        on_error = function(message) { st$error <- message; st$done <- as.numeric(Sys.time()) },
        on_warming = function(active, resuming = FALSE) {
          if (!isTRUE(active) && is.null(st$connected)) st$connected <- as.numeric(Sys.time())
        })
      declared <- names(formals(handler))
      if (!"..." %in% declared) args <- args[intersect(names(args), declared)]
      st$value <- do.call(handler, args)
      st$sync_call <- as.numeric(Sys.time()) - w0
      if (!with_page) { st$page <- 0; st$messages <- 0L; return(invisible(NULL)) }
      # The page is requested while the CLI is initializing.
      later::later(function() loader(sid, "thread-page", function(messages, ...) {
        st$page <- as.numeric(Sys.time()); st$messages <- length(messages)
      }, limit = 50L, project = project, on_status = function(status, text = NULL) {
        st$statuses <- unique(c(st$statuses, status))
      }), 0.3)
    }, 0)
    deadline <- t0 + init_secs + 120
    while ((is.null(st$done) || is.null(st$page)) && as.numeric(Sys.time()) < deadline) {
      later::run_now(0.01)
    }
    spin(0.2); hb$on <- FALSE; spin(0.1)
    t_conn <- st$connected %||% as.numeric(Sys.time())
    ts <- hb$t
    # Beats up to the moment the connection settled (work it triggers afterwards
    # is not part of the connect).
    window <- c(max(c(t0, ts[ts < t0])), ts[ts >= t0 & ts <= t_conn], t_conn)
    out <- list(gap = max(diff(window)), connect = t_conn - t0,
                page = (st$page %||% NA_real_) - t0, messages = st$messages %||% 0L,
                statuses = paste(st$statuses %||% "-", collapse = "|"), error = st$error)
    cat(sprintf("[gate] %-6s send call %.3f s, reply at %.2f s\n", label, st$sync_call %||% NA,
                (st$done %||% NA_real_) - t0))
    cat(sprintf("[gate] %-6s connect %.2f s  max gap during connect %.3f s  page at %.2f s (%d msgs, %s)%s\n",
                label, out$connect, out$gap, out$page, out$messages, out$statuses,
                if (is.null(out$error)) "" else paste(" error:", out$error)))
    attr(handler, "cleanup")()
    out
  }
  invisible(run_case("warm", 5, new_reader, with_page = FALSE))
  alone <- run_case("alone", 5, new_reader, with_page = FALSE)
  before <- run_case("before", 0, function(sidecar) readRDS(sidecar))
  after <- run_case("after", 5, new_reader)
  chk("part1: connection settles without error", is.null(after$error), after$error %||% "")
  # The connect itself (process start, SDK setup) has a gap of its own ("alone").
  chk("part1: max main-loop gap during cold connect < 0.5 s or <= alone + 0.1 s",
      after$gap < 0.5 || after$gap <= alone$gap + 0.1,
      sprintf("alone %.3f s, before %.3f s, after %.3f s", alone$gap, before$gap, after$gap))
  chk("part1: history page does not delay the connect (<= alone + 0.3 s)",
      after$connect <= alone$connect + 0.3,
      sprintf("alone %.2f s, before %.2f s, after %.2f s (init %.1f s)",
              alone$connect, before$connect, after$connect, init_secs))
  chk("part1: history page still arrives", after$messages > 0 && is.finite(after$page),
      sprintf("before %.2f s, after %.2f s", before$page, after$page))
  options(shinyAssistantUI.history_defer_connect_secs = NULL)
}

# ── Part 2 ────────────────────────────────────────────────────────────────────
if (part %in% c("", "2")) {
  suppressPackageStartupMessages({ library(chromote); library(callr); library(jsonlite) })
  web <- file.path(root, "web"); dir.create(web)
  sessions <- c(Alpha = "77777777-7777-4777-8777-777777777777",
                Beta = "88888888-8888-4888-8888-888888888888")
  pdir <- file.path(config, "projects", gsub("[^a-zA-Z0-9]", "-", web))
  dir.create(pdir, recursive = TRUE)
  for (title in names(sessions)) {
    write_history(file.path(pdir, paste0(sessions[[title]], ".jsonl")), sessions[[title]], web, 0,
                  paste0("HISTORY_READY_", title))
  }
  unlink(file.path(root, "cli-starts.log"))
  port <- httpuv::randomPort()
  stderr <- file.path(root, "app.err")
  app <- callr::r_bg(function(web, root, port, sessions, cli) {
    suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI); library(ClaudeAgentSDK) })
    map <- file.path(root, "web-session-map.rds")
    handler <- make_claude_handler(
      options = ClaudeAgentOptions(cwd = web, cli_path = cli, include_partial_messages = TRUE,
                                   permission_mode = "default", permission_prompt_tool_name = "stdio"),
      session_map_path = map, cwd_provider = function(...) web,
      memory_guard_config = list(enabled = FALSE))
    onStop(attr(handler, "cleanup"))
    ui <- bslib::page_fluid(tags$head(tags$link(rel = "icon", href = "data:,")),
                            assistantUIOutput("chat", height = "94vh"))
    server <- function(input, output, session) {
      loader <- make_claude_session_loader(map)
      api <- assistantUIServer(
        "chat", handler, persistence = "server", show_thread_list = TRUE, prewarm = TRUE,
        diagnostics = TRUE,
        on_session_load = function(session_id, thread_id, send_thread, cursor = NULL,
                                   limit = 50L, project = NULL, on_status = NULL) {
          loader(session_id, thread_id, send_thread, cursor, limit, project, on_status)
        })
      session$onFlushed(function() {
        api$send_sessions(list(sessions = lapply(names(sessions), function(title)
          list(id = sessions[[title]], title = title, project = web))))
      }, once = TRUE)
    }
    runApp(shinyApp(ui, server), host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(web = web, root = root, port = port, sessions = sessions, cli = cli),
  supervise = TRUE, stderr = stderr, stdout = file.path(root, "app.out"))
  b <- NULL
  cleanup <- make_verification_cleanup(function() b, function() app)
  for (i in 1:300) {
    if (!app$is_alive() || (file.exists(stderr) &&
        any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE)))) break
    Sys.sleep(0.1)
  }
  stopifnot(app$is_alive())
  b <- ChromoteSession$new(width = 1200, height = 900)
  errs <- 0L
  b$Runtime$enable()
  b$Runtime$exceptionThrown(callback_ = function(m) errs <<- errs + 1L)
  ev <- function(js) tryCatch(b$Runtime$evaluate(js, returnByValue = TRUE)$result$value, error = function(e) NULL)
  waitf <- function(js, secs = 20, step = 0.05) {
    t <- Sys.time() + secs
    while (Sys.time() < t) { if (isTRUE(ev(js))) return(TRUE); Sys.sleep(step) }
    FALSE
  }
  has <- function(text, n = 1L) sprintf(
    "(document.body.innerText.split(%s).length - 1) >= %d", toJSON(text, auto_unbox = TRUE), n)
  b$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); b$Page$loadEventFired()
  chk("part2: page mounts", waitf("!!document.querySelector('[contenteditable=true]')", 40))
  select <- function(title) {
    waitf(sprintf("(()=>{const row=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(x=>x.innerText.includes(%s));const btn=row?.querySelector('[data-slot=aui_thread-list-item-trigger]');if(!btn)return false;btn.click();return true})()",
                  toJSON(title, auto_unbox = TRUE)), 20) &&
      waitf(has(paste0("HISTORY_READY_", title)), 20)
  }
  click_composer <- function() {
    box <- ev("(()=>{const r=document.querySelector('[contenteditable=true]').getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()")
    for (type in c("mousePressed", "mouseReleased")) {
      b$Input$dispatchMouseEvent(type = type, x = box[[1]], y = box[[2]], button = "left", clickCount = 1L)
    }
  }
  key <- function(k, code = k, vk = 0L, text = NULL) {
    args <- list(type = "keyDown", key = k, code = code, windowsVirtualKeyCode = vk)
    if (!is.null(text)) args$text <- text
    do.call(b$Input$dispatchKeyEvent, args)
    b$Input$dispatchKeyEvent(type = "keyUp", key = k, code = code, windowsVirtualKeyCode = vk)
  }
  send_timed <- function(text, reply_count) {
    ev("document.querySelector('[contenteditable=true]').focus(); true")
    b$Input$insertText(text = text); Sys.sleep(0.2)
    t0 <- Sys.time()
    key("Enter", vk = 13L)
    ok <- waitf(has("SLOW_INIT_REPLY", reply_count), init_secs + 20, step = 0.02)
    list(ok = ok, secs = as.numeric(difftime(Sys.time(), t0, units = "secs")))
  }

  # prewarm = TRUE also warms the initial blank conversation at mount (one CLI).
  Sys.sleep(init_secs + 1)
  base <- cli_starts()
  chk("part2: Alpha history opens", select("Alpha"))
  Sys.sleep(init_secs + 1)
  chk("part2: opening a history conversation starts no CLI", cli_starts() == base,
      sprintf("starts=%d (mount warmup %d)", cli_starts(), base))
  click_composer(); Sys.sleep(0.1); click_composer()
  key("a", "KeyA", 65L, "a"); key("b", "KeyB", 66L, "b")
  Sys.sleep(init_secs + 1.5)
  chk("part2: composer click/keys start exactly one CLI", cli_starts() == base + 1L,
      sprintf("starts=%d", cli_starts()))
  key("Backspace", vk = 8L); key("Backspace", vk = 8L)
  alpha <- send_timed("hello alpha", 1L)
  if (!isTRUE(alpha$ok)) cat("[gate] debug page text:\n", substr(ev("document.body.innerText") %||% "", 1, 1500), "\n")
  chk("part2: Send after prewarm reuses the warm CLI", cli_starts() == base + 1L, sprintf("starts=%d", cli_starts()))
  chk("part2: reply after prewarm arrives without the init wait", alpha$ok && alpha$secs < init_secs,
      sprintf("%.2f s (init %.1f s)", alpha$secs, init_secs))

  chk("part2: Beta history opens", select("Beta"))
  beta <- send_timed("hello beta", 1L)
  chk("part2: cold Send (no prior click) still works", beta$ok && beta$secs >= init_secs,
      sprintf("%.2f s, starts=%d", beta$secs, cli_starts()))
  Sys.sleep(1.5)
  diag_dir <- file.path(root, ".shinyassistantui", "diagnostics")
  rows <- unlist(lapply(list.files(diag_dir, "^diag-v1-.*[.]jsonl$", full.names = TRUE),
                        readLines, warn = FALSE))
  rows <- lapply(rows[grepl("\"send_timing\"", rows, fixed = TRUE)], fromJSON)
  metric <- function(row, name) row$metrics[[name]] %||% row[[name]] %||% NA
  summary <- vapply(rows, function(row) sprintf("reused=%s prewarmed=%s cold=%sms firstEvent=%sms",
    metric(row, "reusedClient"), metric(row, "prewarmed"), metric(row, "coldConnectMs"),
    metric(row, "firstEventMs")), "")
  cat(sprintf("[gate] send_timing: %s\n", paste(summary, collapse = " | ")))
  chk("part2: first send_timing row reusedClient=true prewarmed=true",
      length(rows) >= 1L && identical(metric(rows[[1L]], "reusedClient"), "true") &&
        identical(metric(rows[[1L]], "prewarmed"), "true"),
      sprintf("rows=%d", length(rows)))
  chk("part2: no page exceptions", errs == 0L, sprintf("exceptions=%d", errs))
}

if (exists("cleanup", inherits = FALSE)) try(cleanup(), silent = TRUE)
unlink(root, recursive = TRUE, force = TRUE)
cat(sprintf("\n[gate] %s\n", if (length(fail)) paste("FAILED:", paste(fail, collapse = "; ")) else "ALL PASS"))
quit(status = if (length(fail)) 1L else 0L)
