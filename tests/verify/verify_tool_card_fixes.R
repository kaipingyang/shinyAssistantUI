# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressPackageStartupMessages({ library(callr); library(chromote); library(jsonlite) })
# OPT-009: stop and confirm every runner-owned descendant (app, callr supervisor,
# Chrome) on any exit, so the bounded runner no longer reports LEAK.
source(aui_source_root("tests", "verify", "ide_isolation.R"))
source(aui_source_root("tests", "verify", "owned_process_cleanup.R"))
register_owned_process_cleanup()
`%||%` <- function(x, y) if (is.null(x)) y else x
project <- aui_source_root()
port <- 9596L
unlink(c("/tmp/aui-tcf.out", "/tmp/aui-tcf.err"))
failures <- character()
chk <- function(name, cond, detail = "") {
  ok <- isTRUE(cond); cat(sprintf("[%s] %-52s %s\n", if (ok) "PASS" else "FAIL", name, detail))
  if (!ok) failures <<- c(failures, name); invisible(ok)
}
app <- callr::r_bg(function(project, port) {
  setwd(project); suppressPackageStartupMessages(library(shiny))
  shiny::runApp("tests/verify/tool_card_fixes_app.R", host = "127.0.0.1", port = port, launch.browser = FALSE)
}, args = list(project = project, port = port), stdout = "/tmp/aui-tcf.out", stderr = "/tmp/aui-tcf.err")
on.exit(try(app$kill(), silent = TRUE), add = TRUE)
for (i in seq_len(100)) { if (!app$is_alive()) break; if (file.exists("/tmp/aui-tcf.err") && any(grepl("Listening on", readLines("/tmp/aui-tcf.err", warn = FALSE)))) break; Sys.sleep(0.25) }
if (!app$is_alive()) { cat(tail(readLines("/tmp/aui-tcf.err", warn = FALSE), 20), sep = "\n"); stop("boot failed") }

chromote::set_chrome_args(unique(c(chromote::default_chrome_args(), "--disable-dev-shm-usage", "--no-sandbox", "--disable-gpu")))
browser <- ChromoteSession$new(width = 720, height = 900)
on.exit({ try(browser$close(), silent = TRUE); try(browser$parent$get_browser()$get_process()$kill(), silent = TRUE) }, add = TRUE)
console_errors <- character()
browser$Runtime$enable()
browser$Runtime$consoleAPICalled(callback_ = function(m) if (identical(m$type, "error")) console_errors <<- c(console_errors, "err"))
browser$Runtime$exceptionThrown(callback_ = function(m) console_errors <<- c(console_errors, "exc"))
value <- function(s) { r <- browser$Runtime$evaluate(s, returnByValue = TRUE); if (!is.null(r$exceptionDetails)) stop(r$exceptionDetails$text); r$result$value }
wait_for <- function(s, t = 15, i = 0.05) { d <- Sys.time() + t; repeat { if (isTRUE(tryCatch(value(s), error = function(e) FALSE))) return(TRUE); if (Sys.time() >= d) return(FALSE); Sys.sleep(i) } }
click_sel <- function(sel) {
  j <- value(sprintf("(function(){const e=document.querySelector(%s);if(!e)return null;e.scrollIntoView({block:'nearest'});const r=e.getBoundingClientRect();const x=r.left+r.width/2,y=r.top+r.height/2;const h=document.elementFromPoint(x,y);return JSON.stringify({x,y,hit:!!h&&e.contains(h),what:h?(h.tagName+'.'+String(h.className).slice(0,60)+'['+(h.dataset?.slot||'')+']'):'none'})})()", jsonlite::toJSON(sel, auto_unbox = TRUE)))
  if (is.null(j)) return(FALSE); p <- fromJSON(j)
  if (!isTRUE(p$hit)) cat(sprintf("  click_sel(%s): point hits %s\n", sel, p$what))
  browser$Input$dispatchMouseEvent(type = "mousePressed", x = p$x, y = p$y, button = "left", clickCount = 1L)
  browser$Input$dispatchMouseEvent(type = "mouseReleased", x = p$x, y = p$y, button = "left", clickCount = 1L); TRUE
}
press_key <- function(key, code, vk) {
  browser$Input$dispatchKeyEvent(type = "keyDown", key = key, code = code, windowsVirtualKeyCode = vk)
  browser$Input$dispatchKeyEvent(type = "keyUp",   key = key, code = code, windowsVirtualKeyCode = vk)
}

browser$Page$navigate(sprintf("http://127.0.0.1:%d/", port)); browser$Page$loadEventFired()
chk("widget mounted", wait_for("!!document.querySelector('.aui-root')", 15))
click_sel(".aui-lexical-input[contenteditable='true']"); Sys.sleep(0.35)
browser$Input$insertText(text = "go"); Sys.sleep(0.25)
press_key("Enter", "Enter", 13L); Sys.sleep(0.3)

chk("diff view rendered", wait_for("!!document.querySelector('[data-arg-view=\"diff\"]')", 15))

# C: Edit 未设 defaultOpen 也自动展开(diff 内容可见,无需点开)
chk("Edit card is expanded by default (diff visible without click)",
    isTRUE(value("(function(){var e=document.querySelector('[data-arg-view=\"diff\"]');if(!e)return false;var r=e.getBoundingClientRect();return r.height>0 && r.width>0;})()")))

# D (0.5.8.9043): no separate path row; the full path is the file name's tooltip,
# and Open / Preview sit in the title row between the duration and the chevron.
card_js <- "document.querySelector('.aui-shiny-tool[data-tool-name=Edit]')"
chk("no separate path row (no .aui-tool-file-path)",
    isTRUE(value(sprintf("(()=>{const c=%s;return !!c&&!c.querySelector('.aui-tool-file-path')&&c.querySelectorAll('[data-open-file]').length===1})()", card_js))))
chk("file name's tooltip is the FULL path",
    isTRUE(value(sprintf("(()=>{const c=%s;const a=c?.querySelector('[data-slot=tool-fallback-args]');const o=c?.querySelector('[data-open-file]');return !!a&&!!o&&a.title===o.getAttribute('data-open-file')&&a.title.endsWith('/edit_target_demo.R')})()", card_js))),
    value(sprintf("%s?.querySelector('[data-slot=tool-fallback-args]')?.title||'<none>'", card_js)))
chk("Open and Preview are in the title row",
    wait_for(sprintf("(()=>{const r=%s?.querySelector('[data-slot=tool-fallback-header-row]');return !!r&&!!r.querySelector('[data-open-file]')&&!!r.querySelector('[data-slot=aui_file_preview_button]')})()", card_js), 15))
chk("Open keeps its aria-label",
    isTRUE(value(sprintf("(()=>{const o=%s?.querySelector('[data-open-file]');return o?.getAttribute('aria-label')==='Open '+o?.getAttribute('data-open-file')+' in RStudio'})()", card_js))))

# One-row check: trigger, name, buttons and chevron share the row's vertical centre,
# nothing overflows the row, and the buttons stay inside the card.
same_row_js <- sprintf("(()=>{const c=%s;const r=c?.querySelector('[data-slot=tool-fallback-header-row]');if(!r)return JSON.stringify({ok:false,why:'no row'});
const parts={trigger:r.querySelector('[data-slot=tool-fallback-trigger]'),name:r.querySelector('[data-slot=tool-fallback-args]'),open:r.querySelector('[data-open-file]'),eye:r.querySelector('[data-slot=aui_file_preview_button]'),chevron:r.querySelector('[data-slot=tool-fallback-chevron-trigger]')};
const rr=r.getBoundingClientRect(),cr=c.getBoundingClientRect();const mid=rr.top+rr.height/2;const out={};let ok=rr.height<=36&&r.scrollWidth<=r.clientWidth+1;
for(const [k,e] of Object.entries(parts)){if(!e){ok=false;out[k]='missing';continue}const b=e.getBoundingClientRect();const m=b.top+b.height/2;out[k]=[Math.round(b.left),Math.round(b.width),Math.round(m)];if(b.width<=0||Math.abs(m-mid)>4||b.right>cr.right+1)ok=false}
const o=parts.open.getBoundingClientRect(),d=r.querySelector('[data-slot=tool-fallback-duration]')?.getBoundingClientRect(),ch=parts.chevron.getBoundingClientRect();if(d&&!(d.right<=o.left&&o.right<=ch.left))ok=false;
return JSON.stringify({ok,vw:innerWidth,cardW:Math.round(cr.width),rowH:Math.round(rr.height),rowW:Math.round(rr.width),parts:out})})()", card_js)
shots <- Sys.getenv("AUI_SHOTS")
for (w in c(420L, 1200L)) {
  browser$Emulation$setDeviceMetricsOverride(width = w, height = 900L, deviceScaleFactor = 1, mobile = FALSE)
  Sys.sleep(0.6)
  res <- fromJSON(value(same_row_js))
  chk(sprintf("%d px: buttons on the same row as the title", w), isTRUE(res$ok),
      sprintf("vw=%s cardW=%s rowH=%s rowW=%s %s", res$vw, res$cardW, res$rowH, res$rowW, gsub("\"", "", toJSON(res$parts, auto_unbox = TRUE))))
  if (nzchar(shots)) {
    dir.create(shots, recursive = TRUE, showWarnings = FALSE)
    writeBin(jsonlite::base64_dec(browser$Page$captureScreenshot(format = "png")$data),
             file.path(shots, sprintf("tool-card-title-row-%dpx.png", w)))
  }
}
# Back to the starting 720 px (clearing the override left clicks outside the viewport).
browser$Emulation$setDeviceMetricsOverride(width = 720L, height = 900L, deviceScaleFactor = 1, mobile = FALSE); Sys.sleep(0.6)

# Buttons and the name do not toggle the card; the name and Open go through on_open_file.
expanded <- function() value(sprintf("%s?.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-expanded')", card_js))
opened_n <- function() length(strsplit(value("document.getElementById('opened')?.textContent||''"), "\n", fixed = TRUE)[[1]])
before_state <- expanded()
chk("click Open in RStudio", click_sel(".aui-shiny-tool[data-tool-name=Edit] [data-open-file]"))
chk("Open reached on_open_file", wait_for("(document.getElementById('opened')?.textContent||'').endsWith('/edit_target_demo.R')", 10))
chk("Open did not toggle the card", identical(expanded(), before_state), paste(before_state, "->", expanded()))
n1 <- opened_n()
# useOpeningFile ignores clicks while the first open is still "opening".
wait_for(sprintf("%s?.querySelector('[data-open-file]')?.dataset.fileOpenState==='idle'", card_js), 10)
chk("click the file name", click_sel(".aui-shiny-tool[data-tool-name=Edit] [data-slot=tool-fallback-args]"))
chk("file name opens the file like the old link", wait_for(sprintf("(document.getElementById('opened')?.textContent||'').split('\\n').length>%d", n1), 10),
    value(sprintf("JSON.stringify({opened:document.getElementById('opened')?.textContent,state:%s?.querySelector('[data-open-file]')?.dataset.fileOpenState,n1:%d})", card_js, n1)))
chk("file name did not toggle the card", identical(expanded(), before_state), paste(before_state, "->", expanded()))
# Click the tile: the trigger's centre is on the file name, which opens the file instead.
chk("the trigger still toggles", click_sel(".aui-shiny-tool[data-tool-name=Edit] [data-slot=tool-fallback-trigger] [data-slot=aui_tool_tile]") &&
      wait_for(sprintf("%s?.querySelector('[data-slot=tool-fallback-trigger]')?.getAttribute('aria-expanded')!==%s", card_js, toJSON(before_state, auto_unbox = TRUE)), 5))
click_sel(".aui-shiny-tool[data-tool-name=Edit] [data-slot=tool-fallback-trigger] [data-slot=aui_tool_tile]"); Sys.sleep(0.5)

# ③ 标题:显示文件名,不再 Edit(false)
chk("title shows file basename (not Edit(false))",
    isTRUE(value("(function(){var t=document.body.innerText||'';return t.includes('edit_target_demo.R') && !t.includes('Edit(false)');})()")),
    value("(document.body.innerText.match(/Edit\\([^)]*\\)/)||['<none>'])[0]"))

# ④ diff 行号:出现真实行号 4(而非从 1)
chk("diff gutter shows real line number 4 (not 1)",
    isTRUE(value("Array.from(document.querySelectorAll('[data-slot=\"diff-viewer-line-number\"]')).some(e => (e.textContent||'').trim()==='4')")),
    value("Array.from(document.querySelectorAll('[data-slot=\"diff-viewer-line-number\"]')).map(e=>(e.textContent||'').trim()).join(',')"))

# Last: the Files tab can cover the thread at this width.
chk("click Preview", click_sel(".aui-shiny-tool[data-tool-name=Edit] [data-slot=aui_file_preview_button]"))
chk("Preview opens the Files tab", wait_for("!!document.querySelector('[data-slot=aui_files_tab]')", 10),
    value("JSON.stringify({inspector:document.querySelector('[data-slot=aui_inspector]')?.dataset?.tab??null,tabs:[...document.querySelectorAll('[data-slot=aui_inspector] [role=tab]')].map(t=>t.textContent)})"))
chk("Preview did not toggle the card", identical(expanded(), before_state), paste(before_state, "->", expanded()))

chk("no browser console errors", length(console_errors) == 0, if (length(console_errors)) paste(utils::head(console_errors, 3), collapse = " | ") else "0 errors")
try(browser$close(), silent = TRUE); try(app$kill(), silent = TRUE)
invisible(.cleanup_runner_owned_descendants())
if (length(failures)) stop("verification failed: ", paste(failures, collapse = ", "))
cat("TOOL_CARD_FIXES_VERIFY_DONE\n")
