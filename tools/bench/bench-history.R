# History hot paths on a synthetic transcript (tools/bench/gen-transcript.R).
# Runs against an installed (byte-compiled) shinyAssistantUI in `lib`.
#
#   Rscript tools/bench/bench-history.R <lib> <transcript.jsonl> [iterations] [out.rds]
args <- commandArgs(trailingOnly = TRUE)
lib <- args[[1]]
path <- args[[2]]
iterations <- if (length(args) > 2) as.integer(args[[3]]) else 3L
out <- if (length(args) > 3) args[[4]] else NULL
library(shinyAssistantUI, lib.loc = lib)
ns <- asNamespace("shinyAssistantUI")
f <- function(name) get(name, envir = ns)
cat("package:", format(packageVersion("shinyAssistantUI", lib.loc = lib)), "from", lib, "\n")
cat("transcript:", sprintf("%.1f MB", file.size(path) / 1024^2), "\n")

index <- f(".build_claude_history_index")(path, sdk_version = "bench")
indexed <- f(".claude_index_units")(index)
chain_ids <- indexed$chain_ids
raw_all <- f(".read_claude_index_entries")(index, chain_ids, character(),
                                           chain = indexed$chain, chain_ids = chain_ids)
first <- f(".claude_index_page")(index, traversal_id = "bench")
sidecar <- tempfile(fileext = ".rds")
f(".write_history_sidecar")(index, sidecar)
cat(sprintf("entries %d, chain %d, units %d, raw messages %d, page %d msgs\n",
            length(index$entries), length(indexed$chain), length(indexed$units),
            length(raw_all), length(first$messages)))

marks <- list(
  build_index = bench::mark(
    f(".build_claude_history_index")(path, sdk_version = "bench"),
    iterations = iterations, check = FALSE, filter_gc = FALSE),
  index_columns = bench::mark(
    f(".history_index_columns")(index$entries),
    iterations = 5L, check = FALSE, filter_gc = FALSE),
  index_units = bench::mark(
    f(".claude_index_units")(index), iterations = 5L, check = FALSE, filter_gc = FALSE),
  tail_messages = bench::mark(
    f(".claude_index_tail_messages")(index), iterations = 5L, check = FALSE, filter_gc = FALSE),
  page_first = bench::mark(
    f(".claude_index_page")(index, traversal_id = "bench"),
    iterations = 5L, check = FALSE, filter_gc = FALSE),
  page_older = bench::mark(
    f(".claude_index_page")(index, cursor = first$cursor, traversal_id = "bench"),
    iterations = 5L, check = FALSE, filter_gc = FALSE),
  msgs_to_thread_all = bench::mark(
    f(".claude_msgs_to_thread")(raw_all), iterations = 3L, check = FALSE, filter_gc = FALSE),
  read_sidecar = bench::mark(
    f(".read_history_sidecar")(sidecar), iterations = 3L, check = FALSE, filter_gc = FALSE)
)
table <- do.call(rbind, lapply(names(marks), function(name) {
  m <- marks[[name]]
  data.frame(step = name, median_s = as.numeric(m$median), mem_mb = as.numeric(m$mem_alloc) / 1024^2,
             n_gc = sum(m$n_gc), n_itr = m$n_itr)
}))
print(table, digits = 3, row.names = FALSE)
if (!is.null(out)) saveRDS(list(table = table, path_mb = file.size(path) / 1024^2), out)
