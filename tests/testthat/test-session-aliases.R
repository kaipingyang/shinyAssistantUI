# Plan 208: a thread created in the page keeps its local id while the catalog
# lists the same conversation by session id; the catalog carries the aliases.

test_that("aliases group local thread ids by the session they map to", {
  map <- list(
    t_1_a = "uuid-1", "uuid-1" = "uuid-1", t_2_b = "uuid-2",
    t_3_c = "uuid-1", broken = NULL, empty = ""
  )
  aliases <- shinyAssistantUI:::.claude_session_aliases(map)
  expect_setequal(aliases[["uuid-1"]], c("t_1_a", "t_3_c"))
  expect_identical(aliases[["uuid-2"]], "t_2_b")
  expect_false("uuid-1" %in% unlist(aliases))
  expect_identical(shinyAssistantUI:::.claude_session_aliases(list()), list())
})

test_that("catalog entries carry aliases and alias-archived sessions stay archived", {
  sessions <- list(
    list(id = "uuid-1", title = "A", archived = FALSE, project = "/p"),
    list(id = "uuid-2", title = "B", archived = FALSE),
    list(id = "uuid-3", title = "C", archived = FALSE)
  )
  aliases <- list("uuid-1" = c("t_1_a"), "uuid-2" = "t_2_b")
  archived_for <- function(project) if (identical(project, "/p")) "t_1_a" else character()
  out <- shinyAssistantUI:::.addin_attach_session_aliases(sessions, aliases, archived_for)
  expect_identical(out[[1]]$aliases, list("t_1_a"))
  expect_true(out[[1]]$archived)
  expect_identical(out[[2]]$aliases, list("t_2_b"))
  expect_false(out[[2]]$archived)
  expect_null(out[[3]]$aliases)
  # Without aliases the snapshot is returned unchanged.
  expect_identical(shinyAssistantUI:::.addin_attach_session_aliases(sessions, list()), sessions)
  json <- jsonlite::toJSON(out[[2]], auto_unbox = TRUE)
  expect_match(as.character(json), '"aliases":\\["t_2_b"\\]')
})

test_that("a local thread id resolves to its session for archive and delete", {
  path <- withr::local_tempfile(fileext = ".rds")
  saveRDS(list(t_1_a = "uuid-1", "uuid-1" = "uuid-1"), path)
  resolve <- shinyAssistantUI:::.claude_resolve_session_id
  expect_identical(resolve(path, "t_1_a"), "uuid-1")
  expect_identical(resolve(path, "uuid-1"), "uuid-1")
  expect_identical(resolve(path, "unknown"), "unknown")
  expect_identical(resolve(NULL, "t_1_a"), "t_1_a")
})

test_that("archiving by local id stores the session id and unarchive clears both", {
  map_path <- withr::local_tempfile(fileext = ".rds")
  archived_path <- withr::local_tempfile(fileext = ".rds")
  saveRDS(list(t_1_a = "uuid-1"), map_path)
  shinyAssistantUI:::.claude_archive_session(archived_path, map_path, "/p", "t_1_a", TRUE)
  expect_identical(shinyAssistantUI:::.read_archived_ids(archived_path, "/p"), "uuid-1")
  # A legacy entry stored under the local id is cleared together on unarchive.
  shinyAssistantUI:::.toggle_archived_id(archived_path, "/p", "t_1_a", TRUE)
  shinyAssistantUI:::.claude_archive_session(archived_path, map_path, "/p", "t_1_a", FALSE)
  expect_length(shinyAssistantUI:::.read_archived_ids(archived_path, "/p"), 0L)
})
