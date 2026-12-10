# Plan 210 (LOCAL-005): the package is reinstalled while the addin's Background Job
# runs. The Job serves its page from its own copy of the assets, notices the change
# and tells the page; Viewer restore does not reopen a page it cannot render.

ns <- function(name) getFromNamespace(name, "shinyAssistantUI")

fake_install <- function(lib, version = "1.0.0", built = "R 4.4.3; ; 2026-12-06 10:00:00 UTC; unix",
                         pkg = "shinyAssistantUI", rdb = "x") {
  dir <- file.path(lib, pkg)
  dir.create(file.path(dir, "R"), recursive = TRUE, showWarnings = FALSE)
  dir.create(file.path(dir, "www", "katex", "fonts"), recursive = TRUE, showWarnings = FALSE)
  writeLines(c(paste0("Package: ", pkg), paste0("Version: ", version), paste0("Built: ", built)),
             file.path(dir, "DESCRIPTION"))
  writeLines(rdb, file.path(dir, "R", paste0(pkg, ".rdb")))
  writeLines("// js", file.path(dir, "www", "shinyAssistantUI.js"))
  writeLines("/* css */", file.path(dir, "www", "style.css"))
  writeLines("/* katex */", file.path(dir, "www", "katex", "katex.min.css"))
  writeLines("font", file.path(dir, "www", "katex", "fonts", "a.woff2"))
  dir
}

test_that("the fingerprint reads version, build time and the code database", {
  lib <- withr::local_tempdir()
  dir <- fake_install(lib)
  fp <- ns(".aui_package_fingerprint")(dir)
  expect_identical(fp$version, "1.0.0")
  expect_match(fp$built, "2026-12-06")
  expect_true(is.numeric(fp$rdb_size) && fp$rdb_size > 0)
  expect_null(ns(".aui_package_fingerprint")(file.path(lib, "missing")))
  unlink(file.path(dir, "R", "shinyAssistantUI.rdb"))
  expect_null(ns(".aui_package_fingerprint")(dir))
})

test_that("compare reports unchanged, reinstalling and updated", {
  lib <- withr::local_tempdir()
  dir <- fake_install(lib)
  compare <- ns(".aui_package_compare")
  base <- ns(".aui_package_fingerprint")(dir)
  expect_identical(compare(base, dir)$state, "unchanged")
  # A stale lock folder alone does not count as a reinstall.
  dir.create(file.path(lib, "00LOCK-shinyAssistantUI"))
  expect_identical(compare(base, dir)$state, "unchanged")
  # R CMD INSTALL moved the package into the lock and is writing a new one.
  file.rename(dir, file.path(lib, "00LOCK-shinyAssistantUI", "shinyAssistantUI"))
  expect_identical(compare(base, dir)$state, "reinstalling")
  dir.create(dir)
  expect_identical(compare(base, dir)$state, "reinstalling")
  unlink(dir, recursive = TRUE)
  fake_install(lib, version = "1.0.1")
  expect_identical(compare(base, dir)$state, "reinstalling")  # lock still held
  unlink(file.path(lib, "00LOCK-shinyAssistantUI"), recursive = TRUE)
  expect_identical(compare(base, dir), list(state = "updated", installed = "1.0.1"))
})

test_that("a rebuild with the same version counts as updated", {
  lib <- withr::local_tempdir()
  dir <- fake_install(lib)
  base <- ns(".aui_package_fingerprint")(dir)
  fake_install(lib, built = "R 4.4.3; ; 2026-12-06 11:00:00 UTC; unix")
  expect_identical(ns(".aui_package_compare")(base, dir)$state, "updated")
})

test_that("the Job copies the page assets and the dependencies use the copy", {
  lib <- withr::local_tempdir()
  dir <- fake_install(lib)
  dest <- file.path(withr::local_tempdir(), "assets")
  out <- ns(".aui_copy_job_assets")(dir, dest)
  expect_identical(out, dest)
  expect_true(all(file.exists(file.path(dest, c("shinyAssistantUI.js", "style.css",
                                                 "katex/katex.min.css", "katex/fonts/a.woff2")))))
  withr::local_options(shinyAssistantUI.job_assets = list(dir = dest, version = "9.9.9"))
  dep <- ns(".assistantui_dependency")()
  expect_identical(unname(dep$src$file), dest)
  expect_identical(dep$version, "9.9.9")
  expect_identical(unname(ns(".katex_dependency")()$src$file), file.path(dest, "katex"))
  # The library going away does not matter to the copy.
  unlink(dir, recursive = TRUE)
  expect_true(file.exists(file.path(ns(".assistantui_dependency")()$src$file, "shinyAssistantUI.js")))
})

test_that("an incomplete copy is removed and the library is used", {
  lib <- withr::local_tempdir()
  dir <- fake_install(lib)
  unlink(file.path(dir, "www", "style.css"))
  dest <- file.path(withr::local_tempdir(), "assets")
  expect_null(suppressWarnings(ns(".aui_copy_job_assets")(dir, dest)))
  expect_false(dir.exists(dest))
  withr::local_options(shinyAssistantUI.job_assets = NULL)
  expect_identical(unname(ns(".assistantui_dependency")()$src$file),
                   system.file("www", package = "shinyAssistantUI"))
})

test_that("the watch tells listeners once per change and new pages get the state", {
  lib <- withr::local_tempdir()
  dir <- fake_install(lib)
  changes <- list()
  watch <- ns(".new_package_watch")(dir, on_change = function(s) changes[[length(changes) + 1L]] <<- s)
  sent <- list()
  unsub <- watch$subscribe(function(msg) sent[[length(sent) + 1L]] <<- msg)
  watch$check()
  expect_length(sent, 0L)
  expect_identical(watch$message(), list(version = 1L, state = "unchanged", running = "1.0.0", installed = NULL))
  unlink(dir, recursive = TRUE)
  watch$check(); watch$check()
  expect_length(sent, 1L)
  expect_identical(sent[[1]]$state, "reinstalling")
  fake_install(lib, version = "1.0.1")
  watch$check()
  expect_length(sent, 2L)
  expect_identical(sent[[2]], list(version = 1L, state = "updated", running = "1.0.0", installed = "1.0.1"))
  expect_identical(vapply(changes, `[[`, "", "state"), c("reinstalling", "updated"))
  expect_true(watch$changed())
  unsub()
  expect_identical(watch$listener_count(), 0L)
})

test_that("the checks still work when the package's own functions are gone", {
  lib <- withr::local_tempdir()
  dir <- fake_install(lib)
  watch <- ns(".new_package_watch")(dir)
  # The watch holds its helpers; it does not look them up again.
  env <- environment(watch$check)
  expect_true(is.function(get("compare", envir = env)))
  unlink(dir, recursive = TRUE)
  expect_identical(watch$check()$state, "reinstalling")
})

test_that("a page session gets the state in its addon and follows changes", {
  lib <- withr::local_tempdir()
  dir <- fake_install(lib)
  watch <- ns(".new_package_watch")(dir)
  session <- shiny::MockShinySession$new()
  sent <- list()
  session$sendCustomMessage <- function(type, message) sent[[length(sent) + 1L]] <<- list(type = type, message = message)
  addon <- ns(".bind_package_watch")(watch, session, "chat_input")
  expect_identical(addon$version, 1L)
  expect_identical(addon$status$state, "unchanged")
  fake_install(lib, version = "2.0.0")
  watch$check()
  expect_identical(sent[[1]]$type, "chat_input:package-changed")
  expect_identical(sent[[1]]$message$installed, "2.0.0")
  # A page connecting after the change starts with it.
  session2 <- shiny::MockShinySession$new()
  expect_identical(ns(".bind_package_watch")(watch, session2, "chat_input")$status$state, "updated")
  session$close()
  expect_identical(watch$listener_count(), 1L)
})

test_that("viewer restore skips a page the Job cannot render after a reinstall", {
  allows <- ns(".aui_package_watch_allows_restore")
  expect_true(allows(NULL))
  unchanged <- list(changed = function() FALSE, assets_copied = FALSE)
  copied <- list(changed = function() TRUE, assets_copied = TRUE)
  broken <- list(changed = function() TRUE, assets_copied = FALSE)
  expect_true(allows(unchanged)); expect_true(allows(copied)); expect_false(allows(broken))

  make <- ns(".new_viewer_restore")
  reopened <- 0L; notes <- character(); timers <- list()
  restore <- make(reopen = function() reopened <<- reopened + 1L,
                  notify = function(text) notes <<- c(notes, text),
                  schedule = function(callback, delay) { timers[[length(timers) + 1L]] <<- callback; function() NULL },
                  allow = function() allows(broken))
  restore$session_started(); restore$session_ended("ide_unload")
  timers[[1]]()
  expect_identical(reopened, 0L)
  # 0.5.8.9002: the departure line comes first; the ask is then refused and not retried.
  expect_match(utils::tail(notes, 1), "reinstalled")
  expect_length(timers, 1L)
})

test_that("the instance timer runs the package check", {
  ticks <- 0L; scheduled <- list()
  path <- file.path(withr::local_tempdir(), "x.instance.json")
  stop_writer <- ns(".aui_instance_start_writer")(path, list(version = 1L),
    schedule = function(callback, delay) scheduled[[length(scheduled) + 1L]] <<- callback,
    on_tick = function() ticks <<- ticks + 1L)
  scheduled[[1]]()
  expect_identical(ticks, 1L)
  scheduled[[2]]()
  expect_identical(ticks, 2L)
  stop_writer()
})

test_that("startup copies the assets, logs a change once and cleans up", {
  lib <- withr::local_tempdir()
  dir <- fake_install(lib)
  log <- file.path(withr::local_tempdir(), "job.log")
  dest <- file.path(withr::local_tempdir(), "assets")
  notes <- character()
  withr::local_options(shinyAssistantUI.job_assets = NULL)
  watch <- ns(".aui_package_watch_start")(dir, dest = dest, log_path = log, mode = "chat",
                                          notify = function(text) notes <<- c(notes, text))
  expect_identical(getOption("shinyAssistantUI.job_assets")$dir, dest)
  expect_true(watch$assets_copied)
  emitted <- list()
  watch$set_emit(function(event, metrics) emitted[[length(emitted) + 1L]] <<- c(list(event = event), metrics))
  fake_install(lib, version = "1.0.2")
  watch$check(); watch$check()
  rows <- readLines(log)
  expect_length(grep("event=package_changed", rows), 1L)
  expect_match(grep("event=package_changed", rows, value = TRUE), "reason=updated")
  expect_length(notes, 1L)
  expect_match(notes, "updated to 1.0.2")
  expect_identical(emitted[[1]], list(event = "package_changed", state = "updated"))
  watch$stop()
  expect_false(dir.exists(dest))
  expect_null(getOption("shinyAssistantUI.job_assets"))
})

test_that("package_changed rows pass the canonical diagnostics schema", {
  row <- ns(".diagnostics_safe_event")
  expect_false(is.null(row("backend", "package_changed", list(state = "updated"))))
  expect_false(is.null(row("backend", "package_changed", list(state = "reinstalling"))))
  expect_null(row("backend", "package_changed", list(state = "exploded")))
})

test_that("the package watch is wired into the Job and its page server", {
  run <- deparse(ns(".claude_run_in_job"))
  expect_true(any(grepl(".aui_package_watch_start", run, fixed = TRUE)))
  expect_true(any(grepl("on_tick", run, fixed = TRUE)))
  app <- deparse(ns(".claude_chat_app"))
  expect_true(any(grepl(".bind_package_watch", app, fixed = TRUE)))
  expect_true(any(grepl(".aui_package_watch_allows_restore", app, fixed = TRUE)))
})
