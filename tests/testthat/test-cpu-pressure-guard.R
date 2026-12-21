.cpu_fake_scheduler <- function() {
  state <- new.env(parent = emptyenv())
  state$items <- list()
  state$serial <- 0L
  list(
    schedule = function(callback, delay) {
      state$serial <- state$serial + 1L
      item <- new.env(parent = emptyenv())
      item$callback <- callback
      item$delay <- delay
      item$cancelled <- FALSE
      state$items[[as.character(state$serial)]] <- item
      function() item$cancelled <- TRUE
    },
    run_next = function(before = NULL) {
      for (key in names(state$items)) {
        item <- state$items[[key]]
        state$items[[key]] <- NULL
        if (!isTRUE(item$cancelled)) {
          if (is.function(before)) before(item$delay)
          item$callback()
          return(invisible(item$delay))
        }
      }
      invisible(NULL)
    },
    pending = function() sum(vapply(
      state$items, function(item) !isTRUE(item$cancelled), logical(1)
    ))
  )
}

.cpu_guard_config <- function(...) utils::modifyList(list(
  enabled = TRUE,
  soft_pss_bytes = 100, hard_pss_bytes = 200,
  soft_rss_bytes = 125, hard_rss_bytes = 225,
  consecutive_samples = 2L, hysteresis = 0.8,
  active_interval = 1, idle_interval = 5, settle_delay = 2
), list(...))

.cpu_sample <- function(psi_some = NULL, pss = 50) list(
  available = TRUE, source = "smaps_rollup",
  pss_bytes = pss, rss_bytes = pss + 10,
  captured_at = Sys.time(),
  cgroup_cpu_pressure = list(some = psi_some, full = NULL)
)

test_that("cpu.stat and cpu.pressure are parsed with the cgroup sample", {
  root <- tempfile("cpu-proc-")
  cgroup <- tempfile("cpu-cgroup-")
  pid <- 4343L
  dir.create(file.path(root, pid), recursive = TRUE)
  dir.create(cgroup)
  on.exit(unlink(c(root, cgroup), recursive = TRUE), add = TRUE)
  writeLines("VmRSS: 2048 kB", file.path(root, pid, "status"))
  writeLines("4096", file.path(cgroup, "memory.current"))
  writeLines(c("usage_usec 123456789", "user_usec 100", "system_usec 23",
               "nr_periods 50", "nr_throttled 7", "throttled_usec 250000"),
             file.path(cgroup, "cpu.stat"))
  writeLines(c("some avg10=62.50 avg60=10.00 avg300=1.00 total=999",
               "full avg10=0.00 avg60=0.00 avg300=0.00 total=0"),
             file.path(cgroup, "cpu.pressure"))
  at <- as.POSIXct("2026-12-01 09:00:00", tz = "UTC")
  value <- .read_linux_memory_snapshot(
    pid = pid, proc_root = root, cgroup_root = cgroup, now = function() at,
    include_pss = FALSE
  )
  expect_identical(value$cgroup_cpu_stat$usage_usec, 123456789)
  expect_identical(value$cgroup_cpu_stat$nr_throttled, 7)
  expect_identical(value$cgroup_cpu_stat$throttled_usec, 250000)
  expect_identical(value$cgroup_cpu_pressure, list(some = 62.5, full = 0))
  expect_identical(value$cpu_captured_at, at)

  # Missing files stay unknown; they do not become zero.
  unlink(file.path(cgroup, c("cpu.stat", "cpu.pressure")))
  missing <- .read_linux_memory_snapshot(
    pid = pid, proc_root = root, cgroup_root = cgroup, now = function() at,
    include_pss = FALSE
  )
  expect_null(missing$cgroup_cpu_stat$usage_usec)
  expect_identical(missing$cgroup_cpu_pressure, list(some = NULL, full = NULL))
  expect_null(missing$cpu_captured_at)

  skipped <- .read_linux_memory_snapshot(
    pid = pid, proc_root = root, cgroup_root = cgroup, now = function() at,
    include_pss = FALSE, include_cgroup = FALSE
  )
  expect_null(skipped$cpu_captured_at)
})

test_that("production sampler reads cpu files only on the cgroup cadence", {
  root <- tempfile("cpu-cadence-")
  pid <- 4444L
  cgroup <- file.path(root, "cgroup")
  dir.create(file.path(root, pid), recursive = TRUE)
  dir.create(cgroup)
  on.exit(unlink(root, recursive = TRUE), add = TRUE)
  writeLines("VmRSS: 2048 kB", file.path(root, pid, "status"))
  writeLines("4096", file.path(cgroup, "memory.current"))
  writeLines("usage_usec 1000", file.path(cgroup, "cpu.stat"))
  writeLines("some avg10=1.00 total=1", file.path(cgroup, "cpu.pressure"))
  clock <- as.POSIXct("2026-12-01 09:00:00", tz = "UTC")
  sampler <- .new_linux_memory_guard_sampler(
    cgroup_every = 3L, pid = pid, proc_root = root, cgroup_root = cgroup,
    now = function() clock
  )
  first <- sampler()
  writeLines("usage_usec 9000", file.path(cgroup, "cpu.stat"))
  writeLines("some avg10=80.00 total=2", file.path(cgroup, "cpu.pressure"))
  clock <- clock + 1
  second <- sampler()
  expect_identical(second$cgroup_cpu_stat$usage_usec, 1000)
  expect_identical(second$cgroup_cpu_pressure$some, 1)
  expect_identical(second$cpu_captured_at, first$cpu_captured_at)
  clock <- clock + 1
  third <- sampler()
  expect_identical(third$cgroup_cpu_stat$usage_usec, 9000)
  expect_identical(third$cgroup_cpu_pressure$some, 80)
  expect_identical(third$cpu_captured_at, clock)
})

test_that("guard tick drift is measured as event-loop lag and is bounded", {
  now <- 1000
  scheduler <- .cpu_fake_scheduler()
  guard <- .new_memory_pressure_guard(
    sample = function() .cpu_sample(),
    busy_snapshot = function() list(busy = FALSE),
    gc_full = function() invisible(NULL),
    schedule = scheduler$schedule,
    config = .cpu_guard_config(),
    clock = function() now
  )
  guard$start()
  # The first tick is due immediately; it fires on time.
  scheduler$run_next()
  lag <- guard$snapshot()$loop_lag
  expect_identical(lag$latest_seconds, 0)
  # Next tick is due 5 s later; a 2 s synchronous block delays it.
  scheduler$run_next(before = function(delay) now <<- now + delay + 2)
  lag <- guard$snapshot()$loop_lag
  expect_equal(lag$latest_seconds, 2)
  expect_equal(lag$max_seconds, 2)
  expect_identical(lag$measured_at, now)
  # An early clock (skew backwards) clamps at zero instead of going negative.
  scheduler$run_next(before = function(delay) now <<- now + delay - 3)
  expect_identical(guard$snapshot()$loop_lag$latest_seconds, 0)
  expect_equal(guard$snapshot()$loop_lag$max_seconds, 2)
  # The window max forgets lag older than 60 s, and the ring stays bounded.
  for (i in seq_len(40)) scheduler$run_next(before = function(delay) now <<- now + delay)
  expect_identical(guard$snapshot()$loop_lag$max_seconds, 0)
  expect_lte(guard$snapshot()$loop_lag$ring_size, 32L)
  # The observed sample carries the lag summary for the Orb.
  expect_true(is.list(guard$snapshot()$latest$loop_lag))
  expect_identical(scheduler$pending(), 1L)
  guard$dispose()
})

test_that("high CPU PSI pauses background admission but never explicit work", {
  psi <- 10
  guard <- .new_memory_pressure_guard(
    sample = function() .cpu_sample(psi_some = psi),
    busy_snapshot = function() list(busy = FALSE),
    gc_full = function() invisible(NULL),
    schedule = function(callback, delay) function() NULL,
    config = .cpu_guard_config(),
    clock = function() 1000
  )
  guard$observe()
  expect_true(guard$allows("warmup"))
  expect_identical(guard$snapshot()$cpu$state, "normal")
  psi <- 75
  guard$observe()
  expect_identical(guard$snapshot()$cpu$state, "high")
  expect_identical(guard$snapshot()$cpu$reason, "psi")
  for (op in c("warmup", "proactive", "auto_continue")) expect_false(guard$allows(op))
  for (op in c("foreground", "compact", "resume", "reload", "approval", "interrupt"))
    expect_true(guard$allows(op))
  expect_identical(guard$snapshot()$state, "normal")
  psi <- 49
  guard$observe()
  expect_true(guard$allows("warmup"))
})

test_that("an event-loop stall pauses background work for the hold window only", {
  now <- 1000
  scheduler <- .cpu_fake_scheduler()
  guard <- .new_memory_pressure_guard(
    sample = function() .cpu_sample(),
    busy_snapshot = function() list(busy = FALSE),
    gc_full = function() invisible(NULL),
    schedule = scheduler$schedule,
    config = .cpu_guard_config(loop_lag_hold_seconds = 30),
    clock = function() now
  )
  guard$start()
  scheduler$run_next()
  expect_true(guard$allows("warmup"))
  scheduler$run_next(before = function(delay) now <<- now + delay + 0.5)
  expect_true(guard$allows("warmup"))
  scheduler$run_next(before = function(delay) now <<- now + delay + 2)
  expect_false(guard$allows("warmup"))
  expect_true(guard$allows("foreground"))
  expect_identical(guard$snapshot()$cpu$reason, "loop_lag")
  now <- now + 29
  expect_false(guard$allows("warmup"))
  now <- now + 2
  expect_true(guard$allows("warmup"))
  guard$dispose()
})

test_that("unknown CPU data and a disabled guard admit background work", {
  guard <- .new_memory_pressure_guard(
    sample = function() list(available = TRUE, pss_bytes = 50, rss_bytes = 60),
    busy_snapshot = function() list(busy = FALSE),
    gc_full = function() invisible(NULL),
    schedule = function(callback, delay) function() NULL,
    config = .cpu_guard_config()
  )
  guard$observe()
  expect_true(guard$allows("warmup"))
  expect_identical(guard$snapshot()$cpu$state, "unknown")
  disabled <- .new_memory_pressure_guard(
    sample = function() .cpu_sample(psi_some = 99),
    busy_snapshot = function() list(busy = FALSE),
    gc_full = function() invisible(NULL),
    schedule = function(callback, delay) function() NULL,
    config = .cpu_guard_config(enabled = FALSE)
  )
  disabled$observe()
  expect_true(disabled$allows("warmup"))
})

test_that("CPU thresholds are normalized", {
  config <- .normalize_memory_guard_config(list(
    cpu_psi_some_high = 150, loop_lag_high_seconds = -1, loop_lag_hold_seconds = "x"
  ))
  defaults <- .memory_guard_default_config()
  expect_identical(config$cpu_psi_some_high, defaults$cpu_psi_some_high)
  expect_identical(config$loop_lag_high_seconds, defaults$loop_lag_high_seconds)
  expect_identical(config$loop_lag_hold_seconds, defaults$loop_lag_hold_seconds)
  expect_identical(defaults$cpu_psi_some_high, 50)
  expect_identical(defaults$loop_lag_high_seconds, 1)
  expect_identical(defaults$loop_lag_hold_seconds, 30)
})

test_that("cpu.max gives the core limit; max means unlimited, bad lines stay unknown", {
  path <- tempfile("cpu-max-")
  on.exit(unlink(path), add = TRUE)
  writeLines("400000 100000", path)
  expect_identical(.memory_parse_cpu_max(path), list(quota = 4e5, period = 1e5))
  writeLines("max 100000", path)
  expect_identical(.memory_parse_cpu_max(path), list(quota = Inf, period = 1e5))
  for (bad in c("", "max", "abc 100000", "400000 0", "-5 100000")) {
    writeLines(bad, path)
    expect_identical(.memory_parse_cpu_max(path), list(quota = NULL, period = NULL), info = bad)
  }
  expect_identical(.memory_parse_cpu_max(tempfile("absent-")), list(quota = NULL, period = NULL))
})
