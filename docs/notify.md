# Local operator notifications and Xcode build slots

Three optional macOS helpers let a home reach its operator outside the terminal and share a limited number of Xcode builds between workers.
Nothing in Firstmate calls them by default; a home opts in by wiring the hook below and by naming the scripts in its own local rules or brief additions.
Each script's header owns its exact usage, arguments, files and exit codes.

## Notifications

`bin/fm-notify.sh` posts one notification per call at a priority level: `info`, `waiting`, `choose`, `urgent` or `sim`.
`clear`, `sim-done` and `remind-due` manage notifications already posted.
Each notification belongs to the group `fm-<level>-<ref>`, so notifications for different refs never replace each other and can be cleared one at a time.
A `waiting` notification with a URL offers Open PR for a pull request, merge request or change on any supported forge and Open in browser for anything else, such as a site preview, a blog post or a local `file://` page.
A GitHub Enterprise host counts as a forge only when [`config/github-hosts`](configuration.md#github-enterprise-hosts-configgithub-hosts) lists it.

Install `alerter` (for example `brew install alerter`) for notifications with buttons.
Without it the script falls back to a plain `osascript` banner with no buttons.
`jq` is required; `tmux` is needed to type button results into the supervisor's pane, and `bin/fm-inbox.sh note` is the fallback when that pane cannot be reached.

The `sim` level and the Open Simulator button use `xcrun simctl` and a per-task review simulator descriptor at `data/<task-id>/sim-review.json`.
Simulators listed in `base_sims` are never booted or launched.
Wherever Open Simulator is offered, Open in Xcode follows it when the task's worktree has an Xcode workspace or project at its root, for installing the build on a device.
Pressing it only opens that project in Xcode; it builds nothing and starts no simulator.

A `waiting` notification also offers Open App when the task has a valid Mac test build descriptor at `data/<task-id>/mac-review.json`.
Pressing it quits the running app, moves the installed copy to the Trash, copies the test build into `/Applications` and opens it there, so macOS permissions such as Accessibility keep working.
It replaces only an installed app with the same bundle id; a different app under the same file name is left alone and the reason is posted.
An app that does not quit within a few seconds, for example because it asks about unsaved changes, is left running and the reason is posted; close it and press Open App on a new notification.
The script header owns the descriptor keys and the checks.

### Configuration

Copy [`examples/notify`](examples/notify) to the home's local, gitignored `config/notify` and edit it.
Every key is optional, an environment variable overrides the file where the script header names one, and an absent file keeps the neutral defaults.

### AskUserQuestion hook

`bin/fm-notify-ask.sh` mirrors a Claude Code `AskUserQuestion` prompt as a `choose` notification and clears it once the question is answered.
Wire it in the home's local, gitignored `.claude/settings.local.json`:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "AskUserQuestion",
        "hooks": [{ "type": "command", "command": "bash \"$CLAUDE_PROJECT_DIR\"/bin/fm-notify-ask.sh 2>/dev/null || true", "timeout": 10 }]
      }
    ],
    "PostToolUse": [
      {
        "matcher": "AskUserQuestion",
        "hooks": [{ "type": "command", "command": "bash \"$CLAUDE_PROJECT_DIR\"/bin/fm-notify-ask.sh answered 2>/dev/null || true", "timeout": 10 }]
      }
    ]
  }
}
```

Hook configuration is read when a session starts, so restart the session after changing it.

### Files

The notifier writes `state/notify.log`, `state/notify-groups` and `state/notify-reminders/`.

## Xcode build slots

`bin/fm-xcode-slot.sh` is a first-in, first-out semaphore that caps concurrent Xcode builds on one Mac.
A worker runs `acquire <task-id>` before building, keeps the slot across builds, and runs `release <task-id>` when it no longer needs it.
The limit is `XCODE_SLOT_MAX`, else the number in `state/xcode-slots/max`, else 2.
`status` prints the limit, the holders and the queue.

## Tests

`tests/fm-notify.test.sh`, `tests/fm-notify-ask.test.sh` and `tests/fm-xcode-slot.test.sh` cover the scripts with recording shims, so they never post a notification, play a sound, touch a simulator, open Xcode or install an app.
