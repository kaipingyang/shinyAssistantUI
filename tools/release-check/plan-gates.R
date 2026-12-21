# plan-gates.R <manifest.tsv> <src-dir> <out-dir> <mode: full|quick> <smoke-list> <jobs> <lanes-per-job> [<timings-dir>]
# Splits the gates into lanes balanced by run time (longest first, into the least loaded lane).
# Times: the median of the recent full runs' first-round times (their gates-results.tsv, column
# first_secs; release-check.sh copies up to 3 into <timings-dir>), else the manifest's last_secs
# (90 s for a gate that is in neither).
# Lanes of one job share a pod, so gates with a fixed port only go to the first lane of each job
# (they could clash on the same port otherwise); others go anywhere. Lanes are tried pod by pod
# (g1-1, g2-1, ..., g1-2, ...), so the longest gates start on different pods, and the 4 longest
# plus the load-sensitive ones go to the pod holding the fewest of them (they slow each other
# down when two run side by side on one pod's 4 CPUs).
args <- commandArgs(TRUE)
manifest_path <- args[[1]]; src <- args[[2]]; out <- args[[3]]; mode <- args[[4]]
smoke_path <- args[[5]]; jobs <- as.integer(args[[6]]); per_job <- as.integer(args[[7]])
timings_dir <- if (length(args) >= 8L) args[[8]] else ""
dir.create(out, recursive = TRUE, showWarnings = FALSE)

m <- read.delim(manifest_path, stringsAsFactors = FALSE, quote = "")
present <- list.files(file.path(src, "tests", "verify"), pattern = "^verify_.*\\.R$")
new_gates <- setdiff(present, m$gate)
if (length(new_gates)) m <- rbind(m, data.frame(gate = new_gates, category = "run", last_secs = 90,
                                                note = "new gate, no timing yet", stringsAsFactors = FALSE))
m <- m[m$gate %in% present, ]
tfiles <- if (nzchar(timings_dir) && dir.exists(timings_dir)) list.files(timings_dir, pattern = "\\.tsv$", full.names = TRUE) else character()
timed <- 0L
if (length(tfiles)) {
  t <- do.call(rbind, lapply(tfiles, function(f) {
    x <- tryCatch(read.delim(f, stringsAsFactors = FALSE, quote = ""), error = function(e) NULL)
    if (!is.null(x) && "first_secs" %in% names(x)) names(x)[names(x) == "first_secs"] <- "last_secs"
    if (is.null(x) || !all(c("gate", "last_secs") %in% names(x))) return(NULL)
    x <- x[, c("gate", "last_secs")]
    x$last_secs <- suppressWarnings(as.numeric(x$last_secs))
    x
  }))
  if (!is.null(t)) {
    t <- t[is.finite(t$last_secs) & t$last_secs > 0, ]
    med <- tapply(t$last_secs, t$gate, stats::median)
    hit <- m$gate %in% names(med)
    m$last_secs[hit] <- as.numeric(med[m$gate[hit]])
    timed <- sum(hit)
  }
}
if (identical(mode, "quick")) {
  smoke <- readLines(smoke_path); smoke <- smoke[nzchar(smoke)]
  m <- m[m$gate %in% smoke, ]
}
fixed_re <- "port *= *[0-9]{4,5}L?\\b|PORT *<- *[0-9]{4,5}"
m$fixed_port <- vapply(m$gate, function(g) {
  any(grepl(fixed_re, readLines(file.path(src, "tests", "verify", g), warn = FALSE), perl = TRUE))
}, logical(1))
# Gates that load the main checkout's .Renviron (real model credentials) are skipped unless the
# run was started with --allow-renviron (state/allow-renviron).
renviron_re <- 'readRenviron\\(file\\.path\\(\\s*(PROJ|proj)\\b|file\\.path\\(PROJ, *"\\.Renviron"\\)'
if (!file.exists(file.path(dirname(out), "state", "allow-renviron"))) {
  reads <- vapply(m$gate, function(g) {
    any(grepl(renviron_re, readLines(file.path(src, "tests", "verify", g), warn = FALSE), perl = TRUE))
  }, logical(1))
  m$category[reads & !grepl("^skip", m$category)] <- "skip-reads-renviron"
}
run <- m[!grepl("^skip", m$category), ]
run <- run[order(-run$last_secs), ]

# job varies fastest: ties go to a new pod before a second lane of the same pod.
lanes <- expand.grid(job = seq_len(jobs), lane = seq_len(per_job))
lanes$id <- sprintf("g%d-%d", lanes$job, lanes$lane)
lanes$fixed_ok <- lanes$lane == 1L | per_job == 1L
lanes$load <- 0
run$lane <- NA_character_
run$spread <- seq_len(nrow(run)) <= 4L | run$category == "load-sensitive"
pod_spread <- integer(jobs)
for (i in seq_len(nrow(run))) {
  ok <- if (run$fixed_port[[i]]) lanes$fixed_ok else rep(TRUE, nrow(lanes))
  if (run$spread[[i]] && jobs > 1L) {
    n <- pod_spread[lanes$job]
    ok <- ok & n == min(n[ok])
  }
  k <- which(ok)[which.min(lanes$load[ok])]
  run$lane[[i]] <- lanes$id[[k]]
  lanes$load[[k]] <- lanes$load[[k]] + run$last_secs[[i]]
  if (run$spread[[i]]) pod_spread[[lanes$job[[k]]]] <- pod_spread[[lanes$job[[k]]]] + 1L
}
for (id in lanes$id) writeLines(run$gate[run$lane == id], file.path(out, paste0("lane-", id, ".txt")))
skipped <- m[grepl("^skip", m$category), ]
plan <- rbind(run[, c("gate", "category", "last_secs", "fixed_port", "lane")],
              if (nrow(skipped)) data.frame(skipped[, c("gate", "category", "last_secs", "fixed_port")], lane = "skip"))
write.table(plan, file.path(out, "plan.tsv"), sep = "\t", quote = FALSE, row.names = FALSE)
cat(sprintf("planned %d gates (%d skipped) into %d lanes; times from %d run(s) for %d gates; estimated lane minutes: %s\n",
            nrow(run), nrow(skipped), nrow(lanes), length(tfiles), timed,
            paste(sprintf("%s %.1f", lanes$id, lanes$load / 60), collapse = " / ")))
