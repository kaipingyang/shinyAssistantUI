kiro_fixture <- function(current = "new launcher\n", previous = c("old launcher\n")) {
  root <- tempfile("kiro-copy-")
  dir <- file.path(root, "setup-claude-kiro")
  dir.create(file.path(dir, "bin"), recursive = TRUE)
  dir.create(file.path(dir, "lib"))
  writeLines("app", file.path(dir, "app.R"))
  writeLines("steps", file.path(dir, "lib", "steps.sh"))
  writeBin(charToRaw(current), file.path(dir, "bin", "claude-kiro"))
  sha <- function(text) {
    f <- tempfile(); on.exit(unlink(f)); writeBin(charToRaw(text), f)
    sub(" .*$", "", system2("sha256sum", shQuote(f), stdout = TRUE))
  }
  meta <- list(source = "team", commit = strrep("a", 40), dirty = FALSE,
               files = list(`bin/claude-kiro` = sha(current)),
               previous_launchers = as.list(vapply(previous, sha, "")))
  jsonlite::write_json(meta, file.path(root, "SOURCE.json"), auto_unbox = TRUE)
  list(root = root, dir = dir)
}

user_launcher <- function(text) {
  f <- tempfile("user-claude-kiro-")
  if (!is.null(text)) writeBin(charToRaw(text), f)
  f
}

test_that("claude-kiro status separates current, outdated, missing and unknown copies", {
  skip_if(!nzchar(Sys.which("sha256sum")))
  fx <- kiro_fixture()
  expect_identical(.claude_kiro_status(user_launcher("new launcher\n"), fx$dir)$status, "current")
  expect_identical(.claude_kiro_status(user_launcher("old launcher\n"), fx$dir)$status, "outdated")
  expect_identical(.claude_kiro_status(user_launcher(NULL), fx$dir)$status, "missing")
  # Edited by hand, or newer than this package: never offer a downgrade.
  expect_identical(.claude_kiro_status(user_launcher("my own edit\n"), fx$dir)$status, "unknown")
  expect_identical(.claude_kiro_status(user_launcher("x"), file.path(tempdir(), "nope"))$status,
                   "unavailable")
})

test_that("the shipped copy knows the current launcher as current", {
  skip_if(!nzchar(Sys.which("sha256sum")))
  dir <- .claude_kiro_copy_dir()
  skip_if(!nzchar(dir))
  expect_identical(.claude_kiro_status(file.path(dir, "bin", "claude-kiro"), dir)$status, "current")
})

new_kiro_plugin <- function(status_seq, launch = NULL) {
  calls <- new.env()
  calls$status <- 0L
  calls$launch <- 0L
  calls$sent <- list()
  plugin <- .new_claude_kiro_addin_plugin(
    status = function() {
      calls$status <- calls$status + 1L
      list(status = status_seq[[min(calls$status, length(status_seq))]])
    },
    launch_installer = launch %||% function(on_ready, on_error) {
      calls$launch <- calls$launch + 1L
      on_ready("https://example.test/p/abcd/")
      list(alive = function() TRUE, kill = function() invisible(NULL))
    },
    schedule = function(fn, delay) invisible(NULL)
  )
  list(plugin = plugin, calls = calls)
}

test_that("outdated launcher is offered once and upgrade opens the installer", {
  k <- new_kiro_plugin(list("outdated", "outdated", "current"))
  expect_identical(k$plugin$config()$state$status, "outdated")
  shiny::testServer(function(input, output, session) {
    k$plugin$bind(session, "chat_input")
  }, {
    session$sendCustomMessage <- function(type, message) {
      k$calls$sent[[length(k$calls$sent) + 1L]] <- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_claude_kiro_action = list(action = "ready", ts = 1))
    session$flushReact()
    last <- tail(k$calls$sent, 1L)[[1L]]
    expect_identical(last$type, "chat_input:claude-kiro-status")
    expect_identical(last$message$status, "outdated")
    session$setInputs(chat_input_claude_kiro_action = list(action = "upgrade", requestId = "r1", ts = 2))
    session$flushReact()
    expect_identical(k$calls$launch, 1L)
    last <- tail(k$calls$sent, 1L)[[1L]]$message
    expect_identical(last$status, "installer")
    expect_identical(last$url, "https://example.test/p/abcd/")
    expect_identical(last$requestId, "r1")
    # A second click while the installer runs reuses it.
    session$setInputs(chat_input_claude_kiro_action = list(action = "upgrade", requestId = "r2", ts = 3))
    session$flushReact()
    expect_identical(k$calls$launch, 1L)
    expect_identical(tail(k$calls$sent, 1L)[[1L]]$message$requestId, "r2")
    session$setInputs(chat_input_claude_kiro_action = list(action = "recheck", ts = 4))
    session$flushReact()
    expect_identical(tail(k$calls$sent, 1L)[[1L]]$message$status, "hidden")
  })
})

test_that("a missing launcher offers to install it", {
  k <- new_kiro_plugin(list("missing", "missing"))
  expect_identical(k$plugin$config()$state$status, "missing")
  shiny::testServer(function(input, output, session) {
    k$plugin$bind(session, "chat_input")
  }, {
    session$sendCustomMessage <- function(type, message) {
      k$calls$sent[[length(k$calls$sent) + 1L]] <- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_claude_kiro_action = list(action = "ready", ts = 1))
    session$flushReact()
    expect_identical(tail(k$calls$sent, 1L)[[1L]]$message$status, "missing")
    session$setInputs(chat_input_claude_kiro_action = list(action = "upgrade", requestId = "i", ts = 2))
    session$flushReact()
    expect_identical(k$calls$launch, 1L)
    expect_identical(tail(k$calls$sent, 1L)[[1L]]$message$status, "installer")
  })
})

test_that("current, unknown and unavailable launchers show nothing; dismiss hides for the session", {
  for (st in c("current", "unknown", "unavailable")) {
    k <- new_kiro_plugin(list(st))
    expect_identical(k$plugin$config()$state$status, "hidden")
  }
  k <- new_kiro_plugin(list("outdated"))
  shiny::testServer(function(input, output, session) {
    k$plugin$bind(session, "chat_input")
  }, {
    session$sendCustomMessage <- function(type, message) {
      k$calls$sent[[length(k$calls$sent) + 1L]] <- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_claude_kiro_action = list(action = "dismiss", ts = 1))
    session$flushReact()
    expect_identical(tail(k$calls$sent, 1L)[[1L]]$message$status, "hidden")
    session$setInputs(chat_input_claude_kiro_action = list(action = "ready", ts = 2))
    session$flushReact()
    expect_identical(tail(k$calls$sent, 1L)[[1L]]$message$status, "hidden")
  })
})

test_that("upgrade clicks while the installer is starting reuse that one process", {
  pending <- NULL
  launches <- 0L
  k <- new_kiro_plugin(list("outdated"), launch = function(on_ready, on_error) {
    launches <<- launches + 1L
    pending <<- on_ready
    list(alive = function() TRUE, kill = function() invisible(NULL))
  })
  shiny::testServer(function(input, output, session) {
    k$plugin$bind(session, "chat_input")
  }, {
    session$sendCustomMessage <- function(type, message) {
      k$calls$sent[[length(k$calls$sent) + 1L]] <- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_claude_kiro_action = list(action = "upgrade", requestId = "a", ts = 1))
    session$flushReact()
    session$setInputs(chat_input_claude_kiro_action = list(action = "upgrade", requestId = "b", ts = 2))
    session$flushReact()
    expect_identical(launches, 1L)
    last <- tail(k$calls$sent, 1L)[[1L]]$message
    expect_identical(last$status, "opening")
    expect_identical(last$requestId, "b")
    pending("https://example.test/p/x/")
    last <- tail(k$calls$sent, 1L)[[1L]]$message
    expect_identical(last$status, "installer")
    expect_identical(last$requestId, "b")
  })
})

test_that("installer start failure is reported and can be retried", {
  attempts <- 0L
  k <- new_kiro_plugin(list("outdated"), launch = function(on_ready, on_error) {
    attempts <<- attempts + 1L
    on_error("port never opened")
    NULL
  })
  shiny::testServer(function(input, output, session) {
    k$plugin$bind(session, "chat_input")
  }, {
    session$sendCustomMessage <- function(type, message) {
      k$calls$sent[[length(k$calls$sent) + 1L]] <- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_claude_kiro_action = list(action = "upgrade", requestId = "a", ts = 1))
    session$flushReact()
    last <- tail(k$calls$sent, 1L)[[1L]]$message
    expect_identical(last$status, "failed")
    expect_match(last$message, "port never opened")
    session$setInputs(chat_input_claude_kiro_action = list(action = "upgrade", requestId = "b", ts = 2))
    session$flushReact()
    expect_identical(attempts, 2L)
  })
})

test_that("installer URL prefers rserver-url, then translateLocalUrl, then localhost", {
  expect_identical(
    .claude_kiro_public_url(5555, rserver_url = function(port) "https://host/s/x/p/abc/",
                            translate = function(u) stop("unused")),
    "https://host/s/x/p/abc/")
  expect_identical(
    .claude_kiro_public_url(5555, rserver_url = function(port) NULL,
                            translate = function(u) "https://host/p/zz/"),
    "https://host/p/zz/")
  expect_identical(
    .claude_kiro_public_url(5555, rserver_url = function(port) NULL,
                            translate = function(u) stop("no rstudio")),
    "http://127.0.0.1:5555/")
})
