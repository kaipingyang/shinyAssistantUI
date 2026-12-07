#!/usr/bin/env Rscript
# =============================================================================
# shinyAssistantUI — reproducible screenshot generator (changelog + tutorial)
# =============================================================================
# Run from the repository root, AFTER the package is installed in the Home library
# (`npm run build && R CMD INSTALL --no-multiarch --with-keep.source .`):
#
#   Rscript tools/screenshots/make_screenshots.R
#   AUI_SHOT_SCENES=1,3,5 AUI_SHOT_THEMES=dark Rscript tools/screenshots/make_screenshots.R
#
# Options (environment variables)
#   AUI_SHOT_OUT     output folder (default ~/pwb_runs/screenshots/<package version>/)
#   AUI_SHOT_SCENES  comma list of scene numbers (default 1,2,3,4,5,6,7,8,9)
#   AUI_SHOT_THEMES  comma list of light,dark (default light,dark)
#   AUI_SHOT_SCALE   device pixel ratio of the PNGs (default 2 = crisp on HiDPI)
#
# Output: <scene>-<slug>-<theme>-<wide|narrow>.png plus manifest.json
#   (file, title, description, scene, theme, theme_mechanism, viewport, scale,
#    package_version, git_commit, console_errors) and the list of skipped scenes.
#
# Design decisions (recorded here on purpose)
# * Uses the INSTALLED package (library(shinyAssistantUI)); never reinstalls. The
#   manifest records the installed version and the repository HEAD commit.
# * Every app runs in a callr::r_bg child with an isolated temporary HOME,
#   SHINYASSISTANTUI_HOME, CLAUDE_CONFIG_DIR and SHINYASSISTANTUI_KIRO_SESSIONS_DIR,
#   and drops credential-like environment variables before loading anything. Fake
#   CLIs are first on PATH: `kiro-cli` -> demo_kiro_peer.R (ACP, same protocol as
#   tests/testthat/fixtures/fake_kiro_peer.R) and `claude` -> demo_claude_peer.R
#   (stream-json, same protocol as tests/verify/fixtures/backend_latency_peer.R).
#   No real AI provider is ever contacted; all names, projects and data are synthetic
#   ("demo-project", "sales-forecast", "survey-analysis").
# * Addin scenes (Kiro Chat, Claude Code Chat, Workspace) launch the real addin
#   shell `.claude_chat_app()` exactly as tests/verify/verify_kiro_addin.R does.
#   Other scenes use small fixture apps in tools/screenshots/apps/ modelled on
#   tests/verify/{message_spacing,run_r_review,large_history_sync}_app.R.
# * Themes: fixture apps use assistantUIServer(dark_mode = "auto") and the browser
#   emulates prefers-color-scheme. The addin shells have no dark switch (they start
#   light), so their dark variant adds the widget's own `dark` class (the mechanism
#   behind dark_mode = TRUE). The manifest field `theme_mechanism` says which.
# * Viewports: 1280x800 for every scene; 420x800 (RStudio Viewer-like) for scenes
#   1, 2 and 6. Every PNG is cropped to the widget element (#chat).
# * Every shot waits for a deterministic DOM condition, then two animation frames
#   and a short transition settle; the caret is hidden with caret-color.
#   Console errors, exceptions and window 'error' events fail the shot.
# * Privacy guard: the page text, input values, titles, aria-labels, placeholders and
#   links are checked for the OS user name (and its parts), host name, "/home/",
#   "/usrfiles" and any words in AUI_SHOT_PRIVATE_WORDS (comma list, e.g. your name and
#   organisation; kept out of the repo). Set it before running. Also checked:
#   host name. A hit deletes the PNG and fails the run.
# * Large history (scene 5) uses the OPT-012 test seams (background-index threshold
#   2 KB, worker delay 3 s) over a ~1 MB synthetic transcript (300 turns), not 300 MB.
# * Processes: every app/peer/Chromium is killed (kill_tree) and the temp root is
#   deleted on exit; no pkill.
# =============================================================================
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })

repo <- normalizePath(".", mustWork = TRUE)
tools_dir <- file.path(repo, "tools", "screenshots")
if (!file.exists(file.path(tools_dir, "make_screenshots.R")))
  stop("Run from the repository root: Rscript tools/screenshots/make_screenshots.R")
source(file.path(tools_dir, "helpers.R"))
source(file.path(repo, "tests", "verify", "window_error_capture.R"))
source(file.path(repo, "tests", "verify", "owned_process_cleanup.R"))
register_owned_process_cleanup()

started_at <- Sys.time()
pkg_path <- normalizePath(find.package("shinyAssistantUI"))
pkg_version <- as.character(packageVersion("shinyAssistantUI"))
git_commit <- tryCatch(system2("git", c("-C", shQuote(repo), "rev-parse", "--short", "HEAD"),
                               stdout = TRUE, stderr = FALSE)[[1L]], error = function(e) NA_character_)
parse_list <- function(x) trimws(strsplit(x, ",", fixed = TRUE)[[1L]])
scenes <- as.integer(parse_list(Sys.getenv("AUI_SHOT_SCENES", "1,2,3,4,5,6,7,8,9")))
themes <- parse_list(Sys.getenv("AUI_SHOT_THEMES", "light,dark"))
stopifnot(all(themes %in% c("light", "dark")), all(scenes %in% 1:9))
scale <- as.numeric(Sys.getenv("AUI_SHOT_SCALE", "2"))
out_dir <- path.expand(Sys.getenv("AUI_SHOT_OUT", file.path("~/pwb_runs/screenshots", pkg_version)))
dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
WIDE <- c(1280L, 800L); NARROW <- c(420L, 800L)

# Temp root: /tmp/Rtmp*/aui-shots-*; the fake HOME is ".../u" (not "home", so the
# "/home/" privacy pattern only catches real paths).
root <- tempfile("aui-shots-")
dir.create(root)
log_dir <- file.path(root, "logs"); dir.create(log_dir)
cat(sprintf("shinyAssistantUI %s (installed at %s), HEAD %s\nout: %s\n",
            pkg_version, basename(dirname(pkg_path)), git_commit, out_dir))

chromote::set_chrome_args(unique(c(chromote::default_chrome_args(),
  "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu",
  "--disable-breakpad", "--disable-crash-reporter", "--no-crash-upload", "--hide-scrollbars")))

manifest <- list(); failures <- character(); skipped <- list()
fail <- function(msg) { failures <<- c(failures, msg); cat("FAIL ", msg, "\n", sep = "") }

# ---- child-process prelude (serialized into every app) ------------------------
child_prelude <- function(secret_re) {
  secret <- grep(secret_re, names(Sys.getenv()), value = TRUE)
  if (length(secret)) Sys.unsetenv(secret)
  options(shiny.launch.browser = FALSE)
}

# ---- app definitions -----------------------------------------------------------
app_defs <- list()

# Kiro Chat shell (scenes 1, 2, 7, 8) and Kiro Workspace shell (scene 9).
setup_kiro <- function(key, workspace) {
  dir <- file.path(root, key); home <- file.path(dir, "u"); bin <- file.path(dir, "bin")
  sessions <- file.path(dir, "kiro-sessions")
  names <- if (workspace) c("demo-project", "sales-forecast", "survey-analysis") else "demo-project"
  projects <- file.path(home, "projects", names)
  for (d in c(home, bin, sessions, projects)) dir.create(d, recursive = TRUE, showWarnings = FALSE)
  projects <- normalizePath(projects)
  write_peer_wrapper(file.path(bin, "kiro-cli"), file.path(tools_dir, "demo_kiro_peer.R"))
  header <- function(id, cwd, hours_ago, title) {
    t <- iso_utc(Sys.time() - hours_ago * 3600)
    writeLines(toJSON(list(session_id = id, cwd = cwd, created_at = t, updated_at = t, title = title,
                           session_created_reason = "user", session_state = list(version = "v1")),
                      auto_unbox = TRUE, pretty = TRUE), file.path(sessions, paste0(id, ".json")))
  }
  titles <- list(
    "demo-project" = c("Clean the quarterly sales data", "Draft a summary table for the report",
                       "Explain the forecasting model", "Fix the failing unit tests"),
    "sales-forecast" = c("Compare ARIMA and ETS forecasts", "Plot monthly revenue by region"),
    "survey-analysis" = c("Recode the Likert items", "Weight responses by age group",
                          "Write the methods section"))
  ages <- c(0.5, 5, 30, 80)
  for (i in seq_along(projects)) {
    t <- titles[[names[[i]]]]
    for (j in seq_along(t)) header(sprintf("demo-%s-%d", names[[i]], j), projects[[i]],
                                   ages[[j]] + i, t[[j]])
  }
  fun <- function(prelude, secret_re, project, projects, workspace, port) {
    prelude(secret_re)
    suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
    app <- if (workspace) {
      shinyAssistantUI:::.claude_chat_app(project, prewarm = FALSE, backend = "kiro",
                                          workspace = TRUE, workspace_projects = projects)
    } else {
      shinyAssistantUI:::.claude_chat_app(project, prewarm = FALSE, backend = "kiro")
    }
    shiny::runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
  }
  start_app(key, fun, args = list(prelude = child_prelude, secret_re = SECRET_ENV_RE,
                                  project = projects[[1]], projects = projects,
                                  workspace = workspace, port = httpuv::randomPort()),
            env = c(HOME = home, PATH = paste(bin, Sys.getenv("PATH"), sep = ":"),
                    SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"),
                    SHINYASSISTANTUI_KIRO_SESSIONS_DIR = sessions,
                    CLAUDE_CONFIG_DIR = file.path(home, ".claude")),
            wd = dir, log_dir = log_dir)
}
app_defs$kiro <- list(setup = function() setup_kiro("kiro", FALSE), mechanism = "class")
app_defs$kiro_ws <- list(setup = function() setup_kiro("kiro_ws", TRUE), mechanism = "class")

# Claude Code Chat shell (scenes 6, 7, 8): fake `claude` stream-json peer on PATH.
write_claude_transcript <- function(config_dir, project, sid, hours_ago, title, prompt, answer) {
  pdir <- file.path(config_dir, "projects", gsub("[^a-zA-Z0-9]", "-", project))
  dir.create(pdir, recursive = TRUE, showWarnings = FALSE)
  t <- Sys.time() - hours_ago * 3600
  line <- function(x) as.character(toJSON(x, auto_unbox = TRUE, null = "null"))
  f <- file.path(pdir, paste0(sid, ".jsonl"))
  writeLines(c(
    line(list(type = "user", uuid = paste0(sid, "-u1"), parentUuid = NULL, sessionId = sid,
              cwd = project, timestamp = iso_utc(t),
              message = list(role = "user", content = prompt))),
    line(list(type = "assistant", uuid = paste0(sid, "-a1"), parentUuid = paste0(sid, "-u1"),
              sessionId = sid, cwd = project, timestamp = iso_utc(t + 20),
              message = list(role = "assistant", content = list(list(type = "text", text = answer))))),
    line(list(type = "custom-title", customTitle = title, sessionId = sid))
  ), f)
  Sys.setFileTime(f, t + 20)
}
setup_claude <- function() {
  dir <- file.path(root, "claude"); home <- file.path(dir, "u"); bin <- file.path(dir, "bin")
  config <- file.path(home, ".claude"); project <- file.path(home, "projects", "demo-project")
  for (d in c(home, bin, config, project)) dir.create(d, recursive = TRUE, showWarnings = FALSE)
  project <- normalizePath(project)
  cli <- write_peer_wrapper(file.path(bin, "claude"), file.path(tools_dir, "demo_claude_peer.R"))
  # The addin routes Claude through a backend service (default "kiro": the
  # claude-kiro launcher's `--ensure-proxy`, which prints PROXY|<port>|<overlay>).
  # Stand-in launcher: reports a local overlay and starts nothing; the overlay's
  # base URL is a closed local port and the fake CLI never uses it anyway.
  overlay <- file.path(dir, "kiro-overlay.json")
  writeLines('{"env":{"ANTHROPIC_BASE_URL":"http://127.0.0.1:9"}}', overlay)
  launcher <- file.path(home, ".local", "bin", "claude-kiro")
  dir.create(dirname(launcher), recursive = TRUE)
  writeLines(c("#!/bin/bash", "# Screenshot stand-in for claude-kiro: no proxy, no network.",
               "case \"$1\" in", sprintf("  --ensure-proxy) echo 'PROXY|0|%s' ;;", overlay),
               "  *) exit 0 ;;", "esac"), launcher)
  Sys.chmod(launcher, "0755")
  sessions <- list(
    c("4b1f6c3e-9a51-4d2a-8c7e-1f2a3b4c5d01", 0.6, "Speed up the region summary",
      "summarise_region() is slow on the full data, can you speed it up?"),
    c("4b1f6c3e-9a51-4d2a-8c7e-1f2a3b4c5d02", 6, "Add tests for clean_sales()",
      "Please add testthat tests for clean_sales()."),
    c("4b1f6c3e-9a51-4d2a-8c7e-1f2a3b4c5d03", 28, "Explain the forecast residuals plot",
      "What does the residuals plot in the forecast report tell us?"),
    c("4b1f6c3e-9a51-4d2a-8c7e-1f2a3b4c5d04", 75, "Tidy the README",
      "Tidy up the README and add an install section."))
  for (s in sessions) write_claude_transcript(config, project, s[[1]], as.numeric(s[[2]]), s[[3]], s[[4]],
                                              "Done - see the changes above.")
  # Synthetic personal skills, so the slash menu shows a Skills group.
  skill <- function(name, description) {
    d <- file.path(config, "skills", name); dir.create(d, recursive = TRUE, showWarnings = FALSE)
    writeLines(c("---", paste0("name: ", name), paste0("description: ", description), "---", "",
                 paste("#", name)), file.path(d, "SKILL.md"))
  }
  skill("tidy-report", "Restructure an R Markdown report into clear sections")
  skill("write-tests", "Draft testthat tests for the function under the cursor")
  fun <- function(prelude, secret_re, project, cli, port) {
    prelude(secret_re)
    stopifnot(identical(unname(Sys.which("claude")), cli))
    suppressPackageStartupMessages({ library(shiny); library(shinyAssistantUI) })
    app <- shinyAssistantUI:::.claude_chat_app(project, prewarm = FALSE, backend = "claude")
    shiny::runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
  }
  start_app("claude", fun, args = list(prelude = child_prelude, secret_re = SECRET_ENV_RE,
                                       project = project, cli = cli, port = httpuv::randomPort()),
            env = c(HOME = home, PATH = paste(bin, Sys.getenv("PATH"), sep = ":"),
                    CLAUDE_CONFIG_DIR = config, CLAUDE_AGENT_SDK_SKIP_VERSION_CHECK = "1",
                    SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"),
                    SHINYASSISTANTUI_KIRO_SESSIONS_DIR = file.path(dir, "kiro-sessions")),
            wd = dir, log_dir = log_dir)
}
app_defs$claude <- list(setup = setup_claude, mechanism = "class")

# Fixture apps (scenes 3, 4, 5).
fixture_fun <- function(prelude, secret_re, app_file, port) {
  prelude(secret_re)
  shiny::runApp(app_file, host = "127.0.0.1", port = port, launch.browser = FALSE)
}
setup_spacing <- function() {
  dir <- file.path(root, "spacing"); home <- file.path(dir, "u")
  dir.create(home, recursive = TRUE)
  start_app("spacing", fixture_fun,
            args = list(prelude = child_prelude, secret_re = SECRET_ENV_RE,
                        app_file = file.path(tools_dir, "apps", "spacing_app.R"),
                        port = httpuv::randomPort()),
            env = c(HOME = home, SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui")),
            wd = dir, log_dir = log_dir)
}
app_defs$spacing <- list(setup = setup_spacing, mechanism = "media")

setup_runr <- function() {
  dir <- file.path(root, "runr"); home <- file.path(dir, "u")
  dir.create(home, recursive = TRUE)
  console_url <- paste0("ipc://", file.path(dir, "console.sock"))
  review_url <- paste0("ipc://", file.path(dir, "review.sock"))
  thread_file <- file.path(dir, "thread.txt")
  # Main-session stand-in: the real console capture behind the real socket.
  console <- callr::r_bg(function(prelude, secret_re, url) {
    prelude(secret_re)
    library(shinyAssistantUI)
    sock <- nanonext::socket("rep", listen = url)
    repeat shinyAssistantUI:::.addin_console_service_once(sock, timeout = 100)
  }, args = list(prelude = child_prelude, secret_re = SECRET_ENV_RE, url = console_url),
  env = c(HOME = home), wd = dir, supervise = TRUE, user_profile = FALSE, system_profile = FALSE,
  stdout = file.path(log_dir, "runr-console.out"), stderr = file.path(log_dir, "runr-console.err"))
  register_proc("runr_console", console)
  app <- start_app("runr", fixture_fun,
                   args = list(prelude = child_prelude, secret_re = SECRET_ENV_RE,
                               app_file = file.path(tools_dir, "apps", "run_r_review_app.R"),
                               port = httpuv::randomPort()),
                   env = c(HOME = home, SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"),
                           AUI_REVIEW_URL = review_url, AUI_THREAD_FILE = thread_file),
                   wd = dir, log_dir = log_dir)
  app$console_url <- console_url; app$review_url <- review_url
  app$thread_file <- thread_file; app$home <- home; app$dir <- dir
  app
}
app_defs$runr <- list(setup = setup_runr, mechanism = "media")

# Large history: one synthetic transcript per theme (each is indexed on first open,
# so each theme sees the indexing placeholder) plus a small one.
large_sessions <- c(light = "5c2d8e10-7b3a-4f21-9d4e-6a7b8c9d0e01",
                    dark = "5c2d8e10-7b3a-4f21-9d4e-6a7b8c9d0e02")
large_titles <- c(light = "Revenue review 2026", dark = "Revenue review 2025")
setup_large <- function() {
  dir <- file.path(root, "large"); home <- file.path(dir, "u")
  config <- file.path(home, ".claude"); index <- file.path(dir, "history-index")
  pdir <- file.path(config, "projects", "-demo-project")
  for (d in c(home, pdir, index)) dir.create(d, recursive = TRUE, showWarnings = FALSE)
  line <- function(sid, type, uuid, parent, content) as.character(toJSON(list(
    type = type, uuid = uuid, parentUuid = parent, sessionId = sid, cwd = "/workspace/demo-project",
    message = list(role = type, content = content)), auto_unbox = TRUE, null = "null"))
  write_transcript <- function(sid, turns, year) {
    rows <- function(n) paste(sprintf("%s,2026-W%02d,%d,%d", c("North", "South", "East", "West"),
                                      n, 300 + n, 15000 + 37 * n), collapse = "\n")
    payload <- function(n) paste0("region,week,units,revenue\n", paste(rep(rows(n), 3), collapse = "\n"))
    lines <- character(); parent <- NULL
    for (n in seq_len(turns)) {
      lines <- c(lines,
        line(sid, "user", paste0("u", n), parent, sprintf("How did revenue change in week %d of %d?", n, year)),
        line(sid, "assistant", paste0("a", n), paste0("u", n), list(list(
          type = "tool_use", id = paste0("tool-", n), name = "Read",
          input = list(file_path = sprintf("data/week_%02d.csv", n))))),
        line(sid, "user", paste0("r", n), paste0("a", n), list(list(
          type = "tool_result", tool_use_id = paste0("tool-", n), content = payload(n), is_error = FALSE))),
        line(sid, "assistant", paste0("b", n), paste0("r", n), list(list(type = "text", text = sprintf(
          "Week %d: revenue rose **%.1f%%** week on week, led by the North region.", n, 1 + (n %% 7) / 2)))))
      parent <- paste0("b", n)
    }
    writeLines(lines, file.path(pdir, paste0(sid, ".jsonl")))
  }
  for (th in names(large_sessions)) write_transcript(large_sessions[[th]], 300L,
                                                     if (th == "light") 2026L else 2025L)
  small <- "5c2d8e10-7b3a-4f21-9d4e-6a7b8c9d0e03"
  write_transcript(small, 3L, 2026L)
  sessions <- list(
    list(id = large_sessions[["light"]], title = large_titles[["light"]],
         preview = "300 weekly check-ins", createdAt = "2026-11-30T09:00:00Z"),
    list(id = large_sessions[["dark"]], title = large_titles[["dark"]],
         preview = "300 weekly check-ins", createdAt = "2026-11-29T09:00:00Z"),
    list(id = small, title = "Monthly KPI check", preview = "3 short turns",
         createdAt = "2026-11-28T09:00:00Z"))
  start_app("large", fixture_fun,
            args = list(prelude = child_prelude, secret_re = SECRET_ENV_RE,
                        app_file = file.path(tools_dir, "apps", "large_history_app.R"),
                        port = httpuv::randomPort()),
            env = c(HOME = home, CLAUDE_CONFIG_DIR = config, AUI_LARGE_HISTORY_INDEX_DIR = index,
                    SHINYASSISTANTUI_HOME = file.path(home, ".shinyassistantui"),
                    AUI_LARGE_HISTORY_WORKER_DELAY = "3", AUI_LARGE_HISTORY_BACKGROUND_BYTES = "2000",
                    AUI_LARGE_HISTORY_SESSIONS = as.character(toJSON(sessions, auto_unbox = TRUE))),
            wd = dir, log_dir = log_dir)
}
app_defs$large <- list(setup = setup_large, mechanism = "media")

scene_apps <- list(`1` = "kiro", `2` = "kiro", `3` = "runr", `4` = "spacing", `5` = "large",
                   `6` = "claude", `7` = c("claude", "kiro"), `8` = c("claude", "kiro"), `9` = "kiro_ws")
apps <- list()
get_app <- function(key) {
  if (is.null(apps[[key]])) stop("app not started: ", key)
  if (!isTRUE(apps[[key]]$ready)) { wait_app(apps[[key]]); apps[[key]]$ready <<- TRUE }
  apps[[key]]
}

# ---- shot bookkeeping ----------------------------------------------------------
take <- function(page, scene, slug, title, description, vp_label = "wide") {
  page$mouse(2, 2)   # park the pointer (no accidental hover), except hover shots
  page$settle()
  file <- sprintf("%02d-%s-%s-%s.png", scene, slug, page$theme, vp_label)
  path <- file.path(out_dir, file)
  page$shoot(path)
  record(page, scene, file, title, description, vp_label)
}
take_hover <- function(page, scene, slug, title, description, vp_label = "wide") {
  page$settle()
  file <- sprintf("%02d-%s-%s-%s.png", scene, slug, page$theme, vp_label)
  page$shoot(file.path(out_dir, file))
  record(page, scene, file, title, description, vp_label)
}
record <- function(page, scene, file, title, description, vp_label) {
  path <- file.path(out_dir, file)
  # Private patterns: rendered text + input values + titles/labels/links.
  # The synthetic temp root is not private; it only fails when RENDERED (it does
  # appear in folder tooltips, which a screenshot cannot show).
  hits <- c(privacy_hits(page$visible_text(attrs = TRUE)),
            intersect(privacy_hits(page$visible_text(attrs = FALSE), extra = c(temp_root = root)),
                      "temp_root"))
  errors <- page$all_errors()
  if (length(hits)) {
    if ("temp_root" %in% hits) {
      lines <- strsplit(page$visible_text(attrs = FALSE), "\n", fixed = TRUE)[[1L]]
      cat("  temp path shown in: ", paste(unique(gsub(root, "<tmp>", grep(root, lines, value = TRUE, fixed = TRUE),
                                                    fixed = TRUE)), collapse = " | "), "\n", sep = "")
    }
    unlink(path)
    fail(sprintf("%s: private data visible (%s); PNG deleted", file, paste(hits, collapse = ",")))
    return(invisible(NULL))
  }
  if (length(errors)) fail(sprintf("%s: %d console/window error(s): %s", file, length(errors),
                                   paste(head(errors, 2), collapse = " | ")))
  manifest[[length(manifest) + 1L]] <<- list(
    file = file, title = title, description = description, scene = scene, theme = page$theme,
    theme_mechanism = page$mechanism, viewport = paste(page$size, collapse = "x"), scale = page$scale,
    package_version = pkg_version, git_commit = git_commit, console_errors = length(errors))
  cat(sprintf("  shot %s\n", file))
}
# Narrow (RStudio Viewer-like) shots collapse the sidebar first, as a user would at
# that width, and expand it again afterwards (the choice persists in localStorage).
take_narrow <- function(p, scene, slug, title, description) {
  p$viewport(NARROW[[1]], NARROW[[2]])
  p$waitf("document.documentElement.clientWidth<=420", 5, "narrow viewport")
  collapse <- "[data-slot=aui_sidebar_toggle][aria-label='Collapse sidebar']"
  collapsed <- isTRUE(p$val(sprintf("!!document.querySelector(%s)", toJSON(collapse, auto_unbox = TRUE))))
  if (collapsed) {
    p$click(collapse)
    p$waitf("!!document.querySelector('[data-slot=aui_sidebar_toggle][aria-label=\"Expand sidebar\"]')", 5,
            "sidebar collapsed")
  }
  take(p, scene, slug, title, paste(description, "Sidebar collapsed."), "narrow")
  if (collapsed) p$click("[data-slot=aui_sidebar_toggle][aria-label='Expand sidebar']")
  p$viewport(WIDE[[1]], WIDE[[2]])
}
open_page <- function(key, theme, viewport = WIDE) {
  app <- get_app(key)
  p <- new_page(app$port, theme, app_defs[[key]]$mechanism, viewport, scale)
  p$go()
  p
}
approve_js <- paste0("(function(){const bs=Array.from(document.querySelectorAll('.aui-shiny-approval button'));",
                     "const y=bs.find(x=>!/deny|reject|no\\b|tell/i.test(x.textContent));",
                     "if(!y)return false;y.click();return true})()")

# ---- scenes --------------------------------------------------------------------
scene_fns <- list()

scene_fns[["1"]] <- function(theme) {
  p <- open_page("kiro", theme); on.exit(p$close())
  p$waitf(paste(p$body_has("Clean the quarterly sales data"), "&&", p$body_has("Fix the failing unit tests")),
          30, "sidebar titles")
  p$waitf("!!document.querySelector('.aui-permission-mode select')", 20, "Ask / Trust all switch")
  take(p, 1, "kiro-home", "Kiro Chat home",
       "Kiro Chat addin: project sessions in the sidebar and the composer with the Ask / Trust all permission switch.")
  take_narrow(p, 1, "kiro-home", "Kiro Chat home (narrow)",
              "Kiro Chat at an RStudio Viewer-like width.")
}

scene_fns[["2"]] <- function(theme) {
  p <- open_page("kiro", theme); on.exit(p$close())
  p$send("Run the package tests, please")
  p$waitf("!!document.querySelector('.aui-shiny-approval button')", 40, "approval card")
  take(p, 2, "kiro-approval-pending", "Kiro tool approval (pending)",
       "Kiro asks before running a shell command; the card offers allow once / always / reject.")
  stopifnot(isTRUE(p$val(approve_js)))
  p$waitf("!!document.querySelector('[data-approval-result=\"approved\"]')", 20, "approval recorded")
  p$waitf(paste(p$body_has("PASS 42"), "&&", p$body_has("Nothing needs fixing"), "&& !(", p$running, ")"),
          30, "approved tool result + final text")
  take(p, 2, "kiro-approval-approved", "Kiro tool approval (approved)",
       "After approval the card records the decision and shows the command output; the reply continues.")
  take_narrow(p, 2, "kiro-approval-approved", "Kiro tool approval (approved, narrow)",
              "The approved tool card at an RStudio Viewer-like width.")
}

scene_fns[["3"]] <- function(theme) {
  app <- get_app("runr")
  p <- open_page("runr", theme); on.exit(p$close())
  p$send("How is mpg distributed in mtcars?")
  p$waitf(p$body_has("decide whether to share it"), 20, "fixture reply")
  thread_id <- readLines(app$thread_file, warn = FALSE)[[1L]]
  script <- system.file("mcp", "run_r_server.R", package = "shinyAssistantUI")
  env <- Sys.getenv(); env <- env[!grepl(SECRET_ENV_RE, names(env))]
  env[c("HOME", "CLAUDE_ADDIN_CONSOLE_URL", "CLAUDE_ADDIN_REVIEW_URL", "CLAUDE_ADDIN_THREAD_ID",
        "CLAUDE_ADDIN_REVIEW_TIMEOUT_MS", "R_LIBS")] <-
    c(app$home, app$console_url, app$review_url, thread_id, "120000", paste(.libPaths(), collapse = ":"))
  mcp <- processx::process$new(file.path(R.home("bin"), "Rscript"), c("--vanilla", script),
                               stdin = "|", stdout = "|", stderr = "|", env = env, cleanup_tree = TRUE)
  register_proc(paste0("runr_mcp_", theme), mcp)
  on.exit(try(mcp$kill_tree(), silent = TRUE), add = TRUE)
  rpc <- function(x) mcp$write_input(paste0(toJSON(x, auto_unbox = TRUE), "\n"))
  buffer <- character()
  await_rpc <- function(id, timeout = 30) {
    deadline <- Sys.time() + timeout
    repeat {
      buffer <<- c(buffer, tryCatch(mcp$read_output_lines(), error = function(e) character()))
      for (l in buffer) {
        m <- tryCatch(fromJSON(l, simplifyVector = FALSE), error = function(e) NULL)
        if (is.list(m) && !is.null(m$id) && as.numeric(m$id) == id) return(m)
      }
      if (Sys.time() >= deadline) stop("run_r MCP timeout (id ", id, ")")
      Sys.sleep(0.05)
    }
  }
  rpc(list(jsonrpc = "2.0", id = 1, method = "initialize", params = list(
    protocolVersion = "2024-11-05", capabilities = list(),
    clientInfo = list(name = "screenshots", version = "0"))))
  await_rpc(1)
  rpc(list(jsonrpc = "2.0", id = 2, method = "tools/call", params = list(name = "run_r", arguments = list(
    code = "summary(mtcars$mpg)\ntable(cut(mtcars$mpg, breaks = c(10, 15, 20, 25, 35)))"))))
  p$waitf("!!document.querySelector('[data-run-r-review-source=server]')", 40, "run_r review card")
  p$waitf("(document.querySelector('[data-run-r-review-text]')?.value||'').includes('Median')", 10)
  take(p, 3, "run-r-review-pending", "run_r output review (pending)",
       "Review R output before it is shared: the output of run_r waits for Approve, Edit or Reject.")
  p$click("[data-run-r-review-action=approve]")
  msg <- await_rpc(2)
  if (isTRUE(msg$result$isError)) stop("run_r call returned an error after approval")
  p$waitf("!document.querySelector('[data-run-r-review]')", 10, "review panel closes")
}

scene_fns[["4"]] <- function(theme) {
  p <- open_page("spacing", theme); on.exit(p$close())
  p$send("Rebuild the monthly sales report")
  p$waitf("[...document.querySelectorAll('.aui-shiny-approval button')].some(b=>/^Approve/.test(b.innerText.trim()))",
          20, "approval button")
  p$val("[...document.querySelectorAll('.aui-shiny-approval button')].find(b=>/^Approve/.test(b.innerText.trim())).click()")
  p$waitf(paste(p$body_has("now covers all four regions"), "&& !(", p$running, ")"), 20, "turn one done")
  p$waitf("!!document.querySelector('[data-approval-result]')", 10, "approval record")
  take(p, 4, "message-spacing-turn", "Message spacing within a turn",
       "One turn: text, tools, the approval record, more tools and the final text; the footer appears only at the end.")
  p$send("What changed compared with last month?")
  p$waitf(paste(p$body_has("North** grew"), "||", p$body_has("North grew"), "&& !(", p$running, ")"),
          20, "turn two done")
  p$waitf(paste("document.querySelectorAll('[data-slot=aui_user-message-root]').length===2 && !(", p$running, ")"), 10)
  # Hover the final text row of the earlier turn.
  pt <- p$val(paste0(
    "(()=>{const slots=[...document.querySelectorAll('[data-slot=aui_message-slot]')];",
    "const users=slots.map((s,i)=>s.querySelector('[data-slot=aui_user-message-root]')?i:-1).filter(i=>i>=0);",
    "const end=slots[users[1]-1];if(!end)return null;const c=end.querySelector('[data-slot=aui_assistant-message-content]')||end;",
    "const r=c.getBoundingClientRect();return {x:r.left+Math.min(120,r.width/2),y:r.top+r.height/2}})()"))
  if (is.null(pt)) stop("earlier turn not found")
  p$mouse(pt$x, pt$y)
  p$waitf(paste0(
    "(()=>{const slots=[...document.querySelectorAll('[data-slot=aui_message-slot]')];",
    "return slots.slice(0,-1).some(s=>{const f=s.querySelector('[data-slot=aui_assistant-message-footer]');",
    "if(!f)return false;const r=f.getBoundingClientRect();return r.height>0&&getComputedStyle(f).visibility!=='hidden'})})()"),
    10, "earlier turn footer on hover")
  take_hover(p, 4, "message-spacing-hover", "Hovering an earlier turn",
             "Hovering an earlier turn reveals its Copy / Refresh footer without moving the conversation.")
}

scene_fns[["5"]] <- function(theme) {
  p <- open_page("large", theme); on.exit(p$close())
  title <- large_titles[[theme]]
  p$waitf(p$body_has(title), 20, "large session listed")
  p$val(sprintf(paste0("(()=>{const e=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')]",
                       ".find(e=>(e.innerText||'').includes(%s));const b=e?.querySelector(",
                       "'[data-slot=aui_thread-list-item-trigger]')||e;b?.click();return !!b})()"),
                toJSON(title, auto_unbox = TRUE)))
  p$waitf("!!document.querySelector('[data-slot=aui_history_indexing]')", 15, "indexing placeholder")
  take(p, 5, "history-indexing", "Indexing a large conversation",
       "Opening a very large Claude conversation for the first time shows an indexing placeholder; the history then arrives by itself.")
  p$waitf(p$body_has("Week 300:"), 90, "newest turn after indexing")
  p$waitf("!document.querySelector('[data-slot=aui_history_indexing]')", 10)
  p$send("Thanks, that matches my numbers")
  p$waitf(paste(p$body_has("comparison above still holds"), "&& !(", p$running, ")"), 20, "turn reply")
  p$waitf("!!document.querySelector('[data-slot=aui_load_older]')", 15, "load older control")
  # Scroll up like a user (mouse wheel) so the bottom-follow mode lets go.
  visible_js <- paste0("(()=>{const r=document.querySelector('[data-slot=aui_load_older]')?.getBoundingClientRect();",
                       "return !!r&&r.height>0&&r.top>=0&&r.bottom<innerHeight})()")
  for (i in 1:80) {
    if (isTRUE(p$val(visible_js))) break
    p$b$Input$dispatchMouseEvent(type = "mouseWheel", x = p$size[[1]] * 0.6, y = 300, deltaX = 0, deltaY = -700)
    Sys.sleep(0.15)
  }
  p$waitf(visible_js, 10, "load older visible")
  take(p, 5, "history-load-older", "Loading older messages",
       "After a new turn in a long conversation, scrolling to the top still loads older turns (the Load older control shows while a page is fetched; the fixture delays older pages by 4 s so it stays on screen).")
}

scene_fns[["6"]] <- function(theme) {
  p <- open_page("claude", theme); on.exit(p$close())
  p$waitf(p$body_has("Speed up the region summary"), 30, "claude sessions in sidebar")
  p$send("Check the summary helper and run the tests")
  p$waitf(paste(p$body_has("test_local"), "&&", p$running), 40, "Bash tool card while running")
  take(p, 6, "claude-streaming", "Claude Code Chat while streaming",
       "Claude Code Chat streams the reply; tool cards (Read, Bash) appear as the agent works.")
  p$waitf(paste(p$body_has("Document the"), "&& !(", p$running, ")"), 40, "finished reply")
  take(p, 6, "claude-reply-tools", "Claude Code Chat reply with tool cards",
       "The finished reply: text, a Read card and a Bash card with the test summary.")
  take_narrow(p, 6, "claude-reply-tools", "Claude Code Chat reply (narrow)",
              "The same reply at an RStudio Viewer-like width.")
}

settings_shot <- function(key, theme, slug, label) {
  p <- open_page(key, theme); on.exit(p$close())
  p$click("button[aria-label=Settings][aria-expanded]")
  p$waitf("!!document.querySelector('[data-slot=aui_settings_dialog]')", 10, "settings dialog")
  p$waitf("!!document.querySelector('[data-slot=aui_composer_density]')", 10, "density control")
  backend <- isTRUE(p$val("!!document.querySelector('[data-slot=aui_backend_select]')"))
  take(p, 7, slug, sprintf("Settings (%s)", label), paste0(
    sprintf("The %s Settings panel: composer height (density), assistant text size and other preferences", label),
    if (backend) ", including the Model backend choice." else ". (No Model backend selector is shown in this launch.)"))
}
scene_fns[["7"]] <- function(theme) {
  settings_shot("claude", theme, "settings-claude", "Claude Code Chat")
  settings_shot("kiro", theme, "settings-kiro", "Kiro Chat")
}

slash_shot <- function(p, slug, title, description, needle) {
  p$type_text("/")
  p$waitf(sprintf("(document.querySelector('[data-slot=composer-trigger-popover]')?.innerText||'').includes(%s)",
                  toJSON(needle, auto_unbox = TRUE)), 15, "slash menu")
  take(p, 8, slug, title, description)
  p$key("Escape", "Escape", 27L)
}
scene_fns[["8"]] <- function(theme) {
  p <- open_page("claude", theme)
  tryCatch(slash_shot(p, "slash-claude", "Slash menu (Claude Code Chat)",
                      "Typing / lists Claude actions (/compact, /context, /model ...) and personal skills.",
                      "ompact"), finally = p$close())
  p <- open_page("kiro", theme); on.exit(p$close())
  p$send("Give me an overview of the sales data")
  p$waitf(paste(p$body_has("North leads"), "&& !(", p$running, ")"), 30, "kiro reply")
  slash_shot(p, "slash-kiro", "Slash menu (Kiro Chat)",
             "After the first Kiro turn, / lists the commands Kiro advertises (/compact, /context, /tools ...).",
             "Compact the conversation")
}

scene_fns[["9"]] <- function(theme) {
  p <- open_page("kiro_ws", theme); on.exit(p$close())
  p$waitf("document.querySelectorAll('[data-slot=aui_workspace-project-group]').length>=3", 30,
          "three project groups")
  # Expand the second project too, so two projects show their conversations.
  p$click("[data-slot=aui_workspace-project-chevron]", 1L)
  p$waitf(p$body_has("Compare ARIMA and ETS forecasts"), 10, "second project expanded")
  take(p, 9, "workspace-sidebar", "Workspace mode",
       "Kiro Workspace: one sidebar groups the conversations of several projects (demo-project, sales-forecast, survey-analysis).")
}

# ---- run -------------------------------------------------------------------------
cleanup_all <- function() {
  close_chromote()
  kill_all_procs()
  unlink(root, recursive = TRUE, force = TRUE)
}
status <- tryCatch({
  needed <- unique(unlist(scene_apps[as.character(scenes)]))
  for (key in needed) apps[[key]] <- app_defs[[key]]$setup()   # boot in parallel
  for (s in scenes) {
    for (theme in themes) {
      cat(sprintf("scene %d (%s)\n", s, theme))
      t0 <- Sys.time()
      ok <- tryCatch({ scene_fns[[as.character(s)]](theme); TRUE }, error = function(e) {
        fail(sprintf("scene %d (%s): %s", s, theme, conditionMessage(e)))
        FALSE
      })
      cat(sprintf("  %s in %.1f s\n", if (ok) "done" else "FAILED", as.numeric(difftime(Sys.time(), t0, units = "secs"))))
    }
  }
  "ok"
}, error = function(e) { fail(conditionMessage(e)); "error" }, finally = {
  if (length(failures)) {
    for (key in names(apps)) {
      err <- apps[[key]]$err
      if (file.exists(err)) {
        tail_lines <- tail(readLines(err, warn = FALSE), 8)
        tail_lines <- tail_lines[!grepl(paste0(root, "|/home/|/usrfiles"), tail_lines)]
        if (length(tail_lines)) cat(sprintf("--- %s stderr (tail)\n", key), tail_lines, sep = "\n")
      }
    }
  }
  cleanup_all()
})

runtime <- as.numeric(difftime(Sys.time(), started_at, units = "secs"))
writeLines(toJSON(list(
  package_version = pkg_version, git_commit = git_commit, generated_at = iso_utc(Sys.time()),
  runtime_seconds = round(runtime, 1), scenes = scenes, themes = themes, scale = scale,
  shots = manifest, skipped = skipped, failures = failures
), auto_unbox = TRUE, pretty = TRUE, null = "null"), file.path(out_dir, "manifest.json"))
cat(sprintf("\n%d screenshot(s) in %s (%.0f s); %d failure(s)\n", length(manifest), out_dir, runtime,
            length(failures)))
if (length(failures)) quit(save = "no", status = 1L)
