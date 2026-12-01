# Helpers for tools/screenshots/make_screenshots.R (sourced; not part of the package).
# Process launch mirrors tests/verify (callr::r_bg + "Listening on" in stderr);
# browser capture uses chromote with the window-error probe from
# tests/verify/window_error_capture.R.
`%||%` <- function(x, y) if (is.null(x)) y else x

# Names of environment variables that may carry provider credentials or endpoints.
# Child apps drop them before loading anything (values are never printed).
SECRET_ENV_RE <- "^(ANTHROPIC_|CLAUDE_CODE_|AWS_|OPENAI_|DATABRICKS_|AZURE_|GEMINI_|GOOGLE_|KIRO_|GITHUB_TOKEN|GH_TOKEN|GITLAB_|COPILOT_)"

# ---- process registry ------------------------------------------------------
.shot_procs <- new.env(parent = emptyenv())
register_proc <- function(name, proc) assign(name, proc, envir = .shot_procs)

kill_all_procs <- function() {
  for (name in ls(.shot_procs)) {
    p <- get(name, envir = .shot_procs)
    try(if (p$is_alive()) p$kill_tree(), silent = TRUE)
    try(p$wait(timeout = 5000L), silent = TRUE)
    rm(list = name, envir = .shot_procs)
  }
  invisible(NULL)
}

close_chromote <- function() {
  cm <- tryCatch(chromote::default_chromote_object(), error = function(e) NULL)
  if (is.null(cm)) return(invisible(NULL))
  browser <- tryCatch(cm$get_browser(), error = function(e) NULL)
  proc <- if (is.null(browser)) NULL else tryCatch(browser$get_process(), error = function(e) NULL)
  try(cm$close(), silent = TRUE)
  if (!is.null(proc)) {
    try(if (proc$is_alive()) proc$kill_tree(), silent = TRUE)
    try(proc$wait(timeout = 5000L), silent = TRUE)
  }
  invisible(NULL)
}

# Launch a Shiny app in a background R process (same pattern as tests/verify).
# `fun` runs in the child; `env` is merged into the inherited environment.
start_app <- function(name, fun, args, env, wd, log_dir) {
  out <- file.path(log_dir, paste0(name, ".out"))
  err <- file.path(log_dir, paste0(name, ".err"))
  proc <- callr::r_bg(fun, args = args, env = env, wd = wd, stdout = out, stderr = err,
                      supervise = TRUE, user_profile = FALSE, system_profile = FALSE)
  register_proc(name, proc)
  list(name = name, proc = proc, err = err, out = out, port = args$port)
}

wait_app <- function(app, timeout = 90) {
  deadline <- Sys.time() + timeout
  repeat {
    if (!app$proc$is_alive()) break
    if (file.exists(app$err) && any(grepl("Listening on", readLines(app$err, warn = FALSE), fixed = TRUE)))
      return(invisible(TRUE))
    if (Sys.time() >= deadline) break
    Sys.sleep(0.2)
  }
  tail_err <- if (file.exists(app$err)) tail(readLines(app$err, warn = FALSE), 25) else character()
  stop(sprintf("app '%s' failed to boot:\n%s", app$name, paste(tail_err, collapse = "\n")), call. = FALSE)
}

# Shell wrapper that runs an R peer script under Rscript --vanilla with our libraries.
write_peer_wrapper <- function(path, peer, extra_args = "", kiro_probe = basename(path) == "kiro-cli") {
  rscript <- file.path(R.home("bin"), "Rscript")
  # The fake kiro-cli answers the OPT-022 version probe like a current v3 CLI
  # (otherwise Kiro Chat refuses to start a conversation); never updates.
  probe <- if (isTRUE(kiro_probe)) c(
    "case \"$1 $2\" in",
    "  '--version '*) echo 'kiro-cli 3.8.0'; exit 0 ;;",
    "  'acp --help') echo '      --agent-engine <ENGINE>'; exit 0 ;;",
    "  'update --check') echo 'You are on the latest version'; exit 0 ;;",
    "  update*) echo 'no updates in screenshots' >&2; exit 1 ;;",
    "esac"
  ) else character()
  writeLines(c(
    "#!/bin/sh",
    probe,
    sprintf("R_LIBS=%s; export R_LIBS", shQuote(paste(.libPaths(), collapse = ":"))),
    sprintf("exec %s --vanilla %s %s\"$@\"", shQuote(rscript), shQuote(peer), extra_args)
  ), path)
  Sys.chmod(path, "0755")
  path
}

iso_utc <- function(t) format(t, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")

# ---- browser page ------------------------------------------------------------
# One ChromoteSession per (scene, theme). theme_mechanism:
#   "media" -> prefers-color-scheme emulation; the fixture app uses dark_mode = "auto"
#   "class" -> the addin shells have no dark switch; the widget element gets the same
#              `dark` class assistantUIServer(dark_mode = TRUE) applies
new_page <- function(port, theme, theme_mechanism, viewport, scale) {
  b <- chromote::ChromoteSession$new(width = viewport[[1]], height = viewport[[2]])
  page <- new.env(parent = emptyenv())
  page$b <- b; page$theme <- theme; page$mechanism <- theme_mechanism
  page$port <- port; page$scale <- scale
  page$errors <- character()
  b$Runtime$enable()
  b$Runtime$consoleAPICalled(callback_ = function(m) {
    if (identical(m$type, "error")) {
      text <- paste(vapply(m$args, function(a) as.character(a$value %||% a$description %||% ""), ""),
                    collapse = " ")
      page$errors <- c(page$errors, paste("console.error:", substr(text, 1, 300)))
    }
  })
  b$Runtime$exceptionThrown(callback_ = function(m) {
    d <- m$exceptionDetails
    page$errors <- c(page$errors, paste("exception:", substr(d$exception$description %||% d$text %||% "", 1, 300)))
  })
  page$window_errors <- capture_browser_window_errors(b, stage = function() "screenshot")
  page$all_errors <- function() {
    w <- vapply(page$window_errors(), function(e) paste("window.error:", e$message %||% ""), "")
    c(page$errors, w)
  }
  page$viewport <- function(w, h) {
    b$Emulation$setDeviceMetricsOverride(width = as.integer(w), height = as.integer(h),
                                         deviceScaleFactor = scale, mobile = FALSE)
    page$size <- c(w, h)
    invisible(NULL)
  }
  page$viewport(viewport[[1]], viewport[[2]])
  b$Emulation$setEmulatedMedia(media = "screen", features = list(
    list(name = "prefers-color-scheme", value = theme)))

  page$val <- function(js, await = FALSE) {
    r <- b$Runtime$evaluate(js, returnByValue = TRUE, awaitPromise = await)
    if (!is.null(r$exceptionDetails)) stop(r$exceptionDetails$text, call. = FALSE)
    r$result$value
  }
  page$waitf <- function(js, timeout = 30, what = js) {
    deadline <- Sys.time() + timeout
    repeat {
      if (isTRUE(tryCatch(page$val(js), error = function(e) FALSE))) return(invisible(TRUE))
      if (Sys.time() >= deadline) {
        body <- tryCatch(page$val("document.body.innerText.slice(-400)"), error = function(e) "")
        if (length(privacy_hits(body))) body <- "<withheld>"
        stop("timed out waiting for: ", substr(what, 1, 200), "\n  page tail: ", gsub("\\s+", " ", body), call. = FALSE)
      }
      Sys.sleep(0.15)
    }
  }
  page$go <- function(path = "/") {
    url <- sprintf("http://127.0.0.1:%d%s", port, path)
    loaded <- function() tryCatch({ b$Page$navigate(url, wait_ = FALSE); b$Page$loadEventFired(timeout_ = 45); TRUE },
                                   error = function(e) FALSE)
    if (!loaded() && !loaded()) stop("page did not load: ", url, call. = FALSE)
    page$waitf("!!document.querySelector(\".aui-lexical-input[contenteditable='true']\")", 60,
               "composer")
    # Hide the blinking caret everywhere (inputs, Lexical, textareas).
    page$val(paste0(
      "(()=>{const s=document.createElement('style');s.id='aui-shot-style';",
      "s.textContent='*{caret-color:transparent!important}';document.head.appendChild(s);return true})()"))
    if (identical(theme_mechanism, "class") && identical(theme, "dark")) {
      page$val(paste0(
        "(()=>{const el=document.getElementById('chat');if(!el)return false;",
        "const keep=()=>{if(!el.classList.contains('dark'))el.classList.add('dark')};keep();",
        "new MutationObserver(keep).observe(el,{attributes:true,attributeFilter:['class']});",
        "document.documentElement.style.colorScheme='dark';",
        "document.body.style.background=getComputedStyle(el.querySelector('.aui-root')||el).backgroundColor;",
        "return true})()"))
    }
    invisible(TRUE)
  }
  page$point <- function(sel, index = 0L) {
    js <- sprintf(paste0(
      "(function(){const e=document.querySelectorAll(%s)[%d];if(!e)return null;",
      "e.scrollIntoView({block:'nearest'});const r=e.getBoundingClientRect();",
      "return {x:r.left+Math.min(20,r.width/2),y:r.top+r.height/2}})()"),
      jsonlite::toJSON(sel, auto_unbox = TRUE), as.integer(index))
    page$val(js)
  }
  page$click <- function(sel, index = 0L) {
    p <- page$point(sel, index)
    if (is.null(p)) stop("missing element: ", sel, call. = FALSE)
    b$Input$dispatchMouseEvent(type = "mouseMoved", x = p$x, y = p$y)
    b$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
    b$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
    invisible(TRUE)
  }
  page$mouse <- function(x, y) b$Input$dispatchMouseEvent(type = "mouseMoved", x = x, y = y)
  page$key <- function(k, code = k, vk = 13L) {
    b$Input$dispatchKeyEvent(type = "keyDown", key = k, code = code, windowsVirtualKeyCode = vk)
    b$Input$dispatchKeyEvent(type = "keyUp", key = k, code = code, windowsVirtualKeyCode = vk)
  }
  page$composer <- ".aui-lexical-input[contenteditable='true']"
  page$type_text <- function(text) {
    page$click(page$composer)
    page$waitf(sprintf("document.activeElement===document.querySelector(%s)",
                       jsonlite::toJSON(page$composer, auto_unbox = TRUE)), 5, "composer focus")
    b$Input$insertText(text = text)
  }
  page$send <- function(text) {
    page$type_text(text)
    page$waitf(sprintf("(document.querySelector(%s)?.innerText||'').includes(%s)",
                       jsonlite::toJSON(page$composer, auto_unbox = TRUE),
                       jsonlite::toJSON(substr(text, 1, 20), auto_unbox = TRUE)), 5, "typed text")
    page$key("Enter")
  }
  page$body_has <- function(text) sprintf("document.body.innerText.includes(%s)",
                                          jsonlite::toJSON(text, auto_unbox = TRUE))
  page$running <- "!!document.querySelector('[aria-label=\"Stop generating\"], .aui-composer-cancel')"
  page$settle <- function() {
    page$val(paste0("(async()=>{await document.fonts.ready;",
                    "await new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)));return true})()"),
             await = TRUE)
    # Let CSS enter transitions (popover/dialog fade-in, ~150-200 ms) finish.
    Sys.sleep(0.35)
  }
  page$visible_text <- function(attrs = TRUE) page$val(paste0(
    "(()=>{const parts=[document.title,document.body.innerText];if(!", if (attrs) "true" else "false", ")return parts.join('\\n');",
    "document.querySelectorAll('input,textarea,select').forEach(e=>parts.push(String(e.value||'')));",
    "document.querySelectorAll('[title],[aria-label],[placeholder],[href]').forEach(e=>",
    "['title','aria-label','placeholder','href'].forEach(a=>{const v=e.getAttribute(a);if(v)parts.push(v)}));",
    "return parts.join('\\n')})()"))
  # Crop to the widget (#chat, the htmlwidget element), clipped to the viewport.
  page$shoot <- function(file) {
    r <- page$val(paste0(
      "(()=>{const el=document.getElementById('chat')||document.querySelector('.aui-root');",
      "const r=el.getBoundingClientRect();const x=Math.max(0,r.left),y=Math.max(0,r.top);",
      "return {x,y,w:Math.min(innerWidth,r.right)-x,h:Math.min(innerHeight,r.bottom)-y}})()"))
    res <- b$Page$captureScreenshot(format = "png", clip = list(
      x = r$x, y = r$y, width = r$w, height = r$h, scale = 1))
    writeBin(jsonlite::base64_dec(res$data), file)
    invisible(file)
  }
  page$close <- function() try(b$close(), silent = TRUE)
  page
}

# Private-data guard on everything the page shows (text, values, labels, links).
# Returns the LABELS of the patterns found (never the matched values).
privacy_hits <- function(text, extra = character()) {
  info <- Sys.info()
  # Personal / organisation words come from the environment, never from the repo:
  # AUI_SHOT_PRIVATE_WORDS="word1,word2" (e.g. given name, organisation).
  words <- trimws(strsplit(Sys.getenv("AUI_SHOT_PRIVATE_WORDS", ""), ",", fixed = TRUE)[[1]])
  names(words) <- if (length(words)) paste0("private", seq_along(words)) else character()
  user_parts <- strsplit(info[["user"]], "[._-]")[[1]]
  names(user_parts) <- if (length(user_parts)) paste0("user_part", seq_along(user_parts)) else character()
  patterns <- c(words, user_parts, home_path = "/home/", share_path = "/usrfiles",
                os_user = info[["user"]], host = info[["nodename"]], extra)
  patterns <- patterns[nzchar(patterns) & nchar(patterns) >= 4]
  low <- tolower(text)
  names(patterns)[vapply(patterns, function(p) grepl(tolower(p), low, fixed = TRUE), logical(1))]
}
