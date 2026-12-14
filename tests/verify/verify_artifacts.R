#!/usr/bin/env Rscript
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
source("tests/verify/ide_isolation.R")  # keep R children away from the user's RStudio
suppressMessages({ library(chromote); library(callr) })
PROJ <- aui_source_root(); PORT <- 8995
proc <- callr::r_bg(function(proj, port) {
  setwd(proj); suppressMessages(library(shiny))
  shiny::runApp("tests/verify/artifacts_app.R", host="127.0.0.1", port=port, launch.browser=FALSE)
}, args=list(proj=PROJ, port=PORT), stdout="/tmp/af.log", stderr="/tmp/af.err")
on.exit({ try(proc$kill(), silent=TRUE) }, add=TRUE)
`%||%` <- function(x,y) if (is.null(x)) y else x
Sys.sleep(9); if (!proc$is_alive()) { cat(readLines("/tmp/af.err"), sep="\n"); quit(status=1) }
b <- ChromoteSession$new()
errs <- c()
b$Runtime$enable()
b$Runtime$consoleAPICalled(callback_=function(m) if(identical(m$type,"error")) errs<<-c(errs, paste(sapply(m$args,function(a)a$value %||% a$description %||% ""),collapse=" ")))
b$Runtime$exceptionThrown(callback_=function(m) errs<<-c(errs, m$exceptionDetails$exception$description %||% "exception"))
b$Page$navigate(sprintf("http://127.0.0.1:%d/", PORT)); b$Page$loadEventFired(); Sys.sleep(4)
ev <- function(js) tryCatch(b$Runtime$evaluate(js)$result$value, error=function(e) NA)
chk <- function(n,c,d="") cat(sprintf("[%s] %-24s %s\n", if(isTRUE(c))"PASS" else "FAIL", n, d))
ev("document.querySelector('[contenteditable=true]').focus()"); Sys.sleep(0.5)
b$Input$insertText(text = "draft a plan")
Sys.sleep(0.5)
b$Input$dispatchKeyEvent(type="keyDown", key="Enter", code="Enter", windowsVirtualKeyCode=13L)
b$Input$dispatchKeyEvent(type="keyUp", key="Enter", code="Enter", windowsVirtualKeyCode=13L)
Sys.sleep(3)
chk("artifact_panel_opened", isTRUE(ev("!!document.querySelector('.aui-artifact-panel')")), "")
title <- ev("(function(){var t=document.querySelector('.aui-artifact-title');return t?t.innerText:'(none)'})()")
chk("artifact_title", identical(title, "Project Plan"), title)
body_has <- ev("(function(){var p=document.querySelector('.aui-artifact-panel');return p?/Phase 1|Deadline/.test(p.innerText):false})()")
chk("artifact_content_rendered", isTRUE(body_has), "")
# A3:markdown 真渲染 —— 有标题元素 + 列表项,且没有残留的裸 "# " 语法
md_heading <- ev("(function(){var p=document.querySelector('.aui-artifact-markdown');return p?!!p.querySelector('h1,h2,h3'):false})()")
md_list    <- ev("(function(){var p=document.querySelector('.aui-artifact-markdown');return p?!!p.querySelector('ul li'):false})()")
md_no_raw  <- ev("(function(){var p=document.querySelector('.aui-artifact-markdown');return p?p.innerText.indexOf('# Project')===-1:false})()")
chk("artifact_markdown_real_render", isTRUE(md_heading) && isTRUE(md_list) && isTRUE(md_no_raw), "heading+list, no raw '#'")
# 点关闭
ev("(function(){var b=document.querySelector('.aui-artifact-close');if(b){b.click();return true}return false})()")
Sys.sleep(1)
chk("artifact_panel_closed", !isTRUE(ev("!!document.querySelector('.aui-artifact-panel')")), "")
chk("no_console_errors", length(errs) == 0, if (length(errs)) paste(utils::head(errs,2),collapse=" | ") else "0 errors")
b$close(); proc$kill(); system("rm -f /tmp/af.log /tmp/af.err")
cat("DONE\n")
