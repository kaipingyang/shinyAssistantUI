# 0.5.8.9058: faster versions of per-message and history hot paths must give
# the same results as the code they replaced (kept here as references).

reference_terminal_suffix <- function(streamed, terminal) {
  scalar <- function(value) {
    value <- value %||% ""
    if (!is.character(value) || length(value) == 0L || is.na(value[[1L]])) return("")
    value[[1L]]
  }
  streamed <- scalar(streamed)
  terminal <- scalar(terminal)
  if (!nzchar(terminal)) return("")
  if (!nzchar(streamed)) return(terminal)
  if (identical(trimws(streamed), trimws(terminal))) return("")
  max_overlap <- min(nchar(streamed), nchar(terminal))
  if (max_overlap > 0L) {
    for (size in seq.int(max_overlap, 1L)) {
      streamed_end <- substr(streamed, nchar(streamed) - size + 1L, nchar(streamed))
      terminal_start <- substr(terminal, 1L, size)
      if (identical(streamed_end, terminal_start))
        return(substr(terminal, size + 1L, nchar(terminal)))
    }
  }
  terminal
}

test_that("the terminal suffix matches the quadratic reference on random text", {
  set.seed(9058)
  alphabet <- c("a", "b", " ", "\n", "\t", "\u00e9", "\u4e2d", "\U0001F600", ".", "*",
                "(", "[", "\\", "\"")
  random_text <- function() {
    paste(sample(alphabet[seq_len(sample(3:14, 1))], sample(0:25, 1), TRUE), collapse = "")
  }
  for (i in seq_len(1000)) {
    streamed <- random_text()
    terminal <- random_text()
    roll <- stats::runif(1)
    if (roll < 0.4 && nzchar(streamed)) {
      terminal <- paste0(substr(streamed, sample(nchar(streamed), 1), nchar(streamed)), terminal)
    } else if (roll < 0.55) {
      terminal <- paste0(sample(c("", " ", "\n\t"), 1), streamed, sample(c("", " ", "\r\n"), 1))
    }
    expect_identical(.claude_terminal_suffix(streamed, terminal),
                     reference_terminal_suffix(streamed, terminal))
  }
  cases <- list(
    list(character(), "terminal"), list(NA_character_, "terminal"),
    list("stream", NA_character_), list(NULL, "x"), list("abc", "abc"),
    list(" abc ", "abc"), list("xyab", "abcd"), list("aaaa", "aaab"), list("ab", "  "),
    list("  ", "\t"), list("abab", "ababab"), list("caf\u00e9 ", "\u00e9 more")
  )
  for (case in cases) {
    expect_identical(do.call(.claude_terminal_suffix, case),
                     do.call(reference_terminal_suffix, case))
  }
})

test_that("the terminal suffix handles latin1 text through the exact fallback", {
  streamed <- iconv("prefix caf\u00e9", "UTF-8", "latin1")
  terminal <- iconv("caf\u00e9 au lait", "UTF-8", "latin1")
  expect_identical(Encoding(streamed), "latin1")
  expect_identical(.claude_terminal_suffix(streamed, terminal),
                   reference_terminal_suffix(streamed, terminal))
  expect_identical(.claude_terminal_suffix(enc2utf8(streamed), terminal),
                   reference_terminal_suffix(enc2utf8(streamed), terminal))
})

test_that("the terminal suffix stays fast for a long turn whose text does not overlap", {
  words <- c("alpha", "beta", "gamma", "delta")
  streamed <- paste(rep(words, 5000), collapse = " ")
  terminal <- paste0(gsub(" ", "  ", streamed), "x")
  elapsed <- system.time(value <- .claude_terminal_suffix(streamed, terminal))[["elapsed"]]
  # Only the final "a" of "delta" overlaps the leading "a" of "alpha".
  expect_true(identical(value, substring(terminal, 2L)))
  expect_lt(elapsed, 5)
  short_streamed <- substr(streamed, 1L, 3000L)
  short_terminal <- substr(terminal, 1L, 3000L)
  expect_true(identical(.claude_terminal_suffix(short_streamed, short_terminal),
                        reference_terminal_suffix(short_streamed, short_terminal)))
})

test_that("visible-text and synthetic-text checks match their trimws() versions", {
  texts <- c("", " ", "\t\r\n", "a", " a ", "\u00a0", "\n<tick>", "x<tick>",
             " [Request interrupted by user for tool use]", "<goal>", NA)
  expect_identical(.claude_has_visible_text(texts), nzchar(trimws(texts)))
  reference_synthetic <- function(text) {
    if (!is.character(text) || length(text) != 1L) return(FALSE)
    trimmed <- trimws(text)
    if (!nzchar(trimmed)) return(FALSE)
    grepl(.SYNTHETIC_SYSTEM_USER_RE, trimmed, perl = TRUE)
  }
  for (text in as.list(texts)) {
    expect_identical(.is_synthetic_system_user_text(text), reference_synthetic(text))
  }
})

test_that("batched argsText equals one toJSON() per value", {
  one <- function(value) {
    tryCatch(as.character(jsonlite::toJSON(value, auto_unbox = TRUE)), error = function(e) "{}")
  }
  values <- list(
    list(file_path = "/tmp/a.R"),
    list(command = "echo \"[a, b]\" , {x}", description = "quotes \\ and \\\" inside"),
    list(text = "caf\u00e9 \u4e2d\u6587 \U0001F600", n = 3.14159265, flag = NA),
    list(),
    structure(list(), names = character()),
    list(nested = list(list(a = 1L), list(b = list()), list())),
    list(nulls = NULL, empty = character(), many = c(1, 2, 3)),
    list(edits = list(list(old_string = "]", new_string = "[,"), list(old_string = "}")))
  )
  expect_identical(.claude_json_texts(values), vapply(values, one, character(1)))
  expect_identical(.claude_json_texts(values[1L]), one(values[[1L]]))
  expect_identical(.claude_json_texts(list()), character())
  classed <- c(values[1:2], list(structure(list(a = 1), class = "custom")))
  expect_identical(.claude_json_texts(classed), vapply(classed, one, character(1)))
  expect_identical(.claude_json_array_elements("[{\"a\":\"],[\"},[1,2]]"),
                   c("{\"a\":\"],[\"}", "[1,2]"))
})

test_that("history argsText is unchanged with several tool calls", {
  inputs <- list(list(file_path = "/tmp/\u00e9.R"), list(command = "ls \"[x]\""), list())
  msgs <- list(list(type = "assistant", uuid = "a1", message = list(content = lapply(
    seq_along(inputs), function(i) list(type = "tool_use", id = paste0("t", i), name = "Bash",
                                        input = inputs[[i]])
  ))))
  thread <- .claude_msgs_to_thread(msgs)
  texts <- vapply(thread[[1L]]$content, `[[`, character(1), "argsText")
  expect_identical(texts, vapply(inputs, function(value) {
    as.character(jsonlite::toJSON(value, auto_unbox = TRUE))
  }, character(1)))
})

test_that("fast index columns match the per-entry columns and fall back on odd entries", {
  entries <- list(
    list(uuid = "a", parent = NULL, type = "user", is_sidechain = FALSE, is_meta = FALSE,
         has_team = FALSE, compact = FALSE, renderable = TRUE, tool_uses = character(),
         tool_results = character(), start = 0, end = 10),
    list(uuid = "b", parent = "a", type = "assistant", is_sidechain = TRUE, is_meta = FALSE,
         has_team = FALSE, compact = FALSE, renderable = NA, tool_uses = "t1",
         tool_results = c("r1", "r2"), start = 10, end = 25)
  )
  columns <- .history_index_columns(entries)
  expect_identical(columns$parent, c(NA_character_, "a"))
  expect_identical(columns$main, c(TRUE, FALSE))
  expect_identical(columns$renderable, c(TRUE, FALSE))
  expect_identical(columns$results, c(0L, 2L))
  odd <- entries
  odd[[1L]]$type <- NULL
  odd[[2L]]$renderable <- 1
  expect_null(tryCatch(.history_index_columns_fast(odd), error = function(e) NULL))
  slow <- .history_index_columns(odd)
  expect_identical(slow$type, c("", "assistant"))
  expect_identical(slow$renderable, c(TRUE, FALSE))
})
