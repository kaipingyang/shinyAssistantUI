# select-gates.R <repo> <base-sha> <sha> <gate-map.tsv> <core-list> <out-file>
# Picks the gates for `release-check.sh <ref> --changed`: the core set (smoke-gates.txt) plus the
# gates that gate-map.tsv lists for the files changed between <base-sha> and <sha>.
# Writes the gate list to <out-file>, or the single word ALL when a full check is needed
# (a row says ALL, or a changed file matches no row). Prints one line per changed file and why.
# Runs locally (git only, base R); reads the gate scripts from <sha>, not from the working tree.
args <- commandArgs(TRUE)
repo <- args[[1]]; base <- args[[2]]; sha <- args[[3]]
map_path <- args[[4]]; core_path <- args[[5]]; out <- args[[6]]

git <- function(...) {
  r <- suppressWarnings(system2("git", c("-C", shQuote(repo), ...), stdout = TRUE, stderr = FALSE))
  if (!is.null(attr(r, "status")) && attr(r, "status") != 0) stop("git failed: ", paste(c(...), collapse = " "))
  r
}
changed <- git("diff", "--name-only", "--no-renames", base, sha)
core <- readLines(core_path, warn = FALSE); core <- core[nzchar(core)]
present <- basename(git("ls-tree", "--name-only", sha, "tests/verify/"))
present <- present[grepl("^verify_.*\\.R$", present)]

map <- readLines(map_path, warn = FALSE)
map <- map[nzchar(map) & !startsWith(map, "#")]
map <- do.call(rbind, lapply(strsplit(map, "\t", fixed = TRUE), function(p) {
  if (length(p) != 2L) stop("gate-map.tsv: expected glob<TAB>gates, got: ", paste(p, collapse = " | "))
  data.frame(glob = p[[1]], gates = p[[2]], stringsAsFactors = FALSE)
}))
# glob2rx turns * into .*, so a * also crosses "/" (documented in gate-map.tsv).
map$re <- vapply(map$glob, utils::glob2rx, "", trim.head = FALSE)
listed <- setdiff(unique(unlist(strsplit(map$gates, " +"))), c("-", "ALL", ""))
unknown <- setdiff(listed, present)
if (length(unknown)) message("gate-map.tsv names gates that do not exist at ", substr(sha, 1, 7), ": ",
                             paste(unknown, collapse = " "))

# Gate scripts that name a file (by basename), read from <sha>.
gates_naming <- function(path) {
  r <- suppressWarnings(system2("git", c("-C", shQuote(repo), "grep", "-l", "-F", "-e", shQuote(basename(path)),
                                         sha, "--", "tests/verify/verify_*.R"), stdout = TRUE, stderr = FALSE))
  g <- basename(sub("^[^:]*:", "", r))
  intersect(g, present)
}
version_only <- function() {
  d <- git("diff", "--unified=0", base, sha, "--", "DESCRIPTION")
  d <- d[grepl("^[+-]", d) & !grepl("^(\\+\\+\\+|---) ", d)]
  length(d) > 0L && all(grepl("^[+-](Version|Date):", d))
}

sel <- character(); full <- FALSE; why <- character()
for (f in changed) {
  g <- NULL; reason <- NULL
  if (grepl("^tests/verify/verify_[^/]*\\.R$", f)) {
    g <- if (basename(f) %in% present) basename(f) else character(); reason <- "gate script"
  } else if (grepl("^(tests/verify|examples)/", f)) {
    g <- gates_naming(f)
    if (startsWith(f, "examples/") && "verify_examples.R" %in% present) g <- union(g, "verify_examples.R")
    reason <- "named by gate scripts"
  } else if (identical(f, "DESCRIPTION") && version_only()) {
    g <- intersect(c("verify_boot_and_version.R", "verify_package_reinstall.R"), present)
    reason <- "version bump only"
  } else {
    hit <- map[vapply(map$re, function(re) grepl(re, f), logical(1)), , drop = FALSE]
    if (!nrow(hit)) { full <- TRUE; reason <- "not in gate-map.tsv -> full" }
    else if (any(hit$gates == "ALL")) { full <- TRUE; reason <- paste0("ALL (", hit$glob[hit$gates == "ALL"][[1]], ")") }
    else {
      g <- setdiff(unique(unlist(strsplit(hit$gates, " +"))), c("-", ""))
      g <- intersect(g, present)
      reason <- paste(hit$glob, collapse = ", ")
    }
  }
  sel <- union(sel, g)
  why <- c(why, sprintf("%s\t%s\t%s", f, reason, if (length(g)) paste(g, collapse = " ") else "-"))
}
cat(sprintf("changed files %s..%s: %d\n", substr(base, 1, 7), substr(sha, 1, 7), length(changed)))
cat(paste0("  ", why), sep = "\n")
if (full) {
  writeLines("ALL", out)
  cat("selection: ALL (full check)\n")
} else {
  sel <- union(intersect(core, present), sel)
  writeLines(sort(sel), out)
  cat(sprintf("selection: %d gates (%d core + %d from changes)\n", length(sel),
              length(intersect(core, present)), length(setdiff(sel, core))))
}
