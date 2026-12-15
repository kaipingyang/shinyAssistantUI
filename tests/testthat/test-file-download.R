# 0.5.8.9035: Files tab download links.

download_fixture <- function() {
  root <- withr::local_tempdir(.local_envir = parent.frame())
  writeLines(c("a,b", "1,2"), file.path(root, "data.csv"))
  writeLines("SECRET=x", file.path(root, ".Renviron"))
  dir.create(file.path(root, "folder"))
  normalizePath(root, winslash = "/")
}

token_seq <- function() {
  n <- 0L
  function(...) {
    n <<- n + 1L
    sprintf("%032x", n)
  }
}

request <- function(token, method = "GET") {
  list(REQUEST_METHOD = method, QUERY_STRING = paste0("?w=&nonce=abc&token=", token))
}

test_that("a confirmed regular file streams from disk with an attachment header", {
  root <- download_fixture()
  store <- .new_file_download_store()
  token <- store$register(file.path(root, "data.csv"))
  expect_match(token, "^[0-9a-f]{32}$")
  response <- store$respond(request(token))
  expect_s3_class(response, "httpResponse")
  expect_identical(response$status, 200L)
  expect_identical(response$content, list(file = file.path(root, "data.csv"), owned = FALSE))
  expect_identical(response$content_type, "application/octet-stream")
  expect_match(response$headers$`Content-Disposition`, "^attachment; filename=\"data.csv\"")
  expect_identical(response$headers$`Cache-Control`, "no-store")
  expect_identical(response$headers$`X-Content-Type-Options`, "nosniff")
  # The same link works again in this session (clicking Download twice).
  expect_identical(store$respond(request(token))$status, 200L)
  expect_identical(store$respond(request(token, "HEAD"))$status, 200L)
})

test_that("sensitive files and directories get no link", {
  root <- download_fixture()
  store <- .new_file_download_store()
  expect_null(store$register(file.path(root, ".Renviron")))
  expect_null(store$register(file.path(root, "folder")))
  expect_null(store$register(file.path(root, "missing.txt")))
  expect_null(store$register(NA_character_))
  expect_null(store$register(c("a", "b")))
  expect_identical(store$size(), 0L)
  dir.create(file.path(root, ".ssh"))
  writeLines("k", file.path(root, ".ssh", "config"))
  expect_null(store$register(file.path(root, ".ssh", "config")))
  writeLines("k", file.path(root, "server.pem"))
  expect_null(store$register(file.path(root, "server.pem")))
})

test_that("a wrong, malformed or missing token is not found; other methods are refused", {
  root <- download_fixture()
  store <- .new_file_download_store(token = token_seq())
  token <- store$register(file.path(root, "data.csv"))
  expect_identical(store$respond(request(sprintf("%032x", 99L)))$status, 404L)
  expect_identical(store$respond(request("../../etc/passwd"))$status, 404L)
  expect_identical(store$respond(request(paste0(token, "0")))$status, 404L)
  expect_identical(store$respond(list(REQUEST_METHOD = "GET", QUERY_STRING = "?w="))$status, 404L)
  expect_identical(store$respond(list(REQUEST_METHOD = "GET",
                                      QUERY_STRING = paste0("?token=", token, "&token=", token)))$status, 404L)
  expect_identical(store$respond(request(token, "POST"))$status, 405L)
})

test_that("a token from another session's store is not found", {
  root <- download_fixture()
  first <- .new_file_download_store()
  second <- .new_file_download_store()
  token <- first$register(file.path(root, "data.csv"))
  expect_identical(second$respond(request(token))$status, 404L)
  expect_identical(first$respond(request(token))$status, 200L)
})

test_that("the path is checked again when served", {
  root <- download_fixture()
  store <- .new_file_download_store()
  path <- file.path(root, "data.csv")
  token <- store$register(path)
  unlink(path)
  dir.create(path)
  expect_identical(store$respond(request(token))$status, 404L)
})

test_that("old tokens are dropped past the limit; a closed store serves nothing", {
  root <- download_fixture()
  store <- .new_file_download_store(max_entries = 2L, token = token_seq())
  path <- file.path(root, "data.csv")
  first <- store$register(path)
  store$register(path)
  third <- store$register(path)
  expect_identical(store$size(), 2L)
  expect_identical(store$respond(request(first))$status, 404L)
  expect_identical(store$respond(request(third))$status, 200L)
  store$close()
  expect_identical(store$respond(request(third))$status, 410L)
  expect_null(store$register(path))
})

test_that("no random source means no link", {
  root <- download_fixture()
  store <- .new_file_download_store(token = function() NULL)
  expect_null(store$register(file.path(root, "data.csv")))
})

test_that("the attachment name is escaped and carries the UTF-8 name", {
  expect_identical(.file_download_disposition("a\"b;c.txt"),
                   "attachment; filename=\"a_b_c.txt\"; filename*=UTF-8''a%22b%3Bc.txt")
  value <- .file_download_disposition("résumé.csv")
  expect_match(value, "filename*=UTF-8''r%C3%A9sum%C3%A9.csv", fixed = TRUE)
})

test_that("the binding registers one data object per session and appends the token", {
  root <- download_fixture()
  calls <- list()
  session <- list(registerDataObj = function(name, data, filterFunc) {
    calls[[length(calls) + 1L]] <<- list(name = name, data = data, filter = filterFunc)
    sprintf("session/tok/dataobj/%s?w=&nonce=n1", name)
  })
  binding <- .file_download_binding(session, "chat_input-file-download",
                                    .new_file_download_store(token = token_seq()))
  url <- binding$link(file.path(root, "data.csv"))
  expect_identical(url, paste0("session/tok/dataobj/chat_input-file-download?w=&nonce=n1&token=",
                               sprintf("%032x", 1L)))
  binding$link(file.path(root, "data.csv"))
  expect_length(calls, 1L)
  expect_null(binding$link(file.path(root, ".Renviron")))
  # The registered filter serves through the store.
  response <- calls[[1]]$filter(calls[[1]]$data, request(sprintf("%032x", 2L)))
  expect_identical(response$status, 200L)
  # A session without registerDataObj (MockShinySession) offers no downloads.
  expect_null(.file_download_binding(list(), "x")$link(file.path(root, "data.csv")))
})

test_that("a preview reply carries the download link only for confirmed files", {
  root <- download_fixture()
  fake <- list(registerDataObj = function(name, data, filterFunc) "session/t/dataobj/x?w=&nonce=n")
  handler <- function(...) NULL
  reader <- function(path, thread_id = NULL, project = NULL, cursor = NULL) {
    if (identical(path, "data.csv")) {
      return(list(ok = TRUE, kind = "text", resolvedPath = file.path(root, "data.csv"), content = "a"))
    }
    if (identical(path, "folder")) {
      return(list(ok = TRUE, kind = "binary", resolvedPath = file.path(root, "folder")))
    }
    list(ok = FALSE, error = "sensitive", resolvedPath = file.path(root, ".Renviron"))
  }
  sent <- list()
  shiny::testServer(function(input, output, session) {
    assistantUIServer("chat", handler, file_preview_reader = reader, working_dir = root)
  }, {
    session$registerDataObj <- fake$registerDataObj
    session$sendCustomMessage <- function(type, message) {
      sent[[length(sent) + 1L]] <<- list(type = type, message = message)
    }
    session$flushReact()
    for (path in c("data.csv", "folder", ".Renviron")) {
      session$setInputs(chat_input_file_preview = list(
        version = 1L, requestId = paste0("r-", path), threadId = "t1", path = path
      ))
    }
  })
  replies <- Filter(function(x) identical(x$type, "chat_input:file-preview"), sent)
  expect_length(replies, 3L)
  expect_match(replies[[1]]$message$downloadUrl, "&token=[0-9a-f]{32}$")
  expect_null(replies[[2]]$message$downloadUrl)
  expect_null(replies[[3]]$message$downloadUrl)
})
