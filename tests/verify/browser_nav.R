# Deterministic chromote navigation for gates (OPT-054).
#
# `b$Page$navigate(url); b$Page$loadEventFired()` is racy: the synchronous navigate
# returns only after the Page.navigate reply, and under load the page can finish
# loading before loadEventFired() registers its listener, so the second call waits
# for a load that already happened and times out ("timed out waiting for event
# Page.loadEventFired"). The navigate reply itself can also exceed chromote's 10 s
# default when the pod is busy ("timed out waiting for response to command
# Page.navigate").
#
# aui_navigate()/aui_reload() register the load listener first, send the command
# without waiting for its reply, and then wait for whichever comes first: the load
# event, or the new document reporting readyState "complete" (a marker written into
# the old document tells old and new documents apart). One timeout covers it all.

.aui_nav_eval <- function(b, code) {
  tryCatch(b$Runtime$evaluate(code, returnByValue = TRUE, timeout_ = 5)$result$value,
           error = function(e) NULL)
}

.aui_nav_go <- function(b, send, timeout) {
  mark <- paste0("aui-nav-", as.integer(stats::runif(1, 1, 1e9)))
  .aui_nav_eval(b, sprintf("window.__auiNavMark = '%s'", mark))
  loaded <- FALSE
  p <- b$Page$loadEventFired(wait_ = FALSE, timeout_ = timeout)
  p <- promises::then(p, function(value) loaded <<- TRUE, function(e) NULL)
  send()
  probe <- sprintf("document.readyState === 'complete' && window.__auiNavMark !== '%s'", mark)
  deadline <- Sys.time() + timeout
  while (Sys.time() < deadline) {
    later::run_now(0.1, loop = b$get_child_loop())
    if (loaded || isTRUE(.aui_nav_eval(b, probe))) return(invisible(TRUE))
  }
  stop(sprintf("page did not load within %s s", timeout), call. = FALSE)
}

aui_navigate <- function(b, url, timeout = 60) {
  .aui_nav_go(b, function() b$Page$navigate(url, wait_ = FALSE), timeout)
}

aui_reload <- function(b, timeout = 60) {
  .aui_nav_go(b, function() b$Page$reload(wait_ = FALSE), timeout)
}

# Type into the composer and submit, waiting on each step instead of fixed sleeps:
# the composer has focus, the text is in it, and after Enter the composer is empty
# again (the message left). `doc` is a JS expression for the document holding the
# composer (e.g. an iframe's contentDocument). Returns TRUE when the message left.
aui_send <- function(b, text, composer = ".aui-lexical-input[contenteditable=true]",
                     doc = "document", timeout = 15) {
  sel <- jsonlite::toJSON(composer, auto_unbox = TRUE)
  txt <- jsonlite::toJSON(text, auto_unbox = TRUE)
  wait <- function(code, secs = timeout) {
    deadline <- Sys.time() + secs
    while (Sys.time() < deadline) {
      if (isTRUE(.aui_nav_eval(b, code))) return(TRUE)
      Sys.sleep(0.05)
    }
    FALSE
  }
  focused <- sprintf("(()=>{const d=%s;const e=d&&d.querySelector(%s);if(!e)return false;if(d.activeElement!==e)e.focus();return d.activeElement===e})()",
                     doc, sel)
  content <- sprintf("((%s)?.querySelector(%s)?.textContent||'')", doc, sel)
  if (!wait(focused)) return(FALSE)
  b$Input$insertText(text = text)
  if (!wait(sprintf("%s.includes(%s)", content, txt))) return(FALSE)
  # Enter is ignored while the composer's Send button is disabled (e.g. Kiro before its
  # CLI check finished); wait for it like a user would.
  send_ready <- sprintf("(()=>{const d=%s;const e=d&&d.querySelector(%s);if(!e)return false;const r=e.closest('.aui-root')||d;const s=r.querySelector('.aui-composer-send');return !s||!s.disabled})()",
                        doc, sel)
  if (!wait(send_ready, max(timeout, 60))) return(FALSE)
  b$Input$dispatchKeyEvent(type = "keyDown", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  b$Input$dispatchKeyEvent(type = "keyUp", key = "Enter", code = "Enter", windowsVirtualKeyCode = 13L)
  wait(sprintf("!%s.includes(%s)", content, txt))
}
