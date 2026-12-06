# Plan 208: a chat created in the page keeps its local thread id (`t_...`) while
# the catalog lists the same conversation by its session id. The session map
# (thread id -> session id) is the link; the catalog carries the local ids of each
# session so the browser shows one row, and archive/delete by a local id act on
# the session it maps to.

# list(<session id> = c(<local ids>)) from a session map; self entries are skipped.
.claude_session_aliases <- function(session_map) {
  if (!length(session_map) || is.null(names(session_map))) return(list())
  out <- list()
  for (key in names(session_map)) {
    value <- session_map[[key]]
    if (!is.character(value) || length(value) != 1L || is.na(value) || !nzchar(value)) next
    if (!nzchar(key) || identical(key, value)) next
    out[[value]] <- unique(c(out[[value]], key))
  }
  out
}

# Attach `aliases` (a JSON array) to catalog entries. A session archived under one
# of its local ids (stored before Plan 208) stays archived.
.addin_attach_session_aliases <- function(sessions, aliases, archived_ids_for = NULL) {
  if (!length(aliases) || !length(sessions)) return(sessions)
  lapply(sessions, function(s) {
    a <- aliases[[s$id %||% ""]]
    if (!length(a)) return(s)
    s$aliases <- as.list(unname(a))
    if (is.function(archived_ids_for) && !isTRUE(s$archived)) {
      ids <- tryCatch(archived_ids_for(s$project %||% NULL), error = function(e) character())
      if (any(a %in% ids)) s$archived <- TRUE
    }
    s
  })
}

# The session a thread id maps to; the id itself when unmapped.
.claude_resolve_session_id <- function(session_map_path, id) {
  if (is.null(session_map_path) || !is.character(id) || length(id) != 1L) return(id)
  mapped <- .read_claude_session_map(session_map_path)[[id]]
  if (is.character(mapped) && length(mapped) == 1L && !is.na(mapped) && nzchar(mapped)) mapped else id
}

.claude_archive_session <- function(archived_path, session_map_path, project, id, archived) {
  session_id <- .claude_resolve_session_id(session_map_path, id)
  .toggle_archived_id(archived_path, project, session_id, archived)
  if (!isTRUE(archived) && !identical(session_id, id)) {
    .toggle_archived_id(archived_path, project, id, FALSE)
  }
  invisible(session_id)
}
