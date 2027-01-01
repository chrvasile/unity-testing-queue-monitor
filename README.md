# Queue Monitor

See which Unity tests are running, what’s waiting, and which runs failed from the macOS menu bar. Queue Monitor groups jobs by status across Git worktrees. Click a linked job to return to the Claude or Codex conversation that started the work.

<img src="docs/queue-monitor.png" width="344" alt="Queue Monitor showing two running tests, a queued push, and two finished tests with example data">

**Compatibility** · Queue Monitor reads local ticket files written by a test runner. Unity’s Test Runner window alone doesn’t produce these files. The app is a read-only viewer. Your runner handles scheduling, launching Unity, and pushing commits.

## Build and run

Use macOS 14 or later and a Swift 6 toolchain with the macOS SDK. There are no third-party Swift dependencies.

```sh
git clone https://github.com/chrvasile/unity-testing-queue-monitor.git
cd unity-testing-queue-monitor
make test
make run
```

On first launch, select your project's **main Git checkout**, the directory containing the `.git` folder. Click the flask in the menu bar. Its number counts running and queued jobs. The power button quits the viewer without interrupting tests.

`make` builds and ad hoc signs `Queue Monitor.app` locally. You can move it to Applications. Quit the running copy before launching a rebuild.

### Try it without Unity

Choose the Queue Monitor clone itself in the folder picker. From that clone, run the optional Python 3 example.

```sh
python3 Examples/demo.py
```

Open the flask menu. The demo waits eight seconds, runs for eight seconds, then finishes with no Unity result. It writes a temporary ticket inside the clone’s `.git` directory. To choose a different project, quit the app and run `open "Queue Monitor.app" --args --choose-project`.

## Reading the menu

| Section | What you see |
| --- | --- |
| Running | The logo pulses. `3m 21s / ~7min` means 3 minutes 21 seconds elapsed and about 7 minutes estimated **in total**. Reduce Motion keeps the logo steady. |
| Queued | A still logo and an estimated duration. The estimate excludes time spent waiting. |
| Finished | Dimmed rows, newest first. Red means Unity reported a failure. Hover to distinguish a pass from a missing result. Erasers clear only the viewer’s history. |

Hover over a job for the full branch, task, checkout, and estimate source. A push and its test share one row when they can be matched. Estimates use recent Unity logs and NUnit results when available, with rough defaults for new selections.

## Connect your runner

[Examples/demo.py](Examples/demo.py) shows the ticket lifecycle. Create one JSON file per job in the main checkout’s `.git/turns/tests/` directory, or `.git/turns/push/` for a push. Use sortable names such as `00000001.ticket`. All worktrees share these directories.

```json
{
  "who": "inventory-search",
  "folder": "/absolute/path/to/checkout",
  "what": "edit-mode tests, only Game.Tests.InventoryTests.AddItem",
  "since": 1735689600.0,
  "running": false
}
```

1. Open the file and hold an exclusive `flock` on it for the job’s lifetime. Write and flush the JSON as soon as the job enters the queue.
2. When the test gets a slot, rewrite the **same file** with `running` set to `true` and `since` reset to the start time in Unix seconds. Keep the lock and flush the update.
3. Finish writing any results, then remove the ticket and close the file. The viewer polls once per second and ignores unlocked tickets. A job that waits outside the queue has no ticket to display.

Use `edit-mode tests` or `play-mode tests` for a full run. Append `, only ` and semicolon-separated method names for a selection. For pushes, `putting <branch> on main` preserves the original branch during temporary checkouts.

For results and estimates, create `Logs/tests/YYYYMMDD-HHMMSS-<runner-pid>/` in the ticket’s checkout when the test starts. Write Unity’s `unity.log` and NUnit `results.xml` there. The viewer matches the folder by checkout, creation time, and Python ticket holder’s process ID when available. Keep logs out of version control.

## Privacy

Use a trusted local checkout and runner. Queue Monitor reads the file paths in tickets, Git metadata, local test logs, and the names of processes holding tickets and their parents. It stores the project path, observed test history, and available conversation IDs in local macOS preferences. The viewer has no network client or telemetry.

Claude and Codex are optional. The viewer uses local Claude session metadata or a Codex worktree’s `codex-thread.json` to build links. It does not read chat transcripts. Shared Codex worktrees link to their owning thread. Clicking a link opens the corresponding desktop app. If a link is unavailable, the row stays read-only. Icons come from the installed apps, with a flask as the fallback.

When reporting a problem, use fictional ticket data. Branch names, paths, logs, screenshots, and conversation links can reveal private project details.

## License

Queue Monitor is available under the [MIT License](LICENSE).
