# 0.5.9.9016: multi-file HTML preview in the Files tab.
#
# A rendered HTML file used to go into `<iframe srcdoc>`, which has no base URL:
# relative CSS, images, fonts and links of a multi-file page broke. Now the page's
# folder is served from where it is, through the running httpuv server
# (`getShinyOption("server")$setStaticPath()`), under a prefix that is relative to
# the app (works behind the Workbench path proxy). Files are served by httpuv's
# own thread; R is not involved per request. No copy, no timer, no polling.
#
# Two modes, each with its own prefix per folder:
#   isolated (default) the iframe has `sandbox="allow-scripts allow-forms
#            allow-popups"` (never allow-same-origin) and every response carries a
#            CSP `sandbox` header with the same tokens, so a new tab is sandboxed
#            too. `Access-Control-Allow-Origin: *` lets web fonts load into the
#            opaque ("null") origin.
#   trusted  a folder the user trusted (stored here, R side, under shared/): no
#            sandbox, no CSP sandbox header; the page runs with the addin's origin.
# The page never says which mode it wants: R mounts the trusted prefix only for a
# folder in the trust list.
#
# Credentials are never served. httpuv's `excludeStaticPath()` matches the raw
# request path, so `prefix/./.secret` or `prefix//.secret` still reach a file under
# an excluded name (checked). Instead nothing that holds an unsafe entry is
# mounted as a whole: a bounded scan of the folder (entries and depth capped)
# marks dotfiles, credential names (`.file_preview_sensitive()`) and symlinks as
# unsafe; a directory without unsafe entries below it is mounted as one static
# path, otherwise its safe children are mounted one by one (files as file static
# paths) and its unsafe entries not at all. A request that matches no mounted
# path falls through to Shiny, which answers 404. `..` is refused by httpuv (400).
# The scan runs again each time an HTML file of the folder is opened, so mounts
# follow files added or removed since; mounts live until the process ends.

.html_preview_sandbox <- "allow-scripts allow-forms allow-popups"
.html_preview_mode_letter <- c(isolated = "i", trusted = "t")

.html_preview_max_entries <- function() {
  value <- suppressWarnings(as.integer(getOption("shinyAssistantUI.html_preview_max_entries", 5000L))[[1L]])
  if (length(value) != 1L || is.na(value) || value < 1L) 5000L else value
}
.html_preview_max_depth <- 12L
.html_preview_max_mounts <- 500L

.html_preview_headers <- function(mode) {
  base <- list("Cache-Control" = "no-store", "Referrer-Policy" = "no-referrer")
  if (!identical(mode, "isolated")) return(base)
  c(list("Content-Security-Policy" = paste("sandbox", .html_preview_sandbox),
         "Access-Control-Allow-Origin" = "*"), base)
}

# Process-level: one random part per process, one mount record per (mode, folder).
.html_preview_state <- new.env(parent = emptyenv())

.html_preview_salt <- function() {
  if (is.null(.html_preview_state$salt)) {
    .html_preview_state$salt <- substr(.diagnostics_hex_token(n = 8L) %||% format(Sys.getpid()), 1L, 12L)
  }
  .html_preview_state$salt
}

.html_preview_prefix <- function(dir, mode) {
  hash <- sub("^[a-z0-9]+:", "", .aui_hash_bytes(charToRaw(enc2utf8(dir))))
  paste0("aui-html-", .html_preview_mode_letter[[mode]], substr(hash, 1L, 10L), "-", .html_preview_salt())
}

# Why a folder is not served (NULL = may be served): the root, the home folder or a
# folder above it, a credential folder, or one that cannot be read.
.html_preview_refusal <- function(dir, home = path.expand("~")) {
  if (!is.character(dir) || length(dir) != 1L || is.na(dir) || !nzchar(dir)) return("invalid")
  if (!isTRUE(file_test("-d", dir)) || file.access(dir, 4L) != 0L) return("not_readable")
  dir <- sub("/+$", "", dir)
  if (!nzchar(dir)) return("root")
  home_real <- tryCatch(normalizePath(home, winslash = "/", mustWork = TRUE), error = function(e) home)
  home_real <- sub("/+$", "", home_real)
  if (nzchar(home_real) && (identical(dir, home_real) || startsWith(paste0(home_real, "/"), paste0(dir, "/")))) {
    return("home")
  }
  if (.file_preview_sensitive(paste0(dir, "/")) || .file_preview_sensitive(dir)) return("sensitive")
  NULL
}

.html_preview_unsafe <- function(name, path, link) {
  startsWith(name, ".") || nzchar(link) || .file_preview_sensitive(path)
}

# Bounded scan: list(ok, paths) where `paths` are relative paths to mount (the
# whole folder is ""), or list(ok = FALSE, reason) when the folder is too big/deep.
.html_preview_plan <- function(dir, max_entries = .html_preview_max_entries(),
                               max_depth = .html_preview_max_depth,
                               max_mounts = .html_preview_max_mounts) {
  seen <- 0L
  too_big <- FALSE
  # Returns list(safe, mounts) for `rel` (relative dir, "" = root).
  walk <- function(rel, depth) {
    full <- if (nzchar(rel)) file.path(dir, rel) else dir
    names <- list.files(full, all.files = TRUE, no.. = TRUE)
    seen <<- seen + length(names)
    if (seen > max_entries || depth > max_depth) { too_big <<- TRUE; return(NULL) }
    if (!length(names)) return(list(safe = TRUE, mounts = character()))
    paths <- file.path(full, names)
    links <- Sys.readlink(paths)
    links[is.na(links)] <- "x"
    is_dir <- file_test("-d", paths)
    rels <- if (nzchar(rel)) file.path(rel, names) else names
    safe <- TRUE
    mounts <- vector("list", length(names))
    for (i in seq_along(names)) {
      if (.html_preview_unsafe(names[[i]], paths[[i]], links[[i]])) { safe <- FALSE; next }
      if (isTRUE(is_dir[[i]])) {
        sub <- walk(rels[[i]], depth + 1L)
        if (too_big) return(NULL)
        if (sub$safe) mounts[[i]] <- rels[[i]] else { safe <- FALSE; mounts[[i]] <- sub$mounts }
      } else if (isTRUE(file_test("-f", paths[[i]]))) {
        mounts[[i]] <- rels[[i]]
      } else safe <- FALSE # sockets, fifos, unreadable entries
    }
    list(safe = safe, mounts = unlist(mounts, use.names = FALSE) %||% character())
  }
  result <- tryCatch(walk("", 0L), error = function(e) NULL)
  if (too_big) return(list(ok = FALSE, reason = "too_many_files"))
  if (is.null(result)) return(list(ok = FALSE, reason = "scan_failed"))
  paths <- if (result$safe) "" else result$mounts
  if (length(paths) > max_mounts) return(list(ok = FALSE, reason = "too_many_files"))
  list(ok = TRUE, paths = paths)
}

.html_preview_encode_path <- function(rel) {
  parts <- strsplit(rel, "/", fixed = TRUE)[[1L]]
  paste(vapply(parts, utils::URLencode, character(1), reserved = TRUE), collapse = "/")
}

# Mount (or re-mount) `dir` in `mode` on `server`; returns the prefix or a refusal.
.html_preview_mount_dir <- function(server, dir, mode, scan = .html_preview_plan) {
  plan <- .aui_timed("html_preview_scan", scan(dir))
  if (!isTRUE(plan$ok)) return(list(ok = FALSE, reason = plan$reason %||% "scan_failed"))
  key <- paste0(mode, "|", dir)
  record <- .html_preview_state[[key]]
  prefix <- record$prefix %||% .html_preview_prefix(dir, mode)
  old <- record$paths %||% character()
  new <- plan$paths
  url_of <- function(rel) if (nzchar(rel)) paste0(prefix, "/", rel) else prefix
  headers <- .html_preview_headers(mode)
  gone <- setdiff(old, new)
  for (rel in gone) tryCatch(server$removeStaticPath(url_of(rel)), error = function(e) NULL)
  added <- setdiff(new, old)
  if (length(added)) {
    specs <- lapply(added, function(rel) {
      httpuv::staticPath(if (nzchar(rel)) file.path(dir, rel) else dir, indexhtml = FALSE,
                         fallthrough = FALSE, headers = headers)
    })
    names(specs) <- vapply(added, url_of, character(1))
    ok <- tryCatch({ server$setStaticPath(.list = specs); TRUE }, error = function(e) FALSE)
    if (!ok) return(list(ok = FALSE, reason = "mount_failed"))
  }
  assign(key, list(prefix = prefix, paths = new), envir = .html_preview_state)
  list(ok = TRUE, prefix = prefix, paths = new)
}

# ── trust list (R side; the page can only ask for a folder it was shown) ─────────
.html_preview_trust_file <- function() .aui_storage_path("html_trust")

.html_preview_trusted <- function(path = .html_preview_trust_file()) {
  value <- .aui_read_json(path)
  folders <- if (is.list(value)) unlist(value$folders, use.names = FALSE) else NULL
  folders <- folders[is.character(folders) & !is.na(folders) & nzchar(folders)]
  unique(as.character(folders))
}

.html_preview_set_trusted <- function(folders, path = .html_preview_trust_file()) {
  .aui_write_json_atomic(list(version = 1L, folders = I(unique(as.character(folders)))), path)
  invisible(folders)
}

# ── per session binding ───────────────────────────────────────────────────────
# `mount(real)` for a confirmed, readable HTML file: list(ok, mode, url, folder,
# mountId) or list(ok = FALSE, reason); NULL when no server is available (the page
# keeps the srcdoc preview). The input `<id>_html_preview` takes `trust` / `revoke`
# for a `mountId` this session was given, `revoke` for a listed folder, and `list`.
.html_preview_binding <- function(session, input_id,
                                  server = shiny::getShinyOption("server"),
                                  trust_path = NULL) {
  trust_file <- function() trust_path %||% .html_preview_trust_file()
  usable <- !is.null(server) && is.function(server$setStaticPath) && is.function(server$removeStaticPath)
  grants <- new.env(parent = emptyenv()) # mountId -> list(dir, rel)
  counter <- 0L
  mount <- function(real) {
    if (!usable || !is.character(real) || length(real) != 1L || is.na(real)) return(NULL)
    dir <- dirname(real)
    refusal <- .html_preview_refusal(dir)
    if (!is.null(refusal)) return(list(ok = FALSE, reason = refusal))
    mode <- if (dir %in% .html_preview_trusted(trust_file())) "trusted" else "isolated"
    mounted <- .html_preview_mount_dir(server, dir, mode)
    if (!isTRUE(mounted$ok)) return(list(ok = FALSE, reason = mounted$reason))
    # The file itself must be served (a dotfile or credential name never is).
    if (!"" %in% mounted$paths && !basename(real) %in% mounted$paths) return(list(ok = FALSE, reason = "sensitive"))
    counter <<- counter + 1L
    id <- paste0("h", counter)
    assign(id, list(dir = dir, real = real), envir = grants)
    list(ok = TRUE, mode = mode, url = paste0(mounted$prefix, "/", .html_preview_encode_path(basename(real))),
         folder = dir, mountId = id)
  }
  handle <- function(msg) {
    op <- msg$op
    folders <- .html_preview_trusted(trust_file())
    if (identical(op, "list")) return(list(ok = TRUE, trusted = I(folders)))
    grant <- if (is.character(msg$mountId) && length(msg$mountId) == 1L &&
                 exists(msg$mountId, envir = grants, inherits = FALSE)) get(msg$mountId, envir = grants)
    if (identical(op, "trust")) {
      if (is.null(grant)) return(list(ok = FALSE, error = "unknown_mount", trusted = I(folders)))
      .html_preview_set_trusted(c(folders, grant$dir), trust_file())
      return(c(list(trusted = I(unique(c(folders, grant$dir)))), list(mount = mount(grant$real)), list(ok = TRUE)))
    }
    if (identical(op, "revoke")) {
      dir <- grant$dir %||% (if (is.character(msg$folder) && length(msg$folder) == 1L) msg$folder)
      if (is.null(dir) || !dir %in% folders) return(list(ok = FALSE, error = "not_trusted", trusted = I(folders)))
      rest <- setdiff(folders, dir)
      .html_preview_set_trusted(rest, trust_file())
      return(c(list(ok = TRUE, trusted = I(rest)), if (!is.null(grant)) list(mount = mount(grant$real))))
    }
    list(ok = FALSE, error = "unknown_op", trusted = I(folders))
  }
  name <- paste0(input_id, "_html_preview")
  shiny::observeEvent(session$input[[name]], {
    msg <- session$input[[name]]
    if (!is.list(msg) || !identical(as.integer(msg$version), 1L) || !is.character(msg$requestId) ||
        length(msg$requestId) != 1L || nchar(msg$requestId, type = "bytes") > 200L) return()
    result <- tryCatch(handle(msg), error = function(e) list(ok = FALSE, error = "failed"))
    session$sendCustomMessage(paste0(input_id, ":html-preview"),
                              c(list(version = 1L, requestId = msg$requestId), result))
  }, ignoreNULL = TRUE, ignoreInit = TRUE)
  list(mount = mount, handle = handle, usable = function() usable)
}
