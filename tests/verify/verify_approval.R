#!/usr/bin/env Rscript
# Locate the source tree under test from this script's own path (see verify_root.R).
source(Filter(file.exists, file.path(c(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE))),
  file.path(Sys.getenv("AUI_SOURCE_ROOT"), "tests", "verify"), file.path("tests", "verify"), "."), "verify_root.R"))[[1L]])
setwd(aui_source_root())
suppressMessages({ library(chromote); library(callr) })
# OPT-009: stop and confirm every runner-owned descendant (app, callr supervisor,
# Chrome) on any exit, so the bounded runner no longer reports LEAK.
source(aui_source_root("tests", "verify", "ide_isolation.R"))
source(aui_source_root("tests", "verify", "owned_process_cleanup.R"))
register_owned_process_cleanup()
PORT <- 8933
proc <- callr::r_bg(function(port, root) {
  setwd(root)
  suppressMessages(library(shiny))
  shiny::runApp("tests/verify/approval_app.R", host = "127.0.0.1",
                port = port, launch.browser = FALSE)
}, args = list(port = PORT, root = aui_source_root()), stdout = "/tmp/appr.log", stderr = "/tmp/appr.err")
on.exit({ try(proc$kill(), silent = TRUE) }, add = TRUE)
Sys.sleep(9)
if (!proc$is_alive()) { cat(readLines("/tmp/appr.err"), sep="\n"); quit(status=1) }

b <- ChromoteSession$new()
b$Page$navigate(sprintf("http://127.0.0.1:%d/", PORT)); b$Page$loadEventFired()
Sys.sleep(4)
ev <- function(js) b$Runtime$evaluate(js)$result$value
chk <- function(name, cond, detail="") cat(sprintf("[%s] %-30s %s\n", if(isTRUE(cond))"PASS" else "FAIL", name, detail))

# 提交消息
ev("document.querySelector('[contenteditable=true]').focus()")
Sys.sleep(0.5)
b$Input$insertText(text = "delete the file")
Sys.sleep(0.6)
b$Input$dispatchKeyEvent(type="keyDown", key="Enter", code="Enter", windowsVirtualKeyCode=13L)
b$Input$dispatchKeyEvent(type="keyUp",   key="Enter", code="Enter", windowsVirtualKeyCode=13L)
Sys.sleep(3)

# 1) 审批卡片出现(awaiting approval)
txt1 <- ev("document.body.innerText")
chk("approval_card_shown", grepl("awaiting approval|delete_file", txt1), "")
# 审批按钮"Approve"存在(registry 迁移后为 Approve/Deny,非旧 Yes/No)
yes_exists <- ev("Array.from(document.querySelectorAll('button')).some(b=>/^\\s*Approve\\s*$/.test(b.innerText))")
chk("approve_button_present", yes_exists, "")

# 2) 点击 Approve 批准
clicked <- ev("(function(){var bs=Array.from(document.querySelectorAll('button'));var t=bs.find(b=>/^\\s*Approve\\s*$/.test(b.innerText));if(t){t.click();return true}return false})()")
chk("approve_clicked", clicked, "")
Sys.sleep(3)

# 3) 批准后 R 收到并回结果 + 后续文本
txt2 <- ev("document.body.innerText")
chk("approved_badge_or_result", grepl("Approved|File deleted successfully|Deletion approved", txt2), "")
chk("post_approval_reply", grepl("Deletion approved and completed", txt2), "")

b$close(); proc$kill()
invisible(.cleanup_runner_owned_descendants())
cat("DONE\n")
