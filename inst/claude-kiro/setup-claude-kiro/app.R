# app.R — Guided installer for Claude Code on Kiro models (claude-kiro), bslib.
#
# SINGLE-FILE by design (same as setup-claude-copilot/app.R): works when you
# can only Ctrl+Enter code into an R console. No source() of sibling files.
#
# Run it EITHER way:
#   1) open this file in RStudio / VS Code and click Run App, or
#      shiny::runApp("<this folder>/app.R")   (works wherever the folder is), OR
#   2) Select-all + Ctrl+Enter to send the whole file to the console
#      (the folder is found from the file open in the editor).
#
# All real work is done by setup-claude-kiro/{setup.sh,lib/steps.sh}.
# Needs only shiny, bslib, processx and later (no icon packages).

library(shiny)
library(bslib)

ico <- function(sym, class = NULL, style = NULL) {
  span(sym, class = class, style = style, `aria-hidden` = "true")
}

# ============================================================================
# PATH RESOLUTION — find setup.sh / steps.sh
# ============================================================================
# Fixed rule: lib/ and bin/ always sit next to this app.R. The folder is taken
# from fixed places first, and the first one that holds lib/steps.sh and
# bin/claude-kiro wins: the CLAUDE_KIRO_SETUP_DIR environment variable (set by
# whoever starts the app, e.g. the shinyAssistantUI addin); this file's own
# folder (the this.path package when it happens to be installed, never
# required; source(); `Rscript app.R` via --file=; the working directory, since
# Run App / runApp() switch into the app's folder); the file open in the editor
# when the code is sent from RStudio / VS Code (Ctrl+Enter). Only when none of
# these match does it scan, as a last resort: the working directory's parents,
# then an unzipped copy up to three folders deep in the home directory (newest
# first). The home search can take tens of seconds on a large network home.
.resolve_setup_dir <- function() {
  is_setup <- function(d) {
    length(d) == 1 && !is.na(d) && nzchar(d) &&
      file.exists(file.path(d, "lib", "steps.sh")) &&
      file.exists(file.path(d, "bin", "claude-kiro"))
  }
  first_setup <- function(dirs) {
    for (d in unique(dirs)) if (is_setup(d)) return(normalizePath(d, mustWork = FALSE))
    NULL
  }
  file_dir <- function(f) {
    if (length(f) == 1 && !is.na(f) && nzchar(f))
      dirname(normalizePath(f, mustWork = FALSE))
    else character(0)
  }
  env_dir <- Sys.getenv("CLAUDE_KIRO_SETUP_DIR", "")
  if (is_setup(env_dir)) return(normalizePath(env_dir, mustWork = FALSE))
  own_dirs <- function() c(
    if (requireNamespace("this.path", quietly = TRUE))
      file_dir(tryCatch(this.path::this.path(), error = function(e) NULL)),
    file_dir(tryCatch(sys.frame(1)$ofile, error = function(e) NULL)),
    file_dir(sub("^--file=", "", grep("^--file=", commandArgs(trailingOnly = FALSE), value = TRUE)[1])),
    getwd()
  )
  editor_dir <- function() {
    file_dir(tryCatch(
      if (requireNamespace("rstudioapi", quietly = TRUE) && rstudioapi::isAvailable())
        rstudioapi::getSourceEditorContext()$path,
      error = function(e) NULL))
  }
  wd_chain <- function() {
    out <- file.path(getwd(), "setup-claude-kiro")
    d <- getwd()
    for (i in 1:6) {
      d <- dirname(d)
      out <- c(out, d, file.path(d, "setup-claude-kiro"))
      if (d == dirname(d)) break
    }
    out
  }
  home_dirs <- function() {
    home <- Sys.glob(path.expand(c("~/setup-claude-kiro", "~/*/setup-claude-kiro",
                                   "~/*/*/setup-claude-kiro", "~/*/*/*/setup-claude-kiro")))
    home[order(file.mtime(home), decreasing = TRUE)]
  }
  for (step in list(own_dirs, editor_dir, wd_chain, home_dirs)) {
    found <- first_setup(step())
    if (!is.null(found)) return(found)
  }
  NULL
}

SETUP_DIR <- .resolve_setup_dir()
if (is.null(SETUP_DIR)) {
  stop("Cannot find setup-claude-kiro/lib/steps.sh. Open setup-claude-kiro/app.R ",
       "and click Run App, or run shiny::runApp(\"<folder>/setup-claude-kiro/app.R\"); ",
       "keep app.R next to lib/ and bin/.")
}
SETUP_SH <- file.path(SETUP_DIR, "setup.sh")

# ============================================================================
# STATUS PROTOCOL
# ============================================================================
STEP_META <- list(
  claude      = list(label = "Claude Code CLI",   desc = "the command-line program"),
  onboarding  = list(label = "Skip login screen", desc = "hasCompletedOnboarding flag"),
  prereq      = list(label = "Prerequisites",     desc = "python3, curl, flock, sha256sum, tar"),
  claude_kiro = list(label = "claude-kiro",       desc = "the launcher command"),
  kiro_rs     = list(label = "kiro.rs proxy",     desc = "local Kiro proxy program"),
  api_key     = list(label = "Kiro API key",      desc = "export KIRO_API_KEY in ~/.bashrc"),
  smoke       = list(label = "End-to-end test",   desc = "one short request via claude-kiro")
)
STEP_ORDER    <- names(STEP_META)
INSTALL_STEPS <- c("claude", "onboarding", "prereq", "claude_kiro", "kiro_rs")

parse_status_lines <- function(lines) {
  hits <- grep("^STATUS\\|", lines, value = TRUE)
  if (length(hits) == 0) {
    return(data.frame(id = character(), state = character(),
                      msg = character(), stringsAsFactors = FALSE))
  }
  parts <- strsplit(hits, "\\|")
  do.call(rbind, lapply(parts, function(p) {
    data.frame(id = p[2], state = p[3],
               msg = if (length(p) >= 4) paste(p[4:length(p)], collapse = "|") else "",
               stringsAsFactors = FALSE)
  }))
}

check_one <- function(id) {
  out <- tryCatch(
    processx::run("bash", c(SETUP_SH, "check1", id), error_on_status = FALSE)$stdout,
    error = function(e) "")
  s <- parse_status_lines(strsplit(out, "\n", fixed = TRUE)[[1]])
  if (nrow(s)) s[1, ] else
    data.frame(id = id, state = "TODO", msg = "not checked", stringsAsFactors = FALSE)
}

progress_frac <- function(df) {
  sum(df$state == "DONE") / nrow(df)
}

# ============================================================================
# ASYNC PROCESS ENGINE
# ============================================================================
start_proc <- function(args) {
  processx::process$new("bash", args, stdout = "|", stderr = "|", supervise = TRUE)
}

drain_lines <- function(p) {
  out <- character(0)
  if (p$is_alive() || p$has_output_connection())
    out <- c(out, tryCatch(p$read_output_lines(), error = function(e) character(0)))
  if (p$is_alive() || p$has_error_connection())
    out <- c(out, tryCatch(p$read_error_lines(), error = function(e) character(0)))
  # drop ANSI colour codes from the CLI renderer
  gsub("\033\\[[0-9;]*m", "", out)
}

# Saves the key through `setup.sh api_key`, handing it over on stdin: it never
# appears on a command line, in the log or in a file other than ~/.bashrc.
save_api_key <- function(key) {
  p <- processx::process$new("bash", c(SETUP_SH, "api_key"),
                             stdin = "|", stdout = "|", stderr = "|")
  p$write_input(paste0(key, "\n"))
  close(p$get_input_connection())
  p$wait(15000)
  if (p$is_alive()) p$kill()
  out <- c(p$read_all_output_lines(), p$read_all_error_lines())
  list(ok = identical(p$get_exit_status(), 0L), lines = gsub("\033\\[[0-9;]*m", "", out))
}

# ============================================================================
# UI HELPERS
# ============================================================================
state_icon <- function(state) {
  switch(state,
    DONE  = ico("✔", class = "text-success"),
    WARN  = ico("⚠", class = "text-warning"),
    ERROR = ico("✖", class = "text-danger"),
    CHECKING = span(class = "spinner-border spinner-border-sm text-warning"),
    ico("○", class = "text-secondary"))
}
state_badge <- function(state) {
  if (identical(state, "CHECKING"))
    return(span(class = "badge rounded-pill bg-warning-subtle text-warning-emphasis", "CHECKING"))
  cls <- switch(state, DONE = "text-bg-success", WARN = "text-bg-warning",
                ERROR = "text-bg-danger", "text-bg-secondary")
  span(class = paste("badge", cls), state)
}

KIRO_APP_URL  <- "https://app.kiro.dev/settings/api-keys"
KIRO_DOCS_URL <- "https://kiro.dev/docs/getting-started/authentication/#api-key-authentication-cli"

# Open-external-link helper for the Posit iframe (same as the Copilot
# installer): a button that tries window.open, plus a copy-URL button, since
# popups are often blocked inside the Workbench iframe.
ext_link <- function(url, label, btn_id) {
  tagList(
    tags$a(class = "btn btn-primary w-100 mb-2",
           href = url, target = "_blank", rel = "noopener noreferrer",
           onclick = sprintf(
             "try{window.open('%s','_blank','noopener');}catch(e){} return true;", url),
           ico("↗"), paste0(" ", label)),
    div(class = "small text-muted mb-1",
        "If nothing opens (iframe blocks popups), copy this URL and paste it into a new browser tab:"),
    tags$button(id = btn_id,
      class = "btn btn-outline-primary font-monospace w-100 mb-2",
      style = "word-break:break-all; white-space:normal; text-align:left; font-size:12px;",
      onclick = sprintf(
        "(function(btn){navigator.clipboard.writeText('%s').then(function(){
           btn.classList.remove('btn-outline-primary'); btn.classList.add('btn-success');
           btn.innerHTML='\\u2714 Copied! Paste it into a new browser tab';
           setTimeout(function(){btn.classList.add('btn-outline-primary');btn.classList.remove('btn-success');
             btn.innerHTML='%s \\uD83D\\uDCCB';},2500);
         }).catch(function(){btn.innerHTML='Select and copy manually: %s';});})(this)",
        url, url, url),
      paste0(url, " 📋"))
  )
}

# ============================================================================
# UI
# ============================================================================
ui <- page_sidebar(
  title = tagList(ico("🤖"), " Claude Code on Kiro — Guided Installer"),
  theme = bs_theme(version = 5, preset = "shiny", primary = "#7c3aed"),
  fillable = FALSE,

  sidebar = sidebar(
    width = 360, open = TRUE,
    card(
      card_header(ico("⚙"), " Part 1 — Automatic install"),
      card_body(
        p(class = "small text-muted mb-2",
          "Installs Claude Code (if missing), the ", tags$code("claude-kiro"),
          " command and the kiro.rs proxy. Finished steps are skipped, so you can ",
          "click it again any time to repair or upgrade."),
        input_task_button("btn_install", "✨ Install / repair / upgrade"),
        actionButton("btn_refresh", "↻ Re-check status",
                     class = "btn-outline-secondary w-100 mt-2")
      )
    ),
    card(
      card_header(ico("⚙"), " Settings"),
      card_body(
        p(class = "small text-muted mb-2",
          "Optional — claude-kiro already starts with sensible default models. ",
          "Change or test them here once setup is done; applies to newly started claude-kiro."),
        actionButton("btn_settings", "⚙ Choose models",
                     class = "btn-outline-primary w-100")
      )
    ),
    card(
      card_header(ico("ℹ"), " What this changes"),
      card_body(class = "small text-muted",
        tags$ul(class = "mb-0 ps-3",
          tags$li("Adds ", tags$code("~/.local/bin/claude-kiro"), "."),
          tags$li("Puts kiro.rs under ", tags$code("~/.local/opt/kiro-rs/"), "."),
          tags$li("Stores your key as one line in ", tags$code("~/.bashrc"),
                  " (a key already in ", tags$code("~/.Renviron"), " keeps working)."),
          tags$li(tags$b("Does not"), " change ", tags$code("~/.claude/settings.json"),
                  ": plain ", tags$code("claude"), " keeps working as before.")))
    ),
    hr(),
    div(class = "small text-muted", "Overall progress"),
    div(class = "progress", style = "height: 20px;",
        div(id = "prog_bar", class = "progress-bar", role = "progressbar",
            style = "width: 0%;", "0%")),
    uiOutput("progress_txt")
  ),

  layout_columns(
    col_widths = 12,

    card(
      card_header(ico("☑"), " Install status",
                  span(class = "ms-2 small text-muted", "(checked on open; differs per person)")),
      card_body(uiOutput("status_list"))
    ),

    card(
      card_header(ico("🔑"), " Part 2 — Your Kiro API key"),
      card_body(
        conditionalPanel("output.key_state == 'checking'",
          div(class = "text-muted",
              span(class = "spinner-border spinner-border-sm me-2"), "Checking…")),
        conditionalPanel("output.key_state == 'done'",
          div(class = "alert alert-success mb-2",
              ico("✔"), " A Kiro API key is saved — nothing to do here. ",
              actionLink("replace_key", "Replace it with a new key…"))),

        # Steps 1-2 only when a key is still needed, or on "Replace it…": with a
        # key already saved, a form asking for one was taken as "the key is missing".
        conditionalPanel("output.key_form_open",
        div(class = "border rounded p-3 mb-3",
          h6(class = "fw-bold", "Step 1 — Create a key on the Kiro website"),
          tags$ol(class = "small mb-2 ps-3",
            tags$li("Open the Kiro API Keys page below and sign in with your Kiro account."),
            tags$li("Create a new key ",
                    "(give it a name you will recognise, e.g. ", tags$code("workbench"), ")."),
            tags$li("Copy it right away — the full key (starting with ", tags$code("ksk_"),
                    ") is shown only once.")),
          ext_link(KIRO_APP_URL, "Open Kiro API Keys page", "copy_kiro_url"),
          div(class = "small text-muted",
            "API keys need a Kiro Pro, Pro+, Pro Max or Power subscription; on a ",
            "company-managed subscription an admin must allow API keys first. ",
            tags$a(href = KIRO_DOCS_URL, target = "_blank", rel = "noopener noreferrer",
                   "Kiro docs: API key authentication"), ".")
        ),

        div(class = "border rounded p-3",
          h6(class = "fw-bold", "Step 2 — Paste the key here"),
          p(class = "small text-muted",
            "It is saved as the line ", tags$code("export KIRO_API_KEY=…"), " in ",
            tags$code("~/.bashrc"), " (an existing one is replaced) and never shown in the log. ",
            tags$code("claude-kiro"), " uses it right away; ", tags$code("kiro-cli"),
            ", if you use it, gets it in newly opened terminals."),
          p(class = "small text-muted",
            ico("⚠"), " Before sharing your ", tags$code(".bashrc"), " with anyone, remove that line."),
          passwordInput("api_key", NULL, placeholder = "ksk_…", width = "100%"),
          input_task_button("btn_key", "💾 Save key")
        )
        )
      )
    ),

    card(
      card_header(ico("🧪"), " Part 3 — End-to-end test"),
      card_body(
        p(class = "small text-muted",
          "Sends one short request through ", tags$code("claude-kiro"),
          " and checks that a real reply comes back (about 10 seconds). ",
          "It runs by itself once everything above is ready and has not been tested yet; ",
          "run it again any time, e.g. after saving a new key."),
        input_task_button("btn_smoke", "▶ Run test")
      )
    ),

    card(
      card_header(ico("🚀"), " Using it"),
      card_body(class = "small",
        p("Open a ", tags$b("new"), " terminal, then:"),
        tags$pre(class = "mb-2",
"claude-kiro              # Claude Code on Kiro (default model: Opus)
claude-kiro --resume     # pick up an earlier conversation
claude-kiro --yolo       # skip permission prompts
claude-kiro update       # upgrade the kiro.rs proxy
claude-kiro --help       # all options"),
        p(class = "text-muted mb-0",
          "Several claude-kiro windows in the same Workbench session share one proxy; ",
          "separate Workbench sessions (RStudio, VS Code…) each run their own.")
      )
    ),

    card(
      full_screen = TRUE,
      card_header(ico("⌨"), " Live log"),
      card_body(
        tags$pre(id = "logbox",
          style = "max-height: 320px; overflow-y: auto; background:#0d1117; color:#c9d1d9; padding:12px; border-radius:6px; font-size:12px;",
          textOutput("log_text", container = function(...) tags$code(...)))
      )
    )
  ),

  tags$script(HTML("
    Shiny.addCustomMessageHandler('setProgress', function(m){
      var b = document.getElementById('prog_bar');
      if(!b) return;
      if(m.pct < 0){
        b.style.width = '100%'; b.textContent = 'Checking…';
        b.className = 'progress-bar progress-bar-striped progress-bar-animated bg-secondary';
      } else {
        b.style.width = m.pct + '%'; b.textContent = m.pct + '%';
        b.className = 'progress-bar' + (m.pct==100 ? ' bg-success' : '');
      }
    });
    Shiny.addCustomMessageHandler('scrollLog', function(x){
      var l = document.getElementById('logbox');
      if(l){ l.scrollTop = l.scrollHeight; }
    });
  "))
)

# ============================================================================
# SERVER
# ============================================================================
server <- function(input, output, session) {

  rv <- reactiveValues(
    status = data.frame(id = STEP_ORDER, state = "CHECKING",
                        msg = "Checking…", stringsAsFactors = FALSE),
    checking = TRUE,
    log = character(0),
    proc = NULL,          # running install or smoke test
    proc_kind = NULL,
    replace_key = FALSE   # Part 2 form opened on purpose although a key is saved
  )

  append_log <- function(lines) {
    lines <- lines[nzchar(lines)]
    if (length(lines)) rv$log <- c(rv$log, lines)
  }

  set_rows <- function(s) {
    if (!nrow(s)) return()
    df <- isolate(rv$status)
    for (i in seq_len(nrow(s))) {
      j <- which(df$id == s$id[i])
      if (length(j)) { df$state[j] <- s$state[i]; df$msg[j] <- s$msg[i] }
    }
    rv$status <- df      # reassign the whole frame so observers fire
  }

  # ---- checks: one step at a time, letting the browser paint in between ----
  check_generation <- 0L
  check_prog <- NULL

  queue_check_after_flush <- function(ids, i, generation) {
    session$onFlushed(function() {
      later::later(function() {
        if (isTRUE(session$isClosed()) || generation != check_generation) return()
        run_one_check(ids, i, generation)
      }, delay = 0.05)
    }, once = TRUE)
  }

  run_one_check <- function(ids, i, generation) {
    if (generation != check_generation) return()
    id <- ids[i]
    if (!is.null(check_prog)) check_prog$set(value = i, detail = STEP_META[[id]]$label)
    set_rows(check_one(id))
    if (i >= length(ids)) {
      if (!is.null(check_prog)) check_prog$close()
      check_prog <<- NULL
      rv$checking <- FALSE
    } else {
      queue_check_after_flush(ids, i + 1L, generation)
    }
  }

  start_check <- function(ids = STEP_ORDER) {
    check_generation <<- check_generation + 1L
    generation <- check_generation
    if (!is.null(check_prog)) check_prog$close()
    df <- isolate(rv$status)
    df$state[df$id %in% ids] <- "CHECKING"
    df$msg[df$id %in% ids] <- "Checking…"
    rv$status <- df
    rv$checking <- TRUE
    check_prog <<- shiny::Progress$new(session, min = 0, max = length(ids))
    check_prog$set(value = 0, message = "Checking your environment…")
    queue_check_after_flush(ids, 1L, generation)
  }

  start_check()

  output$status_list <- renderUI({
    df <- rv$status
    tagList(lapply(seq_len(nrow(df)), function(i) {
      meta <- STEP_META[[df$id[i]]]
      div(class = "d-flex align-items-center py-2 border-bottom",
        div(class = "me-3", style = "font-size:1.3rem;", state_icon(df$state[i])),
        div(class = "flex-grow-1",
          div(class = "fw-semibold", meta$label),
          div(class = "small text-muted", df$msg[i])),
        state_badge(df$state[i]))
    }))
  })

  observe({
    if (isTRUE(rv$checking)) {
      session$sendCustomMessage("setProgress", list(pct = -1))
    } else {
      session$sendCustomMessage("setProgress", list(pct = round(progress_frac(rv$status) * 100)))
    }
  })

  output$progress_txt <- renderUI({
    df <- rv$status
    if (isTRUE(rv$checking))
      return(div(class = "text-muted small mt-1",
                 span(class = "spinner-border spinner-border-sm me-1"), "Checking…"))
    done <- sum(df$state == "DONE")
    if (done == nrow(df))
      div(class = "text-success small mt-1", ico("✔"), " All set — open a new terminal and run claude-kiro")
    else
      div(class = "text-muted small mt-1", sprintf("%d / %d steps done", done, nrow(df)))
  })

  observeEvent(input$btn_refresh, {
    append_log("── Re-checking status ──")
    start_check()
  })

  # ---- Part 1: install (async, streams STATUS lines into the checklist) ----
  observeEvent(input$btn_install, {
    if (!is.null(rv$proc)) { showNotification("Something is already running…"); return() }
    append_log("── Starting install (setup.sh install) ──")
    auto_smoke_tried <<- FALSE       # an install may bring a new kiro.rs
    rv$proc_kind <- "install"
    rv$proc <- start_proc(c(SETUP_SH, "install"))
  })

  # ---- Part 3: end-to-end test (async) ----
  run_smoke <- function(auto = FALSE) {
    append_log(if (auto) "── Everything is ready — running the end-to-end test automatically ──"
               else "── Running end-to-end test (setup.sh smoke) ──")
    df <- isolate(rv$status)
    df$state[df$id == "smoke"] <- "CHECKING"; df$msg[df$id == "smoke"] <- "Testing…"
    rv$status <- df
    rv$proc_kind <- "smoke"
    rv$proc <- start_proc(c(SETUP_SH, "smoke"))
  }

  observeEvent(input$btn_smoke, {
    if (!is.null(rv$proc)) { showNotification("Something is already running…"); return() }
    run_smoke()
  })

  # When a check finishes with every other step ready and the end-to-end test
  # still to do (first setup, new key, kiro.rs upgraded), run it once by
  # itself, so the page can reach 100% without an extra click. Once per
  # opening of the app: a failure is not retried in a loop.
  auto_smoke_tried <- FALSE
  observeEvent(rv$checking, {
    if (isTRUE(rv$checking) || auto_smoke_tried || !is.null(isolate(rv$proc))) return()
    df <- isolate(rv$status)
    others <- df$state[df$id != "smoke"]
    if (all(others %in% c("DONE", "WARN")) && df$state[df$id == "smoke"] == "TODO") {
      auto_smoke_tried <<- TRUE
      showNotification("Everything is ready — running the end-to-end test (about 10 seconds)…",
                       type = "message", duration = 6)
      run_smoke(auto = TRUE)
    }
  })

  observe({
    p <- rv$proc
    if (is.null(p)) return()
    invalidateLater(600, session)
    new <- drain_lines(p)
    if (length(new)) {
      append_log(grep("^STATUS\\|", new, value = TRUE, invert = TRUE))
      set_rows(parse_status_lines(new))
    }
    if (!p$is_alive()) {
      new <- drain_lines(p)
      append_log(grep("^STATUS\\|", new, value = TRUE, invert = TRUE))
      code <- tryCatch(p$get_exit_status(), error = function(e) NA)
      append_log(sprintf("── Done (exit %s) ──", code))
      kind <- isolate(rv$proc_kind)
      rv$proc <- NULL
      rv$proc_kind <- NULL
      if (identical(kind, "smoke") && !identical(code, 0L))
        showNotification("The test did not get a reply — see the live log.", type = "error")
      start_check()
    }
  })

  # ---- Settings: model choice (modal dialog) ----
  # The dialog opens at once with a progress bar; `setup.sh settings-data`
  # runs in the background and reports STAGE lines, then the form appears.
  # Model tests (one model, or all) also run in the background and fill the
  # model table as results come in.
  field <- function(lines, tag, i) {
    hits <- grep(paste0("^", tag, "\\|"), lines, value = TRUE)
    vapply(strsplit(hits, "|", fixed = TRUE), function(f) if (length(f) >= i) f[i] else "", "")
  }
  by_role <- function(lines, tag) setNames(field(lines, tag, 3), field(lines, tag, 2))
  empty_tests <- data.frame(id = character(), state = character(), at = character(),
                            info = character(), stringsAsFactors = FALSE)

  s_stage   <- reactiveVal(list(n = 0, text = "Starting…"))
  s_loaded  <- reactiveVal(FALSE)
  s_data    <- reactiveVal(NULL)       # current, defaults, source, read_at, models
  s_tests   <- reactiveVal(empty_tests)
  s_running <- reactiveVal(character(0))
  s_warned  <- reactiveVal("")         # selection already warned about
  sproc <- reactiveVal(NULL)
  sbuf <- character(0)
  skind <- NULL

  put_test <- function(id, state, at, info) {
    df <- isolate(s_tests())
    df <- df[df$id != id, , drop = FALSE]
    s_tests(rbind(df, data.frame(id = id, state = state, at = at, info = info,
                                 stringsAsFactors = FALSE)))
  }

  start_settings_load <- function(refresh = FALSE) {
    if (!is.null(isolate(sproc()))) return()
    s_loaded(FALSE)
    s_stage(list(n = 0, text = "Starting…"))
    sbuf <<- character(0)
    skind <<- "load"
    sproc(start_proc(c(SETUP_SH, "settings-data", if (refresh) "--refresh")))
  }

  start_settings_test <- function(args, ids) {
    if (!is.null(isolate(sproc()))) {
      showNotification("A model test is already running…"); return()
    }
    s_running(ids)
    skind <<- "test"
    append_log(sprintf("── Testing %s ──", paste(ids, collapse = ", ")))
    sproc(start_proc(c(SETUP_SH, args)))
  }

  observe({
    p <- sproc()
    if (is.null(p)) return()
    invalidateLater(300, session)
    new <- drain_lines(p)
    alive <- p$is_alive()
    if (!alive) new <- c(new, drain_lines(p))
    if (length(new)) {
      st <- grep("^STAGE\\|", new, value = TRUE)
      if (length(st)) {
        f <- strsplit(st[length(st)], "|", fixed = TRUE)[[1]]
        s_stage(list(n = as.numeric(f[2]), text = f[3]))
      }
      for (ln in grep("^(TESTING|TEST)\\|", new, value = TRUE)) {
        f <- strsplit(ln, "|", fixed = TRUE)[[1]]
        if (f[1] == "TESTING") {
          s_running(unique(c(isolate(s_running()), f[2])))
        } else {
          put_test(f[2], f[3], format(Sys.time(), "%Y-%m-%d %H:%M"),
                   if (length(f) >= 4) paste(f[4:length(f)], collapse = "|") else "")
          s_running(setdiff(isolate(s_running()), f[2]))
          append_log(sprintf("  %s %s %s", if (f[3] == "OK") "✔" else "✖", f[2],
                             if (length(f) >= 4) f[4] else ""))
        }
      }
      if (identical(skind, "load")) sbuf <<- c(sbuf, new)
      else append_log(grep("^(TESTING|TEST|STAGE)\\|", new, value = TRUE, invert = TRUE))
    }
    if (!alive) {
      if (identical(skind, "load")) {
        tests <- empty_tests
        tl <- grep("^TESTED\\|", sbuf, value = TRUE)
        if (length(tl)) {
          f <- strsplit(tl, "|", fixed = TRUE)
          tests <- data.frame(id = vapply(f, `[`, "", 2), state = vapply(f, `[`, "", 3),
                              at = vapply(f, `[`, "", 4),
                              info = vapply(f, function(x) if (length(x) >= 5) x[5] else "", ""),
                              stringsAsFactors = FALSE)
        }
        s_tests(tests)
        s_data(list(
          current = by_role(sbuf, "CURRENT"), defaults = by_role(sbuf, "DEFAULT"),
          source = field(sbuf, "SOURCE", 2)[1], read_at = field(sbuf, "SOURCE", 3)[1],
          models = data.frame(id = field(sbuf, "MODEL", 2), credits = field(sbuf, "MODEL", 3),
                              desc = field(sbuf, "MODEL", 4), stringsAsFactors = FALSE)))
        s_loaded(TRUE)
      }
      s_running(character(0))
      sproc(NULL)
      skind <<- NULL
    }
  })

  observeEvent(input$btn_settings, {
    s_warned("")
    showModal(modalDialog(
      title = tagList(ico("⚙"), " Model settings"), size = "l", easyClose = TRUE,
      uiOutput("settings_body"),
      footer = tagList(modalButton("Cancel"),
                       actionButton("btn_msave", "💾 Save", class = "btn-primary"))))
    start_settings_load()
  })

  observeEvent(input$btn_mrefresh, start_settings_load(refresh = TRUE))

  output$settings_body <- renderUI({
    if (!s_loaded()) {
      st <- s_stage()
      pct <- max(8, round(st$n / 4 * 100))
      return(div(class = "py-3",
        div(class = "mb-2", span(class = "spinner-border spinner-border-sm me-2"), st$text, "…"),
        div(class = "progress", style = "height: 18px;",
            div(class = "progress-bar progress-bar-striped progress-bar-animated",
                role = "progressbar", style = sprintf("width: %d%%;", pct),
                sprintf("Step %d of 3", max(1, min(3, st$n)))))))
    }
    d <- isolate(s_data())
    if (!length(d$current) || !any(nzchar(d$current)))
      return(p("claude-kiro has not been set up yet. Finish the steps on this page ",
               "(including the end-to-end test), then come back here."))
    df <- d$models
    ids <- unique(c(df$id, d$current[nzchar(d$current)], d$defaults[nzchar(d$defaults)]))
    labels <- vapply(ids, function(i) {
      cr <- df$credits[df$id == i]
      if (length(cr) && nzchar(cr)) sprintf("%s  (%sx credits)", i, cr) else i
    }, "")
    choices <- setNames(ids, labels)
    pick <- function(id, label, role, help)
      div(selectInput(id, label, choices = choices, selected = d$current[[role]], width = "100%"),
          div(class = "small text-muted mb-3", style = "margin-top:-0.5rem;",
              help, " Default: ", tags$code(d$defaults[[role]]), "."))
    source_note <- if (identical(d$source, "kiro-cli"))
      sprintf("Models your Kiro account offers, read with kiro-cli on %s.", d$read_at)
    else "kiro-cli is not installed, so this is the installer's built-in list — use Test to see what works for you."
    tagList(
      div(class = "d-flex justify-content-between align-items-start small text-muted mb-3",
        div(source_note, " Higher credits use up your Kiro quota faster. The default models ",
            "work without opening this dialog."),
        actionLink("btn_mrefresh", "↻ Refresh list", class = "ms-3 text-nowrap")),
      layout_columns(
        col_widths = c(6, 6),
        pick("m_main", "Default model", "main", "What claude-kiro starts with."),
        pick("m_opus", "Opus slot", "opus", "Used for /model opus."),
        pick("m_sonnet", "Sonnet slot", "sonnet", "Used for /model sonnet."),
        pick("m_haiku", "Haiku slot", "haiku", "Background tasks (titles, summaries); keep it cheap.")
      ),
      actionButton("btn_mdefaults", "↺ Restore defaults", class = "btn-sm btn-outline-secondary mb-3"),
      hr(class = "mt-0"),
      div(class = "d-flex justify-content-between align-items-center mb-2",
        h6(class = "fw-bold mb-0", "Test models"),
        actionButton("btn_mtest_all", "▶ Test all", class = "btn-sm btn-outline-primary")),
      div(class = "small text-muted mb-2",
          "Each test sends one tiny request (a second or two). Test all sends one per model."),
      uiOutput("models_table"),
      uiOutput("save_warn")
    )
  })

  output$models_table <- renderUI({
    req(s_loaded())
    d <- s_data()
    tests <- s_tests()
    running <- s_running()
    rows <- lapply(seq_len(nrow(d$models)), function(i) {
      id <- d$models$id[i]
      t <- tests[tests$id == id, , drop = FALSE]
      result <- if (id %in% running)
        span(class = "text-muted", span(class = "spinner-border spinner-border-sm me-1"), "testing…")
      else if (nrow(t) && t$state[1] == "OK")
        span(class = "text-success", ico("✔"), sprintf(" works (%s, %s)", t$at[1], t$info[1]))
      else if (nrow(t))
        span(class = "text-danger", title = t$info[1], ico("✖"), sprintf(" failed (%s)", t$at[1]))
      else span(class = "text-muted", "not tested")
      tags$tr(
        tags$td(tags$code(id),
                if (id %in% d$defaults) span(class = "badge text-bg-light border ms-1", "default")),
        tags$td(class = "text-nowrap", if (nzchar(d$models$credits[i])) paste0(d$models$credits[i], "x") else ""),
        tags$td(result),
        tags$td(class = "text-end",
          tags$a(href = "#", class = "small",
                 onclick = sprintf("Shiny.setInputValue('mtest_row','%s',{priority:'event'});return false;", id),
                 "Test")))
    })
    tags$table(class = "table table-sm small align-middle mb-2",
      tags$thead(tags$tr(tags$th("Model"), tags$th("Credits"), tags$th("Last test"), tags$th(""))),
      tags$tbody(rows))
  })

  observeEvent(input$mtest_row, {
    id <- input$mtest_row
    if (!grepl("^claude-[a-z0-9.-]+$", id)) return()
    start_settings_test(c("model-test", id), id)
  })
  observeEvent(input$btn_mtest_all, {
    start_settings_test("models-test-all", isolate(s_data())$models$id[1])
  })

  observeEvent(input$btn_mdefaults, {
    d <- isolate(s_data())
    for (r in c("main", "opus", "sonnet", "haiku"))
      updateSelectInput(session, paste0("m_", r), selected = d$defaults[[r]])
  })

  output$save_warn <- renderUI({
    w <- s_warned()
    if (!nzchar(w)) return(NULL)
    div(class = "alert alert-warning py-2 small mb-0",
        ico("⚠"), " ", w, " failed its last test. Click ", tags$b("Save"),
        " again to keep it anyway, or pick another model.")
  })

  observeEvent(input$btn_msave, {
    if (!isTRUE(s_loaded())) { showNotification("Still loading…"); return() }
    sel <- c(input$m_main, input$m_opus, input$m_sonnet, input$m_haiku)
    if (length(sel) != 4) return()
    tests <- isolate(s_tests())
    failed <- unique(sel[sel %in% tests$id[tests$state != "OK"]])
    if (length(failed) && !identical(isolate(s_warned()), paste(failed, collapse = ", "))) {
      s_warned(paste(failed, collapse = ", "))
      return()
    }
    res <- tryCatch(processx::run("bash", c(SETUP_SH, "models-set", sel), error_on_status = FALSE),
                    error = function(e) list(status = 1L, stdout = "", stderr = conditionMessage(e)))
    append_log(c("── Saving model settings ──",
                 strsplit(paste(res$stdout, res$stderr), "\n", fixed = TRUE)[[1]]))
    if (identical(res$status, 0L)) {
      removeModal()
      showNotification("Models saved. Newly started claude-kiro uses them.", type = "message")
    } else {
      showNotification("Could not save — see the live log.", type = "error")
    }
  })

  # ---- Part 2: API key ----
  output$key_state <- reactive({
    st <- rv$status$state[rv$status$id == "api_key"]
    if (!length(st) || st == "CHECKING") "checking" else if (st == "DONE") "done" else "todo"
  })
  outputOptions(output, "key_state", suspendWhenHidden = FALSE)
  # Open while a key is needed; a re-check (CHECKING) keeps the last answer so
  # the form does not vanish under the user while they type.
  key_needed <- reactiveVal(FALSE)
  observe({
    st <- rv$status$state[rv$status$id == "api_key"]
    if (length(st) == 1L && st != "CHECKING") key_needed(st != "DONE")
  })
  output$key_form_open <- reactive(isTRUE(rv$replace_key) || key_needed())
  outputOptions(output, "key_form_open", suspendWhenHidden = FALSE)
  observeEvent(input$replace_key, rv$replace_key <- !isTRUE(rv$replace_key))

  observeEvent(input$btn_key, {
    key <- trimws(input$api_key)
    if (!nzchar(key)) { showNotification("Paste your key first", type = "warning"); return() }
    if (!startsWith(key, "ksk_"))
      showNotification("Kiro API keys usually start with ksk_ — saved anyway; the end-to-end test will tell.",
                       type = "warning", duration = 8)
    res <- save_api_key(key)
    rm(key)
    updateTextInput(session, "api_key", value = "")
    append_log(c("── Saving Kiro API key ──", grep("^STATUS\\|", res$lines, value = TRUE, invert = TRUE)))
    if (res$ok) {
      showNotification("Key saved.", type = "message")
      rv$replace_key <- FALSE
      auto_smoke_tried <<- FALSE     # a new key gets its own end-to-end test
      start_check(c("api_key", "smoke"))
    } else {
      showNotification("Could not save the key — see the live log.", type = "error")
    }
  })

  output$log_text <- renderText(paste(tail(rv$log, 400), collapse = "\n"))
  observe({ rv$log; session$sendCustomMessage("scrollLog", TRUE) })
}

shinyApp(ui, server)
