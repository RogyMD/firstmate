#!/usr/bin/env bash
# fm-notify.sh - post a local macOS notification to the operator by priority.
#
# Usage:
#   fm-notify.sh info     <title> <message> [<ref>]          banner + Pop; click shows the terminal
#   fm-notify.sh waiting  <title> <message> [<ref>] [<url>]  banner + Hero; with a url Open PR / Later
#                                                            for a pull request, merge request or
#                                                            change URL on a forge fm-pr-lib.sh
#                                                            supports, or Open in browser / Later
#                                                            for any other url (plus Open Simulator
#                                                            and Open in Xcode when a review
#                                                            simulator descriptor exists), else
#                                                            Approve / Later; either way plus Open
#                                                            App when a valid Mac test build
#                                                            descriptor exists
#   fm-notify.sh choose   <title> <message> [<ref>]          banner + Sosumi; Open / Later
#   fm-notify.sh urgent   <title> <message> [<ref>]          Submarine + spoken phrase + alert that
#                                                            ignores Do Not Disturb + terminal to front
#   fm-notify.sh sim      <title> <message> <task-id> [<url>]
#                                                            start the task's review simulator, then
#                                                            Open Simulator / Open in Xcode / You drive /
#                                                            Remind / Later
#   fm-notify.sh sim-done <task-id>                          clear that task's notifications, reminder
#                                                            and review hold
#   fm-notify.sh remind-due                                  repost reminders whose time has passed
#                                                            (also started detached by every call)
#   fm-notify.sh clear    [<ref>|<level>|all|pending]        remove the notifications for one ref, one
#                                                            level, every posted one, or (default)
#                                                            every one still waiting on the operator
#
# Each notification's group is fm-<level>-<ref>, so different refs never replace each other.
# <ref> defaults to <title>.
# Posting needs `alerter` on PATH; without it a plain `osascript` banner is posted with no buttons.
# A button press is typed into the supervisor's tmux pane as one line, falling back to
# `bin/fm-inbox.sh note` when tmux cannot reach it:
#   Approve         -> "Approved via notification: <ref>"
#   Open Simulator  -> "Sim opened via notification: <ref>"
#   Open in Xcode   -> "Xcode opened via notification: <ref>"
#   You drive       -> "Sim drive via notification: <ref>"
#   Open App        -> "App opened via notification: <ref>"
# Approve only reports the press; it never merges or acts on its own.
#
# Review simulator descriptor (read by `sim` and `waiting`): data/<task-id>/sim-review.json with
# keys udid, bundle_id, sha (the HEAD the install was built from, at least 7 characters) and
# launch_args (array).
# `sim` requires sha to be a prefix of the task worktree HEAD named by `worktree=` in state/<task-id>.meta.
# Opening the simulator writes data/<task-id>/sim-review.hold; `sim-done` removes it.
#
# Open in Xcode opens the first *.xcworkspace, else the first *.xcodeproj, at the root of the task
# worktree; with neither, the button is left out. It looks again when pressed, and posts the reason
# as an `info` notification if the project is gone or does not open.
#
# Mac test build descriptor (read by `waiting`): data/<task-id>/mac-review.json with keys app_path
# (absolute path to the built .app), bundle_id and sha (the commit the build came from, at least 7
# characters). It is valid when the app exists, its Info.plist carries bundle_id, and sha is a
# prefix of the task worktree HEAD; an invalid one is reported on stderr and offers no button.
# Open App checks it again, refuses when app_path is the installed /Applications/<name>.app itself
# or that installed app does not carry bundle_id, quits every running copy of bundle_id (refusing
# when one has not quit after about 5 seconds), moves /Applications/<name>.app to ~/.Trash under a
# timestamped name, copies the build into /Applications and opens it. If it cannot finish it posts
# the reason as an `info` notification; a failed copy puts the old app back.
#
# Configuration: optional local config/notify, `key=value` lines, `#` comments, never sourced.
# Precedence is environment, then config/notify, then the default.
#   title          notification title prefix       default Firstmate
#   urgent_phrase  spoken before an urgent title   default "Your attention please."
#   voice          `say` voice                     env NOTIFY_VOICE, default Samantha
#   term_app       terminal app brought forward    env NOTIFY_TERM_APP, default Terminal
#   tmux_target    supervisor tmux pane            env NOTIFY_TMUX_TARGET; default TMUX_PANE,
#                                                  else firstmate:firstmate
#   base_sims      simulator UDIDs `sim` must never boot or launch (space or comma separated)
#   remind_secs    delay of the Remind button      env NOTIFY_REMIND_SECS, default 900
# NOTIFY_NO_REMIND=1 skips that reminder sweep.
# NOTIFY_APPLICATIONS_DIR replaces /Applications as the Open App install folder (environment only).
# See docs/notify.md and docs/examples/notify.
#
# Files: state/notify.log, state/notify-groups, state/notify-reminders/<ref>.rem.
#
# Exit codes: 0 posted or cleared; 2 unknown level or bad task id; 3 `sim` without a descriptor;
# 4 `sim` could not start the app; 5 `sim` install is older than the worktree HEAD.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"
FM_HOME="${FM_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
CONFIG_FILE="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}/notify"
DATA="$FM_HOME/data"
LEVEL="${1:?level: info|waiting|choose|urgent|sim|sim-done|remind-due|clear}"

cfg() {
  [ -f "$CONFIG_FILE" ] || return 0
  awk -v k="$1" '
    /^[[:space:]]*(#|$)/ { next }
    {
      i = index($0, "="); if (i == 0) next
      key = substr($0, 1, i - 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
      if (key != k) next
      val = substr($0, i + 1); gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
      out = val; found = 1
    }
    END { if (found) print out }
  ' "$CONFIG_FILE"
}

pick() {
  local env_val=$1 key=$2 default=$3 v
  if [ -n "$env_val" ]; then printf '%s' "$env_val"; return; fi
  v="$(cfg "$key")"
  printf '%s' "${v:-$default}"
}

APP_TITLE="$(pick "" title Firstmate)"
URGENT_PHRASE="$(pick "" urgent_phrase "Your attention please.")"
VOICE="$(pick "${NOTIFY_VOICE:-}" voice Samantha)"
TERM_APP="$(pick "${NOTIFY_TERM_APP:-}" term_app Terminal)"
TMUX_TARGET="$(pick "${NOTIFY_TMUX_TARGET:-}" tmux_target "${TMUX_PANE:-firstmate:firstmate}")"
BASE_SIMS="$(pick "" base_sims "" | tr ',' ' ')"
REMIND_SECS="$(pick "${NOTIFY_REMIND_SECS:-}" remind_secs 900)"
case "$REMIND_SECS" in '' | *[!0-9]* | 0) REMIND_SECS=900 ;; esac
REMIND_LABEL="Remind in $(((REMIND_SECS + 59) / 60)) min"

LOG="$STATE/notify.log"
GROUPS_FILE="$STATE/notify-groups"
REMIND_DIR="$STATE/notify-reminders"
ALERTER="$(command -v alerter || true)"
SIM_FILE="" SIM_UDID="" SIM_BUNDLE=""
APPLICATIONS_DIR="${NOTIFY_APPLICATIONS_DIR:-/Applications}"
MAC_APP="" MAC_BUNDLE="" MAC_PROBLEM=""
mkdir -p "$STATE" 2>/dev/null || true

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" >>"$LOG" 2>/dev/null || true; }

slugify() { printf '%s' "$1" | tr -cs 'A-Za-z0-9._-' '-' | cut -c1-60; }

valid_task_id() {
  case "$1" in '' | .* | *[!A-Za-z0-9._-]*) return 1 ;; esac
}

clock() { date -r "$1" +%H:%M 2>/dev/null || date -d "@$1" +%H:%M 2>/dev/null || printf '%s' "$1"; }

group_matches() {
  local which=$1 slug=$2 g=$3 lvl rest
  lvl="${g#fm-}"
  lvl="${lvl%%-*}"
  rest="${g#fm-"$lvl"-}"
  case "$lvl" in info | waiting | choose | urgent | sim) ;; *) [ "$which" = all ]; return ;; esac
  case "$which" in
    all | "$lvl") return 0 ;;
    pending) case "$lvl" in choose | waiting | urgent | sim) return 0 ;; esac ;;
  esac
  [ "$rest" = "$slug" ]
}

clear_groups() {
  local which="$1" g keep slug
  slug="$(slugify "$which")"
  rm -f "$REMIND_DIR/$slug.rem"
  [ "$which" != all ] || rm -f "$REMIND_DIR"/*.rem
  if [ -f "$GROUPS_FILE" ]; then
    keep="$(mktemp "$STATE/.notify-groups.XXXXXX")" || return 1
    while IFS= read -r g; do
      [ -n "$g" ] || continue
      if group_matches "$which" "$slug" "$g"; then
        rm -f "$REMIND_DIR/${g#fm-*-}.rem"
        [ -n "$ALERTER" ] && "$ALERTER" --remove "$g" >/dev/null 2>&1 &
      else
        printf '%s\n' "$g" >>"$keep"
      fi
    done <"$GROUPS_FILE"
    wait 2>/dev/null
    mv "$keep" "$GROUPS_FILE"
  fi
  log "cleared $which"
}

rem_get() { sed -n "s/^$2=//p" "$1" | head -1; }

remind_due() {
  local f claimed now ref due owner
  now="$(date +%s)"
  for f in "$REMIND_DIR"/*.rem.*; do
    [ -f "$f" ] || continue
    owner="${f##*.}"
    case "$owner" in '' | *[!0-9]*) continue ;; esac
    kill -0 "$owner" 2>/dev/null || mv "$f" "${f%.*}" 2>/dev/null || true
  done
  for f in "$REMIND_DIR"/*.rem; do
    [ -f "$f" ] || continue
    due="$(rem_get "$f" due)"
    case "$due" in '' | *[!0-9]*) continue ;; esac
    [ "$due" -le "$now" ] || continue
    claimed="$f.$$"
    mv "$f" "$claimed" 2>/dev/null || continue
    ref="$(rem_get "$claimed" ref)"
    if [ -f "$STATE/$ref.meta" ]; then
      NOTIFY_NO_REMIND=1 NOTIFY_TMUX_TARGET="$(rem_get "$claimed" target)" bash "$0" \
        "$(rem_get "$claimed" level)" "$(rem_get "$claimed" title)" "$(rem_get "$claimed" msg)" \
        "$ref" "$(rem_get "$claimed" url)" || log "remind repost failed: $ref"
    else
      log "remind dropped: $ref is gone"
    fi
    rm -f "$claimed"
  done
}

if [ "$LEVEL" = remind-due ]; then
  remind_due
  exit 0
fi
if [ -z "${NOTIFY_NO_REMIND:-}" ] && [ -d "$REMIND_DIR" ]; then
  (nohup bash "$0" remind-due </dev/null >/dev/null 2>&1 &)
fi

if [ "$LEVEL" = sim-done ]; then
  valid_task_id "${2:-}" || { echo "sim-done: invalid task id: ${2:-}" >&2; exit 2; }
  clear_groups "$2"
  rm -f "$DATA/$2/sim-review.hold"
  exit 0
fi

if [ "$LEVEL" = clear ]; then
  clear_groups "${2:-pending}"
  exit 0
fi

case "$LEVEL" in
  info | waiting | choose | urgent | sim) ;;
  *)
    echo "unknown level: $LEVEL (info|waiting|choose|urgent|sim|sim-done|remind-due|clear)" >&2
    exit 2
    ;;
esac

TITLE="${2:?title}"
MSG="${3:?message}"
REF="${4:-$TITLE}"
URL="${5:-}"
SLUG="$(slugify "$REF")"
GROUP="fm-$LEVEL-$SLUG"

if [ "$LEVEL" = sim ] && ! valid_task_id "$REF"; then
  echo "sim: invalid task id: $REF" >&2
  exit 2
fi

show_terminal() {
  tmux select-window -t "$TMUX_TARGET" 2>/dev/null || true
  open -a "$TERM_APP" 2>/dev/null || true
}

tell_supervisor() {
  if tmux send-keys -t "$TMUX_TARGET" -l "$1" 2>/dev/null && sleep 0.3 &&
    tmux send-keys -t "$TMUX_TARGET" Enter 2>/dev/null; then
    log "told supervisor: $1 (typed into $TMUX_TARGET)"
  else
    "$FM_HOME/bin/fm-inbox.sh" note -- "$1" >/dev/null 2>&1 || true
    log "told supervisor: $1 (inbox note)"
  fi
}

task_worktree() { sed -n 's/^worktree=//p' "$STATE/$REF.meta" 2>/dev/null | head -1; }

worktree_head() {
  local wt
  wt="$(task_worktree)"
  [ -z "$wt" ] || git -C "$wt" rev-parse HEAD 2>/dev/null || true
}

sha_is_current() {
  case "${#1}:$2" in
    [7-9]:"$1"* | [1-9][0-9]:"$1"*) return 0 ;;
  esac
  return 1
}

sim_field() { jq -r --arg k "$1" '.[$k] // empty' "$SIM_FILE" 2>/dev/null; }

sim_load() {
  valid_task_id "$REF" || return 1
  SIM_FILE="$DATA/$REF/sim-review.json"
  [ -f "$SIM_FILE" ] || return 1
  SIM_UDID="$(sim_field udid)"
  SIM_BUNDLE="$(sim_field bundle_id)"
  [ -n "$SIM_UDID" ] && [ -n "$SIM_BUNDLE" ]
}

sim_state() {
  xcrun simctl list devices -j 2>/dev/null |
    jq -r --arg u "$1" '[.devices[][] | select(.udid == $u) | .state][0] // empty'
}

sim_ensure_running() {
  local state args=() a
  case " $BASE_SIMS " in *" $SIM_UDID "*)
    log "sim refused: $SIM_UDID is a base simulator"
    return 1
    ;;
  esac
  state="$(sim_state "$SIM_UDID")"
  [ -n "$state" ] || { log "sim missing: $SIM_UDID"; return 1; }
  if [ "$state" != Booted ]; then
    xcrun simctl boot "$SIM_UDID" >/dev/null 2>&1 || true
    timeout 180 xcrun simctl bootstatus "$SIM_UDID" -b >/dev/null 2>&1 ||
      { log "sim boot failed: $SIM_UDID"; return 1; }
  fi
  xcrun simctl get_app_container "$SIM_UDID" "$SIM_BUNDLE" >/dev/null 2>&1 ||
    { log "sim app missing: $SIM_BUNDLE on $SIM_UDID"; return 1; }
  while IFS= read -r a; do [ -n "$a" ] && args+=("$a"); done \
    < <(jq -r '.launch_args[]? // empty' "$SIM_FILE" 2>/dev/null)
  xcrun simctl launch "$SIM_UDID" "$SIM_BUNDLE" ${args[@]+"${args[@]}"} >/dev/null 2>&1 ||
    { log "sim launch failed: $SIM_BUNDLE on $SIM_UDID"; return 1; }
}

open_sim() {
  [ -n "$SIM_UDID" ] || sim_load || { log "open sim: no descriptor for $REF"; return 1; }
  sim_ensure_running || return 1
  if open -Ra DeviceHub 2>/dev/null; then
    open "devices://device/open?id=$SIM_UDID" 2>/dev/null
    osascript -e 'tell application id "com.apple.dt.Devices" to activate' >/dev/null 2>&1 ||
      open -a DeviceHub 2>/dev/null
  else
    open -a Simulator --args -CurrentDeviceUDID "$SIM_UDID" 2>/dev/null
  fi
  : >"$DATA/$REF/sim-review.hold"
  log "opened sim $SIM_UDID for $REF"
}

# Print the Xcode project to open for the task; fail when its worktree has none.
xcode_project() {
  local wt p
  wt="$(task_worktree)"
  [ -n "$wt" ] || return 1
  for p in "$wt"/*.xcworkspace "$wt"/*.xcodeproj; do
    [ -d "$p" ] || continue
    printf '%s\n' "$p"
    return 0
  done
  return 1
}

open_xcode() {
  local project problem
  if ! project="$(xcode_project)"; then
    problem="no Xcode project in the worktree of $REF"
  elif ! open -a Xcode "$project" 2>/dev/null; then
    problem="Xcode could not open $project"
  else
    log "opened $project in Xcode for $REF"
    return 0
  fi
  log "open in Xcode failed for $REF: $problem"
  NOTIFY_NO_REMIND=1 bash "$0" info "Open in Xcode failed" "$problem" "$REF"
  return 1
}

# Print the bundle id of the app at path $1; fail when it cannot be read.
mac_bundle_id() {
  local id
  id="$(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2>/dev/null)" || return 1
  printf '%s\n' "$id"
}

# Load and check the Mac test build descriptor. On failure MAC_PROBLEM says why,
# and stays empty when the task simply has no descriptor.
mac_load() {
  local file sha head actual
  MAC_PROBLEM=""
  valid_task_id "$REF" || return 1
  file="$DATA/$REF/mac-review.json"
  [ -f "$file" ] || return 1
  MAC_APP="$(jq -r '.app_path // empty' "$file" 2>/dev/null)"
  MAC_APP="${MAC_APP%/}"
  MAC_BUNDLE="$(jq -r '.bundle_id // empty' "$file" 2>/dev/null)"
  sha="$(jq -r '.sha // empty' "$file" 2>/dev/null)"
  case "$MAC_APP" in
    /*.app) ;;
    *) MAC_PROBLEM="app_path is not an absolute path to an .app"; return 1 ;;
  esac
  [ -n "$MAC_BUNDLE" ] || { MAC_PROBLEM="the descriptor has no bundle_id"; return 1; }
  [ -d "$MAC_APP" ] || { MAC_PROBLEM="the test build is missing: $MAC_APP"; return 1; }
  actual="$(mac_bundle_id "$MAC_APP")"
  [ "$actual" = "$MAC_BUNDLE" ] ||
    { MAC_PROBLEM="the test build is ${actual:-unidentified}, not $MAC_BUNDLE"; return 1; }
  head="$(worktree_head)"
  sha_is_current "$sha" "$head" || {
    MAC_PROBLEM="stale test build (${sha:-no sha}, worktree is at $(printf '%.10s' "${head:-unknown}"))"
    return 1
  }
}

# Print the pid of every running copy of the app; fail when that cannot be read.
mac_pids() {
  osascript -l JavaScript -e 'function run(argv) {
    ObjC.import("AppKit");
    return $.NSRunningApplication.runningApplicationsWithBundleIdentifier(argv[0])
      .js.map(a => a.processIdentifier).join("\n");
  }' "$MAC_BUNDLE" 2>/dev/null
}

mac_quit() {
  local pids tries=10
  pids="$(mac_pids)" || return 1
  [ -n "$pids" ] || return 0
  # Bounded: the quit event blocks while the app shows a save dialog.
  timeout 5 osascript -e 'on run argv' -e 'ignoring application responses' \
    -e 'tell application id (item 1 of argv) to quit' \
    -e 'end ignoring' -e 'end run' "$MAC_BUNDLE" >/dev/null 2>&1 || true
  while :; do
    pids="$(mac_pids)" && [ -z "$pids" ] && return 0
    [ "$tries" -gt 0 ] || return 1
    tries=$((tries - 1))
    sleep 0.5
  done
}

mac_install() {
  local name dest actual old=""
  mac_load || { MAC_PROBLEM="${MAC_PROBLEM:-the test build descriptor is gone}"; return 1; }
  name="$(basename "$MAC_APP" .app)"
  dest="$APPLICATIONS_DIR/$name.app"
  [ ! "$MAC_APP" -ef "$dest" ] || { MAC_PROBLEM="app_path is the installed app itself: $dest"; return 1; }
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    actual="$(mac_bundle_id "$dest")"
    [ "$actual" = "$MAC_BUNDLE" ] ||
      { MAC_PROBLEM="the installed $name is ${actual:-unidentified}, not $MAC_BUNDLE"; return 1; }
  fi
  mac_quit || { MAC_PROBLEM="the running $name could not be quit"; return 1; }
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    old="$HOME/.Trash/$name $(date +%Y-%m-%d-%H%M%S).app"
    mv "$dest" "$old" 2>/dev/null ||
      { MAC_PROBLEM="the old $name could not be moved to the Trash"; return 1; }
  fi
  if ! ditto "$MAC_APP" "$dest" 2>/dev/null; then
    MAC_PROBLEM="the test build could not be copied to $dest"
    rm -rf "$dest"
    [ -z "$old" ] || mv "$old" "$dest" 2>/dev/null ||
      MAC_PROBLEM="$MAC_PROBLEM; the old app is in the Trash"
    return 1
  fi
  open "$dest" 2>/dev/null || { MAC_PROBLEM="$dest was installed but did not open"; return 1; }
  log "installed and opened $dest for $REF"
}

open_app() {
  mac_install && return 0
  log "open app failed for $REF: $MAC_PROBLEM"
  NOTIFY_NO_REMIND=1 bash "$0" info "Open App failed" "$MAC_PROBLEM" "$REF"
  return 1
}

remind_schedule() {
  local due tmp
  mkdir -p "$REMIND_DIR"
  due=$(($(date +%s) + REMIND_SECS))
  tmp="$(mktemp "$REMIND_DIR/.tmp.XXXXXX")" || return 1
  printf 'due=%s\ntarget=%s\nlevel=%s\nref=%s\nurl=%s\ntitle=%s\nmsg=%s\n' \
    "$due" "$TMUX_TARGET" "$LEVEL" "$REF" "$URL" \
    "$(printf '%s' "$TITLE" | tr '\n' ' ')" "$(printf '%s' "$MSG" | tr '\n' ' ')" >"$tmp"
  mv "$tmp" "$REMIND_DIR/$SLUG.rem"
  # shellcheck disable=SC2016
  (nohup bash -c 'sleep "$1"; exec bash "$2" remind-due' _ "$REMIND_SECS" "$0" </dev/null >/dev/null 2>&1 &)
  log "remind $REF at $(clock "$due")"
}

url_label() (
  prefix="${URL%%[?#]*}"
  while [[ "$prefix" == */* ]]; do
    if fm_pr_url_parse "$prefix"; then
      printf 'Open PR'
      exit
    fi
    prefix="${prefix%/*}"
  done
  printf 'Open in browser'
)

open_url() {
  open "$URL" 2>/dev/null || true
  log "opened $URL"
}

handle() {
  case "$1" in
    Approve) tell_supervisor "Approved via notification: $REF" ;;
    "Open PR" | "Open in browser") open_url ;;
    "Open Simulator") open_sim && tell_supervisor "Sim opened via notification: $REF" ;;
    "Open in Xcode") open_xcode && tell_supervisor "Xcode opened via notification: $REF" ;;
    "You drive") open_sim && tell_supervisor "Sim drive via notification: $REF" ;;
    "Open App") open_app && tell_supervisor "App opened via notification: $REF" ;;
    "$REMIND_LABEL") remind_schedule ;;
    @CONTENTCLICKED)
      if [ "$LEVEL" = sim ]; then
        open_sim && tell_supervisor "Sim opened via notification: $REF"
      elif [ -n "$URL" ]; then
        open_url
      else
        show_terminal
      fi
      ;;
    "Show in terminal" | Open) show_terminal ;;
  esac
}

post() {
  if [ -n "$ALERTER" ]; then
    grep -qxF "$GROUP" "$GROUPS_FILE" 2>/dev/null || printf '%s\n' "$GROUP" >>"$GROUPS_FILE"
    (handle "$("$ALERTER" "$@" --group "$GROUP" 2>/dev/null || true)") >/dev/null 2>&1 &
    disown || true
  else
    osascript -e 'on run argv' \
      -e 'display notification (item 1 of argv) with title (item 2 of argv) subtitle (item 3 of argv)' \
      -e 'end run' "$MSG" "$APP_TITLE" "$TITLE" >/dev/null 2>&1 || true
  fi
}

sound() {
  (afplay "/System/Library/Sounds/$1.aiff" 2>/dev/null || true) >/dev/null 2>&1 &
  disown || true
}

log "$LEVEL [$GROUP] $TITLE | $MSG"

case "$LEVEL" in
  info)
    sound Pop
    post --title "$APP_TITLE" --subtitle "$TITLE" --message "$MSG" --timeout 30
    ;;
  waiting)
    sound Hero
    actions=Approve dropdown=Choose
    if [ -n "$URL" ]; then
      actions="$(url_label)" dropdown=Open
      if sim_load; then
        actions="$actions,Open Simulator"
        ! xcode_project >/dev/null || actions="$actions,Open in Xcode"
      fi
    fi
    if mac_load; then
      actions="$actions,Open App"
    elif [ -n "$MAC_PROBLEM" ]; then
      echo "waiting: no Open App button: $MAC_PROBLEM" >&2
      log "no Open App button for $REF: $MAC_PROBLEM"
    fi
    case "$actions" in
      *,*) set -- --actions "$actions" --dropdown-label "$dropdown" ;;
      *) set -- --actions "$actions" ;;
    esac
    post --title "$APP_TITLE: waiting for you" --subtitle "$TITLE" --message "$MSG" \
      "$@" --close-label "Later"
    ;;
  choose)
    sound Sosumi
    post --title "$APP_TITLE: choose an option" --subtitle "$TITLE" --message "$MSG" \
      --actions "Open" --close-label "Later"
    ;;
  sim)
    sim_load || { echo "sim: no descriptor at $DATA/$REF/sim-review.json" >&2; exit 3; }
    head="$(worktree_head)"
    sha="$(sim_field sha)"
    if [ -n "$head" ] && ! sha_is_current "$sha" "$head"; then
      echo "sim: stale install (${sha:-no sha}, worktree is at $(printf '%.10s' "$head"))" >&2
      exit 5
    fi
    sim_ensure_running || { echo "sim: app is not running on $SIM_UDID (see $LOG)" >&2; exit 4; }
    actions="Open Simulator"
    ! xcode_project >/dev/null || actions="$actions,Open in Xcode"
    sound Hero
    post --title "$APP_TITLE: ready to test" --subtitle "$TITLE" --message "$MSG" \
      --actions "$actions,You drive,$REMIND_LABEL" --dropdown-label "Test" --close-label "Later"
    ;;
  urgent)
    (
      afplay /System/Library/Sounds/Submarine.aiff 2>/dev/null || true
      say -v "$VOICE" "[[volm 0.8]] $URGENT_PHRASE $TITLE" 2>/dev/null ||
        say "[[volm 0.8]] $URGENT_PHRASE $TITLE" 2>/dev/null || true
    ) >/dev/null 2>&1 &
    disown || true
    post --title "$APP_TITLE: needs you now" --subtitle "$TITLE" --message "$MSG" \
      --actions "Show in terminal" --close-label "Later" --ignore-dnd
    show_terminal
    ;;
esac
