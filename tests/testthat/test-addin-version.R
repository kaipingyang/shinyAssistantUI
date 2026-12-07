# LOCAL-011 (0.5.7.9055): the addin says which shinyAssistantUI it runs — one line in
# the Job pane after "Listening on" and the `addinVersion` addon for Settings / Quit.
# Only a library *label* is shown, never the path.

test_that("mode labels name the addin", {
  expect_equal(.aui_addin_mode_label("claude", FALSE), "Claude Code Chat")
  expect_equal(.aui_addin_mode_label("claude", TRUE), "Claude Code Workspace")
  expect_equal(.aui_addin_mode_label("kiro", FALSE), "Kiro Chat")
  expect_equal(.aui_addin_mode_label("kiro", TRUE), "Kiro Workspace")
})

test_that("the library label is Home, a configured label, or other — never a path", {
  root <- withr::local_tempdir()
  home_lib <- file.path(root, "home-lib"); dir.create(home_lib)
  dev_lib <- file.path(root, "dev-lib"); dir.create(dev_lib)
  stable_lib <- file.path(root, "stable-lib"); dir.create(stable_lib)
  other_lib <- file.path(root, "other-lib"); dir.create(other_lib)
  pkg <- function(lib) file.path(lib, "shinyAssistantUI")
  withr::local_envvar(R_LIBS_USER = home_lib, SHINYASSISTANTUI_LIBRARY_LABELS = "")
  withr::local_options(shinyAssistantUI.library_labels = NULL)
  expect_equal(.aui_library_label(pkg(home_lib)), "Home library")
  expect_equal(.aui_library_label(pkg(dev_lib)), "other library")

  # Labels for shared libraries come from configuration, not from the package.
  withr::local_envvar(SHINYASSISTANTUI_LIBRARY_LABELS =
                        paste0("Dev shared=", dev_lib, ";Stable shared=", stable_lib))
  expect_equal(.aui_library_label(pkg(dev_lib)), "Dev shared")
  expect_equal(.aui_library_label(pkg(stable_lib)), "Stable shared")
  expect_equal(.aui_library_label(pkg(other_lib)), "other library")

  # The option wins over the environment variable.
  withr::local_options(shinyAssistantUI.library_labels = c("Team lib" = other_lib))
  expect_equal(.aui_library_label(pkg(other_lib)), "Team lib")

  # Bad input never errors and never echoes a path.
  expect_equal(.aui_library_label(NA_character_), "other library")
  expect_equal(.aui_library_label(""), "other library")
})

test_that("the version line has version, mode and library label only", {
  info <- list(package = "0.5.7.9055", mode = "Claude Code Workspace", library = "Home library")
  expect_equal(.aui_version_line(info),
               "[ADDIN] shinyAssistantUI 0.5.7.9055 · Claude Code Workspace · Home library")
})

test_that("addin_version_info reads the installed package and never returns a path", {
  info <- .aui_addin_version_info("claude", TRUE)
  expect_equal(info$package, as.character(utils::packageVersion("shinyAssistantUI")))
  expect_equal(info$mode, "Claude Code Workspace")
  expect_true(is.character(info$library) && length(info$library) == 1L)
  expect_false(grepl("/", info$library, fixed = TRUE))
  addon <- .aui_addin_version_addon(info)
  expect_equal(addon$version, 1L)
  expect_equal(addon$package, info$package)
  expect_equal(addon$library, info$library)
  expect_equal(addon$mode, info$mode)
})

test_that("the Job prints the version line once the app is serving", {
  printed <- character()
  scheduled <- list()
  .aui_announce_version(
    list(package = "1.2.3", mode = "Kiro Chat", library = "other library"),
    notify = function(text) printed <<- c(printed, text),
    schedule = function(callback, delay) scheduled[[length(scheduled) + 1L]] <<- list(callback, delay)
  )
  expect_length(printed, 0L)               # not before runApp prints "Listening on"
  expect_length(scheduled, 1L)
  expect_equal(scheduled[[1]][[2]], 0)
  scheduled[[1]][[1]]()
  expect_equal(printed, "[ADDIN] shinyAssistantUI 1.2.3 · Kiro Chat · other library")
})

test_that("a LIBRARY_LABEL file in the installed package names the library (9056)", {
  lib <- withr::local_tempdir()
  pkg <- file.path(lib, "shinyAssistantUI"); dir.create(pkg)
  withr::local_options(shinyAssistantUI.library_labels = NULL)
  withr::local_envvar(SHINYASSISTANTUI_LIBRARY_LABELS = "", R_LIBS_USER = withr::local_tempdir())
  expect_identical(.aui_library_label(pkg), "other library")
  writeLines("Stable shared", file.path(pkg, "LIBRARY_LABEL"))
  expect_identical(.aui_library_label(pkg), "Stable shared")
  # Only the first line, trimmed, and kept short.
  writeLines(c("  Dev shared  ", "ignored"), file.path(pkg, "LIBRARY_LABEL"))
  expect_identical(.aui_library_label(pkg), "Dev shared")
  writeLines(strrep("x", 200), file.path(pkg, "LIBRARY_LABEL"))
  expect_identical(nchar(.aui_library_label(pkg)), 40L)
  writeLines("", file.path(pkg, "LIBRARY_LABEL"))
  expect_identical(.aui_library_label(pkg), "other library")
})

test_that("a configured label wins over the LIBRARY_LABEL file", {
  lib <- withr::local_tempdir()
  pkg <- file.path(lib, "shinyAssistantUI"); dir.create(pkg)
  writeLines("Stable shared", file.path(pkg, "LIBRARY_LABEL"))
  withr::local_options(shinyAssistantUI.library_labels = c("Team test" = lib))
  expect_identical(.aui_library_label(pkg), "Team test")
})

test_that("the LIBRARY_LABEL file wins over the Home library check", {
  lib <- withr::local_tempdir()
  pkg <- file.path(lib, "shinyAssistantUI"); dir.create(pkg)
  writeLines("Pinned copy", file.path(pkg, "LIBRARY_LABEL"))
  withr::local_options(shinyAssistantUI.library_labels = NULL)
  withr::local_envvar(SHINYASSISTANTUI_LIBRARY_LABELS = "", R_LIBS_USER = lib)
  expect_identical(.aui_library_label(pkg), "Pinned copy")
})
