# plan-gates.R <manifest.tsv> <src-dir> <out-dir> <mode: full|quick> <smoke-list> <jobs> <lanes-per-job>
# Splits the gates into lanes balanced by their last run time (longest first, into the least
# loaded lane). Lanes of one job share a pod, so gates with a fixed port only go to the first
# lane of each job (they could clash on the same port otherwise); others go anywhere.
args <- commandArgs(TRUE)
manifest_path <- args[[1]]; src <- args[[2]]; out <- args[[3]]; mode <- args[[4]]
smoke_path <- args[[5]]; jobs <- as.integer(args[[6]]); per_job <- as.integer(args[[7]])
dir.create(out, recursive = TRUE, showWarnings = FALSE)

m <- read.delim(manifest_path, stringsAsFactors = FALSE, quote = "")
present <- list.files(file.path(src, "tests", "verify"), pattern = "^verify_.*\\.R$")
new_gates <- setdiff(present, m$gate)
if (length(new_gates)) m <- rbind(m, data.frame(gate = new_gates, category = "run", last_secs = 90,
                                                note = "new gate, no timing yet", stringsAsFactors = FALSE))
m <- m[m$gate %in% present, ]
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

lanes <- expand.grid(lane = seq_len(per_job), job = seq_len(jobs))
lanes$id <- sprintf("g%d-%d", lanes$job, lanes$lane)
lanes$fixed_ok <- lanes$lane == 1L | per_job == 1L
lanes$load <- 0
run$lane <- NA_character_
for (i in seq_len(nrow(run))) {
  ok <- if (run$fixed_port[[i]]) lanes$fixed_ok else rep(TRUE, nrow(lanes))
  k <- which(ok)[which.min(lanes$load[ok])]
  run$lane[[i]] <- lanes$id[[k]]
  lanes$load[[k]] <- lanes$load[[k]] + run$last_secs[[i]]
}
for (id in lanes$id) writeLines(run$gate[run$lane == id], file.path(out, paste0("lane-", id, ".txt")))
skipped <- m[grepl("^skip", m$category), ]
plan <- rbind(run[, c("gate", "category", "last_secs", "fixed_port", "lane")],
              if (nrow(skipped)) data.frame(skipped[, c("gate", "category", "last_secs", "fixed_port")], lane = "skip"))
write.table(plan, file.path(out, "plan.tsv"), sep = "\t", quote = FALSE, row.names = FALSE)
cat(sprintf("planned %d gates (%d skipped) into %d lanes; estimated lane minutes: %s\n",
            nrow(run), nrow(skipped), nrow(lanes), paste(round(lanes$load / 60, 1), collapse = " / ")))
