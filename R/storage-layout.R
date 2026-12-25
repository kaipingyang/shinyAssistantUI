# Plan 176: one parent folder for everything the addins persist in HOME.
#
#   ~/.shinyassistantui/          (override: SHINYASSISTANTUI_HOME)
#     layout.json                 written last, `complete = true` switches layouts
#     shared/   settings.json backend.json run_r_output_review.json
#               projects.rds recent_dirs.rds follow_files.rds
#     claude/   settings.json session_map.rds tool_decisions.rds tool_metadata.rds archived.rds
#     kiro/     settings.json archived.rds cli-update.json
#     logs/     jobs/<backend>-<mode>-*.log, storage-events.log
#     diagnostics/
#     cache/    history-index/ workspace-index/ workspace_cache.rds job-startup/
#
# Every read/write site asks `.aui_storage_path(key, backend)`. Until
# `layout.json` says complete the old locations (`~/.claude_addin/...`) are
# returned, so versions without the resolver (other library channels) and this
# version agree. Migration runs in the background after the app is up
# (`.aui_storage_start_background()`), one small item per `later` tick.
#
# Safe switch point: a process that builds the addin app pins the layout it saw
# at startup (`.aui_storage_pin()`), so it keeps one set of paths for its whole
# life even when its own background migration completes. The next launch uses
# the new layout; the startup drift guard copies anything the old-pinned
# session (or an old version) wrote to the old files after migration.

.aui_storage_env <- new.env(parent = emptyenv())
.aui_storage_env$pins <- list()
.aui_storage_env$layout_cache <- list()

.aui_storage_backends <- c("claude", "kiro")

# Migrated items, in order. Caches, diagnostics and logs are not migrated.
.aui_migration_items <- c(
  "settings", "backend", "run_r_review", "projects", "recent_dirs",
  "follow_files", "session_map", "tool_decisions", "tool_metadata", "archived"
)

# old: file name under ~/.claude_addin; new: path under the parent folder.
# merge: how drift between old and new copies is reconciled.
.aui_storage_spec <- function() list(
  settings        = list(old = "addin_settings.json", new = "shared/settings.json", merge = "settings"),
  backend         = list(old = "backend.json", new = "shared/backend.json", merge = "new_wins"),
  run_r_review    = list(old = "run_r_output_review.json",
                         new = "shared/run_r_output_review.json", merge = "new_wins"),
  projects        = list(old = "projects.rds", new = "shared/projects.rds",
                         merge = "union_vector", rds = TRUE),
  recent_dirs     = list(old = "recent_dirs.rds", new = "shared/recent_dirs.rds",
                         merge = "union_recent", rds = TRUE),
  follow_files    = list(old = "follow_files.rds", new = "shared/follow_files.rds",
                         merge = "new_wins", rds = TRUE),
  session_map     = list(old = "session_map.rds", new = "claude/session_map.rds",
                         merge = "union_map", rds = TRUE),
  tool_decisions  = list(old = "tool_decisions.rds", new = "claude/tool_decisions.rds",
                         merge = "union_map", rds = TRUE),
  tool_metadata   = list(old = "tool_metadata.rds", new = "claude/tool_metadata.rds",
                         merge = "union_map", rds = TRUE),
  archived        = list(old = "archived.rds", new = "%s/archived.rds", merge = "archived",
                         rds = TRUE, per_backend = TRUE),
  workspace_cache = list(old = "workspace_cache.rds", new = "cache/workspace_cache.rds"),
  # 0.5.8.9025: one @mention index file per project (replaces workspace_cache).
  workspace_index = list(old = NA_character_, new = "cache/workspace-index", new_only = TRUE),
  history_index   = list(old = NA_character_, new = "cache/history-index"),
  diagnostics     = list(old = "diagnostics", new = "diagnostics"),
  job_startup     = list(old = "job-startup", new = "cache/job-startup"),
  # New-only keys: nothing older knows them, so they always live in the new folder.
  logs            = list(old = NA_character_, new = "logs/jobs", new_only = TRUE),
  storage_events  = list(old = NA_character_, new = "logs/storage-events.log", new_only = TRUE),
  kiro_settings   = list(old = NA_character_, new = "kiro/settings.json", new_only = TRUE),
  # OPT-022: daily `kiro-cli update --check` result and the "Later" version.
  kiro_cli_update = list(old = NA_character_, new = "kiro/cli-update.json", new_only = TRUE),
  # 0.5.9.9014: converted documents for the Files tab (PDF, page PNGs, HTML).
  document_cache  = list(old = NA_character_, new = "cache/documents", new_only = TRUE),
  # 0.5.9.9016: folders whose HTML preview runs without the sandbox.
  html_trust      = list(old = NA_character_, new = "shared/html-trusted.json", new_only = TRUE)
)

# ── context / resolver ────────────────────────────────────────────────────────
.aui_storage_ctx <- function(home = NULL) {
  # A `home` equal to $HOME is the default home (many callers pass
  # Sys.getenv("HOME") explicitly); only a different home ignores the override.
  current <- Sys.getenv("HOME", unset = "~")
  explicit <- !is.null(home) && !identical(as.character(home)[[1L]], current)
  home <- if (explicit) as.character(home)[[1L]] else current
  root <- file.path(home, ".shinyassistantui")
  old <- .claude_addin_dir(home)
  if (!explicit) {
    override <- Sys.getenv("SHINYASSISTANTUI_HOME", unset = "")
    if (nzchar(override)) {
      root <- override
      # Plan 195: the legacy folder belongs to the same home as the root. A root
      # outside HOME (tests, gates) must never read or annotate the real
      # ~/.claude_addin; it gets a private, normally absent legacy folder.
      if (!.aui_path_within(root, home)) old <- file.path(root, ".legacy-claude_addin")
    }
  }
  # `override`: the root is not this home's default folder (9049, see
  # .aui_layout_effective()).
  override <- !identical(.aui_path_norm(root), .aui_path_norm(file.path(home, ".shinyassistantui")))
  list(home = home, root = root, old = old, override = override)
}

.aui_path_norm <- function(p) sub("/+$", "", normalizePath(path.expand(p), winslash = "/", mustWork = FALSE))

.aui_path_within <- function(path, parent) {
  norm <- function(p) sub("/+$", "", normalizePath(path.expand(p), winslash = "/", mustWork = FALSE))
  child <- norm(path); base <- norm(parent)
  identical(child, base) || startsWith(child, paste0(base, "/"))
}

.aui_storage_root <- function(home = NULL) .aui_storage_ctx(home)$root

.aui_storage_backend <- function(backend = NULL) {
  backend <- as.character(backend %||% "claude")[[1L]]
  if (!backend %in% .aui_storage_backends) stop("Unknown storage backend: ", backend, call. = FALSE)
  backend
}

.aui_storage_new_path <- function(key, ctx, backend = NULL) {
  spec <- .aui_storage_spec()[[key]]
  if (is.null(spec)) stop("Unknown storage key: ", key, call. = FALSE)
  relative <- if (isTRUE(spec$per_backend)) sprintf(spec$new, .aui_storage_backend(backend)) else spec$new
  file.path(ctx$root, relative)
}

.aui_storage_old_path <- function(key, ctx) {
  spec <- .aui_storage_spec()[[key]]
  if (is.null(spec)) stop("Unknown storage key: ", key, call. = FALSE)
  if (identical(key, "history_index"))
    return(file.path(tools::R_user_dir("shinyAssistantUI", which = "cache"), "history-index"))
  if (is.na(spec$old)) return(NA_character_)
  file.path(ctx$old, spec$old)
}

#' Resolve where one piece of addin state lives (Plan 176)
#' @noRd
.aui_storage_path <- function(key, backend = NULL, home = NULL) {
  ctx <- .aui_storage_ctx(home)
  spec <- .aui_storage_spec()[[key]]
  if (is.null(spec)) stop("Unknown storage key: ", key, call. = FALSE)
  if (isTRUE(spec$per_backend)) backend <- .aui_storage_backend(backend)
  if (isTRUE(spec$new_only) || .aui_layout_complete_ctx(ctx))
    return(.aui_storage_new_path(key, ctx, backend))
  .aui_storage_old_path(key, ctx)
}

.aui_layout_path <- function(ctx) file.path(ctx$root, "layout.json")
.aui_migration_state_path <- function(ctx) file.path(ctx$root, ".migration-state.json")

.aui_read_json <- function(path) {
  if (!file.exists(path)) return(NULL)
  tryCatch(jsonlite::fromJSON(path, simplifyVector = FALSE), error = function(e) NULL)
}

.aui_layout_read <- function(ctx) {
  value <- .aui_read_json(.aui_layout_path(ctx))
  if (is.list(value) && identical(as.integer(value$schema %||% NA), 1L)) value else NULL
}

# On-disk truth, cached by the file's size + mtime (cheap for unpinned callers
# such as the main RStudio session that launches Jobs).
.aui_layout_complete_on_disk <- function(ctx) {
  path <- .aui_layout_path(ctx)
  info <- suppressWarnings(file.info(path, extra_cols = FALSE))
  if (is.na(info$size[[1L]])) return(FALSE)
  stamp <- paste(info$size[[1L]], as.numeric(info$mtime[[1L]]))
  cached <- .aui_storage_env$layout_cache[[ctx$root]]
  if (is.list(cached) && identical(cached$stamp, stamp)) return(cached$complete)
  layout <- .aui_layout_read(ctx)
  complete <- is.list(layout) && isTRUE(layout$complete)
  .aui_storage_env$layout_cache[[ctx$root]] <- list(stamp = stamp, complete = complete)
  complete
}

.aui_layout_complete_ctx <- function(ctx) {
  pinned <- .aui_storage_env$pins[[ctx$root]]
  if (is.logical(pinned) && length(pinned) == 1L) return(pinned)
  .aui_layout_effective(ctx)
}

# Plan 195: with no legacy folder there is nothing to migrate or to share with
# older versions, so a fresh install uses the new layout from its first launch
# (and never creates ~/.claude_addin). The background migration still writes
# layout.json, so a legacy folder created later by an old version cannot flip
# the layout back.
#
# 0.5.8.9049: a SHINYASSISTANTUI_HOME under HOME (not the default root) next to a
# legacy folder that carries MIGRATED.txt also starts on the new layout. That
# folder's data was already copied to another root, so there is nothing to share
# with it; before, diagnostics and the rest kept landing in ~/.claude_addin. The
# default root is unchanged: there layout.json alone decides.
.aui_layout_effective <- function(ctx) {
  .aui_layout_complete_on_disk(ctx) || !dir.exists(ctx$old) || .aui_legacy_migrated_elsewhere(ctx)
}

.aui_legacy_migrated_elsewhere <- function(ctx) {
  isTRUE(ctx$override) && file.exists(file.path(ctx$old, "MIGRATED.txt"))
}

.aui_layout_complete <- function(home = NULL) .aui_layout_complete_ctx(.aui_storage_ctx(home))

# Pin the layout for this process (the addin app process). See header comment.
.aui_storage_pin <- function(home = NULL) {
  ctx <- .aui_storage_ctx(home)
  value <- .aui_layout_effective(ctx)
  .aui_storage_env$pins[[ctx$root]] <- value
  invisible(value)
}
.aui_storage_unpin <- function(home = NULL) {
  .aui_storage_env$pins[[.aui_storage_ctx(home)$root]] <- NULL
  invisible(TRUE)
}
.aui_storage_reset <- function() {
  .aui_storage_env$pins <- list()
  .aui_storage_env$layout_cache <- list()
  invisible(TRUE)
}

# ── byte helpers ──────────────────────────────────────────────────────────────
.aui_read_bytes <- function(path) {
  size <- suppressWarnings(file.size(path))
  if (is.na(size)) return(NULL)
  tryCatch({
    con <- file(path, "rb"); on.exit(close(con), add = TRUE)
    readBin(con, "raw", n = max(size, 0))
  }, error = function(e) NULL)
}

.aui_hash_bytes <- function(bytes) {
  if (is.null(bytes)) return(NA_character_)
  value <- tryCatch(.native_sha256(bytes), error = function(e) NULL)
  if (!is.null(value)) return(value)
  temporary <- tempfile("aui-hash-")
  on.exit(unlink(temporary), add = TRUE)
  writeBin(bytes, temporary)
  paste0("md5:", unname(tools::md5sum(temporary)))
}

.aui_hash_file <- function(path) {
  if (is.na(path) || !file.exists(path)) return(NA_character_)
  .aui_hash_bytes(.aui_read_bytes(path))
}

.aui_rds_bytes <- function(value) {
  temporary <- tempfile("aui-rds-")
  on.exit(unlink(temporary), add = TRUE)
  saveRDS(value, temporary)
  .aui_read_bytes(temporary)
}

.aui_read_rds <- function(path) {
  if (is.na(path) || !file.exists(path)) return(NULL)
  tryCatch(readRDS(path), error = function(e) NULL)
}

.aui_write_json_atomic <- function(value, path) {
  dir.create(dirname(path), recursive = TRUE, mode = "0700", showWarnings = FALSE)
  text <- as.character(jsonlite::toJSON(value, auto_unbox = TRUE, pretty = TRUE,
                                        null = "null", na = "null", digits = NA))
  temporary <- paste0(path, ".tmp-", Sys.getpid(), "-", sample.int(.Machine$integer.max, 1L))
  on.exit(unlink(temporary), add = TRUE)
  writeLines(text, temporary, useBytes = TRUE)
  if (!file.rename(temporary, path)) stop("Could not write ", basename(path), call. = FALSE)
  invisible(TRUE)
}

# copy -> temp -> sha256 verify (+ readRDS / validator) -> rename.
# overwrite = FALSE never replaces an existing target (hard link is atomic
# create-if-absent); returns "written" or "exists".
.aui_write_verified <- function(bytes, target, rds = FALSE, validate = NULL,
                                overwrite = FALSE) {
  directory <- dirname(target)
  if (!dir.exists(directory) &&
      !dir.create(directory, recursive = TRUE, mode = "0700", showWarnings = FALSE))
    stop("Could not create ", directory, call. = FALSE)
  temporary <- file.path(directory, paste0(
    ".", basename(target), ".migrate-", Sys.getpid(), "-", sample.int(.Machine$integer.max, 1L)
  ))
  on.exit(unlink(temporary), add = TRUE)
  con <- file(temporary, "wb")
  ok <- tryCatch({ writeBin(bytes, con); TRUE }, error = function(e) FALSE)
  close(con)
  if (!ok) stop("Could not write ", basename(target), call. = FALSE)
  if (!identical(.aui_hash_file(temporary), .aui_hash_bytes(bytes)))
    stop("Checksum mismatch for ", basename(target), call. = FALSE)
  if (isTRUE(rds) && is.null(tryCatch({ readRDS(temporary); TRUE }, error = function(e) NULL)))
    stop(structure(class = c("aui_unreadable_rds", "error", "condition"),
                   list(message = paste("Unreadable copy of", basename(target)), call = NULL)))
  if (is.function(validate) && !isTRUE(validate(temporary)))
    stop("Invalid copy of ", basename(target), call. = FALSE)
  if (isTRUE(overwrite)) {
    if (!file.rename(temporary, target)) stop("Could not replace ", basename(target), call. = FALSE)
    return("written")
  }
  if (file.exists(target)) return("exists")
  linked <- suppressWarnings(tryCatch(file.link(temporary, target), error = function(e) FALSE))
  if (isTRUE(linked)) return("written")
  if (file.exists(target)) return("exists")
  if (!file.rename(temporary, target)) stop("Could not create ", basename(target), call. = FALSE)
  "written"
}

# ── merge rules (drift and old+new) ──────────────────────────────────────────
.aui_named_list <- function(value) {
  if (!is.list(value)) return(list())
  keys <- names(value)
  if (is.null(keys)) return(list())
  value[!is.na(keys) & nzchar(keys)]
}

.aui_merge_value <- function(kind, new, old) {
  switch(kind,
    union_map = {
      new <- .aui_named_list(new); old <- .aui_named_list(old)
      for (key in setdiff(names(old), names(new))) new[[key]] <- old[[key]]
      new
    },
    union_vector = unique(c(
      if (is.character(new)) new else character(0),
      if (is.character(old)) old else character(0)
    )),
    union_recent = utils::head(unique(c(
      if (is.character(new)) new else character(0),
      if (is.character(old)) old else character(0)
    )), 8L),
    archived = {
      new <- .aui_named_list(new); old <- .aui_named_list(old)
      for (key in names(old)) {
        new[[key]] <- unique(c(as.character(new[[key]] %||% character(0)),
                               as.character(old[[key]] %||% character(0))))
      }
      new
    },
    new
  )
}

# ── Kiro / Claude archive split ──────────────────────────────────────────────
# archived.rds held ids of both backends. A Kiro id is one with a Kiro session
# header (`<kiro sessions root>/<id>.json`); every other id stays with Claude.
.aui_kiro_known_session_ids <- function() {
  root <- tryCatch(.kiro_sessions_root(), error = function(e) NULL)
  if (!is.character(root) || !dir.exists(root)) return(character(0))
  sub("\\.json$", "", list.files(root, pattern = "\\.json$", all.files = FALSE))
}

.aui_split_archived <- function(store, kiro_ids = .aui_kiro_known_session_ids()) {
  store <- .aui_named_list(store)
  claude <- list(); kiro <- list()
  for (key in names(store)) {
    ids <- unique(as.character(store[[key]] %||% character(0)))
    claude[[key]] <- setdiff(ids, kiro_ids)
    kiro_part <- intersect(ids, kiro_ids)
    if (length(kiro_part)) kiro[[key]] <- kiro_part
  }
  list(claude = claude, kiro = kiro)
}

# ── settings split ───────────────────────────────────────────────────────────
.aui_settings_split_objects <- function(object) {
  revisions <- .addin_settings_revision_map(object$`_settingsV2`)
  if (is.null(revisions)) return(NULL)
  fields <- .addin_settings_fields()
  claude_fields <- intersect(fields, .addin_settings_claude_fields())
  shared_fields <- setdiff(fields, claude_fields)
  keys <- setdiff(names(object), "_settingsV2")
  shared <- object[setdiff(keys, claude_fields)]
  claude <- object[intersect(keys, claude_fields)]
  if (!length(shared)) shared <- setNames(list(), character(0))
  if (!length(claude)) claude <- setNames(list(), character(0))
  shared$`_settingsV2` <- list(version = 2L, revisions = revisions[shared_fields])
  claude$`_settingsV2` <- list(version = 2L, revisions = revisions[claude_fields])
  list(shared = shared, claude = claude)
}

.aui_settings_targets <- function(ctx) list(
  shared = file.path(ctx$root, "shared", "settings.json"),
  claude = file.path(ctx$root, "claude", "settings.json")
)

# ── per-item fingerprints ─────────────────────────────────────────────────────
.aui_item_targets <- function(key, ctx) {
  if (identical(key, "settings")) return(unname(unlist(.aui_settings_targets(ctx))))
  if (identical(key, "archived"))
    return(vapply(.aui_storage_backends, function(b) .aui_storage_new_path(key, ctx, b), ""))
  .aui_storage_new_path(key, ctx)
}

.aui_item_dst_hash <- function(key, ctx) {
  targets <- .aui_item_targets(key, ctx)
  if (!any(file.exists(targets))) return(NA_character_)
  if (length(targets) == 1L) return(.aui_hash_file(targets))
  bytes <- do.call(c, lapply(targets, function(path)
    c(.aui_read_bytes(path) %||% raw(0), as.raw(0L))))
  .aui_hash_bytes(bytes)
}

.aui_source_record <- function(path, bytes = NULL) {
  info <- suppressWarnings(file.info(path, extra_cols = FALSE))
  if (is.na(info$size[[1L]])) return(list(srcSha = NA_character_, srcSize = NA_real_, srcMtime = NA_real_))
  list(srcSha = .aui_hash_bytes(bytes %||% .aui_read_bytes(path)),
       srcSize = as.numeric(info$size[[1L]]),
       srcMtime = as.numeric(info$mtime[[1L]]))
}

# ── one item ─────────────────────────────────────────────────────────────────
# mode: "migrate"  — first copy; existing targets are never replaced (map-like
#                    targets are union-merged, keeping everything already there)
#       "old_wins" — drift where only the old copy changed: replace from old
#       "merge"    — drift where both changed: union map-like, others keep new
.aui_migrate_item <- function(key, ctx, mode = c("migrate", "old_wins", "merge")) {
  mode <- match.arg(mode)
  spec <- .aui_storage_spec()[[key]]
  source <- .aui_storage_old_path(key, ctx)
  if (!file.exists(source)) return(c(list(status = "absent"), .aui_source_record(source)))
  bytes <- .aui_read_bytes(source)
  if (is.null(bytes)) stop("Could not read ", basename(source), call. = FALSE)
  record <- .aui_source_record(source, bytes)
  status <- switch(spec$merge,
    settings = .aui_migrate_settings(bytes, source, ctx, mode),
    archived = .aui_migrate_archived(source, ctx, mode),
    .aui_migrate_file(key, spec, bytes, source, ctx, mode)
  )
  c(list(status = status), record)
}

.aui_migrate_file <- function(key, spec, bytes, source, ctx, mode) {
  target <- .aui_storage_new_path(key, ctx)
  rds <- isTRUE(spec$rds)
  # The verified copy is read back with readRDS; identical bytes that do not
  # read back mean the source itself is unreadable: skip it, keep migrating.
  unreadable <- function(e) "skipped_unreadable"
  if (identical(mode, "old_wins")) {
    return(tryCatch({
      .aui_write_verified(bytes, target, rds = rds, overwrite = TRUE)
      "replaced"
    }, aui_unreadable_rds = unreadable))
  }
  if (identical(mode, "migrate") && !file.exists(target)) {
    written <- tryCatch(.aui_write_verified(bytes, target, rds = rds, overwrite = FALSE),
                        aui_unreadable_rds = unreadable)
    if (written %in% c("written", "skipped_unreadable"))
      return(if (identical(written, "written")) "copied" else written)
  }
  if (!spec$merge %in% c("union_map", "union_vector", "union_recent")) return("kept_existing")
  old_value <- tryCatch(readRDS(source), error = function(e) NULL)
  if (is.null(old_value)) return("skipped_unreadable")
  merged <- .aui_merge_value(spec$merge, .aui_read_rds(target), old_value)
  .aui_write_verified(.aui_rds_bytes(merged), target, rds = TRUE, overwrite = TRUE)
  "merged"
}

.aui_migrate_archived <- function(source, ctx, mode) {
  store <- .aui_read_rds(source)
  if (!is.list(store)) return("skipped_unreadable")
  parts <- .aui_split_archived(store)
  for (backend in .aui_storage_backends) {
    target <- .aui_storage_new_path("archived", ctx, backend)
    part <- parts[[backend]]
    value <- if (identical(mode, "old_wins") || !file.exists(target)) part else
      .aui_merge_value("archived", .aui_read_rds(target), part)
    if (!file.exists(target) && identical(mode, "migrate")) {
      if (identical(.aui_write_verified(.aui_rds_bytes(value), target, rds = TRUE), "written")) next
      value <- .aui_merge_value("archived", .aui_read_rds(target), part)
    }
    .aui_write_verified(.aui_rds_bytes(value), target, rds = TRUE, overwrite = TRUE)
  }
  if (identical(mode, "old_wins")) "replaced" else "split"
}

.aui_migrate_settings <- function(bytes, source, ctx, mode) {
  if (identical(mode, "merge")) return("kept_new")
  raw <- .read_strict_json_file(source)
  if (!identical(raw$classification, "valid")) return("skipped_malformed")
  objects <- .aui_settings_split_objects(raw$value)
  if (is.null(objects)) return("skipped_malformed")
  targets <- .aui_settings_targets(ctx)
  fields <- .addin_settings_fields()
  claude_fields <- intersect(fields, .addin_settings_claude_fields())
  group_fields <- list(shared = setdiff(fields, claude_fields), claude = claude_fields)
  lock <- NULL
  if (identical(mode, "old_wins")) {
    lock <- .settings_acquire_lock(targets$shared)
    if (is.null(lock)) stop("Settings are busy", call. = FALSE)
    on.exit(.settings_release_lock(lock), add = TRUE)
  }
  # Validate in memory (the strict parser is slow); bytes are sha-verified.
  for (group in names(group_fields)) {
    if (is.null(.addin_settings_revision_map(objects[[group]]$`_settingsV2`, group_fields[[group]])))
      stop("Split settings are invalid", call. = FALSE)
  }
  kept <- FALSE
  for (group in c("claude", "shared")) {
    written <- .aui_write_verified(
      .settings_json_bytes(objects[[group]]), targets[[group]],
      overwrite = identical(mode, "old_wins")
    )
    if (identical(written, "exists")) kept <- TRUE
  }
  if (identical(mode, "old_wins")) "replaced" else if (kept) "kept_existing" else "copied"
}

# ── locking ──────────────────────────────────────────────────────────────────
# Held for one tick only. A lock left by a dead (or reused-pid) owner is taken
# over; a lock without a readable owner is taken over after 120 s.
.aui_migration_lock_acquire <- function(ctx, now = Sys.time) {
  if (!dir.exists(ctx$root) &&
      !dir.create(ctx$root, recursive = TRUE, mode = "0700", showWarnings = FALSE)) return(NULL)
  lock <- file.path(ctx$root, ".migrate.lock")
  token <- .settings_owner_token()
  if (!.diagnostics_scalar_character(token)) return(NULL)
  acquired <- dir.create(lock, mode = "0700", showWarnings = FALSE)
  if (!acquired && dir.exists(lock)) {
    owner <- .settings_lock_owner(lock)
    stale <- if (is.list(owner)) {
      .settings_migration_owner_status(owner) %in% c("dead", "reused")
    } else {
      info <- suppressWarnings(file.info(lock))
      !is.na(info$mtime[[1L]]) && as.numeric(now()) - as.numeric(info$mtime[[1L]]) > 120
    }
    if (isTRUE(stale)) {
      quarantine <- paste0(lock, ".stale-", token)
      if (isTRUE(file.rename(lock, quarantine))) {
        unlink(quarantine, recursive = TRUE, force = TRUE)
        acquired <- dir.create(lock, mode = "0700", showWarnings = FALSE)
      }
    }
  }
  if (!acquired) return(NULL)
  start_token <- .settings_process_start_token() %||% paste0("unsupported-", Sys.getpid())
  owner <- sprintf('{"pid":%d,"startToken":"%s","createdUtc":%.0f,"token":"%s"}',
                   Sys.getpid(), gsub("[^A-Za-z0-9_-]", "", start_token),
                   floor(as.numeric(now())), token)
  ok <- tryCatch({ writeLines(owner, file.path(lock, "owner.json"), useBytes = TRUE); TRUE },
                 error = function(e) FALSE)
  if (!ok) { unlink(lock, recursive = TRUE, force = TRUE); return(NULL) }
  list(path = lock, token = token)
}
.aui_migration_lock_release <- function(lock) {
  if (!is.list(lock) || !dir.exists(lock$path)) return(invisible(FALSE))
  owner <- tryCatch(readLines(file.path(lock$path, "owner.json"), warn = FALSE),
                    error = function(e) character(0))
  if (!length(owner) || !grepl(paste0('"token":"', lock$token, '"'), owner[[1L]], fixed = TRUE))
    return(invisible(FALSE))
  unlink(lock$path, recursive = TRUE, force = TRUE)
  invisible(!dir.exists(lock$path))
}

# ── events (storage-local log; the canonical diagnostics schema is frozen) ───
.aui_storage_log_event <- function(ctx, event, key = NULL, outcome = NULL) {
  allowed <- function(x) if (is.null(x)) NULL else gsub("[^A-Za-z0-9_.:-]", "_", as.character(x)[[1L]])
  record <- list(time = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
                 event = allowed(event), key = allowed(key), outcome = allowed(outcome))
  path <- .aui_storage_new_path("storage_events", ctx)
  tryCatch({
    dir.create(dirname(path), recursive = TRUE, mode = "0700", showWarnings = FALSE)
    cat(as.character(jsonlite::toJSON(Filter(Negate(is.null), record), auto_unbox = TRUE)),
        "\n", file = path, append = TRUE, sep = "")
  }, error = function(e) NULL)
  invisible(record)
}

# ── migration driver ─────────────────────────────────────────────────────────
.aui_storage_migration_enabled <- function() {
  value <- tolower(Sys.getenv("SHINYASSISTANTUI_STORAGE_MIGRATION", unset = ""))
  if (value %in% c("0", "false", "off", "no")) return(FALSE)
  !identical(getOption("shinyAssistantUI.storage_migration"), FALSE)
}

# Defer while the older settings migration (legacy *.rds -> addin_settings.json)
# is unfinished: its journal or a quarantine is present, or legacy files wait.
.aui_migration_should_defer <- function(ctx) {
  if (!dir.exists(ctx$old)) return(FALSE)
  names <- list.files(ctx$old, all.files = TRUE, no.. = TRUE)
  journal <- .settings_migration_journal_basename
  if (journal %in% names) return(TRUE)
  if (any(startsWith(names, paste0(journal, ".quarantine-")))) return(TRUE)
  legacy <- c("default_permission_mode.rds", "mode_visibility.rds",
              "composer_density.rds", "run_r_enabled.rds")
  !("addin_settings.json" %in% names) && any(legacy %in% names)
}

.aui_migration_state_read <- function(ctx) {
  state <- .aui_read_json(.aui_migration_state_path(ctx))
  if (!is.list(state) || !is.list(state$items)) state <- list(version = 1L, items = list())
  if (!length(state$items)) state$items <- setNames(list(), character(0))
  state
}

.aui_migrated_note <- function(ctx) c(
  "This folder is no longer used by shinyAssistantUI versions with the unified layout.",
  paste0("Its data was copied to: ", ctx$root),
  paste0("Copied (UTC): ", format(Sys.time(), "%Y-%m-%d %H:%M:%S", tz = "UTC")),
  "Older installed versions may still write here; newer versions merge those",
  "changes on start. Do not delete this folder while older versions are in use."
)

# One tick: at most one item. Returns "continue", "complete", "deferred",
# "busy" or "failed" (with attr "error").
.aui_migration_step <- function(ctx) {
  if (.aui_layout_complete_on_disk(ctx)) return("complete")
  if (.aui_migration_should_defer(ctx)) return("deferred")
  lock <- .aui_migration_lock_acquire(ctx)
  if (is.null(lock)) return(if (dir.exists(ctx$root)) "busy" else "failed")
  on.exit(.aui_migration_lock_release(lock), add = TRUE)
  if (.aui_layout_complete_on_disk(ctx)) return("complete")
  outcome <- tryCatch({
    state <- .aui_migration_state_read(ctx)
    pending <- setdiff(.aui_migration_items, names(state$items))
    if (length(pending)) {
      key <- pending[[1L]]
      record <- .aui_migrate_item(key, ctx, "migrate")
      record$dstSha <- if (identical(record$status, "copied") && !identical(key, "settings"))
        record$srcSha else .aui_item_dst_hash(key, ctx)
      state$items[[key]] <- record
      .aui_write_json_atomic(state, .aui_migration_state_path(ctx))
      "continue"
    } else {
      for (directory in c("shared", "claude", "kiro"))
        dir.create(file.path(ctx$root, directory), recursive = TRUE, mode = "0700", showWarnings = FALSE)
      layout <- list(schema = 1L, complete = TRUE,
                     completedUtc = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
                     oldDir = ctx$old, items = state$items)
      .aui_write_json_atomic(layout, .aui_layout_path(ctx))  # written last
      unlink(.aui_migration_state_path(ctx))
      if (dir.exists(ctx$old))
        tryCatch(writeLines(.aui_migrated_note(ctx), file.path(ctx$old, "MIGRATED.txt")),
                 error = function(e) NULL)
      .aui_storage_log_event(ctx, "migration", outcome = "complete")
      "complete"
    }
  }, error = function(e) structure("failed", error = conditionMessage(e)))
  outcome
}

# Synchronous driver (tests, support tooling). Never called from the app's
# startup path; the app uses `.aui_storage_start_background()`.
.aui_storage_migrate_now <- function(home = NULL, max_steps = 100L, busy_wait = 0.05,
                                     max_busy = 200L) {
  ctx <- if (is.list(home)) home else .aui_storage_ctx(home)
  busy <- 0L
  for (i in seq_len(max_steps)) {
    status <- .aui_migration_step(ctx)
    if (identical(as.character(status), "continue")) next
    if (identical(as.character(status), "busy") && busy < max_busy) {
      busy <- busy + 1L; Sys.sleep(busy_wait); next
    }
    return(status)
  }
  "continue"
}

# ── drift guard (startup) ────────────────────────────────────────────────────
# After migration an old-version process (Stable/Shared channel without the
# resolver) — or this version's own old-pinned session — may still change the
# old files. Old-only change: copy it over. Both changed: union map-like files,
# otherwise keep the new copy. Every reconciliation is logged.
.aui_storage_drift_guard <- function(ctx) {
  layout <- .aui_layout_read(ctx)
  if (!is.list(layout) || !isTRUE(layout$complete)) return(list())
  close_enough <- function(a, b) is.numeric(a) && is.numeric(b) && length(a) == 1L &&
    length(b) == 1L && !is.na(a) && !is.na(b) && abs(a - b) < 1e-3
  items <- layout$items %||% list()
  candidates <- character(0)
  for (key in .aui_migration_items) {
    source <- .aui_storage_old_path(key, ctx)
    if (!file.exists(source)) next
    record <- items[[key]] %||% list()
    info <- suppressWarnings(file.info(source, extra_cols = FALSE))
    if (close_enough(as.numeric(info$size[[1L]]), as.numeric(record$srcSize %||% NA)) &&
        close_enough(as.numeric(info$mtime[[1L]]), as.numeric(record$srcMtime %||% NA))) next
    candidates <- c(candidates, key)
  }
  if (!length(candidates)) return(list())
  lock <- .aui_migration_lock_acquire(ctx)
  if (is.null(lock)) return(list())
  on.exit(.aui_migration_lock_release(lock), add = TRUE)
  layout <- .aui_layout_read(ctx)
  items <- layout$items %||% list()
  events <- list()
  for (key in candidates) {
    record <- items[[key]] %||% list()
    source <- .aui_storage_old_path(key, ctx)
    now <- .aui_source_record(source)
    if (identical(now$srcSha, record$srcSha %||% NA_character_)) {
      record[c("srcSize", "srcMtime")] <- now[c("srcSize", "srcMtime")]
      items[[key]] <- record
      next
    }
    dst_now <- .aui_item_dst_hash(key, ctx)
    mode <- if (is.na(dst_now) || identical(dst_now, record$dstSha %||% NA_character_))
      "old_wins" else "merge"
    result <- tryCatch(.aui_migrate_item(key, ctx, mode),
                       error = function(e) list(status = "failed"))
    if (!identical(result$status, "failed")) {
      result$dstSha <- .aui_item_dst_hash(key, ctx)
      items[[key]] <- result
    }
    .aui_storage_log_event(ctx, "drift", key = key, outcome = paste(mode, result$status, sep = ":"))
    events[[length(events) + 1L]] <- list(key = key, mode = mode, status = result$status)
  }
  layout$items <- items
  tryCatch(.aui_write_json_atomic(layout, .aui_layout_path(ctx)), error = function(e) NULL)
  events
}

# Startup (cheap: stats; hashes only files whose size/mtime moved). Runs the
# drift guard when the new layout is in use, then optionally pins the layout.
.aui_storage_startup <- function(home = NULL, pin = FALSE) {
  ctx <- .aui_storage_ctx(home)
  events <- if (.aui_layout_complete_on_disk(ctx))
    tryCatch(.aui_storage_drift_guard(ctx), error = function(e) list()) else list()
  if (isTRUE(pin)) .aui_storage_pin(home)
  invisible(list(complete = .aui_layout_complete_ctx(ctx), events = events))
}

# ── job log retention ────────────────────────────────────────────────────────
.aui_log_dirs <- function(ctx) c(
  file.path(ctx$old, "logs"),                          # chat-*/workspace-*.log (old versions)
  .aui_storage_new_path("logs", ctx)                   # <backend>-<mode>-*.log
)

.aui_logs_prune_candidates <- function(directories, max_age_days = 30, max_files = 200L,
                                       now = Sys.time()) {
  out <- character(0)
  for (directory in directories) {
    if (!dir.exists(directory)) next
    files <- list.files(directory, pattern = "\\.log$", full.names = TRUE)
    if (!length(files)) next
    mtime <- suppressWarnings(file.info(files, extra_cols = FALSE)$mtime)
    expired <- !is.na(mtime) & difftime(now, mtime, units = "days") > max_age_days
    remaining <- files[!expired]
    remaining_mtime <- mtime[!expired]
    excess <- character(0)
    if (length(remaining) > max_files) {
      ordered <- remaining[order(remaining_mtime, decreasing = TRUE)]
      excess <- ordered[-seq_len(max_files)]
    }
    out <- c(out, files[expired], excess)
  }
  unique(out)
}

# ── background scheduler ─────────────────────────────────────────────────────
.aui_storage_delay <- function() {
  value <- suppressWarnings(as.numeric(Sys.getenv("SHINYASSISTANTUI_STORAGE_MIGRATION_DELAY", "")))
  if (is.na(value) || value < 0) 5 else value
}

# Schedules migration (then job-log pruning) on the later loop: nothing runs in
# the caller. Each tick does at most one item / `prune_batch` deletions.
.aui_storage_start_background <- function(home = NULL, delay = .aui_storage_delay(),
                                          tick = 0.05, prune_batch = 20L, migrate = TRUE,
                                          prune = TRUE) {
  if (!requireNamespace("later", quietly = TRUE)) return(NULL)
  ctx <- .aui_storage_ctx(home)
  state <- new.env(parent = emptyenv())
  state$cancelled <- FALSE
  state$status <- "scheduled"
  state$ticks_ms <- numeric(0)       # wall clock per tick
  state$ticks_cpu_ms <- numeric(0)   # CPU (user + system) per tick
  state$busy <- 0L
  state$pruned <- 0L
  state$timer <- NULL
  migrate <- isTRUE(migrate) && .aui_storage_migration_enabled()
  schedule <- function(fn, seconds) {
    if (state$cancelled) return(invisible(NULL))
    state$timer <- later::later(fn, seconds)
    invisible(NULL)
  }
  timed <- function(fn) {
    started <- proc.time()
    on.exit({
      used <- proc.time() - started
      state$ticks_ms <- c(state$ticks_ms, used[["elapsed"]] * 1000)
      state$ticks_cpu_ms <- c(state$ticks_cpu_ms, (used[["user.self"]] + used[["sys.self"]]) * 1000)
    }, add = TRUE)
    fn()
  }
  prune_queue <- NULL
  prune_tick <- function() {
    if (state$cancelled) return(invisible(NULL))
    timed(function() {
      if (is.null(prune_queue))
        prune_queue <<- tryCatch(.aui_logs_prune_candidates(.aui_log_dirs(ctx)),
                                 error = function(e) character(0))
      batch <- utils::head(prune_queue, prune_batch)
      prune_queue <<- prune_queue[-seq_along(batch)]
      if (length(batch)) state$pruned <- state$pruned + sum(file.remove(batch[file.exists(batch)]))
    })
    if (length(prune_queue)) schedule(prune_tick, tick) else state$status <- paste0(state$status, "+pruned")
    invisible(NULL)
  }
  finish <- function() {
    if (isTRUE(prune)) schedule(prune_tick, tick)
  }
  migrate_tick <- function() {
    if (state$cancelled) return(invisible(NULL))
    status <- timed(function() tryCatch(.aui_migration_step(ctx), error = function(e) "failed"))
    state$status <- as.character(status)
    if (identical(state$status, "continue")) return(schedule(migrate_tick, tick))
    if (identical(state$status, "busy") && state$busy < 30L) {
      state$busy <- state$busy + 1L
      return(schedule(migrate_tick, 1))
    }
    if (state$status %in% c("failed", "deferred", "busy"))
      .aui_storage_log_event(ctx, "migration", outcome = state$status)
    finish()
  }
  if (migrate) schedule(migrate_tick, delay) else {
    state$status <- "disabled"
    if (isTRUE(prune)) schedule(prune_tick, delay)
  }
  list(
    state = state,
    cancel = function() {
      state$cancelled <- TRUE
      if (is.function(state$timer)) tryCatch(state$timer(), error = function(e) NULL)
      invisible(TRUE)
    }
  )
}

# ── Kiro settings (kiro/settings.json; new-only, so always the new folder) ───
.kiro_settings_path <- function(home = NULL) .aui_storage_path("kiro_settings", home = home)

.read_kiro_permission_mode <- function(home = NULL) {
  value <- .aui_read_json(.kiro_settings_path(home))$permissionMode
  if (is.character(value) && length(value) == 1L && value %in% c("ask", "trust_all")) value else "ask"
}

.write_kiro_permission_mode <- function(mode, home = NULL) {
  if (!is.character(mode) || length(mode) != 1L || !mode %in% c("ask", "trust_all")) return(invisible(FALSE))
  path <- .kiro_settings_path(home)
  current <- .aui_read_json(path)
  if (!is.list(current) || (length(current) && is.null(names(current)))) current <- list()
  current$version <- 1L
  current$permissionMode <- mode
  if (!isTRUE(tryCatch(.aui_write_json_atomic(current, path), error = function(e) FALSE)))
    return(invisible(FALSE))
  invisible(TRUE)
}

# Precedence: an explicit kiro_addin(permission_mode=) for this launch (not
# persisted) > kiro/settings.json (written by the composer switch) > "ask".
.kiro_resolve_permission_mode <- function(explicit = NULL, home = NULL) {
  if (is.character(explicit) && length(explicit) == 1L && explicit %in% c("ask", "trust_all"))
    return(explicit)
  .read_kiro_permission_mode(home)
}

# Wrap the Kiro shell handler so a successful composer switch is persisted.
.kiro_persist_permission_mode <- function(handler, write = .write_kiro_permission_mode) {
  base <- attr(handler, "action_handler")
  current <- attr(handler, "permission_mode")
  if (!is.function(base) || !is.function(current)) return(handler)
  attr(handler, "action_handler") <- function(id, thread_id = NULL,
                                              send_action_result = function(...) NULL) {
    out <- base(id, thread_id, send_action_result)
    id <- as.character(id)[[1L]]
    if (startsWith(id, "permissions:")) {
      requested <- sub("^permissions:", "", id)
      mode <- tryCatch(current(), error = function(e) NULL)
      if (identical(mode, requested)) tryCatch(write(mode), error = function(e) NULL)
    }
    invisible(out)
  }
  handler
}
