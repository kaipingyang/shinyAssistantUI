# OPT-028: the R <-> JS protocol manifest (inst/protocol/manifest.json) and the
# shared fixtures (inst/protocol/fixtures). Needs the source tree (srcjs/ and
# tools/ are not in the built package), so it skips when run from an install.

protocol_test_root <- function() {
  root <- normalizePath(test_path("..", ".."), mustWork = FALSE)
  helpers <- file.path(root, "tools", "protocol-helpers.R")
  if (!file.exists(helpers) || !dir.exists(file.path(root, "srcjs"))) {
    skip("needs the source tree (srcjs/, tools/)")
  }
  sys.source(helpers, envir = environment(protocol_test_root))
  root
}

test_that("the manifest lists exactly the names both sides use", {
  root <- protocol_test_root()
  problems <- protocol_problems(root)
  expect(length(problems) == 0L,
         paste0("Run `Rscript tools/protocol.R update` and write the notes:\n",
                paste(problems, collapse = "\n")))
  m <- protocol_read_manifest(root)
  expect_true(length(m$messages) >= 50L)
  expect_true(length(m$inputs) >= 40L)
})

test_that("every manifest addon points at real messages, inputs and JS files", {
  root <- protocol_test_root()
  m <- protocol_read_manifest(root)
  for (key in names(m$addons)) {
    a <- m$addons[[key]]
    for (msg in unlist(a$messages)) expect_true(msg %in% names(m$messages), info = paste(key, msg))
    for (inp in unlist(a$inputs)) expect_true(inp %in% names(m$inputs), info = paste(key, inp))
    for (f in unlist(a$js)) expect_true(file.exists(file.path(root, "srcjs", f)), info = paste(key, f))
    expect_true(nzchar(a$note %||% ""), info = paste(key, "needs a note"))
  }
})

test_that("the check catches a name added on one side only", {
  root <- protocol_test_root()
  fake <- withr::local_tempdir()
  for (d in c("R", "srcjs", "inst/protocol")) dir.create(file.path(fake, d), recursive = TRUE)
  file.create(file.path(fake, "DESCRIPTION"))
  writeLines(c("f <- function(s, id) {",
               "  s$sendCustomMessage(paste0(id, \":known\"), list())",
               "  s$sendCustomMessage(paste0(id, \":r-only-new\"), list())",
               "  s$input[[paste0(id, \"_answer\")]]",
               "}"), file.path(fake, "R", "a.R"))
  writeLines(c("Shiny.addCustomMessageHandler(`${id}:known`, f);",
               "Shiny.setInputValue(`${id}_answer`, 1);",
               "Shiny.setInputValue(`${id}_js_only_new`, 1);"), file.path(fake, "srcjs", "a.ts"))
  writeLines(jsonlite::toJSON(list(
    version = 1L,
    messages = list(known = list(direction = "r_to_js")),
    inputs = list(answer = list(direction = "js_to_r")),
    addons = structure(list(), names = character())
  ), auto_unbox = TRUE), file.path(fake, "inst", "protocol", "manifest.json"))
  problems <- protocol_problems(fake)
  expect_true(any(grepl("message sent by R but not in manifest: r-only-new", problems, fixed = TRUE)))
  expect_true(any(grepl("input in JS but not in manifest: js_only_new", problems, fixed = TRUE)))
  expect_false(any(grepl(": known$|: answer$", problems)))
})

test_that("R still produces exactly the shared fixtures", {
  root <- protocol_test_root()
  dir <- protocol_fixture_dir(root)
  files <- list.files(dir, pattern = "\\.json$", recursive = TRUE)
  cases <- protocol_fixture_cases()
  expect_setequal(sub("\\.json$", "", files), names(cases))
  for (name in names(cases)) {
    stored <- jsonlite::fromJSON(file.path(dir, paste0(name, ".json")), simplifyVector = FALSE)
    produced <- jsonlite::fromJSON(protocol_fixture_json(cases[[name]]), simplifyVector = FALSE)
    expect(identical(produced, stored),
           sprintf("fixture %s changed; if intended run `Rscript tools/protocol.R fixtures`:\n%s",
                   name, protocol_fixture_json(cases[[name]])))
  }
})
