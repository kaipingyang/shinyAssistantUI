# The shipped claude-kiro launcher against a fake kiro.rs: a proxy started with
# an older Kiro API key is restarted, one with the current key is reused.
# Everything runs in a temporary HOME with dummy keys; no real proxy is touched.

launcher_path <- function() {
  dir <- system.file("claude-kiro", "setup-claude-kiro", package = "shinyAssistantUI")
  if (!nzchar(dir)) dir <- testthat::test_path("..", "..", "inst", "claude-kiro", "setup-claude-kiro")
  normalizePath(file.path(dir, "bin", "claude-kiro"), mustWork = FALSE)
}

fake_kiro_rs <- '#!/usr/bin/env -S python3 -I
import http.server, json, sys
if "--version" in sys.argv:
    print("kiro-rs 0.0.0"); sys.exit()
port = json.load(open("config.json"))["port"]
class H(http.server.BaseHTTPRequestHandler):
    def reply(self, body):
        data = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        self.reply({"data": []})
    def do_POST(self):
        self.rfile.read(int(self.headers.get("content-length", 0)))
        self.reply({"content": [{"type": "text", "text": "OK"}]})
    def log_message(self, *a):
        pass
http.server.HTTPServer(("127.0.0.1", port), H).serve_forever()
'

launcher_env <- function(home) {
  c(
    HOME = home,
    KIRO_RS_HOME = file.path(home, "kiro-rs-home"),
    PATH = Sys.getenv("PATH"),
    LANG = "C.UTF-8"
  )
}

new_launcher_home <- function() {
  home <- withr::local_tempdir(.local_envir = parent.frame())
  kh <- file.path(home, "kiro-rs-home")
  dir.create(kh)
  writeLines(fake_kiro_rs, file.path(kh, "kiro-rs"))
  Sys.chmod(file.path(kh, "kiro-rs"), "0755")
  home
}

set_dummy_key <- function(home, key) {
  writeLines(sprintf("export KIRO_API_KEY=%s", key), file.path(home, ".bashrc"))
}

run_launcher <- function(home, ...) {
  processx::run(launcher_path(), c(...), env = launcher_env(home), error_on_status = FALSE, timeout = 30)
}

proxy_pid_of <- function(home) {
  f <- Sys.glob(file.path(home, "kiro-rs-home", "hosts", "*", "run", "kiro-rs.pid"))
  if (length(f) != 1L || !file.exists(f)) return(NA_integer_)
  as.integer(readLines(f, warn = FALSE)[[1]])
}

# Whether the dummy key is in the process environment (dummy values only).
proc_has_key <- function(pid, key) {
  env <- readBin(sprintf("/proc/%d/environ", pid), "raw", 1e6)
  env[env == as.raw(0)] <- as.raw(10)
  paste0("KIRO_API_KEY=", key) %in% strsplit(rawToChar(env), "\n", fixed = TRUE)[[1]]
}

proc_is_session_leader <- function(pid) {
  stat <- readLines(sprintf("/proc/%d/stat", pid), warn = FALSE)
  fields <- strsplit(sub("^.*\\) ", "", stat), " ")[[1]]
  as.integer(fields[[4]]) == pid # field 6 (session id) after pid and comm are cut
}

kill_proxy <- function(home) {
  pid <- proxy_pid_of(home)
  if (!is.na(pid)) tools::pskill(pid)
}

skip_if_no_launcher_tools <- function() {
  skip_on_cran()
  skip_if_not(.Platform$OS.type == "unix" && dir.exists("/proc"), "needs /proc")
  for (tool in c("bash", "python3", "curl", "flock", "setsid")) {
    skip_if(!nzchar(Sys.which(tool)), paste(tool, "not available"))
  }
  skip_if(!file.exists(launcher_path()), "launcher not shipped")
}

test_that("a proxy started with an old Kiro key is restarted; the current key is reused", {
  skip_if_no_launcher_tools()
  home <- new_launcher_home()
  withr::defer(kill_proxy(home))

  set_dummy_key(home, "ksk_dummyA")
  r1 <- run_launcher(home, "--ensure-proxy")
  expect_identical(r1$status, 0L)
  expect_match(r1$stdout, "^PROXY\\|[0-9]+\\|")
  pid1 <- proxy_pid_of(home)
  expect_true(proc_has_key(pid1, "ksk_dummyA"))

  r2 <- run_launcher(home, "--ensure-proxy")
  expect_identical(r2$status, 0L)
  expect_identical(proxy_pid_of(home), pid1)
  expect_no_match(r2$stderr, "key changed")

  set_dummy_key(home, "ksk_dummyB")
  r3 <- run_launcher(home, "--ensure-proxy")
  expect_identical(r3$status, 0L)
  expect_match(r3$stderr, "the Kiro API key changed since the proxy started")
  pid2 <- proxy_pid_of(home)
  expect_false(identical(pid2, pid1))
  expect_true(proc_has_key(pid2, "ksk_dummyB"))
  expect_true(proc_is_session_leader(pid2))
  expect_false(tools::pskill(pid1, 0L))
})

test_that("--probe restarts a kept proxy detached after a key change", {
  skip_if_no_launcher_tools()
  home <- new_launcher_home()
  withr::defer(kill_proxy(home))

  set_dummy_key(home, "ksk_dummyA")
  expect_identical(run_launcher(home, "--ensure-proxy")$status, 0L)
  pid1 <- proxy_pid_of(home)

  set_dummy_key(home, "ksk_dummyB")
  r <- run_launcher(home, "--probe", "claude-test-1")
  expect_identical(r$status, 0L)
  expect_match(r$stdout, "^PROBE\\|claude-test-1\\|OK\\|")
  pid2 <- proxy_pid_of(home)
  expect_false(identical(pid2, pid1))
  # The keep file outlives the probe: the proxy is still up and in its own session.
  expect_true(tools::pskill(pid2, 0L))
  expect_true(proc_is_session_leader(pid2))
  expect_true(proc_has_key(pid2, "ksk_dummyB"))
})

test_that("--stop-proxy in use keeps the stdout protocol and hints at --probe", {
  skip_if_no_launcher_tools()
  home <- new_launcher_home()
  withr::defer(kill_proxy(home))
  sleeper <- processx::process$new("sleep", "60")
  withr::defer(sleeper$kill())

  set_dummy_key(home, "ksk_dummyA")
  expect_identical(run_launcher(home, "--ensure-proxy")$status, 0L)
  sessions <- Sys.glob(file.path(home, "kiro-rs-home", "hosts", "*", "run", "sessions"))
  file.create(file.path(sessions, sleeper$get_pid()))

  r <- run_launcher(home, "--stop-proxy")
  expect_identical(r$status, 0L)
  expect_identical(r$stdout, "PROXY|in-use|1\n")
  expect_match(r$stderr, "--probe <model>` restarts it with the new key", fixed = TRUE)
})
