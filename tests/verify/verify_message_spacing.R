#!/usr/bin/env Rscript
# Plan 172 / OPT-001 message-spacing gate (documents/UI-BEHAVIOR-CONTRACT.md "Message spacing").
# Drives the INSTALLED package with a deterministic local fixture (tests/verify/message_spacing_app.R,
# no AI provider). For comfortable and compact density, in the live path and after reloading the
# same conversation from history, it measures every adjacent row pair by getBoundingClientRect:
#   - tool <-> tool within a turn: 0-2px;  text <-> tool within a turn: <= 8px (compact <= 4px);
#   - around user messages: the row gap stays 24px (compact 8px);
#   - the Approved line keeps its own line inside the approval tool card;
#   - only the last turn shows the Copy/Reload footer (a tool-only last turn shows Reload only);
#   - hovering an earlier turn opens its footer and gap, leaving collapses it, scrollTop stays put;
#   - hovering during a streaming run neither opens earlier footers nor breaks bottom follow;
#   - zero console errors, exceptions and window 'error' events.
# AUI_SPACING_OUT selects the evidence directory.
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
source("tests/verify/window_error_capture.R")
`%||%` <- function(x, y) if (is.null(x)) y else x

MEASURE_JS <- "(()=>{
  const vp=document.querySelector('[data-slot=aui_thread-viewport]');
  const visible=e=>{const s=getComputedStyle(e);const r=e.getBoundingClientRect();return s.display!=='none'&&s.visibility!=='hidden'&&r.height>0&&r.width>0};
  const union=root=>{let top=Infinity,bottom=-Infinity;if(!root)return null;
    for(const e of root.querySelectorAll('*')){if(!visible(e))continue;const r=e.getBoundingClientRect();top=Math.min(top,r.top);bottom=Math.max(bottom,r.bottom)}
    return top===Infinity?null:{top,bottom}};
  const hasButton=(footer,label)=>!!footer&&[...footer.querySelectorAll('button')].some(b=>b.textContent.trim()===label&&visible(b));
  const rows=[...document.querySelectorAll('[data-slot=aui_message-slot]')].map(slot=>{
    const user=slot.querySelector('[data-slot=aui_user-message-root]');
    const content=user||slot.querySelector('[data-slot=aui_assistant-message-content]');
    const kind=user?'user':(content&&content.querySelector('.aui-shiny-tool')&&!content.querySelector('[data-slot=aui_assistant-text]'))?'tool':'text';
    const box=union(content);
    const footer=slot.querySelector('[data-slot=aui_assistant-message-footer]');
    const footerVisible=!!footer&&visible(footer);
    const approval=slot.querySelector('[data-approval-result]');
    let approvalLine=null;
    if(approval){const r=approval.getBoundingClientRect();const prev=approval.previousElementSibling?.getBoundingClientRect();
      approvalLine={text:approval.textContent.trim(),top:r.top,height:r.height,prevBottom:prev?prev.bottom:null,
        display:getComputedStyle(approval).display}}
    return {id:slot.dataset.messageId,kind,top:box?.top??null,bottom:box?.bottom??null,
      pad:slot.style.paddingBottom||'0px',footerVisible,
      footerHeight:footer?footer.getBoundingClientRect().height:0,
      copy:hasButton(footer,'Copy'),reload:hasButton(footer,'Refresh'),approval:approvalLine}});
  return {rows,scrollTop:vp.scrollTop,toBottom:vp.scrollHeight-vp.clientHeight-vp.scrollTop,
    overflow:vp.scrollHeight-vp.clientHeight,running:!!document.querySelector('.aui-composer-cancel')}
})()"

main <- function() {
  root <- normalizePath(".")
  installed <- find.package("shinyAssistantUI")
  # The build under test: the Home library by default, or the temporary library R_LIBS
  # points at (gates must not reinstall into Home while the addin there is in use).
  expected_lib <- strsplit(Sys.getenv("R_LIBS", ""), ":", fixed = TRUE)[[1]][1]
  if (is.na(expected_lib) || !nzchar(expected_lib)) expected_lib <- normalizePath("~")
  stopifnot(startsWith(normalizePath(installed), normalizePath(expected_lib)))
  for (file in c("shinyAssistantUI.js", "style.css")) {
    if (!identical(unname(tools::md5sum(file.path(root, "inst/www", file))),
                   unname(tools::md5sum(file.path(installed, "www", file))))) {
      stop("installed ", file, " differs from inst/www; build + R CMD INSTALL first")
    }
  }
  out <- Sys.getenv("AUI_SPACING_OUT", file.path(root, ".kiro/verification-evidence",
                                                paste0("spacing-", format(Sys.time(), "%Y%m%d-%H%M%S"))))
  dir.create(out, recursive = TRUE, showWarnings = FALSE)
  chromote::set_chrome_args(unique(c(
    chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox",
    "--disable-gpu", "--disable-breakpad", "--disable-crash-reporter", "--no-crash-upload"
  )))
  failures <- character()
  evidence <- list()
  for (density in c("comfortable", "compact")) {
    turn_gap <- if (density == "compact") 8 else 24
    text_gap <- if (density == "compact") 4 else 8
    port <- httpuv::randomPort()
    logs <- c(tempfile("aui-spacing-out-"), tempfile("aui-spacing-err-"))
    app <- browser <- NULL
    cleanup <- make_verification_cleanup(function() browser, function() app, logs)
    app <- callr::r_bg(function(project, port, density) {
      setwd(project)
      Sys.setenv(AUI_SPACING_DENSITY = density)
      shiny::runApp("tests/verify/message_spacing_app.R", host = "127.0.0.1", port = port,
                    launch.browser = FALSE)
    }, args = list(root, port, density), stdout = logs[[1L]], stderr = logs[[2L]])
    for (i in seq_len(300L)) {
      if (!app$is_alive()) stop(paste(readLines(logs[[2L]], warn = FALSE), collapse = "\n"))
      if (any(grepl("Listening on", readLines(logs[[2L]], warn = FALSE)))) break
      Sys.sleep(0.1)
    }
    browser <- ChromoteSession$new(width = 1000, height = 720)
    stage <- "boot"
    window_errors <- capture_browser_window_errors(browser, function() stage)
    errors <- character()
    browser$Runtime$consoleAPICalled(callback_ = function(e) if (identical(e$type, "error")) {
      errors <<- c(errors, paste(stage, paste(vapply(e$args, function(a)
        as.character(a$value %||% a$description %||% ""), ""), collapse = " ")))
    })
    browser$Runtime$exceptionThrown(callback_ = function(e) {
      errors <<- c(errors, paste(stage, e$exceptionDetails$exception$description %||% e$exceptionDetails$text))
    })
    value <- function(code) {
      r <- browser$Runtime$evaluate(code, returnByValue = TRUE)
      if (!is.null(r$exceptionDetails)) stop(r$exceptionDetails$text)
      r$result$value
    }
    wait_for <- function(code, timeout = 20) {
      deadline <- Sys.time() + timeout
      repeat {
        if (isTRUE(value(code))) return(TRUE)
        if (Sys.time() > deadline) return(FALSE)
        Sys.sleep(0.1)
      }
    }
    check <- function(name, ok, detail = "") {
      label <- sprintf("%s/%s %s", density, stage, name)
      cat(sprintf("[%s] %s %s\n", if (isTRUE(ok)) "PASS" else "FAIL", label, detail))
      if (!isTRUE(ok)) failures <<- c(failures, label)
    }
    mouse <- function(x, y) browser$Input$dispatchMouseEvent(type = "mouseMoved", x = x, y = y)
    submit <- function(text) {
      p <- value("(()=>{const e=document.querySelector('.aui-lexical-input[contenteditable=true]');const r=e.getBoundingClientRect();return {x:r.x+20,y:r.y+10}})()")
      browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
      browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
      browser$Input$insertText(text = text)
      browser$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
      browser$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
    }
    composer_point <- function() value("(()=>{const e=document.querySelector('.aui-lexical-input');const r=e.getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()")
    # Plan 205: consecutive Bash calls show as one "Bash ×N" row. Collapsed, the decided
    # approval card hides with the run (0.5.8.9052; only a card awaiting approval stays);
    # the spacing contract is then measured with the run open.
    expand_runs <- function() {
      collapsed <- value("(()=>{const t=[...document.querySelectorAll('[data-slot=aui_tool_run_trigger][aria-expanded=false]')];return {n:t.length,approved:[...document.querySelectorAll('[data-approval-result]')].filter(e=>e.getBoundingClientRect().height>0).length}})()")
      check("tool run collapsed hides the decided approval card", collapsed$n >= 1 && collapsed$approved == 0, toJSON(collapsed, auto_unbox = TRUE))
      value("[...document.querySelectorAll('[data-slot=aui_tool_run_trigger][aria-expanded=false]')].forEach(b=>b.click())")
      check("tool runs expanded", wait_for("!document.querySelector('[data-slot=aui_tool_run_trigger][aria-expanded=false]')", 5))
      Sys.sleep(0.6)
    }

    check_layout <- function(m, kinds) {
      rows <- m$rows
      got <- vapply(rows, `[[`, "", "kind")
      check("row kinds", identical(got, kinds), paste(got, collapse = ","))
      if (!identical(got, kinds)) return(invisible())
      for (i in seq_len(length(rows) - 1L)) {
        a <- rows[[i]]; b <- rows[[i + 1L]]
        gap <- round(b$top - a$bottom, 1)
        pair <- sprintf("gap %d %s->%s", i, a$kind, b$kind)
        if (a$kind == "user" || b$kind == "user") {
          # 0.5.8.9006: a turn end before a user row floats its hover footer in the
          # gap, which reserves at least the footer's 30 px.
          want_pad <- if (a$kind != "user" && b$kind == "user") max(turn_gap, 30L) else turn_gap
          check(pair, identical(a$pad, paste0(want_pad, "px")) && gap >= want_pad - 1,
                sprintf("visual=%s pad=%s want row gap %dpx", gap, a$pad, turn_gap))
        } else if (a$kind == "tool" && b$kind == "tool") {
          check(pair, gap >= -0.5 && gap <= 2.5, sprintf("visual=%s want 0-2px", gap))
        } else {
          check(pair, gap >= -0.5 && gap <= text_gap + 0.5, sprintf("visual=%s want <=%dpx", gap, text_gap))
        }
      }
      approvals <- Filter(function(r) !is.null(r$approval), rows)
      check("one approval result line", length(approvals) == 1L)
      if (length(approvals) == 1L) {
        a <- approvals[[1L]]$approval
        check("approval line keeps its own line",
              grepl("Approved", a$text) && a$height > 0 && !is.null(a$prevBottom) &&
                a$top >= a$prevBottom - 0.5 && a$display == "block",
              toJSON(a, auto_unbox = TRUE))
      }
      footers <- which(vapply(rows, function(r) isTRUE(r$footerVisible), TRUE))
      check("only the last turn shows a footer", identical(footers, length(rows)),
            paste(footers, collapse = ","))
      last <- rows[[length(rows)]]
      check("tool-only last turn shows Reload without Copy", isTRUE(last$reload) && !isTRUE(last$copy))
      hidden_space <- vapply(rows[-length(rows)], function(r) r$footerHeight, 0)
      check("earlier turns reserve no footer space", all(hidden_space == 0),
            paste(hidden_space, collapse = ","))
    }

    check_hover <- function(kinds) {
      before <- value(MEASURE_JS)
      end_index <- max(which(kinds == "user")) - 1L
      target <- NULL
      for (i in rev(seq_len(end_index))) {
        if (kinds[[i]] == "user") break
        r <- before$rows[[i]]
        if (r$top > 40 && r$bottom < 600) { target <- r; break }
      }
      check("earlier turn row is on screen for hover", !is.null(target))
      if (is.null(target)) return(invisible())
      check("content overflows the viewport", before$overflow > 100, before$overflow)
      gap_before <- before$rows[[end_index + 1L]]$top - before$rows[[end_index]]$bottom
      mouse(500, (target$top + target$bottom) / 2)
      Sys.sleep(0.8)
      during <- value(MEASURE_JS)
      end_row <- during$rows[[end_index]]
      gap_during <- during$rows[[end_index + 1L]]$top - end_row$bottom
      check("hover shows the earlier turn footer with Copy and Reload",
            isTRUE(end_row$footerVisible) && isTRUE(end_row$copy) && isTRUE(end_row$reload))
      check("hover keeps the gap (footer floats, no layout shift)", abs(gap_during - gap_before) <= 1,
            sprintf("%.1f -> %.1f", gap_before, gap_during))
      check("hover does not move scrollTop", abs(during$scrollTop - before$scrollTop) <= 1,
            sprintf("%.1f -> %.1f", before$scrollTop, during$scrollTop))
      p <- composer_point()
      mouse(p$x, p$y)
      Sys.sleep(0.8)
      after <- value(MEASURE_JS)
      gap_after <- after$rows[[end_index + 1L]]$top - after$rows[[end_index]]$bottom
      check("leaving collapses the footer and gap",
            !isTRUE(after$rows[[end_index]]$footerVisible) && abs(gap_after - gap_before) <= 1,
            sprintf("gap %.1f", gap_after))
      check("collapse does not move scrollTop and keeps bottom",
            abs(after$scrollTop - before$scrollTop) <= 1 && abs(after$toBottom - before$toBottom) <= 1,
            sprintf("scrollTop %.1f->%.1f toBottom %.1f->%.1f", before$scrollTop, after$scrollTop,
                    before$toBottom, after$toBottom))
      list(before = before, during = during, after = after)
    }

    browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
    stage <- "live"
    check("composer ready", wait_for("!!document.querySelector('.aui-lexical-input[contenteditable=true]')", 30))
    Sys.sleep(1)
    submit("turn one")
    check("approval card", wait_for("[...document.querySelectorAll('.aui-shiny-approval button')].some(b=>/^Approve/.test(b.innerText.trim()))"))
    value("[...document.querySelectorAll('.aui-shiny-approval button')].find(b=>/^Approve/.test(b.innerText.trim())).click()")
    check("turn one finished", wait_for("document.body.innerText.includes('FINAL_TEXT') && !document.querySelector('.aui-composer-cancel')"))
    Sys.sleep(0.5)
    submit("turn two")
    check("turn two finished", wait_for("document.querySelectorAll('[data-slot=aui_message-slot]').length===9 && !document.querySelector('.aui-composer-cancel')"))
    p <- composer_point(); mouse(p$x, p$y)
    Sys.sleep(1.2)
    kinds <- c("user", "text", "tool", "tool", "tool", "tool", "text", "user", "tool")
    expand_runs()
    live <- value(MEASURE_JS)
    check_layout(live, kinds)
    browser$screenshot(file.path(out, paste0(density, "-live.png")), show = FALSE)
    live_hover <- check_hover(kinds)

    stage <- "streaming"
    submit("stream")
    check("stream started", wait_for("document.body.innerText.includes('STREAM_02')", 10))
    mouse(500, 300)
    samples <- list()
    for (i in 1:10) {
      Sys.sleep(0.25)
      m <- value(MEASURE_JS)
      samples[[i]] <- list(toBottom = m$toBottom, running = m$running,
                           earlierFooters = sum(vapply(m$rows[-length(m$rows)], function(r) isTRUE(r$footerVisible), TRUE)))
    }
    check("hover while streaming opens no earlier footer",
          all(vapply(samples, `[[`, 0, "earlierFooters") == 0))
    # A sample can land between streamed paragraphs (~42px each) and the next follow
    # frame; under load two paragraphs can arrive in one frame (84px), the next sample
    # is back at 0 (same on 0.5.7.9029). Losing follow mode accumulates hundreds of px,
    # so the check is: never more than ~3 paragraphs behind, usually at most one.
    to_bottom <- vapply(samples, `[[`, 0, "toBottom")
    check("hover while streaming keeps following the bottom",
          max(to_bottom) <= 130 && stats::median(to_bottom) <= 60,
          paste(round(vapply(samples, `[[`, 0, "toBottom")), collapse = ","))
    check("stream finished", wait_for("document.body.innerText.includes('STREAM_40') && !document.querySelector('.aui-composer-cancel')", 20))
    Sys.sleep(0.8)
    check("bottom kept after the stream", value(MEASURE_JS)$toBottom <= 2)
    p <- composer_point(); mouse(p$x, p$y)

    stage <- "history"
    value("(()=>{const row=[...document.querySelectorAll('[data-slot=aui_thread-list-item]')].find(e=>e.innerText.includes('Spacing History'));const b=row?.querySelector('[data-slot=aui_thread-list-item-trigger]')||row;b?.click();return !!b})()")
    check("history loaded", wait_for("document.querySelectorAll('[data-slot=aui_message-slot]').length===9 && document.body.innerText.includes('FINAL_TEXT') && !document.body.innerText.includes('STREAM_01')"))
    Sys.sleep(1.2)
    expand_runs()
    history <- value(MEASURE_JS)
    check_layout(history, kinds)
    browser$screenshot(file.path(out, paste0(density, "-history.png")), show = FALSE)
    history_hover <- check_hover(kinds)

    stage <- "final"
    Sys.sleep(0.3)
    window <- window_errors()
    check("no console errors or exceptions", length(errors) == 0L, paste(head(errors, 3), collapse = " | "))
    check("no window error events", length(window) == 0L,
          paste(vapply(window, function(e) as.character(e$message %||% ""), ""), collapse = " | "))
    evidence[[density]] <- list(live = live, live_hover = live_hover, streaming = samples,
                                history = history, history_hover = history_hover,
                                errors = errors, window_errors = window)
    cleanup()
  }
  writeLines(toJSON(evidence, auto_unbox = TRUE, pretty = TRUE, null = "null", digits = 4),
             file.path(out, "spacing.json"))
  if (length(failures)) {
    cat("SPACING_FAILED evidence=", out, "\n", sep = "")
    stop(length(failures), " spacing check(s) failed: ", paste(failures, collapse = "; "))
  }
  cat("SPACING_DONE evidence=", out, "\n", sep = "")
}
main()
