# Task process fixture

Open a disposable copy of this folder in the signed Zigide app. The build
compiles and runs the Zig fixture using inherited stdout and stderr.

- With `stream` in `task-mode`, run Build and approve the displayed command.
  The first stdout line appears immediately after compilation, the stderr
  line five seconds later, and the last stdout line five seconds after that.
  Check that the early lines are visible while the build is still running.
- Set `task-mode` to `hold`, start a build, wait for `task ready`, and select
  Cancel Build. The app reports a graceful stop.
- Set `task-mode` to `descendant`. Its child reports its PID, ignores TERM,
  and closes both output pipes. Cancel Build reports a forced stop. Confirm
  that the printed PID is no longer running.
- Keep `task-mode` set to `descendant` and configure
  `{"tasks.buildTimeoutSeconds": 4}` in the disposable workspace's
  `.zigide-settings.json`. Run the warmed build and let the deadline expire.
  Check the distinct timeout status and confirm that the descendant stopped.
- With the normal deadline restored, set `task-mode` to `flood`. Both pipes
  deliver 256 KiB plus a newline. The build succeeds and the UI states that
  some output was omitted.

The repository suite drives the same Zig child for burst output, stop
escalation, and process exit classification. The macOS process-group tests
also cover a descendant that outlives its parent after closing both pipes.
