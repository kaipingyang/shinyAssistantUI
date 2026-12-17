# Checks that two installed builds give identical history results for one
# transcript: index entries and columns, chain units, the tail, the first and
# an older page, and the full thread conversion.
#
#   Rscript tools/bench/compare-history.R <lib_before> <lib_after> <transcript.jsonl>
args <- commandArgs(trailingOnly = TRUE)
run <- function(lib, path) {
  callr::r(function(lib, path) {
    library(shinyAssistantUI, lib.loc = lib)
    ns <- asNamespace("shinyAssistantUI")
    f <- function(name) get(name, envir = ns)
    index <- f(".build_claude_history_index")(path, sdk_version = "bench")
    index$source$mtime <- NULL
    indexed <- f(".claude_index_units")(index)
    raw_all <- f(".read_claude_index_entries")(index, indexed$chain_ids, character(),
                                               chain = indexed$chain,
                                               chain_ids = indexed$chain_ids)
    first <- f(".claude_index_page")(index, traversal_id = "bench")
    older <- f(".claude_index_page")(index, cursor = first$cursor, traversal_id = "bench")
    list(entries = index$entries, columns = index$columns,
         slow_columns = f(".history_index_columns")(index$entries),
         units = indexed$unit_positions, raw = raw_all,
         tail = f(".claude_index_tail_messages")(index),
         tail_small = f(".claude_index_tail_messages")(index, max_bytes = 2e5, max_units = 7),
         tail_frac = f(".claude_index_tail_messages")(index, max_units = 2.5, max_page = 1e6),
         tail_wide = f(".claude_index_tail_messages")(index, max_bytes = Inf, max_units = 1e4,
                                                     max_page = 1e6),
         tail_cached = f(".claude_index_tail_messages")(index, cache = new.env()),
         first = first, older = older,
         thread = f(".claude_msgs_to_thread")(raw_all))
  }, list(lib, path))
}
before <- run(args[[1]], args[[3]])
after <- run(args[[2]], args[[3]])
ok <- TRUE
for (name in names(before)) {
  same <- identical(before[[name]], after[[name]])
  cat(sprintf("%-13s %s\n", name, if (same) "identical" else "DIFFERENT"))
  ok <- ok && same
}
if (!ok) quit(status = 1L)
