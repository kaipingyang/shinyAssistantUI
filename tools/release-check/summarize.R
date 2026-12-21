# summarize.R <run-dir> [<baseline-run-dir>]: writes summary.md (Chinese), gates-results.tsv,
# gates-manifest.next.tsv (this run's timings) and state/overall (PASS / FAIL / INFRA) into the run
# directory. A gate that failed because Chrome never started is INFRA, not a gate failure.
args <- commandArgs(TRUE)
run <- args[[1]]; baseline <- if (length(args) > 1 && nzchar(args[[2]])) args[[2]] else NULL
rd <- function(...) { p <- file.path(run, ...); if (file.exists(p)) readLines(p, warn = FALSE) else character() }

read_results <- function(dir) {
  files <- list.files(dir, pattern = "^RESULTS\\.txt$", recursive = TRUE, full.names = TRUE)
  per_file <- lapply(files, function(f) { r <- readLines(f, warn = FALSE); r[grepl("\trc=", r)] })
  rows <- unlist(per_file)
  dirs <- rep(dirname(files), lengths(per_file))
  if (!length(rows)) return(data.frame(gate = character(), rc = integer(), secs = integer(),
                                       kind = character(), stringsAsFactors = FALSE))
  p <- strsplit(rows, "\t")
  out <- data.frame(gate = vapply(p, `[`, "", 1),
                    rc = as.integer(sub("rc=", "", vapply(p, `[`, "", 2))),
                    secs = as.integer(sub("secs=", "", vapply(p, `[`, "", 3))), stringsAsFactors = FALSE)
  out$kind <- ifelse(out$rc == 0, "pass",
                     ifelse(mapply(infra_log, file.path(dirs, paste0(out$gate, ".log"))), "infra", "fail"))
  out
}

# Chrome never came up: chromote could not start it or its debugging port never opened.
infra_re <- "Failed to start chrome|Chrome debugging port not open|Socket path too long|error_stop_port_search"
infra_log <- function(path) {
  if (!file.exists(path)) return(FALSE)
  any(grepl(infra_re, readLines(path, warn = FALSE), perl = TRUE))
}
plan <- if (file.exists(file.path(run, "plan", "plan.tsv"))) read.delim(file.path(run, "plan", "plan.tsv"), stringsAsFactors = FALSE) else
  data.frame(gate = character(), category = character(), lane = character(), stringsAsFactors = FALSE)
first_dirs <- list.dirs(file.path(run, "gates"), recursive = FALSE)
first <- do.call(rbind, lapply(first_dirs[!grepl("/rerun", first_dirs)], read_results))
rerun <- do.call(rbind, lapply(first_dirs[grepl("/rerun", first_dirs)], read_results))
if (is.null(first)) first <- read_results(tempfile())
if (is.null(rerun)) rerun <- read_results(tempfile())

res <- plan[, c("gate", "category", "lane")]
res$first_rc <- first$rc[match(res$gate, first$gate)]
res$first_secs <- first$secs[match(res$gate, first$gate)]
res$rerun_rc <- rerun$rc[match(res$gate, rerun$gate)]
res$first_kind <- first$kind[match(res$gate, first$gate)]
res$rerun_kind <- rerun$kind[match(res$gate, rerun$gate)]
# Any real failure wins; INFRA only when every failed attempt was Chrome not starting.
res$final <- mapply(function(lane, k1, k2) {
  if (identical(lane, "skip")) return("skip")
  if (is.na(k1)) return("not run")
  if (k1 == "pass") return("pass")
  if (!is.na(k2) && k2 == "pass") return("flaky (pass on rerun)")
  if (k1 == "fail" || (!is.na(k2) && k2 == "fail")) return("fail")
  "infra"
}, res$lane, res$first_kind, res$rerun_kind, USE.NAMES = FALSE)
write.table(res, file.path(run, "gates-results.tsv"), sep = "\t", quote = FALSE, row.names = FALSE, na = "")

# Next manifest: this run's time for every gate that ran.
man <- read.delim(file.path(run, "gates-manifest.tsv"), stringsAsFactors = FALSE, quote = "")
i <- match(man$gate, res$gate)
ran <- !is.na(i) & !is.na(res$first_secs[i])
man$last_secs[ran] <- res$first_secs[i[ran]]
# Gates that ran but are not in the manifest yet (new gates) get a row too.
extra <- res[!res$gate %in% man$gate & !is.na(res$first_secs), ]
if (nrow(extra)) man <- rbind(man, data.frame(gate = extra$gate, category = extra$category,
                                              last_secs = extra$first_secs, note = "", stringsAsFactors = FALSE))
man <- man[order(man$gate), ]
write.table(man, file.path(run, "gates-manifest.next.tsv"), sep = "\t", quote = FALSE, row.names = FALSE)

# R CMD check
chk <- list.files(file.path(run, "check"), pattern = "^00check\\.log$", recursive = TRUE, full.names = TRUE)
chk_lines <- if (length(chk)) readLines(chk[[1]], warn = FALSE) else character()
chk_items <- grep("\\.\\.\\. *(\\[.*\\] *)?(WARNING|NOTE|ERROR)$", chk_lines, value = TRUE)
chk_status <- grep("^Status:", chk_lines, value = TRUE)
rt_log <- rd("logs", "rtests.log")
js_log <- gsub("\033\\[[0-9;]*m", "", rd("logs", "jstests.log"))  # vitest colours its summary
rt <- grep("^RTESTS ", rt_log, value = TRUE)
rt_exit <- suppressWarnings(as.integer(sub("^RTESTS_EXIT ", "", grep("^RTESTS_EXIT ", rt_log, value = TRUE))))
rt_ok <- length(rt) == 1L && length(rt_exit) == 1L && rt_exit == 0L &&
  grepl(" failed 0 errors 0 ", paste0(rt, " "))
js <- grep("^ +(Test Files|Tests) ", js_log, value = TRUE)
js_exit <- suppressWarnings(as.integer(sub("^JSTESTS_EXIT ", "", grep("^JSTESTS_EXIT ", js_log, value = TRUE))))
js_ok <- length(js_exit) == 1L && js_exit == 0L
js_lines <- c(grep("^NODE_(OK|ERROR)", js_log, value = TRUE), js,
              if (!js_ok) c(sprintf("JS 测试失败（JSTESTS_EXIT %s）；末尾输出：",
                                    if (length(js_exit)) js_exit else "缺失"),
                            paste0("  ", substr(trimws(utils::tail(js_log[nzchar(trimws(js_log))], 6)), 1, 200))))
rt_lines <- c(rt, if (!rt_ok) sprintf("R 测试失败或未完成（RTESTS_EXIT %s）",
                                      if (length(rt_exit)) rt_exit else "缺失"),
              if (!rt_ok && length(rt)) paste0("  ", trimws(utils::tail(rt_log, -match(rt[[1]], rt_log)))))
chk_exit <- suppressWarnings(as.integer(sub("^CHECK_EXIT ", "", grep("^CHECK_EXIT ", rd("logs", "check.log"), value = TRUE))))
bc <- grep("^BUILD_CONSISTENT", rd("logs", "build-consistency.log"), value = TRUE)
timing <- rd("state", "timing.tsv")
userdiff <- rd("state", "user-diff.txt")

new_fail <- character()
if (!is.null(baseline) && file.exists(file.path(baseline, "gates-results.tsv"))) {
  b <- read.delim(file.path(baseline, "gates-results.tsv"), stringsAsFactors = FALSE)
  bad_now <- res$gate[res$final %in% c("fail", "not run")]
  ok_before <- b$gate[b$final %in% c("pass", "flaky (pass on rerun)")]
  new_fail <- intersect(bad_now, ok_before)
}

tab <- function(x) if (length(x)) paste0("- ", x) else "- （无）"
cnt <- table(factor(res$final, levels = c("pass", "flaky (pass on rerun)", "fail", "infra", "not run", "skip")))
mode <- paste(rd("state", "mode"), collapse = "")
prep_failed <- rd("state", "PREP_FAILED")
check_ok <- !identical(mode, "full") ||
  (length(chk_exit) == 1L && chk_exit == 0L && !any(grepl("ERROR", chk_status)))
unit_fail <- c(if (!rt_ok) "R 单元测试", if (!js_ok) "JS 单元测试", if (!check_ok) "R CMD check",
               if (length(prep_failed)) paste("准备失败：", prep_failed))
overall <- if (length(unit_fail) || cnt[["fail"]] > 0 || cnt[["not run"]] > 0) "FAIL" else
  if (cnt[["infra"]] > 0) "INFRA" else "PASS"
writeLines(overall, file.path(run, "state", "overall"))
fail_rows <- res[res$final == "fail", ]
fail_excerpt <- unlist(lapply(seq_len(nrow(fail_rows)), function(i) {
  g <- fail_rows$gate[[i]]
  logs <- list.files(file.path(run, "gates"), pattern = paste0("^", gsub(".", "\\.", g, fixed = TRUE), "\\.log$"),
                     recursive = TRUE, full.names = TRUE)
  if (!length(logs)) return(NULL)
  l <- readLines(logs[[length(logs)]], warn = FALSE)
  idx <- grep("^\\[FAIL\\]|^Error|^! ", l)
  idx <- sort(unique(pmin(c(idx, idx + 1L), length(l))))
  key <- l[idx]; key <- key[nzchar(trimws(key))]
  c(sprintf("**%s**（%s）", g, sub(paste0("^", run, "/"), "", logs[[length(logs)]])), "```",
    substr(utils::head(if (length(key)) key else utils::tail(l, 5), 10), 1, 300), "```")
}))
out <- c(
  sprintf("# 发布检查结果：%s", basename(run)), "",
  sprintf("提交：%s　模式：%s", paste(rd("state", "sha"), collapse = ""), mode), "",
  sprintf("**总体：%s**（PASS 全部通过；FAIL 有测试、检查或门禁失败；INFRA 只有 Chrome 起不来的门禁）", overall),
  if (length(unit_fail)) paste0("- 失败项：", paste(unit_fail, collapse = "、")), "",
  if (length(rd("state", "changed.txt"))) c("## 变更选择（--changed）", "```", rd("state", "changed.txt"), "```", ""),
  "## R CMD check --as-cran",
  if (length(chk_lines)) c(paste0("- ", chk_status), tab(chk_items)) else "- 未运行（quick 模式）或没有 00check.log",
  "", "## 单元测试", tab(c(rt_lines, js_lines)),
  if (length(bc)) c("", "## 构建一致性", tab(bc)),
  "", "## 门禁",
  sprintf("- 通过 %d，重跑后通过 %d，失败 %d，INFRA（Chrome 起不来）%d，未运行 %d，跳过 %d",
          cnt[["pass"]], cnt[["flaky (pass on rerun)"]], cnt[["fail"]], cnt[["infra"]],
          cnt[["not run"]], cnt[["skip"]]),
  "", "失败、INFRA 与重跑后通过的门禁：", "",
  "| 门禁 | 类别 | 首轮 | 重跑 | 结论 |", "|---|---|---|---|---|",
  with(res[res$final %in% c("fail", "infra", "flaky (pass on rerun)", "not run"), ],
       if (length(gate)) sprintf("| %s | %s | %s | %s | %s |", gate, category,
                                 ifelse(is.na(first_rc), "-", first_rc), ifelse(is.na(rerun_rc), "-", rerun_rc), final)
       else "| （无） | | | | |"),
  if (length(fail_excerpt)) c("", "### 失败门禁的关键输出", fail_excerpt),
  if (!is.null(baseline)) c("", sprintf("## 与基线对比（%s）", basename(baseline)), "新出现的失败：", tab(new_fail)),
  "", "## 用时", if (length(timing)) c("```", timing, "```") else "- 无",
  "", "## 你的真实目录（~/.shinyassistantui/logs/jobs、diagnostics）",
  if (length(userdiff)) c("运行期间出现的变化（门禁都在临时 HOME 里跑；这里的变化通常来自你自己开着的插件 Job）：", "```", userdiff, "```")
  else "- 运行前后没有变化",
  "", "明细：gates-results.tsv；各门禁日志在 gates/<批次>/<lane>/；下次的耗时清单在 gates-manifest.next.tsv。"
)
writeLines(out, file.path(run, "summary.md"))
cat("summary:", file.path(run, "summary.md"), "\n")
