# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({
  library(callr)
  library(chromote)
  library(jsonlite)
})

project <- aui_source_root()
home_lib <- Sys.getenv("AUI_VERIFY_LIB", .libPaths()[1])
expected_package <- file.path(home_lib, "shinyAssistantUI")
installed_package <- find.package(
  "shinyAssistantUI", lib.loc = home_lib, quiet = TRUE
)
if (!nzchar(installed_package) ||
    !identical(normalizePath(installed_package), normalizePath(expected_package))) {
  stop("HOME installed shinyAssistantUI not found at ", expected_package)
}
installed_version <- as.character(utils::packageVersion(
  "shinyAssistantUI", lib.loc = home_lib
))
cat("HOME_PACKAGE_PATH=", normalizePath(installed_package), "\n", sep = "")
cat("HOME_PACKAGE_VERSION=", installed_version, "\n", sep = "")

source(file.path(project, "tests", "verify", "ide_isolation.R"))
source(file.path(project, "tests", "verify", "owned_process_cleanup.R"))
run_id <- paste0(Sys.getpid(), "-", as.integer(Sys.time()))
paths <- file.path("/tmp", paste0("aui-cpu-pressure-", run_id, c(
  ".out", ".err", ".client-sentinel"
)))
stdout_path <- paths[[1L]]
stderr_path <- paths[[2L]]
sentinel_path <- paths[[3L]]
app_project <- file.path("/tmp", paste0("aui-cpu-pressure-project-", run_id))
dir.create(app_project, recursive = TRUE, showWarnings = FALSE)
unlink(paths)

browser <- NULL
app <- NULL
cleanup <- make_verification_cleanup(
  browser_session = function() browser,
  app_process = function() app,
  paths = c(paths, app_project)
)
on.exit(cleanup(), add = TRUE)

failures <- character()
check <- function(name, condition, detail = "") {
  passed <- isTRUE(condition)
  cat(sprintf(
    "[%s] %-58s %s\n",
    if (passed) "PASS" else "FAIL", name, detail
  ))
  if (!passed) failures <<- c(failures, name)
  invisible(passed)
}
read_log <- function(path) {
  if (!file.exists(path)) return(character())
  readLines(path, warn = FALSE)
}
wait_until <- function(predicate, timeout = 15, interval = 0.05) {
  deadline <- Sys.time() + timeout
  repeat {
    if (isTRUE(tryCatch(predicate(), error = function(error) FALSE))) return(TRUE)
    if (Sys.time() >= deadline) return(FALSE)
    Sys.sleep(interval)
  }
}

port <- httpuv::randomPort()
app <- callr::r_bg(
  function(home_lib, app_project, port, sentinel_path) {
    .libPaths(c(home_lib, .libPaths()))
    suppressPackageStartupMessages({
      library(shiny)
      library(shinyAssistantUI, lib.loc = home_lib)
    })
    cat("APP_PACKAGE_PATH=", normalizePath(find.package("shinyAssistantUI")), "\n", sep = "")
    cat("APP_PACKAGE_VERSION=", as.character(packageVersion("shinyAssistantUI")), "\n", sep = "")
    flush.console()
    say <- function(...) { cat(..., "\n", sep = ""); flush.console() }

    # Fake proc + cgroup directory (OPT-007 gate). Nothing reads the real cgroup.
    fixture <- file.path(app_project, "fixture")
    proc_root <- file.path(fixture, "proc")
    cgroup <- file.path(fixture, "cgroup")
    dir.create(file.path(proc_root, "4242"), recursive = TRUE)
    dir.create(cgroup, recursive = TRUE)
    writeLines("VmRSS: 204800 kB", file.path(proc_root, "4242", "status"))
    writeLines(format(2 * 1024^3, scientific = FALSE), file.path(cgroup, "memory.current"))
    writeLines(format(16 * 1024^3, scientific = FALSE), file.path(cgroup, "memory.max"))
    usage <- 5e9
    write_cpu <- function(psi) {
      usage <<- usage + 2.5e6
      writeLines(c(paste("usage_usec", format(usage, scientific = FALSE)),
                   "nr_periods 100", "nr_throttled 4", "throttled_usec 12000"),
                 file.path(cgroup, "cpu.stat"))
      writeLines(c(sprintf("some avg10=%.2f avg60=1.00 avg300=0.50 total=1", psi),
                   "full avg10=0.00 avg60=0.00 avg300=0.00 total=0"),
                 file.path(cgroup, "cpu.pressure"))
    }
    write_cpu(5)
    # 0.5.8.9014 (protocol v6): a 4-core quota gives the "of N cores" scale.
    writeLines("400000 100000", file.path(cgroup, "cpu.max"))
    sampler <- shinyAssistantUI:::.new_linux_memory_guard_sampler(
      cgroup_every = 1L, pid = 4242L, proc_root = proc_root, cgroup_root = cgroup
    )

    original_make_claude_handler <- get(
      "make_claude_handler", envir = asNamespace("shinyAssistantUI")
    )
    started <- FALSE
    testthat::local_mocked_bindings(
      # copilot-api health is "port 4141 open", which differs between pods; pretend
      # it is up so the foreground probe never waits on the service.
      .copilot_api_port_open = function(...) TRUE,
      .new_claude_client = function(options) {
        writeLines(paste("SDK client construction attempted", Sys.time()), sentinel_path)
        stop("SDK client must not be created by this verification")
      },
      make_claude_handler = function(...) {
        handler <- original_make_claude_handler(...)
        if (started) return(handler)
        started <<- TRUE
        allows <- attr(handler, ".memory_guard_allows")
        snapshot <- attr(handler, ".memory_guard_snapshot")
        warmup <- attr(handler, "warmup")
        report <- function(tag) {
          snap <- snapshot()
          say(tag, "_WARMUP_ALLOWED=", allows("warmup"))
          say(tag, "_FOREGROUND_ALLOWED=", allows("foreground"))
          say(tag, "_CPU_STATE=", snap$cpu$state, " reason=", snap$cpu$reason %||% "none")
          say(tag, "_LAG_MAX_MS=", round(1000 * (snap$loop_lag$max_seconds %||% -1)))
          message <- tryCatch({ warmup("cpu-gate-thread"); "WARMED" },
                              error = function(error) conditionMessage(error))
          say(tag, "_WARMUP_RESULT=", message)
        }
        `%||%` <- function(x, y) if (is.null(x)) y else x
        later::later(function() {
          report("BASE")
          write_cpu(75)               # Phase 1: CPU PSI high
          later::later(function() {
            report("PSI")
            write_cpu(5)              # PSI back to normal
            later::later(function() {
              report("PSI_CLEAR")
              say("BLOCK_START")
              Sys.sleep(3)            # Phase 2: artificial 3 s blocking R task
              say("BLOCK_END")
              later::later(function() {
                report("LAG")
                # Admitted baseline warmups reached the mocked SDK construction
                # (proof they ran); reset the sentinel for the foreground probe.
                unlink(sentinel_path)
                say("CPU_PHASES_DONE")
              }, delay = 0.8)
            }, delay = 0.8)
          }, delay = 0.8)
        }, delay = 1.0)
        handler
      },
      .package = "shinyAssistantUI"
    )
    # Default backend is claude-kiro (absent proxy would hold the submission).
    stopifnot(shinyAssistantUI:::.write_addin_backend("copilot"))
    guard_config <- list(
      enabled = TRUE,
      active_interval = 0.2, idle_interval = 0.2, settle_delay = 0.1,
      # 1.5 s, not 1 s: a busy pod produces real loop lag just over 1 s around page load
      # (OPT-054); the 3 s block below stays well above it.
      loop_lag_high_seconds = 1.5, loop_lag_hold_seconds = 600,
      cpu_psi_some_high = 50
    )
    app <- shinyAssistantUI:::.claude_chat_app(
      project = app_project, prewarm = FALSE,
      memory_guard_config = guard_config, memory_sampler = sampler
    )
    shiny::runApp(app, host = "127.0.0.1", port = port, launch.browser = FALSE)
  },
  args = list(home_lib = home_lib, app_project = app_project, port = port,
              sentinel_path = sentinel_path),
  stdout = stdout_path, stderr = stderr_path, supervise = TRUE,
  env = c(R_LIBS_USER = home_lib, HOME = app_project)
)

listening <- wait_until(function() {
  if (!app$is_alive()) return(FALSE)
  any(grepl("Listening on", read_log(stderr_path), fixed = TRUE))
}, timeout = 30)
if (!listening) {
  cat("APP_STDOUT_TAIL\n", paste(tail(read_log(stdout_path), 40), collapse = "\n"), "\n")
  cat("APP_STDERR_TAIL\n", paste(tail(read_log(stderr_path), 40), collapse = "\n"), "\n")
  stop("installed addin app failed to start")
}
check("app process loaded the HOME installed package", any(grepl(
  paste0("APP_PACKAGE_PATH=", normalizePath(expected_package)),
  read_log(stdout_path), fixed = TRUE
)))

chromote::set_chrome_args(unique(c(
  chromote::default_chrome_args(),
  "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu"
)))
browser <- ChromoteSession$new(width = 1280, height = 820)
shots <- Sys.getenv("AUI_SHOTS", "")
if (nzchar(shots)) dir.create(shots, recursive = TRUE, showWarnings = FALSE)
console_errors <- character()
runtime_exceptions <- character()
browser$Runtime$enable()
browser$Runtime$consoleAPICalled(callback_ = function(message) {
  if (!identical(message$type, "error")) return(invisible(NULL))
  values <- vapply(message$args %||% list(), function(arg) {
    as.character(arg$value %||% arg$description %||% "<console error>")
  }, character(1))
  console_errors <<- c(console_errors, paste(values, collapse = " "))
  invisible(NULL)
})
browser$Runtime$exceptionThrown(callback_ = function(message) {
  detail <- message$exceptionDetails
  runtime_exceptions <<- c(
    runtime_exceptions,
    as.character(detail$exception$description %||% detail$text %||% "<runtime exception>")
  )
  invisible(NULL)
})

`%||%` <- function(x, y) if (is.null(x)) y else x
value <- function(script) {
  result <- browser$Runtime$evaluate(script, returnByValue = TRUE)
  if (!is.null(result$exceptionDetails)) {
    stop(result$exceptionDetails$text %||% "JavaScript evaluation failed")
  }
  result$result$value
}
wait_js <- function(script, timeout = 15) {
  wait_until(function() isTRUE(value(script)), timeout = timeout)
}
click_selector <- function(selector) {
  point_json <- value(sprintf(
    paste0(
      "(function(){const e=document.querySelector(%s);if(!e)return null;",
      "const r=e.getBoundingClientRect();",
      "return JSON.stringify({x:r.left+r.width/2,y:r.top+r.height/2});})()"
    ),
    jsonlite::toJSON(selector, auto_unbox = TRUE)
  ))
  if (is.null(point_json)) return(FALSE)
  point <- jsonlite::fromJSON(point_json)
  browser$Input$dispatchMouseEvent(
    type = "mousePressed", x = point$x, y = point$y,
    button = "left", clickCount = 1L
  )
  browser$Input$dispatchMouseEvent(
    type = "mouseReleased", x = point$x, y = point$y,
    button = "left", clickCount = 1L
  )
  TRUE
}
press_enter <- function() {
  browser$Input$dispatchKeyEvent(
    type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L
  )
  browser$Input$dispatchKeyEvent(
    type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L
  )
}

browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port))
browser$Page$loadEventFired()
check("assistant widget mounted", wait_js("!!document.querySelector('.aui-root')", 20))
check("guard phases completed in the app", wait_until(function() any(grepl(
  "CPU_PHASES_DONE", read_log(stdout_path), fixed = TRUE)), timeout = 30))
log <- read_log(stdout_path)
has <- function(line) any(grepl(line, log, fixed = TRUE))
cat("GUARD_LOG=", paste(grep("^(BASE|PSI|LAG|BLOCK)", log, value = TRUE), collapse = " | "), "\n")
check("baseline admits background warmup", has("BASE_WARMUP_ALLOWED=TRUE") &&
        has("BASE_WARMUP_RESULT=SDK client must not be created"))
check("high CPU PSI pauses background warmup", has("PSI_WARMUP_ALLOWED=FALSE") &&
        has("PSI_CPU_STATE=high reason=psi"))
check("high CPU PSI keeps foreground admitted", has("PSI_FOREGROUND_ALLOWED=TRUE"))
check("warmup attribute refuses with the CPU message", any(grepl(
  "PSI_WARMUP_RESULT=Background warmup was paused because the R session is busy", log, fixed = TRUE)))
# PSI clearing must lift the PSI pause. On a busy pod a REAL event-loop lag above the
# threshold can hold warmup in the same window; that is the guard working, so it is
# accepted only with the guard's own evidence (reason loop_lag, measured lag max).
psi_clear_lag <- suppressWarnings(as.numeric(sub("^PSI_CLEAR_LAG_MAX_MS=", "",
  grep("^PSI_CLEAR_LAG_MAX_MS=", log, value = TRUE)[1])))
check("PSI recovery re-admits warmup", has("PSI_CLEAR_WARMUP_ALLOWED=TRUE") ||
        (has("PSI_CLEAR_CPU_STATE=high reason=loop_lag") && isTRUE(psi_clear_lag >= 1500)),
      if (has("PSI_CLEAR_WARMUP_ALLOWED=TRUE")) "" else paste0("held by real loop lag ", psi_clear_lag, " ms"))
lag_line <- grep("^LAG_LAG_MAX_MS=", log, value = TRUE)
lag_ms <- suppressWarnings(as.numeric(sub("^LAG_LAG_MAX_MS=", "", lag_line[1])))
check("3 s block measured as event-loop lag >= 2000 ms", isTRUE(lag_ms >= 2000), paste0(lag_ms, " ms"))
check("event-loop lag pauses background warmup", has("LAG_WARMUP_ALLOWED=FALSE") &&
        has("LAG_CPU_STATE=high reason=loop_lag"))
check("event-loop lag keeps foreground admitted", has("LAG_FOREGROUND_ALLOWED=TRUE"))
check("no SDK client before submission", !file.exists(sentinel_path))

shot <- function(name, selector) {
  if (!nzchar(shots)) return(invisible(NULL))
  rect <- value(sprintf(paste0(
    "(()=>{const e=document.querySelector(%s);if(!e)return null;const r=e.getBoundingClientRect();",
    "return {x:Math.max(0,r.x),y:Math.max(0,r.y),width:Math.min(r.width,innerWidth),height:Math.min(r.height,innerHeight)}})()"
  ), jsonlite::toJSON(selector, auto_unbox = TRUE)))
  if (is.null(rect)) return(invisible(NULL))
  data <- browser$Page$captureScreenshot(format = "png", clip = c(rect, list(scale = 1)))
  writeBin(jsonlite::base64_dec(data$data), file.path(shots, paste0(name, ".png")))
  cat("SCREENSHOT ", name, ".png\n", sep = "")
}
q_attr <- function(slot, attr) sprintf("document.querySelector('[data-slot=%s]')?.getAttribute('%s')", slot, attr)
q_text <- function(slot) sprintf("document.querySelector('[data-slot=%s]')?.textContent||''", slot)
popover_fits <- paste0(
  "(()=>{const p=document.querySelector('[data-slot=aui_performance_orb] [role=status]');if(!p)return false;",
  "const r=p.getBoundingClientRect();return r.width>0&&r.top>=0&&r.left>=0&&r.bottom<=innerHeight+1&&r.right<=innerWidth+1})()")
drawer_fits <- paste0(
  "(()=>{const d=document.querySelector('[data-slot=aui_inspector]');if(!d||!d.querySelector('[data-slot=aui_backend_cpu]'))return false;",
  "const r=d.getBoundingClientRect(),b=d.querySelector('[data-slot=aui_inspector_body]');",
  "return r.top>=0&&r.left>=0&&r.bottom<=innerHeight+1&&r.right<=innerWidth+1&&b.scrollWidth<=b.clientWidth+1})()")

check("Performance Orb expands", click_selector("button[aria-label='Performance diagnostics']"))
check("Orb negotiates snapshot protocol v6", wait_js(
  "((window.Shiny&&Shiny.shinyapp&&Shiny.shinyapp.$inputValues)||{})['chat_input_memory_monitor_visible']?.version === 6", 8))
# The lag max is a 60 s window: open the drawer first, right after the guard phases.
check("Open in panel shows the Performance tab", click_selector("[data-slot=aui_performance_open_panel]") &&
      wait_js("!!document.querySelector('[data-slot=aui_performance_drawer] [data-slot=aui_backend_cpu]')", 8))
check("drawer loop-lag max >= 2000 ms", wait_js(
  "Number(document.querySelector('[data-slot=aui_loop_lag]')?.getAttribute('data-max-ms')) >= 2000", 8),
  value(q_text("aui_loop_lag")))
check("drawer shows background work paused", wait_js(sprintf("%s === 'paused'", q_attr("aui_cpu_admission", "data-state")), 8),
  value(q_text("aui_cpu_admission")))
check("drawer shows fake cgroup CPU PSI", wait_js(sprintf("%s === '5'", q_attr("aui_cpu_stalls", "data-some")), 8),
  value(q_text("aui_cpu_stalls")))
check("drawer shows CPU usage cores from real deltas", wait_js(
  "(function(){const v=document.querySelector('[data-slot=aui_cpu_usage]')?.getAttribute('data-cores');return v!=null&&Number.isFinite(Number(v));})()", 8),
  value(q_text("aui_cpu_usage")))
check("drawer cores bar uses the 4-core cpu.max scale", identical(value(q_attr("aui_cpu_cores_bar", "data-max")), "4") &&
      identical(value(q_attr("aui_cpu_usage", "data-limit-kind")), "limited"))
check("loop-lag chart is drawn from received samples", isTRUE(value(
  "Number(document.querySelector('[data-slot=aui_loop_lag_chart]')?.dataset.points)>=1")))
check("Refresh adds a lag point", click_selector("button[aria-label='Refresh backend memory']") && wait_js(
  "Number(document.querySelector('[data-slot=aui_loop_lag_chart]')?.dataset.points)>=2", 8),
  value(q_attr("aui_loop_lag_chart", "data-points")))
check("frame chart collects points once per second", wait_js(
  "Number(document.querySelector('[data-slot=aui_frame_chart]')?.dataset.points)>=2", 8))
check("drawer fits the viewport without horizontal overflow", isTRUE(value(drawer_fits)))
shot("perf-drawer-cpu-1280", "[data-slot=aui_inspector]")
check("drawer closes at 1280 px", isTRUE(value("(()=>{const b=document.querySelector('[data-slot=aui_inspector_close]');b?.click();return !!b})()")) &&
      wait_js("!document.querySelector('[data-slot=aui_performance_drawer]')", 5))
check("quick popover reopens", click_selector("button[aria-label='Performance diagnostics']") &&
      wait_js("!!document.querySelector('[data-slot=aui_performance_quick]')", 5))
check("quick popover CPU tile is flagged Warning (background work paused)", wait_js(paste0(
  "(()=>{const t=document.querySelector('[data-slot=aui_perf_mini_cpu]');return t?.dataset.status==='warning'&&t.dataset.flag==='warning'",
  "&&!!t.querySelector('[data-status=warning] svg[data-shape=triangle]')})()"), 8))
check("quick popover CPU tile shows cores of the cpu.max limit", wait_js(
  "/of 4\\.00 cores/.test(document.querySelector('[data-slot=aui_perf_mini_cpu]')?.textContent||'')", 8),
  value(q_text("aui_perf_mini_cpu")))
check("quick popover overall status is Warning with a reason", isTRUE(value(paste0(
  "(()=>{const c=document.querySelector('[data-slot=aui_performance_quick] [data-slot=aui_performance_status]');",
  "return c?.dataset.status==='warning'&&c.textContent==='Warning'&&/Background work paused/.test(document.querySelector('[data-slot=aui_performance_reason]')?.textContent||'')})()"))),
  value(q_text("aui_performance_reason")))
check("quick popover stays in the viewport", isTRUE(value(popover_fits)))
shot("perf-popover-warning-1280", "[data-slot=aui_performance_orb] [role=status]")
check("Open in panel again", click_selector("[data-slot=aui_performance_open_panel]") &&
      wait_js("!!document.querySelector('[data-slot=aui_performance_drawer] [data-slot=aui_backend_cpu]')", 8))
browser$Emulation$setDeviceMetricsOverride(width = 420L, height = 760L, deviceScaleFactor = 1, mobile = FALSE)
check("drawer fits 420 px without horizontal overflow", wait_js(drawer_fits, 5))
value("document.querySelector('[data-slot=aui_backend_cpu]').scrollIntoView({block:'start'});true")
Sys.sleep(0.3)
shot("perf-drawer-cpu-420", "[data-slot=aui_inspector]")
# scrollIntoView also scrolls the page; put it back before clicking by coordinates.
value("window.scrollTo(0,0);document.scrollingElement&&(document.scrollingElement.scrollTop=0);true")
value("document.querySelector('[data-slot=aui_inspector_body]').scrollTop=0;true")
Sys.sleep(0.2)
check("drawer closes", isTRUE(value("(()=>{const b=document.querySelector('[data-slot=aui_inspector_close]');b?.click();return !!b})()")) &&
      wait_js("!document.querySelector('[data-slot=aui_performance_drawer]')", 5))
check("quick popover at 420 px", click_selector("button[aria-label='Performance diagnostics']") &&
      wait_js(popover_fits, 5))
shot("perf-popover-warning-420", "[data-slot=aui_performance_orb] [role=status]")
check("Performance Orb collapses", click_selector("button[aria-label='Performance diagnostics']"))
browser$Emulation$setDeviceMetricsOverride(width = 1280L, height = 820L, deviceScaleFactor = 1, mobile = FALSE)

submit_composer <- function(text) {
  if (!click_selector(".aui-lexical-input[contenteditable='true']")) return(FALSE)
  Sys.sleep(0.25)
  browser$Input$insertText(text = text)
  Sys.sleep(0.15)
  press_enter()
  TRUE
}
check("composer submit while background work is paused", submit_composer("cpu gate foreground probe"))
check("foreground reaches SDK construction (not refused by CPU guard)",
      wait_until(function() file.exists(sentinel_path), timeout = 15))
check("no CPU pause message on the foreground path", isTRUE(value(
  "!(document.querySelector('.aui-root')?.innerText||'').includes('R session is busy')")))
check("widget remains mounted", isTRUE(value(
  "!!document.querySelector('.aui-root') && !!document.querySelector(\".aui-lexical-input[contenteditable='true']\")")))
Sys.sleep(0.5)
check("zero browser console errors", length(console_errors) == 0L,
      if (length(console_errors)) paste(console_errors, collapse = " | ") else "count=0")
check("zero Runtime.exceptionThrown events", length(runtime_exceptions) == 0L,
      if (length(runtime_exceptions)) paste(runtime_exceptions, collapse = " | ") else "count=0")
cat("ROOT_TEXT_TAIL=", gsub("\n", " | ", value("(document.querySelector('.aui-root')?.innerText||'').slice(-600)")), "\n", sep = "")
cat("APP_STDERR_TAIL\n", paste(tail(read_log(stderr_path), 25), collapse = "\n"), "\n")
cleanup()
if (length(failures)) stop("verification failed: ", paste(failures, collapse = ", "))
cat("CPU_PRESSURE_VERIFY_DONE\n")
