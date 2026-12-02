# setup-claude-kiro

Guided installer for running **Claude Code on Kiro models** on Posit Workbench.
It installs a `claude-kiro` command that starts a local [kiro.rs](https://github.com/ZyphrZero/kiro.rs)
proxy and runs Claude Code through it. Plain `claude` is not changed.

## Requirements

- Linux on x86_64 or arm64 with `bash`, `python3`, `curl`, `flock`, `tar` and
  `sha256sum` (the installer checks these), and network access to github.com
  (kiro.rs downloads), claude.ai (only if Claude Code is not installed yet) and Kiro.
- A Kiro **Pro, Pro+, Pro Max or Power** subscription (API keys are not offered on
  other plans; on a company-managed subscription an admin must allow API keys).
- R with `shiny`, `bslib` (0.7.0 or later), `processx` and `later` for the app.
  The command-line installer (`setup.sh`) needs none of these.

## Install

**Recommended: RStudio.** Upload `setup-claude-kiro.zip` in the Files pane
(RStudio unzips it), open `setup-claude-kiro/app.R` and click **Run App**.
RStudio opens the page through the Workbench proxy by itself.

Other ways, for those who know them: in VS Code / Positron open `app.R` and run
it (select all + Ctrl+Enter, or the Run App button; in VS Code you may need to
forward the port in the PORTS panel), or from any R console:

```r
shiny::runApp("<path to>/setup-claude-kiro/app.R")
```

Then follow the page:

1. **Install / repair / upgrade** — installs Claude Code (if missing), `claude-kiro`
   and the kiro.rs proxy. Safe to click again at any time. A step that fails does not
   stop the others; the live log ends with the steps that did not complete.
2. **Your Kiro API key** — create one at <https://app.kiro.dev/settings/api-keys>,
   paste it, **Save key**. When a key is already saved the page only says so; use
   **Replace it with a new key…** to change it.
3. **End-to-end test** — runs by itself once everything else is ready.

Without R, the same steps run in a terminal: `bash setup.sh` (interactive), or
`setup.sh check | install | api_key | smoke`. To do every step by hand instead,
follow `MANUAL_zh.md` (step-by-step commands, in Chinese).

## Use

Open a **new** terminal:

```bash
claude-kiro              # Claude Code on Kiro
claude-kiro --resume     # pick up an earlier conversation
claude-kiro --yolo       # skip permission prompts
claude-kiro update       # upgrade the kiro.rs proxy
claude-kiro --help       # all options
```

Tools that run `claude` themselves (such as the RStudio addin) use
`claude-kiro --ensure-proxy`, which starts the proxy on its own and keeps it running,
and `claude-kiro --overlay-path`. `claude-kiro --stop-proxy` stops a proxy kept that way.

**Settings → Choose models** in the app changes which Claude models are used and
tests them. It is optional: sensible defaults are set on first run.

## Where things are

| What | Where |
|---|---|
| Launcher | `~/.local/bin/claude-kiro` (copied from `bin/claude-kiro` here) |
| Kiro API key | the `export KIRO_API_KEY=...` line of `~/.bashrc` (a key in `~/.Renviron` from older versions still works) |
| Proxy program, model settings | `~/.local/opt/kiro-rs/` |
| Proxy log of this Workbench session | `~/.local/opt/kiro-rs/hosts/<hostname>/kiro-rs.log` |

The key is kept on disk only in `~/.bashrc`: the proxy copies it into memory at
start-up, and its own credentials file is emptied straight away. Remove the
`KIRO_API_KEY` line before sharing your `.bashrc` with anyone.

## Troubleshooting

- **A step stays red or yellow** — the message next to it says why; the app's
  *Live log* has the details.
- **claude-kiro answers nothing** — upgrade the proxy (`claude-kiro update`), then
  run the end-to-end test again.
- **"a different key in ~/.Renviron is not used"** — the key in `~/.bashrc` wins;
  delete the old line from `~/.Renviron` if you no longer need it.
