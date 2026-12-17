# Synthetic Claude Code transcript (JSONL) with the shape of a real long
# session: per-block assistant records, tool_result records whose
# toolUseResult repeats the output, progress/system/attachment records, a
# compact boundary and a sidechain. Content is random filler; no user data.
#
#   Rscript tools/bench/gen-transcript.R <out.jsonl> <target_mb> [seed]
gen_transcript <- function(path, target_mb = 20, seed = 1L) {
  set.seed(seed)
  target <- target_mb * 1024^2
  session <- "00000000-0000-4000-8000-000000000001"
  words <- c("the", "function", "returns", "value", "index", "list", "for", "table",
             "message", "result", "file", "update", "check", "cache", "page", "test")
  filler <- function(n_chars) {
    n <- max(1L, as.integer(n_chars / 6))
    paste(sample(words, n, replace = TRUE), collapse = " ")
  }
  code_lines <- function(n) paste(sprintf("%6d\t  x <- f(%d) # %s", seq_len(n), seq_len(n),
                                          vapply(seq_len(n), function(i) filler(30), "")),
                                  collapse = "\n")
  uuid_n <- 0L
  uuid <- function() {
    uuid_n <<- uuid_n + 1L
    sprintf("%08x-0000-4000-8000-%012x", uuid_n, uuid_n)
  }
  ts <- as.POSIXct("2026-12-01 08:00:00", tz = "UTC")
  stamp <- function() {
    ts <<- ts + stats::runif(1, 0.2, 8)
    format(ts, "%Y-%m-%dT%H:%M:%OS3Z")
  }
  common <- function(parent, type, sidechain = FALSE) list(
    parentUuid = parent, isSidechain = sidechain, userType = "external",
    cwd = "/work/project", sessionId = session, version = "2.1.351",
    gitBranch = "dev", type = type, uuid = uuid(), timestamp = stamp()
  )
  usage <- function() list(input_tokens = 3L, cache_creation_input_tokens = 512L,
                           cache_read_input_tokens = 40000L, output_tokens = 120L,
                           service_tier = "standard")
  con <- file(path, open = "wb")
  on.exit(close(con), add = TRUE)
  bytes <- 0
  write <- function(record) {
    line <- jsonlite::toJSON(record, auto_unbox = TRUE, null = "null", digits = NA)
    writeLines(line, con, useBytes = TRUE)
    bytes <<- bytes + nchar(line, type = "bytes") + 1
    record$uuid
  }
  parent <- NULL
  turn <- 0L
  tools <- c("Read", "Bash", "Edit", "Grep", "Write", "Agent")
  while (bytes < target) {
    turn <- turn + 1L
    rec <- common(parent, "user")
    rec$message <- list(role = "user", content = filler(stats::rexp(1, 1 / 300)))
    parent <- write(rec)
    if (turn %% 400L == 0L) {
      rec <- common(parent, "system"); rec$subtype <- "compact_boundary"
      rec$content <- "Conversation compacted"; parent <- write(rec)
      rec <- common(parent, "user"); rec$isCompactSummary <- TRUE
      rec$message <- list(role = "user", content = filler(4000)); parent <- write(rec)
    }
    steps <- sample(1:8, 1)
    for (s in seq_len(steps)) {
      req <- sprintf("req_%06d_%d", turn, s)
      msg_id <- sprintf("msg_%06d_%d", turn, s)
      rec <- common(parent, "assistant"); rec$requestId <- req
      rec$message <- list(id = msg_id, type = "message", role = "assistant",
                          model = "claude-model", stop_reason = NULL,
                          content = list(list(type = "thinking", thinking = filler(400),
                                              signature = strrep("A", 300))),
                          usage = usage())
      parent <- write(rec)
      rec <- common(parent, "assistant"); rec$requestId <- req
      rec$message <- list(id = msg_id, type = "message", role = "assistant",
                          model = "claude-model",
                          content = list(list(type = "text", text = filler(stats::rexp(1, 1 / 500)))),
                          usage = usage())
      parent <- write(rec)
      tool <- sample(tools, 1, prob = c(4, 4, 2, 2, 1, 0.3))
      tid <- sprintf("toolu_%06d_%d", turn, s)
      input <- switch(tool,
        Read = list(file_path = sprintf("/work/project/R/file%03d.R", sample(200, 1))),
        Bash = list(command = "Rscript -e 'devtools::test()'", description = filler(40)),
        Edit = list(file_path = "/work/project/R/a.R", old_string = filler(200),
                    new_string = filler(220)),
        Grep = list(pattern = "foo", path = "/work/project"),
        Write = list(file_path = "/work/project/R/b.R", content = code_lines(80)),
        Agent = list(description = "explore", prompt = filler(600), subagent_type = "Explore"))
      rec <- common(parent, "assistant"); rec$requestId <- req
      rec$message <- list(id = msg_id, type = "message", role = "assistant",
                          model = "claude-model",
                          content = list(list(type = "tool_use", id = tid, name = tool,
                                              input = input)),
                          usage = usage())
      parent <- write(rec)
      # hook progress line hanging off the tool use
      rec <- common(parent, "progress"); rec$toolUseID <- tid
      rec$data <- list(type = "hook_progress", hookEvent = "PreToolUse", hookName = "h")
      write(rec)
      n_lines <- min(2000L, as.integer(stats::rlnorm(1, log(60), 1.2)))
      out <- if (tool %in% c("Read", "Write")) code_lines(n_lines) else filler(n_lines * 50)
      rec <- common(parent, "user")
      rec$message <- list(role = "user", content = list(list(
        tool_use_id = tid, type = "tool_result", content = out,
        is_error = stats::runif(1) < 0.03)))
      rec$toolUseResult <- switch(tool,
        Read = list(type = "text", file = list(filePath = input$file_path, content = out,
                                               numLines = n_lines, startLine = 1L,
                                               totalLines = n_lines)),
        Bash = list(stdout = out, stderr = "", interrupted = FALSE, isImage = FALSE),
        Edit = list(filePath = input$file_path, oldString = input$old_string,
                    newString = input$new_string, originalFile = code_lines(n_lines),
                    structuredPatch = list(), userModified = FALSE, replaceAll = FALSE),
        list(content = out))
      parent <- write(rec)
      if (tool == "Agent") {
        sp <- parent
        for (k in 1:6) {
          rec <- common(sp, if (k %% 2) "assistant" else "user", sidechain = TRUE)
          rec$message <- list(role = rec$type, content = filler(300))
          sp <- write(rec)
        }
      }
      if (stats::runif(1) < 0.1) {
        rec <- common(parent, "attachment")
        rec$attachment <- list(type = "todo", content = list())
        parent <- write(rec)
      }
    }
    rec <- common(parent, "assistant")
    rec$message <- list(id = sprintf("msg_%06d_end", turn), type = "message",
                        role = "assistant", model = "claude-model",
                        content = list(list(type = "text", text = filler(800))),
                        usage = usage())
    parent <- write(rec)
    rec <- common(parent, "system"); rec$subtype <- "turn_duration"; rec$durationMs <- 12345L
    parent <- write(rec)
  }
  invisible(list(path = path, bytes = bytes, turns = turn, records = uuid_n))
}

if (sys.nframe() == 0L) {
  args <- commandArgs(trailingOnly = TRUE)
  info <- gen_transcript(args[[1]], as.numeric(args[[2]]),
                         if (length(args) > 2) as.integer(args[[3]]) else 1L)
  cat(sprintf("wrote %s: %.1f MB, %d turns, %d records\n", info$path,
              info$bytes / 1024^2, info$turns, info$records))
}
