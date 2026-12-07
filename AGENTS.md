# AGENTS.md

Agent-facing operating guide for **shinyAssistantUI** (R Shiny htmlwidget wrapping
`@assistant-ui/react`). The canonical, detailed project doc is **[CLAUDE.md](./CLAUDE.md)** —
read it for architecture, the R↔JS bridge protocol, test coverage, and design history.
This file front-loads the operational rules that are easy to get wrong.

## 🔴 Rule #0 — Standard workflow for any non-trivial change

Follow this pipeline for features, bug fixes, or gap-filling (skip steps only for a truly
one-line change):

1. **Update codegraph** — `codegraph sync .` for shinyAssistantUI. The engine lives in
   `~/.codegraph`; per-project indexes are in each project's `.codegraph/` (gitignored, keep
   untracked). `initialize_workspace` alone does **not** build the index — run `codegraph sync`.
2. **Dual-graph explore** — query BOTH codegraphs before writing code:
   `codegraph query|explore|node` in **shinyAssistantUI** (our wrappers) AND in
   **`assistant-ui-src/`** (upstream `@assistant-ui/react` source: 2600+ files) to find the
   official extension points / prop contracts instead of guessing.
3. **Write a plan** to `.claude/plans/NN-<slug>.md` — root cause with file:line evidence,
   the fix, back-compat notes, test plan, delivery gates, and anything explicitly deferred.
4. **Self-review the plan ~5 passes** — check correctness, edge cases, destructive-action
   safety, closure/timing traps, protocol back-compat, test coverage, no-legacy. Record the
   revisions in the plan.
5. **Test-first (RED → GREEN)** — write the failing test (vitest / testthat), watch it fail,
   implement, watch it pass. Then full `vitest` + `testthat`.
6. **Headless-browser verify** — a real `chromote` script under `tests/verify/` that drives
   the *installed* package and asserts DOM/`data-*` truth + **0 console errors**
   (see Rule #1c). This is the "did it actually work" gate, not just unit tests.

Hard constraints throughout: no `AssistantUI.legacy.tsx` imports in the live tree; do **not**
`git commit`/`push` or `npm audit fix` unless asked; keep `.kiro/` and `.codegraph/` untracked.

## 🔴 Rule #1 — After editing R **or** JS, rebuild + reinstall before testing

Example apps and verification scripts launch via `library(shinyAssistantUI)`, which loads
the **installed** package (byte-compiled `.rdb` in `~/R/.../library/`), **not** the dev
source tree. `callr::r_bg` background apps are separate processes — `devtools::load_all(".")`
does **not** reach them.

```bash
npm run build                                       # JS → dev inst/www/
R CMD INSTALL --no-multiarch --with-keep.source .   # R + inst/www/ → installed library
```

- Edited **R** (`R/*.R`) → reinstall (build not needed unless JS also changed).
- Edited **JS** (`srcjs/*`) → **build first**, then reinstall (htmlwidget serves JS from
  the *installed* `www/` via `system.file`; a dev-only build won't be seen by the browser).
- Order matters: **build → install** (install copies `inst/www/` into the package).

### 🔴 R library roots — Home installs; shared writes require permission

- **Default install target for development and verification:** the current user's Home library.
  Omit `--library`: `R CMD INSTALL --no-multiarch --with-keep.source .`.
- **Shared addins library:**
  `/usrfiles/shared-projects/users/kaiping_yang/Rlibs/rstudio-addins/R-4.4`.
- **Shared Dev library:**
  `/usrfiles/shared-projects/users/kaiping_yang/Rlibs/rstudio-addins_dev/R-4.4`.
  Write there only when the user explicitly asks to make a build available for testing; use an
  explicit `--library=...` and verify `find.package("shinyAssistantUI")` resolves there.
- **Shared Stable library (protected, highest-stability):**
  `/mnt/usrfiles/bgcrh/build/zzz_tools/rstudio-addins/shinyAssistantUI/R-4.4/`.
  This is the library root; the installed package is its `shinyAssistantUI/` child. Before every
  write, explain that this publishes to the majority-user highest-stability channel and obtain
  cautious, explicit confirmation for that release. Dev permission never implies Stable permission.
- Never clean, overwrite, or synchronize one shared library as a side effect of writing another.
  Record the target path, package version, and install timestamp after a shared install.

#### Ordinary R: select one shared library in `~/.Rprofile`

For ordinary non-`renv` R sessions, preserve the existing `.libPaths()` order (including the Home
library) and append exactly one selected shared root. Put this in `~/.Rprofile`; the same block
may be used in a non-`renv` `<project>/.Rprofile`:

```r
local({
  channel <- "shared" # "shared" | "dev" | "stable"
  libs <- c(
    shared = "/usrfiles/shared-projects/users/kaiping_yang/Rlibs/rstudio-addins/R-4.4",
    dev = "/usrfiles/shared-projects/users/kaiping_yang/Rlibs/rstudio-addins_dev/R-4.4",
    stable = "/mnt/usrfiles/bgcrh/build/zzz_tools/rstudio-addins/shinyAssistantUI/R-4.4"
  )
  lib <- libs[[channel]]
  if (dir.exists(lib) && !(lib %in% .libPaths())) .libPaths(c(.libPaths(), lib))
})
```

#### `renv` project: select one external library before activation

A project `.Rprofile` takes precedence over `~/.Rprofile`, and `renv` manages its own library
paths. Do not manually append the shared root with `.libPaths()` after activation. Select one
root and set `RENV_CONFIG_EXTERNAL_LIBRARIES` **before** sourcing `renv/activate.R`:

```r
channel <- "shared" # "shared" | "dev" | "stable"
libs <- c(
  shared = "/usrfiles/shared-projects/users/kaiping_yang/Rlibs/rstudio-addins/R-4.4",
  dev = "/usrfiles/shared-projects/users/kaiping_yang/Rlibs/rstudio-addins_dev/R-4.4",
  stable = "/mnt/usrfiles/bgcrh/build/zzz_tools/rstudio-addins/shinyAssistantUI/R-4.4"
)
lib <- libs[[channel]]
Sys.setenv(RENV_CONFIG_EXTERNAL_LIBRARIES = lib)
source("renv/activate.R")
```

Only one external library is selected, so no path separator or multi-library precedence rule is
needed. Restart R after editing either profile, then verify:

```r
.libPaths()
find.package("shinyAssistantUI")
packageVersion("shinyAssistantUI")
normalizePath(find.package("shinyAssistantUI"), winslash = "/")
# In a renv project:
renv::config$external.libraries()
```

For a one-off check, use `library(shinyAssistantUI, lib.loc = "<library-root>")`. Adding Stable
for read/use never grants permission to publish a Stable build.

If you skip this, verification can run against stale code and make new features appear missing.

## 🔴 Rule #1b — `jsonlite::toJSON()` result must be `as.character()`'d before `sendCustomMessage`

`jsonlite::toJSON(x)` returns a **`json`-classed** value. Shiny's `sendCustomMessage`
serializer runs with `json_verbatim=TRUE`, so a `json`-classed field is emitted as **raw JSON
(unquoted)** → the browser receives an **object**, not a string. If the JS side expects a
string (e.g. a tool part's `argsText`, which `ToolFallback.Args` renders as `{argsText}`),
an object there throws **React #31 "objects are not valid as a React child"** and crashes the
whole widget on render. Always: `argsText = as.character(jsonlite::toJSON(x, auto_unbox=TRUE))`.
(Bit us in the session-load path `.claude_msgs_to_thread`; the live `on_tool_call` path already
did this.)

## 🔴 Rule #1c — Browser verification MUST capture console errors + test the history path

Selector-based checks (`querySelector('.aui-root')`, `.click()` by selector) are **position-
and crash-blind**: they pass even when a component renders **off-screen** (radix popper mis-
anchor) or when React throws inside an **error boundary**. Every chromote check should also:
- **Capture console errors / exceptions** (`Runtime.consoleAPICalled` + `Runtime.exceptionThrown`)
  and assert none look like `Minified React error` / `not valid as a React child`.
- Exercise the **session-load / restore-from-history path** (not just live streaming) — several
  bugs only surface when historical messages (esp. tool calls with `file_path` etc.) are
  re-rendered on open. See `tests/verify/verify_session_load.R`.
- For popovers/menus, assert the opened element is **in the viewport** (getBoundingClientRect),
  not merely present in the DOM.

## 🔴 Rule #2 — Never `pkill -f <pattern>` from your own shell

`pkill -9 -f chrome` (or any `-f <str>`) matches the pkill command's **own** argv, which
contains that string → it **SIGKILLs its own shell** before finishing. This masquerades as
an OOM kill. Use exact-name match or kill via R instead:

```bash
pkill -9 -x chrome            # -x = exact process name, won't match the shell
pkill -9 -f headless_shell    # ONLY safe if "headless_shell" is NOT in your command line
```
```r
try(b$parent$get_browser()$get_process()$kill(), silent = TRUE)   # from chromote
```

## 🔴 Rule #4 — Packaged claude-kiro installer must match the team folder

`inst/claude-kiro/setup-claude-kiro` is a copy of
`/mnt/usrfiles/bgcrh/build/zzz_tools/Rspace/setup-claude-kiro` (repo `teal/Rspace`), shipped so
users without access to the team folder can upgrade claude-kiro. `SOURCE.json` records the
source commit and file hashes. `tests/testthat/test-claude-kiro-copy.R` fails whenever the team
folder changes, and the local `.git/hooks/pre-commit` blocks commits. Then run
`bash tools/sync-claude-kiro.sh sync`, review the diff, and tell the user what changed upstream.
Never edit the copy by hand; change the team folder first.

## Verify in a real browser

Use `chromote` (real headless Chromium) — see the `shiny-browser-verify` skill and
`tests/verify/`. Reads DOM `data-*` attributes as ground truth. Drive the real composer
(contenteditable) via CDP `Input.insertText` + Enter key; don't shortcut with
`Shiny.setInputValue` (lazy per-thread callback registration would be skipped).

- Backends: ellmer AND ClaudeAgentSDK (via copilot-api at `:4141`). Load creds with
  `readRenviron(".Renviron")` **inside** the `callr` function (a fresh R process won't
  auto-read the project `.Renviron`).
- Batch example checks: `tests/verify/verify_examples_range.R <start> <end>` — split across
  **sub-agents** (separate process trees, ≤1 Chrome each) to stay under the shared cgroup
  memory limit (`cat /sys/fs/cgroup/memory.max`); strict per-app Chrome cleanup.
- SDK-alignment checks: `tests/verify/verify_sdk_alignment.R`, `verify_task_progress.R`.

## 🔴 Rule #3 — Use the project bounded-verification skill

For non-trivial verification in this workspace, invoke the project skill instead of launching
an unbounded full suite manually:

```text
/shinyassistantui-verify targeted|js-full|r-full|browser|full|resume|benchmark
```

The skill lives at `.claude/skills/shinyassistantui-verify/SKILL.md` (canonical; `.kiro/skills/` holds
symlinks so Kiro and Claude Code share one copy; both folders stay untracked) and calls its reusable
`scripts/run-verification-bounded.mjs` runner. Its batch limits, Linux child-subreaper plus
TERM→KILL descendant cleanup, fingerprinted resume state, HOME-only install boundary, per-batch progress,
and final evidence report are mandatory. Keep `.kiro/` untracked as required by Rule #0.
A cancelled or timed-out outer tool call is not cleanup evidence: confirm the exact owned child
processes exited before starting replacement work. Never rerun an already evidenced successful
batch merely to improve output wording.

Real-RStudio checks (addin launch as Background Job, white screen, rstudioapi, storage migration on a
copy of user data): project cases in `.claude/skills/shinyassistantui-ide-cases/`, built on the
user-level generic helper `~/.claude/skills/rstudio-ide-verify/` (standalone rsession + headless Chromium).

## Test & regress

```bash
node .claude/skills/shinyassistantui-verify/scripts/run-verification-bounded.mjs js
node .claude/skills/shinyassistantui-verify/scripts/run-verification-bounded.mjs r
```

Use `--files` for targeted checks and `--resume` only with a matching runner fingerprint.

The whole testthat suite runs again in **one** R process (`devtools::test()` or `load_all` +
`testthat::test_dir("tests/testthat")`; about 4.5 min on a `large` pod, OPT-023); per-file shards
remain fine. Keep it that way: a test must not leave a recurring `later` timer, because a later
`shiny::testServer()` `session$getOutput()` waits for an empty later loop and hangs forever. Build
Claude handlers in tests with `local_claude_handler()` (helper; defers `attr(handler, "cleanup")`),
defer `attr(app, "shinyAssistantUI_cleanup")()` for `.claude_chat_app()`, and cancel self-rescheduling
tickers. `test-zzz-later-loop-hygiene.R` (runs last) fails on a leak that survives to the end;
to find a leaker, run each file in its own process and check `later::loop_empty()` after a short drain.

## Git

- Branch `feat/registry-migration`; `main` = v0.1.0 stable backup — do **not** merge without
  explicit confirmation.
- Push via SSH; GitHub token in `~/.Renviron` (`GITHUB_TOKEN`), no `gh` CLI.
- `.ellmer_sessions/` stays gitignored (chat data).
- Chinese comments in R are fine for CRAN; only **non-ASCII in string literals** triggers a
  WARNING (escape with `\uXXXX`).

## ClaudeAgentSDK notes

- R SDK talks to the `claude` CLI subprocess (stream-json), not the Python package.
- `/compact` has **no** SDK method (verified across R / local-python / official-github); it's
  a CLI slash command sent through the input stream (`client$send("/compact")`).
- Control ops as slash **actions** (client-side, not sent to AI): `/model`, `/permissions`,
  `/context`, `/compact`, `/mcp`, `/resume`, `/clear`, fork/tag/stoptask — dispatched by
  `make_claude_handler`'s `action_handler`, auto-wired by `assistantUIServer`.
- Aligned SDK→UI signals: cost/usage footer, subagent/Task progress cards (+ Stop → `stop_task`),
  rate-limit banner, status line, command auto-discovery (`get_server_info`), server-tool badge,
  approval card title/displayName/description, `task_updated` terminal state, hook-event status.
- SDK now at **v0.2.5** (installed): parses `server_tool_use`/`advisor_tool_result`/`task_updated`/
  `HookEventMessage`; `PermissionRequestMessage` has title/display_name/description;
  `ResultMessage` has api_error_status/deferred_tool_use; options add
  include_hook_events/strict_mcp_config/skills.
- **Real-machine data-shape finding (copilot-api :4141 + claude CLI, 2026-07-06)**: a web-search
  prompt yields content blocks `thinking/tool_use/text` only — **`server_tool_use` does NOT
  appear**; WebSearch arrives as a **client `tool_use` (name `WebSearch`)** and renders as a
  normal tool card. So the 🌐 server-tool badge path is **correct but dormant** on this backend
  (fixture-verified, ready if a backend emits `server_tool_use`/`advisor_tool_result`).
  `HookEventMessage` **is emitted by default** here (no `include_hook_events` needed) and does
  not disrupt rendering. Re-confirm server-tool shape if you switch to a backend that runs
  Anthropic server-side tools (advisor/web_search server variants).
