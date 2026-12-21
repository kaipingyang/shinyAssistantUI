#!/usr/bin/env Rscript
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({
  library(chromote)
  library(callr)
})
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R")
source("tests/verify/window_error_capture.R")

main <- function() {
  project <- normalizePath(".")
  host <- Sys.getenv("AUI_THEME_HOST", "bslib")
  stopifnot(host %in% c("bslib", "standalone"))
  port <- httpuv::randomPort()
  stdout <- tempfile("theme-stdout-")
  stderr <- tempfile("theme-stderr-")
  app <- browser <- NULL
  cleanup <- make_verification_cleanup(function() browser, function() app, c(stdout, stderr))
  on.exit(cleanup(), add = TRUE)
  app <- callr::r_bg(function(project, port, host) {
    setwd(project)
    Sys.setenv(AUI_THEME_HOST = host)
    library(shinyAssistantUI)
    installed <- normalizePath(find.package("shinyAssistantUI"))
    stopifnot(startsWith(installed, paste0(normalizePath(Sys.getenv("AUI_VERIFY_LIB", path.expand("~"))), "/")))
    message("INSTALL=", installed, " VERSION=", packageVersion("shinyAssistantUI"))
    shiny::runApp("tests/verify/theme_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(project = project, port = port, host = host), stdout = stdout, stderr = stderr)
  ready <- FALSE
  for (i in seq_len(150L)) {
    if (!app$is_alive()) break
    ready <- any(grepl("Listening on", readLines(stderr, warn = FALSE), fixed = TRUE))
    if (ready) break
    Sys.sleep(0.1)
  }
  if (!ready) stop(paste(readLines(stderr, warn = FALSE), collapse = "\n"), call. = FALSE)
  cat(grep("INSTALL=", readLines(stderr, warn = FALSE), value = TRUE), "\n")
  cat("THEME_HOST=", host, "\n", sep = "")

  errors <- network_errors <- character()
  # Headless Chrome needs an explicit desktop pointer for (hover: hover).
  chromote::set_chrome_args(unique(c(
    chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu",
    "--blink-settings=primaryHoverType=2,availableHoverTypes=2,primaryPointerType=4,availablePointerTypes=4"
  )))
  # Page must remain enabled to preserve the preload error listener across reloads.
  browser <- ChromoteSession$new(width = 1100, height = 1050, auto_events = FALSE)
  browser$Emulation$setDeviceMetricsOverride(
    width = 1100L, height = 1050L, deviceScaleFactor = 1, mobile = FALSE
  )
  browser$Emulation$setTouchEmulationEnabled(enabled = FALSE)
  browser$Runtime$enable()
  browser$Network$enable()
  window_errors <- capture_browser_window_errors(browser)
  browser$Runtime$consoleAPICalled(callback_ = function(event) {
    if (identical(event$type, "error")) errors <<- c(errors, "console.error")
  })
  browser$Runtime$exceptionThrown(callback_ = function(event) {
    errors <<- c(errors, event$exceptionDetails$text)
  })
  browser$Network$loadingFailed(callback_ = function(event) {
    network_errors <<- c(network_errors, event$errorText)
  })
  browser$Network$responseReceived(callback_ = function(event) {
    if (event$response$status >= 400) network_errors <<- c(network_errors, event$response$url)
  })
  value <- function(js) {
    result <- browser$Runtime$evaluate(js, returnByValue = TRUE)
    if (!is.null(result$exceptionDetails)) stop(result$exceptionDetails$text, call. = FALSE)
    result$result$value
  }
  checks <- 0L
  failures <- character()
  check <- function(label, ok) {
    cat(sprintf("[%s] %s\n", if (isTRUE(ok)) "PASS" else "FAIL", label))
    if (!isTRUE(ok)) {
      cat("DOM_STATE ", value("JSON.stringify({roots:document.querySelectorAll('.aui-root').length,threads:document.querySelectorAll('.aui-thread-root').length,body:document.body.innerText.slice(-1500)})"), "\n", sep = "")
      cat(c(errors, network_errors, tail(readLines(stderr, warn = FALSE), 15L)), sep = "\n")
      failures <<- c(failures, label)
    }
    checks <<- checks + 1L
  }
  wait_for <- function(js) {
    deadline <- Sys.time() + 10
    repeat {
      if (isTRUE(value(js))) {
        return(TRUE)
      }
      if (!app$is_alive() || Sys.time() > deadline) {
        return(FALSE)
      }
      Sys.sleep(0.1)
    }
  }
  scheme <- function(name) {
    browser$Emulation$setEmulatedMedia(media = "screen", features = list(
      list(name = "prefers-color-scheme", value = name)
    ))
  }
  palette <- function() {
    value(
      "['chat_light','chat_dark','chat_auto'].map(id=>{const e=document.getElementById(id),r=e.querySelector('.aui-thread-root'),s=getComputedStyle(r);return {id,dark:e.classList.contains('dark')||e.classList.contains('aui-dark')||e.getAttribute('data-bs-theme')!=='light',background:s.backgroundColor,primary:getComputedStyle(e).getPropertyValue('--primary').trim(),radius:getComputedStyle(e).getPropertyValue('--radius').trim()}})"
    )
  }
  hover_rgba <- function(selector, property) {
    quoted <- as.character(jsonlite::toJSON(selector, auto_unbox = TRUE))
    value(sprintf("document.querySelector(%s).scrollIntoView({block:'center',behavior:'instant'});true", quoted))
    Sys.sleep(0.15)
    point <- value(sprintf("(()=>{const r=document.querySelector(%s).getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()", quoted))
    browser$Input$dispatchMouseEvent(type = "mouseMoved", x = point$x, y = point$y)
    Sys.sleep(0.3)
    measurement <- value(sprintf(
      "(()=>{const e=document.querySelector(%s),c=new OffscreenCanvas(1,1),x=c.getContext('2d'),css=getComputedStyle(e).%s;x.fillStyle=css;x.fillRect(0,0,1,1);return {css,hovered:e.matches(':hover'),canHover:matchMedia('(hover:hover)').matches,rgba:[...x.getImageData(0,0,1,1).data]}})()",
      quoted, property
    ))
    cat("HOVER_MEASUREMENT ", jsonlite::toJSON(measurement, auto_unbox = TRUE), "\n", sep = "")
    browser$Input$dispatchMouseEvent(type = "mouseMoved", x = 1000, y = 5)
    unlist(measurement$rgba, use.names = FALSE)
  }
  host_colors_unchanged <- function() {
    if (host == "standalone") {
      return(isTRUE(value(
        "(()=>{const c=new OffscreenCanvas(1,1),x=c.getContext('2d');const rgb=color=>{x.clearRect(0,0,1,1);x.fillStyle=color;x.fillRect(0,0,1,1);return [...x.getImageData(0,0,1,1).data].join(',')};const expected=rgb(getComputedStyle(document.body).getPropertyValue('--primary'));return rgb(getComputedStyle(document.getElementById('host_theme_background')).backgroundColor)===expected&&rgb(getComputedStyle(document.getElementById('host_theme_text')).color)===expected})()"
      )))
    }
    isTRUE(value(
      "(()=>{const rgb=getComputedStyle(document.body).getPropertyValue('--bs-primary-rgb').trim().split(',').map(Number),expected=`rgb(${rgb.join(', ')})`;return getComputedStyle(document.getElementById('host_theme_background')).backgroundColor===expected&&getComputedStyle(document.getElementById('host_theme_text')).color===expected})()"
    ))
  }
  link_palette <- function(id) {
    value(sprintf(
      "(()=>{const root=document.getElementById('%s'),link=root.querySelector('[data-slot=aui_assistant-text] a.aui-web-link'),thread=root.querySelector('.aui-thread-root');if(!link)return null;const c=new OffscreenCanvas(1,1),x=c.getContext('2d'),rgb=color=>{x.clearRect(0,0,1,1);x.fillStyle=color;x.fillRect(0,0,1,1);return [...x.getImageData(0,0,1,1).data]};const s=getComputedStyle(link),fg=rgb(s.color),bg=rgb(getComputedStyle(thread).backgroundColor),lum=rgb=>{const v=rgb.slice(0,3).map(n=>n/255).map(n=>n<=.04045?n/12.92:((n+.055)/1.055)**2.4);return .2126*v[0]+.7152*v[1]+.0722*v[2]},a=lum(fg),b=lum(bg);return {color:fg,underline:s.textDecorationLine.includes('underline'),contrast:(Math.max(a,b)+.05)/(Math.min(a,b)+.05),href:link.getAttribute('href'),target:link.target,rel:link.rel}})()",
      id
    ))
  }
  scheme("light")
  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port))
  browser$Page$loadEventFired()
  check("three installed theme widgets mount", wait_for("['chat_light','chat_dark','chat_auto'].every(id=>document.getElementById(id)?.querySelectorAll('.aui-thread-root').length===1)"))
  check("window-error capture is active on initial load", isTRUE(value("window.__auiWindowErrorProbeReady===true")))
  host_link_color <- value("getComputedStyle(document.getElementById('host_web_link')).color")
  check("desktop mouse hover is available", isTRUE(value("matchMedia('(hover:hover)').matches")))
  initial <- palette()
  cat("INITIAL_PALETTES ", jsonlite::toJSON(initial, auto_unbox = TRUE), "\n", sep = "")
  check("light theme uses scoped CSS-ready tokens", isTRUE(value(
    "document.getElementById('chat_light').style.getPropertyValue('--primary')==='#a21caf'&&document.getElementById('chat_light').style.getPropertyValue('--background')==='#eff6ff'"
  )))
  check("custom background actually paints the light widget", identical(initial[[1L]]$background, "rgb(239, 246, 255)"))
  check("custom radius reaches the widget", identical(initial[[1L]]$radius, "1rem"))
  # OPT-018 (Plan 186): dark is temporarily disabled; dark_mode = TRUE and "auto" render light.
  check(
    "dark_mode TRUE and auto render the light palette; custom light stays isolated",
    !initial[[1L]]$dark && !initial[[2L]]$dark && !initial[[3L]]$dark &&
      identical(initial[[2L]]$background, initial[[3L]]$background) &&
      initial[[1L]]$background != initial[[3L]]$background
  )
  check("host colors remain unchanged outside widgets", host_colors_unchanged())

  for (mode in c("light", "dark", "auto")) {
    id <- paste0("chat_", mode)
    check(paste(id, "real composer ready"), wait_for(sprintf(
      "!!document.querySelector('#%s .aui-lexical-input[contenteditable=true]')", id
    )))
    value(sprintf(
      "(()=>{const e=document.querySelector('#%s .aui-lexical-input');e.scrollIntoView({block:'center'});e.focus();return true})()", id
    ))
    browser$Input$insertText(text = paste(mode, "theme question"))
    if (mode == "light") {
      check("light Send button becomes enabled", wait_for("document.querySelector('#chat_light .aui-composer-send')?.disabled===false"))
      check("custom primary paints the enabled Send button", wait_for(
        "(()=>{const e=document.querySelector('#chat_light .aui-composer-send');return e&&!e.disabled&&getComputedStyle(e).backgroundColor==='rgb(162, 28, 175)'})()"
      ))
      rgba <- hover_rgba("#chat_light .aui-composer-send", "backgroundColor")
      cat("SEND_HOVER_RGBA ", paste(rgba, collapse = ","), "\n", sep = "")
      check(
        "Send hover retains the themed 80 percent alpha",
        length(rgba) == 4L && all(abs(rgba - c(162, 28, 175, 204)) <= 1)
      )
    }
    browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
    browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
    check(paste(id, "receives its own reply"), wait_for(sprintf(
      "document.getElementById('%s').innerText.includes('Theme reply: %s theme question')&&!document.querySelector('#%s .aui-composer-cancel')",
      id, mode, id
    )))
    if (mode == "light") {
      check("assistant links stay blue independently of the custom purple primary", wait_for(
        "(()=>{const e=document.querySelector('#chat_light [data-slot=aui_assistant-text] a');return !!e&&getComputedStyle(e).color==='rgb(37, 99, 235)'})()"
      ))
      rgba <- hover_rgba("#chat_light [data-slot=aui_assistant-text] a", "color")
      cat("LINK_HOVER_RGBA ", paste(rgba, collapse = ","), "\n", sep = "")
      check(
        "link hover retains opaque readable blue",
        length(rgba) == 4L && all(abs(rgba - c(29, 78, 216, 255)) <= 1)
      )
    }
    link <- link_palette(id)
    expected <- c(37L, 99L, 235L, 255L)
    cat("LINK_PALETTE ", jsonlite::toJSON(link, auto_unbox = TRUE), "\n", sep = "")
    check(paste(id, "uses the light link palette"),
          identical(as.integer(unlist(link$color)), expected))
    check(paste(id, "links remain underlined and meet AA contrast"),
          isTRUE(link$underline) && link$contrast >= 4.5)
    check(paste(id, "preserves safe external-link behavior"),
          identical(link$target, "_blank") && identical(link$rel, "noopener noreferrer"))
    check(paste(id, "does not leak replies to another widget"), isTRUE(value(sprintf(
      "['chat_light','chat_dark','chat_auto'].filter(id=>id!=='%s').every(id=>!document.getElementById(id).innerText.includes('Theme reply: %s theme question'))",
      id, mode
    ))))
  }
  check("dark_mode = TRUE assistant text uses the light foreground token", isTRUE(value(
    "(()=>{const e=document.querySelector('#chat_dark [data-slot=aui_assistant-text] p');return !!e&&getComputedStyle(e).color==='oklch(0.141 0.005 285.823)'})()"
  )))

  scheme("dark")
  Sys.sleep(0.5)
  dark <- palette()
  check("auto mode stays light under a system dark change",
        !any(vapply(dark, function(p) isTRUE(p$dark), logical(1))) && identical(dark, initial))
  check("auto links keep the light palette under system dark", identical(
    as.integer(unlist(link_palette("chat_auto")$color)), c(37L, 99L, 235L, 255L)
  ))
  check(
    "system dark does not alter the explicit light theme",
    !dark[[1L]]$dark && identical(dark[[1L]]$background, initial[[1L]]$background)
  )
  scheme("light")
  Sys.sleep(0.3)
  restored <- palette()
  check("all palettes are unchanged after system light again", identical(restored, initial))
  check("system scheme changes leave host colors unchanged", host_colors_unchanged())
  check("widget link rules do not recolor host links", identical(
    value("getComputedStyle(document.getElementById('host_web_link')).color"), host_link_color
  ))

  browser$Page$reload()
  browser$Page$loadEventFired()
  check("window-error capture survives reload", isTRUE(value("window.__auiWindowErrorProbeReady===true")))
  for (mode in c("light", "dark", "auto")) {
    check(paste(mode, "theme history survives reload"), wait_for(sprintf(
      "document.getElementById('chat_%s')?.innerText.includes('Theme reply: %s theme question')", mode, mode
    )))
  }
  check("all scoped palettes survive reload", identical(palette(), initial))
  check("restored history links retain the independent blue palette", identical(
    as.integer(unlist(link_palette("chat_light")$color)), c(37L, 99L, 235L, 255L)
  ))
  check("host colors remain unchanged after reload", host_colors_unchanged())
  scheme("dark")
  Sys.sleep(0.5)
  check("remounted auto theme stays light under system dark", identical(palette(), initial))
  check("zero console errors or runtime exceptions", length(errors) == 0L)
  check("zero direct window errors", length(window_errors()) == 0L)
  check("zero network or HTTP errors", length(network_errors) == 0L)
  if (length(failures)) {
    stop("Theme verification failed: ", paste(failures, collapse = ", "), call. = FALSE)
  }
  cat("THEME_VERIFY_DONE checks=", checks, "\n", sep = "")
}

main()
