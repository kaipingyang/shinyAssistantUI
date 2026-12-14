# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")
source("tests/verify/owned_process_cleanup.R"); register_owned_process_cleanup()
suppressPackageStartupMessages({
  library(callr)
  library(chromote)
  library(jsonlite)
})
main <- function() {
  source("tests/verify/owned_process_cleanup.R", local = TRUE)
  `%||%` <- function(x, y) if (is.null(x)) y else x
  project <- normalizePath(".", winslash = "/", mustWork = TRUE)
  port <- httpuv::randomPort()
  logs <- c(tempfile("aui-tool-views-out-"), tempfile("aui-tool-views-err-"))
  failures <- character()
  chk <- function(name, cond, detail = "") {
    ok <- isTRUE(cond)
    cat(sprintf("[%s] %-52s %s\n", if (ok) "PASS" else "FAIL", name, detail))
    if (!ok) failures <<- c(failures, name)
    invisible(ok)
  }
  app <- callr::r_bg(function(project, port) {
    setwd(project)
    suppressPackageStartupMessages(library(shiny))
    shiny::runApp("tests/verify/tool_views_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
  }, args = list(project = project, port = port), stdout = logs[[1L]], stderr = logs[[2L]])
  browser <- NULL
  cleanup <- make_verification_cleanup(function() browser, function() app, logs)
  on.exit(cleanup(), add = TRUE)
  for (i in seq_len(100)) {
    if (!app$is_alive()) break
    if (file.exists(logs[[2L]]) && any(grepl("Listening on", readLines(logs[[2L]], warn = FALSE)))) break
    Sys.sleep(0.25)
  }
  if (!app$is_alive()) {
    cat(tail(readLines(logs[[2L]], warn = FALSE), 20), sep = "\n")
    stop("boot failed")
  }

  chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
  browser <- ChromoteSession$new(width = 720, height = 900)
  console_errors <- character()
  browser$Runtime$enable()
  browser$Runtime$consoleAPICalled(callback_ = function(m) {
    if (identical(m$type, "error")) {
      console_errors <<- c(console_errors, paste(vapply(m$args, function(a) {
        as.character(a$value %||% a$description %||% "")
      }, character(1)), collapse = " "))
    }
  })
  browser$Runtime$exceptionThrown(callback_ = function(m) {
    console_errors <<- c(
      console_errors, m$exceptionDetails$exception$description %||% m$exceptionDetails$text
    )
  })
  value <- function(s) {
    r <- browser$Runtime$evaluate(s, returnByValue = TRUE)
    if (!is.null(r$exceptionDetails)) stop(r$exceptionDetails$text)
    r$result$value
  }
  wait_for <- function(s, t = 15, i = 0.05) {
    d <- Sys.time() + t
    repeat {
      if (isTRUE(tryCatch(value(s), error = function(e) FALSE))) {
        return(TRUE)
      }
      if (Sys.time() >= d) {
        return(FALSE)
      }
      Sys.sleep(i)
    }
  }
  click_sel <- function(sel) {
    j <- value(sprintf("(function(){const e=document.querySelector(%s);if(!e)return null;const r=e.getBoundingClientRect();return JSON.stringify({x:r.left+r.width/2,y:r.top+r.height/2})})()", jsonlite::toJSON(sel, auto_unbox = TRUE)))
    if (is.null(j)) {
      return(FALSE)
    }
    p <- fromJSON(j)
    browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
    browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L)
    TRUE
  }
  press_key <- function(key, code, vk) {
    browser$Input$dispatchKeyEvent(type = "keyDown", key = key, code = code, windowsVirtualKeyCode = vk)
    browser$Input$dispatchKeyEvent(type = "keyUp", key = key, code = code, windowsVirtualKeyCode = vk)
  }

  browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port))
  browser$Page$loadEventFired()
  chk("widget mounted", wait_for("!!document.querySelector('.aui-root')", 15))
  click_sel(".aui-lexical-input[contenteditable='true']")
  Sys.sleep(0.35)
  browser$Input$insertText(text = "go")
  Sys.sleep(0.25)
  press_key("Enter", "Enter", 13L)
  Sys.sleep(0.3)

  chk("streaming Markdown Preview appears before final args", wait_for(
    "Array.from(document.querySelectorAll('[data-arg-view=markdown][data-args-streaming=true]')).some(e=>e.querySelector('h1')?.textContent==='Streaming preview' && (e.textContent||'').includes('first'))",
    2
  ))
  chk("streaming Markdown Preview grows on a later delta", wait_for(
    "Array.from(document.querySelectorAll('[data-arg-view=markdown][data-args-streaming=true]')).some(e=>(e.textContent||'').includes('second'))",
    2
  ))
  chk("streaming Markdown final canonical args clear running state", wait_for(
    "Array.from(document.querySelectorAll('[data-arg-view=markdown][data-args-streaming=false]')).some(e=>e.querySelector('h1')?.textContent==='Streaming preview' && (e.textContent||'').includes('final'))",
    4
  ))
  chk("streaming Markdown Source control clicked", isTRUE(value(
    "(function(){const r=Array.from(document.querySelectorAll('[data-arg-view=markdown]')).find(e=>e.querySelector('h1')?.textContent==='Streaming preview');const b=Array.from(r?.querySelectorAll('button')||[]).find(x=>(x.innerText||'').trim()==='Source');if(!b)return false;b.click();return true})()"
  )))
  chk("streaming Markdown final Source is exact", wait_for(
    "(function(){const expected=['# Streaming preview','','- first','- second','- final',''].join(String.fromCharCode(10));const s=Array.from(document.querySelectorAll('[data-markdown-source=true]')).find(e=>(e.textContent||'').includes('# Streaming preview'));return !!s&&s.textContent===expected})()",
    2
  ))

  chk(
    "tool cards rendered (arg views present)", wait_for("document.querySelectorAll('[data-arg-view]').length>=5", 15),
    value("document.querySelectorAll('[data-arg-view]').length+''")
  )

  # Edit -> diff
  chk("Edit renders a diff view", isTRUE(value("!!document.querySelector('[data-arg-view=\"diff\"]')")))

  # Bash -> code(bash) with the command text
  chk("Bash renders a bash code block", isTRUE(value("!!document.querySelector('[data-arg-view=\"code\"][data-arg-lang=\"bash\"]')")))
  chk(
    "Bash code block shows the command (not JSON)",
    isTRUE(value("(document.querySelector('[data-arg-lang=\"bash\"]')?.textContent||'').includes('ls -la /tmp')")),
    value("(document.querySelector('[data-arg-lang=\"bash\"]')?.textContent||'').slice(0,40)")
  )

  # Code Write -> code + Prism, never Markdown preview.
  chk("Python Write renders a Prism code view", isTRUE(value(
    "!!document.querySelector('[data-arg-view=\"code\"][data-arg-lang=\"python\"] [data-syntax-highlighter=\"prism\"]')"
  )))
  chk("Python Write shows exact code", isTRUE(value(
    "(document.querySelector('[data-arg-lang=\"python\"]')?.textContent||'')==='print(1)'"
  )))
  chk("R Write renders a Prism code view", isTRUE(value(
    "Array.from(document.querySelectorAll('[data-arg-view=\"code\"][data-arg-lang=\"r\"]')).some(e=>(e.textContent||'').includes('x <- mean(1:3)') && !!e.querySelector('[data-syntax-highlighter=prism]'))"
  )))
  chk("code Write offers no Markdown Preview", isTRUE(value(
    "!Array.from(document.querySelectorAll('[data-arg-view=\"code\"] button')).some(b=>(b.innerText||'').includes('Preview'))"
  )))

  # CSV/TSV -> semantic bounded table, with exact Source available.
  csv_source <- "name,note\r\nAlice,\"hello, \"\"world\"\"\"\r\nHTML,<script>alert(1)</script>\r\n"
  chk("CSV Write starts in table Preview", isTRUE(value(
    "!!document.querySelector('[data-arg-view=\"table\"][data-table-format=\"csv\"][data-table-mode=\"preview\"] table')"
  )))
  chk("CSV quoted comma and escaped quote parsed", isTRUE(value(
    "Array.from(document.querySelectorAll('[data-table-format=\"csv\"] td')).some(e=>(e.textContent||'')==='hello, \"world\"')"
  )))
  chk("CSV HTML-looking cell stays inert text", isTRUE(value(
    "!document.querySelector('[data-table-format=\"csv\"] script') && (document.querySelector('[data-table-format=\"csv\"]')?.textContent||'').includes('<script>alert(1)</script>')"
  )))
  chk("CSV Source control clicked", isTRUE(value(
    "(function(){const r=document.querySelector('[data-table-format=\"csv\"]');const b=Array.from(r?.querySelectorAll('button')||[]).find(x=>(x.innerText||'').trim()==='Source');if(!b)return false;b.click();return true})()"
  )))
  chk("CSV Source remains byte-identical", isTRUE(value(sprintf(
    "document.querySelector('[data-table-format=\"csv\"] [data-table-source=\"true\"]')?.textContent===%s",
    as.character(jsonlite::toJSON(csv_source, auto_unbox = TRUE))
  ))))
  chk("TSV uses tab-delimited table", isTRUE(value(
    "!!document.querySelector('[data-table-format=\"tsv\"] table') && Array.from(document.querySelectorAll('[data-table-format=\"tsv\"] td')).some(e=>(e.textContent||'')==='hello, world')"
  )))

  # TXT -> Source first, explicit sanitized Markdown preview; .md -> Preview first.
  chk("TXT Write starts in exact Source", isTRUE(value(
    "document.querySelector('[data-source-language=\"text\"]')?.textContent==='# Rich note\\n\\n- first item\\n'"
  )))
  chk("TXT offers Preview as Markdown", isTRUE(value(
    "(function(){const s=document.querySelector('[data-source-language=\"text\"]');const r=s?.closest('[data-arg-view=\"markdown\"]');const b=Array.from(r?.querySelectorAll('button')||[]).find(x=>(x.innerText||'').trim()==='Preview as Markdown');if(!b)return false;b.click();return true})()"
  )))
  chk("TXT rich Preview renders heading and list", wait_for(
    "Array.from(document.querySelectorAll('[data-markdown-preview=\"true\"]')).some(e=>e.querySelector('h1')?.textContent==='Rich note' && !!e.querySelector('li'))", 8
  ))
  chk("Markdown Write starts in Preview", isTRUE(value(
    "Array.from(document.querySelectorAll('[data-arg-view=\"markdown\"][data-markdown-mode=\"preview\"]')).some(e=>e.querySelector('h2')?.textContent==='Markdown write')"
  )))


  chk("Markdown Source control clicked", isTRUE(value(
    "(function(){const r=Array.from(document.querySelectorAll('[data-arg-view=markdown]')).find(e=>e.querySelector('h2')?.textContent==='Markdown write');const b=Array.from(r?.querySelectorAll('button')||[]).find(x=>(x.innerText||'').trim()==='Source');if(!b)return false;b.click();return true})()"
  )))
  chk("Markdown Source keeps exact text with Prism highlighting", isTRUE(value(
    "(function(){const s=Array.from(document.querySelectorAll('[data-markdown-source=true][data-source-language=markdown]')).find(e=>(e.textContent||'').includes('## Markdown write'));const expected=['## Markdown write','','| A | B |','|---|---|','| 1 | 2 |',''].join(String.fromCharCode(10));return !!s && !!s.querySelector('[data-syntax-highlighter=prism]') && s.textContent===expected})()"
  )))

  # run_r -> code(r), clean R (no JSON {\"code\":...} wrapper)
  chk("run_r renders an R code block", isTRUE(value("!!document.querySelector('[data-arg-view=\"code\"][data-arg-lang=\"r\"]')")))
  chk(
    "run_r shows clean R code (mean(y), no JSON key)",
    isTRUE(value("(function(){var es=document.querySelectorAll('[data-arg-lang=\"r\"]');for(var i=0;i<es.length;i++){var t=es[i].textContent||'';if(t.includes('mean(y)') && !t.includes('\"code\"'))return true;}return false;})()")),
    value("Array.from(document.querySelectorAll('[data-arg-lang=\"r\"]')).map(e=>(e.textContent||'').slice(0,40)).join('|')")
  )

  # unknown -> generic field view (0.5.8.9012; was JSON)
  chk("unknown tool renders the field view", isTRUE(value("!!document.querySelector('[data-arg-view=\"fields\"] [data-field-key=\"foo\"]')")))
  chk(
    "code views count == 4 (bash + Python Write + R Write + run_r)",
    isTRUE(value("document.querySelectorAll('[data-arg-view=\"code\"]').length===4")),
    value("document.querySelectorAll('[data-arg-view=\"code\"]').length+''")
  )

  # Phase 2: TodoWrite -> checklist
  chk("TodoWrite renders a todos checklist", isTRUE(value("!!document.querySelector('[data-arg-view=\"todos\"]')")))
  chk("todo items carry status", isTRUE(value("!!document.querySelector('[data-todo-status=\"completed\"]') && !!document.querySelector('[data-todo-status=\"in_progress\"]')")))
  chk("todo shows content text", isTRUE(value("(document.querySelector('[data-arg-view=\"todos\"]')?.textContent||'').includes('write tests')")))

  # Phase 2: Grep -> query summary
  chk("Grep renders a query view", isTRUE(value("!!document.querySelector('[data-arg-view=\"query\"]')")))
  chk("Grep query has pattern field", isTRUE(value("(document.querySelector('[data-query-field=\"pattern\"]')?.textContent||'').includes('TODO')")))

  # Phase 2: WebFetch -> query with url link
  chk("WebFetch url renders as a link", isTRUE(value("(function(){var e=document.querySelector('[data-query-field=\"url\"] a');return !!e && (e.getAttribute('href')||'').includes('example.com') && e.getAttribute('target')==='_blank';})()")))

  # Generic auto result: structured WebSearch-shaped data reuses shared JSON highlighting.
  chk("WebSearch-shaped result auto-renders colored JSON", isTRUE(value(
    "(function(){const card=Array.from(document.querySelectorAll('.aui-shiny-tool')).find(e=>(e.querySelector('[data-slot=tool-fallback-trigger]')?.textContent||'').includes('WebSearch'));const result=card?.querySelector('[data-result-view=json]');return !!result && !!result.querySelector('[data-syntax-highlighter=prism-json]') && !!result.querySelector('.token') && (result.textContent||'').includes('synthetic weather marker') && (result.textContent||'').includes('Synthetic result')})()"
  )))
  chk("WebSearch-shaped result does not fall back to console", isTRUE(value(
    "(function(){const card=Array.from(document.querySelectorAll('.aui-shiny-tool')).find(e=>(e.querySelector('[data-slot=tool-fallback-trigger]')?.textContent||'').includes('WebSearch'));return !!card && !card.querySelector('[data-result-view=console]')})()"
  )))

  # Phase 3: run_r text result -> console (monospace, plain text, not JSON)
  chk(
    "run_r result renders as console text (not JSON)",
    isTRUE(value("(function(){var els=document.querySelectorAll('[data-result-view=\"console\"]');for(var i=0;i<els.length;i++){var t=els[i].textContent||'';if(t.includes('[1] 2') && !t.includes('{'))return true;}return false;})()"))
  )


  chk("every tool result uses the shared bounded viewport", isTRUE(value(
    "document.querySelectorAll('.aui-shiny-tool-result').length>0 && document.querySelectorAll('.aui-shiny-tool-result').length===document.querySelectorAll('[data-slot=tool-result-scroll]').length"
  )))
  chk("long Bash result scrolls inside the card", isTRUE(value(
    "(function(){const card=Array.from(document.querySelectorAll('.aui-shiny-tool')).find(e=>(e.querySelector('[data-slot=tool-fallback-trigger]')?.textContent||'').includes('Bash'));const v=card?.querySelector('[data-slot=tool-result-scroll]');if(!v)return false;const r=v.getBoundingClientRect(),c=getComputedStyle(v);return c.overflowY==='auto'&&r.height<=385&&v.scrollHeight>v.clientHeight&&(v.textContent||'').includes('bash result line 200')})()"
  )))

  tool_count <- value("document.querySelectorAll('.aui-shiny-tool').length")
  browser$Page$reload()
  browser$Page$loadEventFired()
  chk("history reload restores the same tool count without duplicates", wait_for(sprintf(
    "document.querySelectorAll('.aui-shiny-tool').length===%d", tool_count
  )))
  chk("historical typed tool arguments remain renderable", wait_for(
    "!!document.querySelector('[data-arg-view=diff]') && !!document.querySelector('[data-arg-lang=python]')"
  ))

  chk("no browser console errors", length(console_errors) == 0, if (length(console_errors)) paste(utils::head(console_errors, 3), collapse = " | ") else "0 errors")
  cleanup()
  if (length(failures)) stop("verification failed: ", paste(failures, collapse = ", "))
  cat("TOOL_VIEWS_VERIFY_DONE\n")
}
main()
