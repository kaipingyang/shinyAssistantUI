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
    installer_store = new.env(parent = emptyenv()), key_files = function() character(),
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

# Field report 2026-12-02: the installer installed claude-kiro, then the addin
# dropped its handle (launcher "current"); GC killed the installer while the user
# was pasting the API key, and nothing retried the Kiro proxy afterwards.
new_watch_plugin <- function(status_seq, key_dir, store = new.env(parent = emptyenv())) {
  calls <- new.env()
  calls$status <- 0L
  calls$launch <- 0L
  calls$retries <- 0L
  calls$alive <- TRUE
  calls$killed <- 0L
  calls$sent <- list()
  calls$tick <- NULL
  plugin <- .new_claude_kiro_addin_plugin(
    status = function() {
      calls$status <- calls$status + 1L
      list(status = status_seq[[min(calls$status, length(status_seq))]])
    },
    launch_installer = function(on_ready, on_error) {
      calls$launch <- calls$launch + 1L
      on_ready("https://example.test/p/abcd/")
      list(alive = function() calls$alive, kill = function() calls$killed <- calls$killed + 1L)
    },
    schedule = function(fn, delay) calls$tick <- fn,
    on_launcher_current = function() calls$retries <- calls$retries + 1L,
    key_files = function() file.path(key_dir, c(".bashrc", ".Renviron")),
    installer_store = store
  )
  list(plugin = plugin, calls = calls, store = store)
}

test_that("the installer stays tracked after claude-kiro becomes current, and a saved key retries the proxy", {
  key_dir <- withr::local_tempdir()
  k <- new_watch_plugin(list("missing", "missing", "current"), key_dir)
  shiny::testServer(function(input, output, session) {
    k$plugin$bind(session, "chat_input")
  }, {
    session$sendCustomMessage <- function(type, message) {
      k$calls$sent[[length(k$calls$sent) + 1L]] <- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_claude_kiro_action = list(action = "upgrade", requestId = "i", ts = 1))
    session$flushReact()
    expect_identical(tail(k$calls$sent, 1L)[[1L]]$message$status, "installer")
    # Part 1 done: the launcher is current -> notice hides, proxy retried once,
    # but the installer handle is kept (the user still has to paste the key).
    k$calls$tick()
    expect_identical(tail(k$calls$sent, 1L)[[1L]]$message$status, "hidden")
    expect_identical(k$calls$retries, 1L)
    expect_false(is.null(k$store$handle))
    expect_identical(k$store$url, "https://example.test/p/abcd/")
    # Nothing changed -> no further retries.
    k$calls$tick()
    expect_identical(k$calls$retries, 1L)
    # Part 2: the installer writes the key -> proxy retried again.
    writeLines("export KIRO_API_KEY='ksk_test'", file.path(key_dir, ".bashrc"))
    Sys.setFileTime(file.path(key_dir, ".bashrc"), Sys.time() + 5)
    k$calls$tick()
    expect_identical(k$calls$retries, 2L)
    # The user closes the installer: handle released, watching stops.
    k$calls$alive <- FALSE
    tick <- k$calls$tick
    k$calls$tick <- NULL
    tick()
    expect_null(k$store$handle)
    expect_null(k$calls$tick)
    expect_identical(tail(k$calls$sent, 1L)[[1L]]$message$status, "hidden")
  })
})

test_that("a running installer is reused after the addin page reloads and is not killed on dispose", {
  key_dir <- withr::local_tempdir()
  store <- new.env(parent = emptyenv())
  first <- new_watch_plugin(list("current"), key_dir, store)
  shiny::testServer(function(input, output, session) first$plugin$bind(session, "chat_input"), {
    session$sendCustomMessage <- function(type, message) invisible(NULL)
    session$flushReact()
    session$setInputs(chat_input_claude_kiro_action = list(action = "upgrade", requestId = "a", ts = 1))
    session$flushReact()
  })
  expect_identical(first$calls$launch, 1L)
  first$plugin$dispose()
  expect_identical(first$calls$killed, 0L)
  expect_false(is.null(store$handle))

  second <- new_watch_plugin(list("current"), key_dir, store)
  shiny::testServer(function(input, output, session) second$plugin$bind(session, "chat_input"), {
    session$sendCustomMessage <- function(type, message) {
      second$calls$sent[[length(second$calls$sent) + 1L]] <- list(type = type, message = message)
    }
    session$flushReact()
    session$setInputs(chat_input_claude_kiro_action = list(action = "upgrade", requestId = "b", ts = 1))
    session$flushReact()
    last <- tail(second$calls$sent, 1L)[[1L]]$message
    expect_identical(last$status, "installer")
    expect_identical(last$url, "https://example.test/p/abcd/")
  })
  expect_identical(second$calls$launch, 0L)
})

test_that("the installer launch passes its folder in CLAUDE_KIRO_SETUP_DIR", {
  skip_if_not_installed("callr")
  skip_if_not_installed("shiny")
  skip_if_not_installed("bslib")
  skip_if_not_installed("processx")
  skip_if_not_installed("later")
  copy_dir <- withr::local_tempdir()
  file.create(file.path(copy_dir, "app.R"))
  seen <- NULL
  fake_r_bg <- function(func, args, ..., env) {
    seen <<- list(args = args, env = env)
    list(is_alive = function() FALSE, kill = function() NULL)
  }
  errors <- character(0)
  handle <- .claude_kiro_launch_installer(
    on_ready = function(url) NULL,
    on_error = function(msg) errors <<- c(errors, msg),
    copy_dir = copy_dir, port = 1L, r_bg = fake_r_bg
  )
  expect_false(is.null(handle))
  expect_identical(seen$args$dir, copy_dir)
  expect_identical(unname(seen$env[["CLAUDE_KIRO_SETUP_DIR"]]), copy_dir)
  safe <- callr::rcmd_safe_env()
  expect_identical(seen$env[names(safe)], safe)
  expect_length(errors, 0L)
})
