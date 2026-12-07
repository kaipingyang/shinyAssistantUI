# Kiro backend adapter (spec addin-backend-decoupling task 2.2).

kiro_header_json <- function(id, cwd, updated, title = paste("Title", id),
                             parent = NULL, reason = "subagent", state_bytes = 0L) {
  header <- list(session_id = id, cwd = cwd, created_at = updated, updated_at = updated,
                 title = title)
  if (!is.null(parent)) header$parent_session_id <- parent
  header$session_created_reason <- reason
  header$session_state <- list(version = "v1", blob = strrep("x", state_bytes))
  jsonlite::toJSON(header, auto_unbox = TRUE, null = "null", pretty = TRUE)
}

make_kiro_sessions_dir <- function(envir = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = envir)
  project <- file.path(dir, "proj")
  other <- file.path(dir, "other")
  dir.create(project)
  dir.create(other)
  write <- function(id, ...) writeLines(kiro_header_json(id, ...), file.path(dir, paste0(id, ".json")))
  write("s-old", project, "2026-11-01T10:00:00.123456789Z")
  write("s-new", paste0(project, "/"), "2026-11-03T10:00:00.5Z", title = "Newest \"quoted\" title")
  write("s-mid", project, "2026-11-02T10:00:00Z", title = NULL)
  write("s-sub", project, "2026-11-04T10:00:00Z", parent = "s-new")
  write("s-other", other, "2026-11-05T10:00:00Z")
  # Huge header: 3 MB of session_state after the scalars (prefix read only).
  write("s-huge", project, "2026-10-01T10:00:00Z", state_bytes = 3 * 1024^2)
  writeLines("{ not json", file.path(dir, "s-corrupt.json"))
  writeLines("", file.path(dir, "s-empty.json"))
  writeLines("{\"version\":\"v1\"}", file.path(dir, "s-new.jsonl"))
  list(dir = dir, project = project, other = other)
}

test_that("list_kiro_sessions filters by cwd, skips subagents and bad files, newest first", {
  fx <- make_kiro_sessions_dir()
  out <- list_kiro_sessions(fx$project, root = fx$dir)
  ids <- vapply(out, `[[`, "", "id")
  expect_identical(ids, c("s-new", "s-mid", "s-old", "s-huge"))
  expect_identical(out[[1]]$title, "Newest \"quoted\" title")
  expect_identical(out[[1]]$preview, "Newest \"quoted\" title")
  # OPT-017: no title and no transcript prompt -> a label, never the raw id.
  expect_identical(out[[2]]$title, "Untitled Kiro session")
  expect_identical(out[[2]]$preview, "")
  expect_equal(out[[1]]$createdAt, as.numeric(as.POSIXct("2026-11-03 10:00:00", tz = "UTC")) * 1000 + 500)
  expect_false(out[[1]]$archived)
  expect_null(attr(out, "next_cursor"))
  expect_setequal(names(out[[1]]), c("id", "title", "preview", "createdAt", "archived"))

  other <- list_kiro_sessions(fx$other, root = fx$dir)
  expect_identical(vapply(other, `[[`, "", "id"), "s-other")
  all <- list_kiro_sessions(NULL, root = fx$dir)
  expect_setequal(vapply(all, `[[`, "", "id"), c("s-new", "s-mid", "s-old", "s-huge", "s-other"))
})

test_that("list_kiro_sessions pages with a cursor and marks archived ids", {
  fx <- make_kiro_sessions_dir()
  first <- list_kiro_sessions(fx$project, limit = 2, root = fx$dir, archived_ids = "s-mid")
  expect_identical(vapply(first, `[[`, "", "id"), c("s-new", "s-mid"))
  expect_true(first[[2]]$archived)
  expect_identical(attr(first, "next_cursor"), "2")
  second <- list_kiro_sessions(fx$project, limit = 2, cursor = attr(first, "next_cursor"),
                               root = fx$dir)
  expect_identical(vapply(second, `[[`, "", "id"), c("s-old", "s-huge"))
  expect_null(attr(second, "next_cursor"))
  expect_length(list_kiro_sessions(fx$project, cursor = "99", root = fx$dir), 0L)
})

test_that("list_kiro_sessions tolerates a missing directory and honours the option root", {
  expect_length(list_kiro_sessions("/nope", root = file.path(tempdir(), "no-such-kiro")), 0L)
  fx <- make_kiro_sessions_dir()
  withr::local_options(shinyAssistantUI.kiro_sessions_dir = fx$dir)
  expect_length(list_kiro_sessions(fx$project), 4L)
})

test_that("session header reader is bounded for huge headers", {
  fx <- make_kiro_sessions_dir()
  path <- file.path(fx$dir, "s-huge.json")
  expect_gt(file.size(path), 2 * 1024^2)
  header <- .kiro_read_session_header(path)
  expect_identical(header$session_id, "s-huge")
  # Without session_state in the prefix, a > 2 MB file is skipped, not parsed.
  big <- file.path(fx$dir, "big-no-state.json")
  writeLines(paste0("{\"pad\":\"", strrep("y", 3 * 1024^2), "\",\"session_id\":\"x\"}"), big)
  expect_null(.kiro_read_session_header(big))
  expect_null(.kiro_read_session_header(file.path(fx$dir, "s-corrupt.json")))
  expect_null(.kiro_read_session_header(file.path(fx$dir, "missing.json")))
})

test_that(".kiro_updates_to_thread groups replayed updates like Claude history", {
  chunk <- function(kind, text) list(sessionUpdate = kind, content = list(type = "text", text = text))
  updates <- list(
    chunk("user_message_chunk", "Hello "), chunk("user_message_chunk", "Kiro"),
    chunk("agent_thought_chunk", "hidden"),
    chunk("agent_message_chunk", "Hi! "), chunk("agent_message_chunk", "Reading."),
    list(sessionUpdate = "tool_call", toolCallId = "t1", title = "Read a.txt", kind = "read",
         rawInput = list(path = "a.txt")),
    list(sessionUpdate = "tool_call_update", toolCallId = "t1", status = "completed",
         rawOutput = list(items = list("body"))),
    list(sessionUpdate = "tool_call", toolCallId = "t2", title = "", kind = "execute"),
    list(sessionUpdate = "tool_call_update", toolCallId = "t2", status = "failed",
         content = list(list(type = "content", content = list(type = "text", text = "exit 1")))),
    list(sessionUpdate = "tool_call", toolCallId = "t3", title = "Never finished"),
    list(sessionUpdate = "tool_call_update", toolCallId = "unknown", status = "completed"),
    chunk("agent_message_chunk", "Done."),
    chunk("user_message_chunk", "Again")
  )
  msgs <- .kiro_updates_to_thread(updates, "sid")
  expect_length(msgs, 3L)
  expect_identical(vapply(msgs, `[[`, "", "role"), c("user", "assistant", "user"))
  expect_identical(vapply(msgs, `[[`, "", "id"), c("h-sid-1", "h-sid-2", "h-sid-3"))
  expect_identical(msgs[[1]]$content, list(list(type = "text", text = "Hello Kiro")))
  parts <- msgs[[2]]$content
  expect_identical(vapply(parts, `[[`, "", "type"),
                   c("text", "tool-call", "tool-call", "tool-call", "text"))
  expect_identical(parts[[1]]$text, "Hi! Reading.")
  expect_identical(parts[[2]]$toolName, "Read a.txt")
  expect_identical(parts[[2]]$args, list(path = "a.txt"))
  expect_identical(parts[[2]]$argsText, "{\"path\":\"a.txt\"}")
  expect_identical(parts[[2]]$result, "{\"items\":[\"body\"]}")
  expect_false(parts[[2]]$isError)
  expect_identical(parts[[3]]$toolName, "execute")
  expect_identical(parts[[3]]$result, "exit 1")
  expect_true(parts[[3]]$isError)
  expect_identical(parts[[3]]$artifact, list(isError = TRUE))
  expect_identical(parts[[4]]$result, "Session ended")
  expect_identical(msgs[[2]]$status, list(type = "complete", reason = "stop"))
  expect_false(any(grepl("hidden", unlist(msgs))))
  expect_length(.kiro_updates_to_thread(list()), 0L)
})

test_that(".kiro_history_page slices newest first", {
  msgs <- lapply(1:5, function(i) list(id = i))
  first <- .kiro_history_page(msgs, NULL, 2L)
  expect_identical(vapply(first$messages, `[[`, 1L, "id"), 4:5)
  expect_identical(first$cursor, "4")
  expect_true(first$has_more)
  second <- .kiro_history_page(msgs, first$cursor, 2L)
  expect_identical(vapply(second$messages, `[[`, 1L, "id"), 2:3)
  last <- .kiro_history_page(msgs, second$cursor, 2L)
  expect_identical(vapply(last$messages, `[[`, 1L, "id"), 1L)
  expect_false(last$has_more)
  expect_null(last$cursor)
  expect_length(.kiro_history_page(msgs, "junk", 2L)$messages, 0L)
  expect_length(.kiro_history_page(list(), NULL, 2L)$messages, 0L)
})

test_that(".kiro_mcp_config converts the shell server list to ACP shape", {
  servers <- list(
    r_session = list(type = "stdio", command = "/usr/bin/Rscript",
                     args = list("--vanilla", "run_r_server.R"),
                     env = list(CLAUDE_ADDIN_CONSOLE_URL = "ipc:///tmp/x", R_LIBS = "/lib"),
                     timeout = 690000L),
    ui = list(command = "Rscript", args = "form.R", env = c(A = "1")),
    web = list(type = "http", url = "https://example.invalid/mcp", headers = list(H = "v")),
    inproc = list(type = "sdk", instance = function() NULL)
  )
  out <- .kiro_mcp_config(servers)
  expect_identical(vapply(out, `[[`, "", "name"), c("r_session", "ui", "web"))
  expect_identical(out[[1]], list(
    name = "r_session", command = "/usr/bin/Rscript",
    args = list("--vanilla", "run_r_server.R"),
    env = list(list(name = "CLAUDE_ADDIN_CONSOLE_URL", value = "ipc:///tmp/x"),
               list(name = "R_LIBS", value = "/lib"))
  ))
  expect_identical(out[[2]]$env, list(list(name = "A", value = "1")))
  expect_identical(out[[3]]$type, "http")
  expect_identical(out[[3]]$headers, list(list(name = "H", value = "v")))
  expect_identical(.kiro_mcp_config(NULL), list())
  expect_identical(.kiro_mcp_config(list()), list())
  json <- as.character(jsonlite::toJSON(out[[1]], auto_unbox = TRUE))
  expect_match(json, "\"env\":\\[\\{\"name\":\"CLAUDE_ADDIN_CONSOLE_URL\"")
})

test_that("kiro_adapter validates with the documented capabilities and members", {
  adapter <- kiro_adapter()
  expect_s3_class(adapter, c("aui_backend_kiro", "aui_backend_adapter"))
  expect_identical(validate_backend_adapter(adapter), adapter)
  expect_identical(adapter$capabilities$permission_modes, c("ask", "trust_all"))
  expect_true(adapter$capabilities$concurrent_threads)
  expect_true(adapter$capabilities$mcp_injection)
  expect_true(adapter$capabilities$history_paging)
  expect_true(adapter$capabilities$image_input)
  expect_false(adapter_supports(adapter, "delete_session"))
  expect_false(adapter_supports(adapter, "rename_session"))
  for (m in c("list_sessions", "load_session", "commands", "mcp_config", "teardown",
              "set_permission_mode")) expect_true(adapter_supports(adapter, m), info = m)
  expect_identical(adapter$commands(tempdir()), list())
  expect_error(adapter$set_permission_mode("bogus"), "ask")
  expect_true(adapter$teardown())
})

# --- fake ACP peer -----------------------------------------------------------

kiro_adapter_peer <- function() {
  path <- test_path("fixtures", "fake_kiro_peer.R")
  skip_if_not(file.exists(path))
  normalizePath(path)
}

kiro_adapter_pump <- function(condition, seconds = 10) {
  deadline <- Sys.time() + seconds
  while (!isTRUE(condition()) && Sys.time() < deadline) later::run_now(0.01)
  isTRUE(condition())
}

new_peer_kiro_adapter <- function(envir = parent.frame(), ...) {
  skip_if_not_installed("processx")
  skip_if_not_installed("later")
  skip_if_not_installed("promises")
  adapter <- kiro_adapter(options = list(
    command = file.path(R.home("bin"), "Rscript"),
    args = c("--vanilla", kiro_adapter_peer()),
    env = c(R_LIBS = paste(.libPaths(), collapse = ":")),
    ...
  ))
  withr::defer(adapter$teardown(), envir = envir)
  # Never look at the real ~/.kiro: an empty sessions root (no transcripts).
  withr::local_options(shinyAssistantUI.kiro_sessions_dir = withr::local_tempdir(.local_envir = envir),
                       .local_envir = envir)
  adapter
}

kiro_adapter_turn <- function(handler, message, thread_id) {
  state <- new.env(parent = emptyenv())
  state$chunks <- character()
  state$done <- FALSE
  state$error <- NULL
  handler(
    message = message, thread_id = thread_id, attachments = list(),
    on_chunk = function(text) state$chunks <- c(state$chunks, text),
    on_done = function(...) state$done <- TRUE,
    on_error = function(message) state$error <- message,
    on_tool_call = function(...) NULL, on_tool_result = function(...) NULL,
    is_cancelled = function() FALSE, register_cancel = function(fn) NULL
  )
  expect_true(kiro_adapter_pump(function() state$done || !is.null(state$error)))
  state
}

test_that("load_session replays via ACP session/load, pages, and continues the session", {
  adapter <- new_peer_kiro_adapter()
  project <- withr::local_tempdir()
  handler <- adapter$new_handler(project)
  sent <- list()
  send_thread <- function(messages, cursor = NULL, has_more = FALSE) {
    sent[[length(sent) + 1L]] <<- list(messages = messages, cursor = cursor, has_more = has_more)
  }
  adapter$load_session("kiro-hist-1", "thread-h", send_thread, limit = 2L, project = project)
  expect_true(kiro_adapter_pump(function() length(sent) == 1L))
  page <- sent[[1]]
  expect_identical(vapply(page$messages, `[[`, "", "role"), c("user", "assistant"))
  expect_identical(page$messages[[1]]$content[[1]]$text, "Second question")
  expect_true(page$has_more)
  expect_identical(page$cursor, "3")

  adapter$load_session("kiro-hist-1", "thread-h", send_thread, cursor = page$cursor,
                       limit = 2L, project = project)
  expect_true(kiro_adapter_pump(function() length(sent) == 2L))
  older <- sent[[2]]
  expect_false(older$has_more)
  expect_identical(vapply(older$messages, `[[`, "", "role"), c("user", "assistant"))
  expect_identical(older$messages[[1]]$content[[1]]$text, "Hello Kiro")
  tools <- Filter(function(p) identical(p$type, "tool-call"), older$messages[[2]]$content)
  expect_identical(vapply(tools, `[[`, "", "toolCallId"), c("t1", "t2"))
  expect_identical(vapply(tools, `[[`, logical(1), "isError"), c(FALSE, TRUE))
  # The replay received the project as session cwd.
  text <- paste(vapply(older$messages[[2]]$content, function(p) p$text %||% "", ""), collapse = "")
  expect_match(text, basename(project), fixed = TRUE)

  # Next prompt on that thread continues the loaded session (R2.3).
  turn <- kiro_adapter_turn(handler, "session-id", "thread-h")
  expect_identical(paste(turn$chunks, collapse = ""), "kiro-hist-1")
})

test_that("load_session reports a failed session/load as one assistant message", {
  adapter <- new_peer_kiro_adapter()
  project <- withr::local_tempdir()
  adapter$new_handler(project)
  sent <- NULL
  statuses <- character()
  adapter$load_session("missing", "thread-m", function(messages, cursor = NULL, has_more = FALSE) {
    sent <<- messages
  }, project = project, on_status = function(status, text = NULL) statuses <<- c(statuses, status))
  expect_true(kiro_adapter_pump(function() !is.null(sent)))
  expect_length(sent, 1L)
  expect_match(sent[[1]]$content[[1]]$text, "session not found")
  expect_identical(statuses, "error")
})

test_that("new_handler passes converted MCP servers and exposes Kiro commands", {
  adapter <- new_peer_kiro_adapter(mcp_servers = function(thread_id) list(
    r_session = list(type = "stdio", command = "Rscript", args = list("x.R"),
                     env = list(CLAUDE_ADDIN_THREAD_ID = thread_id)),
    ui = list(type = "stdio", command = "Rscript", args = list("y.R"))
  ))
  project <- withr::local_tempdir()
  handler <- adapter$new_handler(project)
  turn <- kiro_adapter_turn(handler, "mcp-servers", "thread-mcp")
  expect_identical(paste(turn$chunks, collapse = ""), "r_session,ui")
  cmds <- adapter$commands(project)
  expect_identical(vapply(cmds, `[[`, "", "name"), c("compact", "context"))
  expect_identical(cmds[[1]]$prompt, "/compact")
  expect_identical(cmds[[1]]$kind, "command")
})

test_that("set_permission_mode trust_all auto-approves Kiro permission requests", {
  adapter <- new_peer_kiro_adapter()
  project <- withr::local_tempdir()
  handler <- adapter$new_handler(project)
  adapter$set_permission_mode("trust_all")
  results <- list()
  done <- FALSE
  handler(
    message = "approve", thread_id = "thread-p", attachments = list(),
    on_chunk = function(...) NULL, on_done = function(...) done <<- TRUE,
    on_error = function(...) done <<- TRUE,
    on_tool_call = function(...) NULL,
    on_tool_result = function(tool_call_id, result, is_error) {
      results[[length(results) + 1L]] <<- list(result = result, is_error = is_error)
    },
    is_cancelled = function() FALSE,
    wait_for_approval = function(id) stop("must not ask in trust_all"),
    register_cancel = function(fn) NULL
  )
  expect_true(kiro_adapter_pump(function() done))
  expect_identical(results[[1]]$result, "permission:allow-once")
  expect_false(results[[1]]$is_error)
  # Handlers created later inherit the mode.
  expect_identical(adapter$set_permission_mode("ask"), "ask")
})

# --- OPT-015: shell MCP tools are pinned (never deferred by Kiro tool search) --

test_that("shell tool pins are the run_r and AskUserForm tool ids (OPT-015)", {
  expect_identical(shinyAssistantUI:::.kiro_shell_tool_pins(),
                   c("r_session::run_r", "ui::AskUserForm"))
  expect_identical(shinyAssistantUI:::.kiro_tool_pin("mcp__ui__AskUserForm"), "ui::AskUserForm")
})

kiro_capture_factory <- function() {
  seen <- new.env(parent = emptyenv())
  seen$inits <- list()
  factory <- function(...) list(
    request = function(method, params = NULL, on_response = NULL) {
      if (identical(method, "initialize")) seen$inits[[length(seen$inits) + 1L]] <- params
      if (identical(method, "session/new")) return(promises::promise_resolve(list(sessionId = "s")))
      if (identical(method, "session/prompt")) {
        if (is.function(on_response)) on_response(list())
        return(promises::promise_resolve(list(stopReason = "end_turn")))
      }
      promises::promise_resolve(list())
    },
    notify = function(...) invisible(TRUE), close = function() invisible(TRUE))
  list(seen = seen, factory = factory)
}

kiro_capture_pins <- function(options) {
  cap <- kiro_capture_factory()
  options$client_factory <- cap$factory
  options$mcp_ready_timeout <- 0   # the capture client announces no servers
  adapter <- kiro_adapter(options = options)
  withr::defer(adapter$teardown())
  turn <- kiro_adapter_turn(adapter$new_handler(withr::local_tempdir()), "hi", "thread-pin")
  expect_true(turn$done)
  expect_length(cap$seen$inits, 1L)
  pins <- cap$seen$inits[[1L]]$clientCapabilities[["_meta"]]$kiro$settings$toolSearch$neverDefer
  if (is.null(pins)) NULL else unlist(pins)
}

test_that("an adapter with shell MCP servers pins their tools (OPT-015)", {
  servers <- function(thread_id) list(r_session = list(type = "stdio", command = "Rscript"))
  expect_identical(kiro_capture_pins(list(mcp_servers = servers)),
                   c("r_session::run_r", "ui::AskUserForm"))
  # Explicit option wins; character() turns pinning off.
  expect_identical(kiro_capture_pins(list(mcp_servers = servers, pin_tools = "ui::AskUserForm")),
                   "ui::AskUserForm")
  expect_null(kiro_capture_pins(list(mcp_servers = servers, pin_tools = character())))
  # No shell servers -> nothing to pin.
  expect_null(kiro_capture_pins(list()))
})

test_that("shell steering names only the attached shell tools (OPT-015)", {
  text <- shinyAssistantUI:::.kiro_shell_steering(c("r_session", "ui"))
  expect_match(text, "run_r", fixed = TRUE)
  expect_match(text, "AskUserForm", fixed = TRUE)
  expect_match(text, "directly", fixed = TRUE)
  expect_lt(nchar(text), 900L)
  only_ui <- shinyAssistantUI:::.kiro_shell_steering("ui")
  expect_false(grepl("run_r", only_ui, fixed = TRUE))
  expect_match(only_ui, "AskUserForm", fixed = TRUE)
  expect_identical(shinyAssistantUI:::.kiro_shell_steering(character()), "")
  expect_identical(shinyAssistantUI:::.kiro_shell_steering("codegraph"), "")
})

test_that("adapter sends the shell steering with session/new per thread (OPT-015)", {
  seen <- list()
  factory <- function(...) list(
    request = function(method, params = NULL, on_response = NULL) {
      if (identical(method, "session/new")) {
        seen[[length(seen) + 1L]] <<- params
        return(promises::promise_resolve(list(sessionId = paste0("s", length(seen)))))
      }
      if (identical(method, "session/prompt")) {
        if (is.function(on_response)) on_response(list())
        return(promises::promise_resolve(list(stopReason = "end_turn")))
      }
      promises::promise_resolve(list())
    },
    notify = function(...) invisible(TRUE), close = function() invisible(TRUE))
  run_r_on <- TRUE
  servers <- function(thread_id) {
    out <- list(ui = list(type = "stdio", command = "Rscript"))
    if (run_r_on) out$r_session <- list(type = "stdio", command = "Rscript")
    out
  }
  adapter <- kiro_adapter(options = list(mcp_servers = servers, client_factory = factory,
                                         mcp_ready_timeout = 0))
  withr::defer(adapter$teardown())
  handler <- adapter$new_handler(withr::local_tempdir())
  kiro_adapter_turn(handler, "hi", "thread-1")
  run_r_on <- FALSE
  kiro_adapter_turn(handler, "hi", "thread-2")
  docs <- vapply(seen, function(p) p[["_meta"]]$kiro$steering[[1L]]$content, "")
  expect_match(docs[[1L]], "run_r", fixed = TRUE)
  expect_false(grepl("run_r", docs[[2L]], fixed = TRUE))
  expect_match(docs[[2L]], "AskUserForm", fixed = TRUE)
  # Explicit option: "" turns steering off.
  seen <- list()
  adapter2 <- kiro_adapter(options = list(mcp_servers = servers, client_factory = factory,
                                          steering = "", mcp_ready_timeout = 0))
  withr::defer(adapter2$teardown())
  kiro_adapter_turn(adapter2$new_handler(withr::local_tempdir()), "hi", "thread-3")
  expect_null(seen[[1L]][["_meta"]])
})

# ---- OPT-016 / OPT-017: session files read directly ------------------------------

kiro_v1_line <- function(kind, content, id = NULL) {
  as.character(jsonlite::toJSON(list(version = "v1", kind = kind,
    data = list(message_id = id %||% paste0("m-", sample.int(1e6, 1)), content = content)),
    auto_unbox = TRUE, null = "null"))
}
kiro_v1_turn <- function(i) c(
  kiro_v1_line("Prompt", list(list(kind = "text", data = paste("question", i))), paste0("p", i)),
  kiro_v1_line("AssistantMessage", list(
    list(kind = "thinking", data = list(text = "hidden")),
    list(kind = "text", data = paste("answer", i)),
    list(kind = "toolUse", data = list(toolUseId = paste0("tu", i), name = "read",
                                       input = list(path = paste0("f", i, ".txt"))))), paste0("a", i)),
  kiro_v1_line("ToolResults", list(list(kind = "toolResult", data = list(
    toolUseId = paste0("tu", i), status = if (i == 2) "error" else "success",
    content = list(list(kind = "json", data = list(n = i)), list(kind = "text", data = "ok")))))),
  kiro_v1_line("AssistantMessage", list(list(kind = "text", data = paste("done", i))), paste0("b", i))
)

kiro_v2_lines <- function() vapply(list(
  list(id = "u1", payload = list(type = "user", content = "v2 first question")),
  list(id = "r1", payload = list(type = "assistant", content = "thinking", operationType = "Reasoning")),
  list(id = "s1", payload = list(type = "assistant", content = "v2 answer", operationType = "Say")),
  list(id = "c1", payload = list(type = "tool_call", toolCallId = "call-1", toolName = "run_r",
                                 title = "run_r", args = list(code = "1+1"))),
  list(id = "x1", payload = list(type = "tool_result", toolCallId = "call-1", content = "[1] 2",
                                 success = TRUE)),
  list(id = "t1", payload = list(type = "turn_end"))
), function(x) as.character(jsonlite::toJSON(x, auto_unbox = TRUE)), "")

make_kiro_store <- function(envir = parent.frame()) {
  base <- file.path(withr::local_tempdir(.local_envir = envir), "sessions")
  cli <- file.path(base, "cli")
  project <- file.path(dirname(base), "proj")
  dir.create(cli, recursive = TRUE)
  dir.create(project)
  w1 <- function(id, updated, title, lines) {
    writeLines(kiro_header_json(id, project, updated, title = title), file.path(cli, paste0(id, ".json")))
    con <- file(file.path(cli, paste0(id, ".jsonl")), "wb")
    if (length(lines)) writeBin(charToRaw(paste0(paste(lines, collapse = "\n"), "\n")), con)
    close(con)
  }
  w1("v1-titled", "2026-11-01T10:00:00Z", "Kiro title", kiro_v1_turn(1))
  w1("v1-untitled", "2026-11-02T10:00:00Z", NULL, unlist(lapply(1:3, kiro_v1_turn)))
  w1("v1-empty", "2026-11-09T10:00:00Z", NULL, character())          # never prompted
  long <- paste(rep("中文 long prompt", 20000), collapse = " ")   # > 64 KB line
  w1("v1-long", "2026-11-03T10:00:00Z", NULL,
     kiro_v1_line("Prompt", list(list(kind = "text", data = long)), "pl"))
  v2 <- function(id, updated, title, lines) {
    dir <- file.path(base, "hash1", id)
    dir.create(dir, recursive = TRUE)
    jsonlite::write_json(list(schemaVersion = "1.0.0", id = id, title = title,
                              workspacePaths = list(project), createdAt = updated,
                              lastModifiedAt = updated), file.path(dir, "session.json"),
                         auto_unbox = TRUE, null = "null")
    if (length(lines)) writeLines(lines, file.path(dir, "messages.jsonl"))
  }
  v2("sess_v2", "2026-11-05T10:00:00Z", "", kiro_v2_lines())
  v2("sess_unprompted", "2026-11-08T10:00:00Z", "New Session", character())
  # A v1 session continued by the v2 engine: the newer copy wins.
  v2("v1-titled", "2026-11-06T10:00:00Z", "Kiro title (continued)", kiro_v2_lines())
  list(base = base, cli = cli, project = project)
}

test_that("sessions list both stores, hide unprompted ones and never show raw ids (OPT-016/017)", {
  fx <- make_kiro_store()
  out <- list_kiro_sessions(fx$project, root = fx$cli)
  ids <- vapply(out, `[[`, "", "id")
  expect_identical(ids, c("v1-titled", "sess_v2", "v1-long", "v1-untitled"))
  titles <- setNames(vapply(out, `[[`, "", "title"), ids)
  expect_identical(titles[["v1-titled"]], "Kiro title (continued)")
  expect_identical(titles[["sess_v2"]], "v2 first question")        # empty title -> prompt
  expect_identical(titles[["v1-untitled"]], "question 1")
  expect_lte(nchar(titles[["v1-long"]]), 80L)
  expect_match(titles[["v1-long"]], "^中文 long prompt")
  previews <- setNames(vapply(out, `[[`, "", "preview"), ids)
  expect_identical(previews[["v1-untitled"]], "question 1")
  expect_lte(nchar(previews[["v1-long"]]), 200L)
  expect_false(any(ids %in% c("v1-empty", "sess_unprompted")))
  # The default layout derives the v2 root from `.../sessions/cli` only.
  expect_true(is.na(.kiro_sessions_v2_root(fx$project)))
  expect_identical(normalizePath(.kiro_sessions_v2_root(fx$cli)), normalizePath(fx$base))
})

test_that("the first prompt is read with a bounded prefix", {
  fx <- make_kiro_store()
  path <- file.path(fx$cli, "v1-long.jsonl")
  expect_gt(file.size(path), 65536)
  prompt <- .kiro_first_prompt(path, "v1", max_bytes = 4096L)
  expect_match(prompt, "^中文 long prompt")
  expect_lt(nchar(prompt, type = "bytes"), 4096L)
  expect_identical(.kiro_first_prompt(file.path(fx$cli, "v1-empty.jsonl")), "")
})

test_that("history pages come from the v1 transcript, newest first, by byte cursor (OPT-016)", {
  fx <- make_kiro_store()
  page <- .kiro_transcript_page("v1-untitled", limit = 2L, root = fx$cli)
  expect_identical(vapply(page$messages, `[[`, "", "role"), c("user", "assistant"))
  expect_identical(page$messages[[1]]$content[[1]]$text, "question 3")
  parts <- page$messages[[2]]$content
  expect_identical(vapply(parts, `[[`, "", "type"), c("text", "tool-call", "text"))
  expect_identical(parts[[1]]$text, "answer 3")
  expect_false(any(grepl("hidden", vapply(parts, function(p) p$text %||% "", ""))))
  expect_identical(parts[[2]]$toolCallId, "tu3")
  expect_match(parts[[2]]$result, "\"n\":3")
  expect_true(page$has_more)
  older <- .kiro_transcript_page("v1-untitled", cursor = page$cursor, limit = 4L, root = fx$cli)
  expect_identical(vapply(older$messages, function(m) m$content[[1]]$text %||% "", ""),
                   c("question 1", "answer 1", "question 2", "answer 2"))
  failed <- Filter(function(p) identical(p$type, "tool-call"), older$messages[[4]]$content)[[1]]
  expect_true(failed$isError)
  expect_false(older$has_more)
  expect_null(older$cursor)
  expect_null(.kiro_transcript_page("no-such", root = fx$cli))
})

test_that("history pages read the v2 transcript (OPT-016)", {
  fx <- make_kiro_store()
  page <- .kiro_transcript_page("sess_v2", root = fx$cli)
  expect_identical(page$store, "v2")
  expect_identical(vapply(page$messages, `[[`, "", "role"), c("user", "assistant"))
  parts <- page$messages[[2]]$content
  expect_identical(parts[[1]]$text, "v2 answer")
  expect_identical(parts[[2]]$toolName, "run_r")
  expect_identical(parts[[2]]$result, "[1] 2")
  expect_false(page$has_more)
  # The continued v1 session is read from its newer v2 copy.
  Sys.setFileTime(file.path(fx$cli, "v1-titled.jsonl"), as.POSIXct("2026-01-01", tz = "UTC"))
  expect_identical(.kiro_transcript_page("v1-titled", root = fx$cli)$store, "v2")
})

test_that("opening history reads the file and loads the ACP session only on send (OPT-016)", {
  skip_if_not_installed("processx")
  skip_if_not_installed("later")
  fx <- make_kiro_store()
  withr::local_options(shinyAssistantUI.kiro_sessions_dir = fx$cli)
  adapter <- kiro_adapter(options = list(
    command = file.path(R.home("bin"), "Rscript"),
    args = c("--vanilla", kiro_adapter_peer()),
    env = c(R_LIBS = paste(.libPaths(), collapse = ":"))
  ), sessions_root = fx$cli)
  withr::defer(adapter$teardown())
  handler <- adapter$new_handler(fx$project)
  sent <- list()
  result <- adapter$load_session("v1-untitled", "thread-f", function(messages, cursor = NULL,
                                                                    has_more = FALSE) {
    sent[[length(sent) + 1L]] <<- list(messages = messages, cursor = cursor, has_more = has_more)
  }, limit = 2L, project = fx$project)
  expect_true(promises::is.promising(result))
  expect_length(sent, 1L)                      # synchronous, no ACP round trip
  expect_identical(sent[[1]]$messages[[1]]$content[[1]]$text, "question 3")
  state <- get("state", environment(attr(handler, "load_session")))
  expect_null(state$client)                    # nothing spawned to display history
  # The first send continues the saved session through session/load.
  turn <- kiro_adapter_turn(handler, "session-id", "thread-f")
  expect_identical(paste(turn$chunks, collapse = ""), "v1-untitled")
})

test_that("kiro_adapter warmup starts the project's process without a session (OPT-016)", {
  adapter <- new_peer_kiro_adapter()
  project <- withr::local_tempdir()
  expect_true(adapter$warmup(project))
  handler <- adapter$handler_for(project)
  state <- get("state", environment(attr(handler, "load_session")))
  expect_false(is.null(state$client))
  expect_length(state$sessions, 0L)
})

test_that("Kiro ACP args pin the v3 engine when kiro-cli supports --agent-engine", {
  .kiro_acp_args_cache_reset()
  help_v3 <- function(command) "      --agent-engine <ENGINE>\n          Agent engine to use"
  expect_identical(.kiro_default_acp_args("kiro-cli", help = help_v3),
                   c("acp", "--agent-engine", "v3"))
  .kiro_acp_args_cache_reset()
  expect_identical(.kiro_default_acp_args("kiro-cli", help = function(command) "Usage: kiro-cli acp"),
                   "acp")
  .kiro_acp_args_cache_reset()
  expect_identical(.kiro_default_acp_args("kiro-cli", help = function(command) stop("boom")), "acp")
  # Cached per command: the help probe runs once.
  .kiro_acp_args_cache_reset()
  calls <- 0L
  counting <- function(command) { calls <<- calls + 1L; "--agent-engine" }
  .kiro_default_acp_args("kiro-cli", help = counting)
  .kiro_default_acp_args("kiro-cli", help = counting)
  expect_identical(calls, 1L)
  .kiro_acp_args_cache_reset()
})
