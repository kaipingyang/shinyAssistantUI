## R CMD check results

### Compiled code calls `_exit`

`R CMD check` reports that `src/native/secure_fs.c` calls `_exit`. This is
intentional and never ends the R session the user works in. `_exit` is only
reached inside helper R workers that the package starts with `callr` (the
isolated diagnostics writer and the diagnostics export worker), after they call
`.native_parent_guard_bootstrap()`:

- When the R session that started the worker goes away, the worker receives a
  parent-death signal; its handler ends the worker's own process group and
  leaves with `_exit`.
- A small watcher process created with `fork()` guards the same worker and
  leaves with `_exit` when the worker or its parent is gone. A forked child must
  leave with `_exit`, not `exit`, so it does not run the parent's `atexit`
  handlers or flush the parent's stdio buffers.

### Other notes

- Installed size: the package ships a prebuilt JavaScript bundle and stylesheet
  (`inst/www`) so that users do not need Node.js.
