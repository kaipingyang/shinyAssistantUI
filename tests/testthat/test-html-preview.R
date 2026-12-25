# 0.5.9.9016: multi-file HTML preview served from the page's folder.

fake_server <- function() {
  env <- new.env()
  env$paths <- list()
  env$setStaticPath <- function(..., .list = NULL) {
    for (n in names(.list)) env$paths[[n]] <- .list[[n]]
    invisible()
  }
  env$removeStaticPath <- function(path) {
    env$paths[[path]] <- NULL
    invisible()
  }
  env
}

make_site <- function() {
  root <- normalizePath(tempfile("aui-html-site-"), mustWork = FALSE)
  dir.create(file.path(root, "css"), recursive = TRUE)
  dir.create(file.path(root, "sub"))
  dir.create(file.path(root, "img"))
  writeLines("<link rel=stylesheet href=css/a.css>", file.path(root, "index.html"))
  writeLines("body{}", file.path(root, "css", "a.css"))
  writeLines("<p>", file.path(root, "sub", "page.html"))
  writeBin(as.raw(1:4), file.path(root, "img", "x.png"))
  normalizePath(root)
}

reset_state <- function() {
  for (n in ls(.html_preview_state, all.names = TRUE)) rm(list = n, envir = .html_preview_state)
}

test_that("a folder without unsafe entries is one mount", {
  site <- make_site()
  plan <- .html_preview_plan(site)
  expect_true(plan$ok)
  expect_identical(plan$paths, "")
})

test_that("dotfiles, credential names and symlinks are never in a mount", {
  site <- make_site()
  writeLines("s", file.path(site, ".secret"))
  dir.create(file.path(site, ".git"))
  writeLines("x", file.path(site, ".git", "config"))
  writeLines("k", file.path(site, "sub", "id_rsa"))
  writeLines("k", file.path(site, "sub", "server.pem"))
  file.symlink(tempdir(), file.path(site, "css", "out"))
  plan <- .html_preview_plan(site)
  expect_true(plan$ok)
  # Root and sub/ hold unsafe entries: their safe children are mounted one by one.
  expect_setequal(plan$paths, c("index.html", "img", "sub/page.html", "css/a.css"))
  expect_false(any(grepl("(^|/)\\.", plan$paths)))
  expect_false(any(grepl("id_rsa|pem|out", plan$paths)))
})

test_that("a scan over the entry cap refuses the folder", {
  site <- make_site()
  expect_identical(.html_preview_plan(site, max_entries = 3L)$reason, "too_many_files")
  expect_identical(.html_preview_plan(site, max_depth = 0L)$reason, "too_many_files")
})

test_that("root, home, folders above home and credential folders are refused", {
  home <- normalizePath(tempfile("aui-home-"), mustWork = FALSE)
  dir.create(file.path(home, ".ssh"), recursive = TRUE)
  dir.create(file.path(home, "proj"))
  home <- normalizePath(home)
  expect_identical(.html_preview_refusal("/", home = home), "root")
  expect_identical(.html_preview_refusal(home, home = home), "home")
  expect_identical(.html_preview_refusal(dirname(home), home = home), "home")
  expect_identical(.html_preview_refusal(file.path(home, ".ssh"), home = home), "sensitive")
  expect_null(.html_preview_refusal(file.path(home, "proj"), home = home))
  expect_identical(.html_preview_refusal(file.path(home, "nope"), home = home), "not_readable")
})

test_that("isolated headers sandbox and allow fonts; trusted headers do not sandbox", {
  iso <- .html_preview_headers("isolated")
  expect_identical(iso[["Content-Security-Policy"]], "sandbox allow-scripts allow-forms allow-popups")
  expect_identical(iso[["Access-Control-Allow-Origin"]], "*")
  expect_identical(iso[["Cache-Control"]], "no-store")
  expect_identical(iso[["Referrer-Policy"]], "no-referrer")
  tr <- .html_preview_headers("trusted")
  expect_null(tr[["Content-Security-Policy"]])
  expect_identical(tr[["Cache-Control"]], "no-store")
})

test_that("mounts reuse the prefix per folder and mode, and follow the folder on re-scan", {
  reset_state()
  site <- make_site()
  srv <- fake_server()
  a <- .html_preview_mount_dir(srv, site, "isolated")
  b <- .html_preview_mount_dir(srv, site, "isolated")
  t <- .html_preview_mount_dir(srv, site, "trusted")
  expect_true(a$ok)
  expect_identical(a$prefix, b$prefix)
  expect_false(identical(a$prefix, t$prefix))
  expect_match(a$prefix, "^aui-html-i[0-9a-f]{10}-[0-9a-f]+$")
  expect_match(t$prefix, "^aui-html-t[0-9a-f]{10}-")
  expect_setequal(names(srv$paths), c(a$prefix, t$prefix))
  expect_false(srv$paths[[a$prefix]]$fallthrough %||% FALSE)
  # A dotfile appears: the whole-folder mount is replaced by its safe children.
  writeLines("s", file.path(site, ".env"))
  c2 <- .html_preview_mount_dir(srv, site, "isolated")
  expect_identical(c2$prefix, a$prefix)
  iso <- grep(paste0("^", a$prefix), names(srv$paths), value = TRUE)
  expect_false(a$prefix %in% iso)
  expect_setequal(iso, paste0(a$prefix, "/", c("index.html", "css", "img", "sub")))
  reset_state()
})

binding_session <- function() {
  sent <- list()
  session <- shiny::MockShinySession$new()
  session$sendCustomMessage <- function(type, message) sent[[length(sent) + 1L]] <<- list(type = type, message = message)
  list(session = session, sent = function() sent)
}

test_that("the binding mounts isolated by default and trusts only a granted mount", {
  reset_state()
  site <- make_site()
  srv <- fake_server()
  trust <- tempfile("trust-", fileext = ".json")
  s <- binding_session()
  b <- shiny::isolate(.html_preview_binding(s$session, "chat", server = srv, trust_path = trust))
  m <- b$mount(file.path(site, "index.html"))
  expect_true(m$ok)
  expect_identical(m$mode, "isolated")
  expect_match(m$url, "^aui-html-i.*/index\\.html$")
  expect_identical(m$folder, site)
  # The page cannot name a folder to trust, only a mount it was given.
  expect_identical(b$handle(list(op = "trust", folder = site))$error, "unknown_mount")
  expect_identical(b$handle(list(op = "trust", mountId = "h999"))$error, "unknown_mount")
  r <- b$handle(list(op = "trust", mountId = m$mountId))
  expect_true(r$ok)
  expect_identical(as.character(r$trusted), site)
  expect_identical(r$mount$mode, "trusted")
  expect_match(r$mount$url, "^aui-html-t")
  expect_identical(b$mount(file.path(site, "sub", "page.html"))$mode, "isolated") # sub/ is another folder
  expect_identical(b$mount(file.path(site, "index.html"))$mode, "trusted")
  expect_identical(as.character(b$handle(list(op = "list"))$trusted), site)
  # Revoke from Settings names the folder; only a listed folder can be removed.
  expect_identical(b$handle(list(op = "revoke", folder = "/elsewhere"))$error, "not_trusted")
  expect_true(b$handle(list(op = "revoke", folder = site))$ok)
  expect_length(b$handle(list(op = "list"))$trusted, 0L)
  expect_identical(b$mount(file.path(site, "index.html"))$mode, "isolated")
  reset_state()
})

test_that("a dotfile HTML page or a refused folder is not mounted; no server keeps srcdoc", {
  reset_state()
  site <- make_site()
  writeLines("<p>", file.path(site, ".hidden.html"))
  s <- binding_session()
  b <- shiny::isolate(.html_preview_binding(s$session, "chat", server = fake_server(),
                                            trust_path = tempfile(fileext = ".json")))
  expect_identical(b$mount(file.path(site, ".hidden.html"))$reason, "sensitive")
  expect_true(b$mount(file.path(site, "index.html"))$ok)
  none <- shiny::isolate(.html_preview_binding(s$session, "chat", server = NULL))
  expect_null(none$mount(file.path(site, "index.html")))
  reset_state()
})

test_that("file names in the URL are percent-encoded per segment", {
  expect_identical(.html_preview_encode_path("a b/c#d.html"), "a%20b/c%23d.html")
})

test_that("assistantUIServer sends the html_preview config only with a reader", {
  args <- names(formals(assistantUIServer))
  expect_true("html_preview" %in% args)
  expect_false(formals(assistantUIServer)$html_preview)
})
