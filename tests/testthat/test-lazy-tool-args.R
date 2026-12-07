# OPT-005 (Plan 179): large tool arguments and non-progressive (html/table/image)
# results become lazy descriptors fetched on demand through the existing protocol.

read_all_chunks <- function(store, descriptor) {
  offset <- 0
  out <- character()
  repeat {
    chunk <- store$read_chunk(
      handle = descriptor$handle, generation = descriptor$generation,
      thread_id = descriptor$threadId, tool_call_id = descriptor$toolCallId,
      offset = offset, max_bytes = descriptor$chunkBytes
    )
    expect_false(is.null(chunk))
    out <- c(out, chunk$text)
    offset <- chunk$nextOffset
    if (isTRUE(chunk$done)) break
  }
  paste(out, collapse = "")
}

test_that("store handles carry the configured prefix", {
  store <- .new_lazy_tool_result_store(root = tempfile("lazy-full-"), threshold_bytes = 4,
                                       prefix = "full-")
  on.exit(store$cleanup(), add = TRUE)
  descriptor <- store$put("0123456789", "thread-a", "tool-a::args")
  expect_match(descriptor$handle, "^full-")
  default <- .new_lazy_tool_result_store(root = tempfile("lazy-default-"), threshold_bytes = 4)
  on.exit(default$cleanup(), add = TRUE)
  expect_match(default$put("0123456789", "thread-a", "tool-a")$handle, "^result-")
})

test_that("small arguments are left untouched", {
  store <- .new_lazy_tool_result_store(root = tempfile("lazy-full-"), prefix = "full-")
  on.exit(store$cleanup(), add = TRUE)
  args <- list(file_path = "a.R", content = "x <- 1")
  expect_null(.lazy_tool_args_part(args, NULL, store, "thread-a", "tool-a"))
})

test_that("large Write arguments become a bounded preview plus descriptor", {
  store <- .new_lazy_tool_result_store(root = tempfile("lazy-full-"), prefix = "full-",
                                       chunk_bytes = 256 * 1024)
  on.exit(store$cleanup(), add = TRUE)
  content <- paste(sprintf("value_%05d <- %d", 1:20000, 1:20000), collapse = "\n")
  args <- list(file_path = "/tmp/big.R", content = content, replace_all = FALSE)
  args_text <- as.character(jsonlite::toJSON(args, auto_unbox = TRUE))

  lazy <- .lazy_tool_args_part(args, args_text, store, "thread-a", "tool-a")
  expect_false(is.null(lazy))
  expect_identical(lazy$args$file_path, "/tmp/big.R")
  expect_identical(lazy$args$replace_all, FALSE)
  expect_lte(nchar(lazy$args$content, type = "bytes"), 8192)
  expect_true(startsWith(content, lazy$args$content))
  expect_lte(length(strsplit(lazy$args$content, "\n", fixed = TRUE)[[1]]), 200)
  expect_lt(nchar(lazy$argsText, type = "bytes"), 16 * 1024)
  expect_type(lazy$argsText, "character")
  expect_false(inherits(lazy$argsText, "json"))
  expect_identical(lazy$descriptor$toolCallId, "tool-a::args")
  expect_identical(lazy$descriptor$threadId, "thread-a")
  expect_match(lazy$descriptor$handle, "^full-")
  expect_equal(lazy$descriptor$originalBytes, nchar(args_text, type = "bytes"))
  expect_identical(read_all_chunks(store, lazy$descriptor), args_text)
})

test_that("argument text is derived from args when the caller omits it", {
  store <- .new_lazy_tool_result_store(root = tempfile("lazy-full-"), prefix = "full-")
  on.exit(store$cleanup(), add = TRUE)
  args <- list(file_path = "x.md", old_string = strrep("a\n", 50000), new_string = "b")
  lazy <- .lazy_tool_args_part(args, NULL, store, "thread-a", "tool-b")
  expect_false(is.null(lazy))
  expect_identical(lazy$args$new_string, "b")
  restored <- jsonlite::fromJSON(read_all_chunks(store, lazy$descriptor), simplifyVector = FALSE)
  expect_identical(restored$old_string, args$old_string)
})

test_that("html, table and image results above the threshold become full-fetch descriptors", {
  store <- .new_lazy_tool_result_store(root = tempfile("lazy-full-"), prefix = "full-")
  on.exit(store$cleanup(), add = TRUE)
  html <- paste0("<html><body>", strrep("<p>cell</p>", 20000), "</body></html>")
  for (type in c("html", "table", "image")) {
    descriptor <- .lazy_tool_full_result(html, type, store, "thread-a", paste0("tool-", type))
    expect_false(is.null(descriptor), info = type)
    expect_identical(descriptor$toolCallId, paste0("tool-", type, "::full"))
    expect_identical(read_all_chunks(store, descriptor), html)
  }
  expect_null(.lazy_tool_full_result(html, "file", store, "thread-a", "tool-file"))
  expect_null(.lazy_tool_full_result(html, "auto", store, "thread-a", "tool-auto"))
  expect_null(.lazy_tool_full_result("<p>small</p>", "html", store, "thread-a", "tool-small"))
  expect_null(.lazy_tool_full_result(list(a = 1), "table", store, "thread-a", "tool-list"))
})

test_that("history tool parts get lazy args and full-fetch results without touching small parts", {
  lazy_store <- .new_lazy_tool_result_store(root = tempfile("lazy-res-"))
  full_store <- .new_lazy_tool_result_store(root = tempfile("lazy-full-"), prefix = "full-",
                                            chunk_bytes = 256 * 1024)
  on.exit({ lazy_store$cleanup(); full_store$cleanup() }, add = TRUE)
  big <- paste(rep("line", 30000), collapse = "\n")
  write_args <- list(file_path = "big.txt", content = big)
  part <- list(
    type = "tool-call", toolCallId = "write-1", toolName = "Write", args = write_args,
    argsText = as.character(jsonlite::toJSON(write_args, auto_unbox = TRUE)),
    result = "File written", artifact = list(defaultOpen = TRUE)
  )
  out <- .prepare_lazy_tool_part(part, "thread-h", "chat_input", lazy_store, full_store)
  expect_identical(out$result, "File written")
  expect_identical(out$artifact$lazyArgs$toolCallId, "write-1::args")
  expect_identical(out$artifact$inputId, "chat_input")
  expect_identical(out$artifact$threadId, "thread-h")
  expect_true(out$artifact$defaultOpen)
  expect_lt(nchar(out$argsText, type = "bytes"), 16 * 1024)
  expect_identical(out$args$file_path, "big.txt")

  html_part <- list(
    type = "tool-call", toolCallId = "html-1", toolName = "render", args = list(i = 1),
    argsText = "{\"i\":1}", result = paste0("<div>", strrep("x", 70000), "</div>"),
    artifact = list(resultType = "html")
  )
  html_out <- .prepare_lazy_tool_part(html_part, "thread-h", "chat_input", lazy_store, full_store)
  expect_identical(html_out$result$toolCallId, "html-1::full")
  expect_match(html_out$result$handle, "^full-")
  expect_null(html_out$artifact$lazyArgs)
  expect_identical(html_out$args, list(i = 1))

  text_part <- list(
    type = "tool-call", toolCallId = "bash-1", toolName = "Bash", args = list(command = "seq"),
    argsText = "{\"command\":\"seq\"}", result = strrep("1\n", 50000), artifact = list()
  )
  text_out <- .prepare_lazy_tool_part(text_part, "thread-h", "chat_input", lazy_store, full_store)
  expect_identical(text_out$result$toolCallId, "bash-1")
  expect_match(text_out$result$handle, "^result-")

  small <- list(type = "tool-call", toolCallId = "s-1", toolName = "Read", args = list(file_path = "a"),
                argsText = "{\"file_path\":\"a\"}", result = "ok", artifact = list())
  expect_identical(.prepare_lazy_tool_part(small, "thread-h", "chat_input", lazy_store, full_store), small)
})

test_that("assistantUIServer sends lazy args live, caps deltas, and serves full chunks", {
  old <- options(shinyAssistantUI.lazy_tool_full_threshold_bytes = 1024)
  on.exit(options(old), add = TRUE)
  content <- paste(sprintf("line_%04d <- %d", 1:400, 1:400), collapse = "\n")
  html <- paste0("<div>", strrep("<p>cell</p>", 300), "</div>")
  sent <- list()
  handler <- function(message, on_tool_call, on_tool_call_start, on_tool_call_delta,
                      on_tool_result, on_done, ...) {
    on_tool_call_start("tool-w", "Write")
    for (i in 1:10) on_tool_call_delta("tool-w", strrep("x", 300))
    on_tool_call("tool-w", "Write", list(file_path = "/tmp/w.R", content = content))
    on_tool_result("tool-w", "File written")
    on_tool_call("tool-h", "render", list(i = 1), annotations = list(resultType = "html"))
    on_tool_result("tool-h", html)
    on_done()
  }
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler = handler)
  }, {
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input = list(text = "go", threadId = "thread-l", runId = "run-l", ts = 1))
    session$flushReact()
    for (i in seq_len(20L)) { later::run_now(timeoutSecs = 0.01); session$flushReact() }

    deltas <- Filter(function(x) identical(x$type, "chat_input:tool-call-delta"), sent)
    expect_lt(length(deltas), 10L)
    expect_gte(length(deltas), 3L)

    calls <- Filter(function(x) identical(x$type, "chat_input:tool-call") &&
                      identical(x$message$toolCallId, "tool-w"), sent)
    expect_length(calls, 1L)
    call <- calls[[1L]]$message
    expect_identical(call$args$file_path, "/tmp/w.R")
    expect_lt(nchar(call$args$content, type = "bytes"), nchar(content, type = "bytes"))
    descriptor <- call$annotations$lazyArgs
    expect_identical(descriptor$toolCallId, "tool-w::args")
    expect_match(descriptor$handle, "^full-")

    html_result <- Filter(function(x) identical(x$type, "chat_input:tool-result") &&
                            identical(x$message$toolCallId, "tool-h"), sent)[[1L]]$message$result
    expect_identical(html_result$toolCallId, "tool-h::full")

    sent <<- list()
    session$setInputs(chat_input_tool_result_chunk = list(
      handle = descriptor$handle, generation = descriptor$generation,
      threadId = descriptor$threadId, toolCallId = descriptor$toolCallId,
      requestId = "req-args", offset = 0, maxBytes = descriptor$chunkBytes, ts = 2
    ))
    session$flushReact()
    chunk <- Filter(function(x) identical(x$type, "chat_input:tool-result-chunk"), sent)[[1L]]$message
    expect_true(isTRUE(chunk$done))
    restored <- jsonlite::fromJSON(chunk$text, simplifyVector = FALSE)
    expect_identical(restored$content, content)
  })
})

test_that("question tools keep their complete arguments", {
  lazy_store <- .new_lazy_tool_result_store(root = tempfile("lazy-res-"))
  full_store <- .new_lazy_tool_result_store(root = tempfile("lazy-full-"), prefix = "full-")
  on.exit({ lazy_store$cleanup(); full_store$cleanup() }, add = TRUE)
  args <- list(questions = list(list(question = strrep("q", 80000), options = list())))
  for (name in c("AskUserQuestion", "mcp__shiny__AskUserForm")) {
    part <- list(type = "tool-call", toolCallId = "ask-1", toolName = name, args = args,
                 argsText = as.character(jsonlite::toJSON(args, auto_unbox = TRUE)),
                 result = "answered", artifact = list())
    out <- .prepare_lazy_tool_part(part, "thread-a", "chat_input", lazy_store, full_store)
    expect_identical(out$args, args)
    expect_null(out$artifact$lazyArgs)
  }
})
