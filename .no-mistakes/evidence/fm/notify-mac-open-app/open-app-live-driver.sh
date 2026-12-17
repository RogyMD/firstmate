#!/bin/bash
# Drives the real bin/fm-notify.sh. Real: osascript pid lookup, plutil, ditto, mv, open, git, jq, tmux
# (private socket), AppKit apps. Shimmed: alerter (records args, returns the button press), afplay, say.
# The quit request is delivered with NSRunningApplication.terminate() rather than AppleScript.
set -u
LAB=$1; ROOT=$2; N="$ROOT/bin/fm-notify.sh"; FAILS=0
BIN="$LAB/bin"; mkdir -p "$BIN" "$LAB/tmux"
for t in jq git; do ln -sf "$(command -v $t)" "$BIN/$t"; done
REALTMUX=$(command -v tmux)
for t in afplay say xcrun; do printf '#!/bin/sh\necho "%s $*" >>"$CALLS"\n' $t >"$BIN/$t"; done
printf '#!/bin/sh\necho "tmux $*" >>"$CALLS"\nexec env -u TMUX TMUX_TMPDIR="%s/tmux" "%s" -L fm-lab "$@"\n' "$LAB" "$REALTMUX" >"$BIN/tmux"
cat >"$BIN/alerter" <<'X'
#!/bin/sh
echo "alerter $*" >>"$CALLS"
case "$*" in *"Open App"*--group\ fm-waiting*) [ -z "${BEFORE_PRESS:-}" ] || sh -c "$BEFORE_PRESS"; printf '%s' "${PRESS:-}";; esac
X
cat >"$BIN/open" <<X
#!/bin/sh
echo "open \$*" >>"\$CALLS"
case "\$1" in "$LAB"/*) exec /usr/bin/open "\$@";; esac
X
cat >"$BIN/osascript" <<'X'
#!/bin/sh
for id; do :; done
case "$id" in com.fmlab.*) ;; *) echo "osascript(recorded only) $*" >>"$CALLS"; exit 0;; esac
case "$*" in
 *"to quit"*) echo "quit request -> $id" >>"$CALLS"
   exec /usr/bin/osascript -l JavaScript -e 'function run(a){ObjC.import("AppKit");$.NSRunningApplication.runningApplicationsWithBundleIdentifier(a[0]).js.forEach(x=>x.terminate)}' "$id";;
 *) exec /usr/bin/osascript "$@";;
esac
X
chmod +x "$BIN"/*
t() { env -u TMUX TMUX_TMPDIR="$LAB/tmux" "$REALTMUX" -L fm-lab "$@"; }
t kill-server 2>/dev/null; t new-session -d -x 160 -y 50 -s sup cat
home() { H="$LAB/home-$1"; ID="com.fmlab.$1"; mkdir -p "$H"/{state,data/task,user/.Trash,Applications}
  CALLS="$H/calls"; : >"$CALLS"; git init -q "$H/wt"; commit first
  echo "worktree=$H/wt" >"$H/state/task.meta"; APP="$H/Applications/Lab Demo.app"; BUILD="$H/build/Lab Demo.app"
  bash "$LAB/mkapp.sh" "$BUILD" "$ID" 2.0-test false; desc "$(git -C "$H/wt" rev-parse --short=10 HEAD)"; }
commit() { git -C "$H/wt" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m "$1"; }
desc() { printf '{"app_path":"%s","bundle_id":"%s","sha":"%s"}\n' "$BUILD" "$ID" "$1" >"$H/data/task/mac-review.json"; }
installed() { bash "$LAB/mkapp.sh" "$APP" "${1:-$ID}" 1.0-old "${2:-false}"; }
say_() { printf '\n%s\n' "$*"; }
notify() { env -u TMUX -u TMUX_PANE -u NOTIFY_TERM_APP -u NOTIFY_VOICE -u NOTIFY_REMIND_SECS -u FM_STATE_OVERRIDE -u FM_CONFIG_OVERRIDE \
  HOME="$H/user" NOTIFY_APPLICATIONS_DIR="$H/Applications" NOTIFY_TMUX_TARGET=sup NOTIFY_NO_REMIND=1 FM_HOME="$H" CALLS="$CALLS" \
  PRESS="${PRESS:-}" BEFORE_PRESS="${BEFORE_PRESS:-}" PATH="$BIN:/usr/bin:/bin:/usr/sbin:/sbin" bash "$N" "$@"; }
waitfor() { local i=0; until grep -qF -- "$1" "$2" 2>/dev/null; do i=$((i+1)); [ $i -lt 200 ] || { echo "   TIMEOUT waiting for: $1"; return 1; }; sleep 0.1; done; }
running() { ps -axo pid=,command= | grep -F "$H/" | grep labapp | grep -v grep | sed "s#$LAB#LAB#"; }
ver() { plutil -extract CFBundleShortVersionString raw -o - "$1/Contents/Info.plist" 2>/dev/null || echo none; }
show() { echo "   installed version: $(ver "$APP")"; echo "   Trash: $(ls "$H/user/.Trash" | tr '\n' ';')"; echo "   running: $(running)"
  echo "   calls:"; sed "s#$LAB#LAB#g;s/^/     /" "$CALLS"; }
ck() { if eval "$2"; then echo "   PASS $1"; else echo "   FAIL $1"; FAILS=$((FAILS+1)); fi; }
launch() { /usr/bin/open "$APP"; local i=0; until [ -n "$(running)" ] || [ $i -gt 50 ]; do sleep 0.1; i=$((i+1)); done; sleep 0.7; OLDPID=$(running | awk '{print $1}'); echo "   before: $(running) (version $(ver "$APP"))"; }
stop() { pkill -9 -f "$H/" ; sleep 0.2; }
refused() { waitfor "Open App failed" "$CALLS"; show; ck "reason posted: $1" 'grep -F "Open App failed" "$CALLS" | grep -qF -- "'"$1"'"'
  ck "supervisor not told it opened" '! grep -q "App opened" "$CALLS"'; ck "old version kept" '[ "$(ver "$APP")" = 1.0-old ]'; ck "Trash empty" '[ -z "$(ls "$H/user/.Trash")" ]'; }

say_ "S1 Buttons offered for a valid Mac test build"; home s1
notify waiting "Plan" "approve?" task; notify waiting "PR" "ready" task https://github.com/example/app/pull/1; sleep 0.5
sed 's/^/   /' "$CALLS"; ck "no url: Approve + Open App" 'grep -qF -- "--actions Approve,Open App " "$CALLS"'; ck "PR url: Open PR + Open App" 'grep -qF -- "--actions Open PR,Open App " "$CALLS"'

say_ "S2 Press Open App while the old app is running"; home s2; installed; launch
PRESS="Open App" notify waiting "Lab Demo" "test it" task; waitfor "App opened" "$CALLS"; sleep 1.5; show
ck "old process gone" '! kill -0 $OLDPID 2>/dev/null'; ck "test build installed" '[ "$(ver "$APP")" = 2.0-test ]'
ck "exactly one copy runs, from the install folder" '[ "$(running | wc -l | tr -d " ")" = 1 ] && running | grep -qF "Applications/Lab Demo.app"'
ck "old app is in the Trash, intact" '[ "$(ver "$H/user/.Trash/$(ls "$H/user/.Trash")")" = 1.0-old ] && codesign --verify "$H/user/.Trash/$(ls "$H/user/.Trash")"'
ck "installed signature valid" 'codesign --verify "$APP"'; ck "build kept" '[ "$(ver "$BUILD")" = 2.0-test ]'
echo "   supervisor pane (real tmux):"; t capture-pane -p -t sup | grep . | sed 's/^/     /'; ck "supervisor pane got the line" 't capture-pane -p -t sup | grep -q "App opened via notification: task"'; stop

say_ "S3 Press Open App with nothing installed"; home s3
PRESS="Open App" notify waiting "Lab Demo" "test it" task; waitfor "App opened" "$CALLS"; sleep 1.5; show
ck "installed and running" '[ "$(ver "$APP")" = 2.0-test ] && running | grep -qF "Applications/Lab Demo.app"'; ck "Trash empty" '[ -z "$(ls "$H/user/.Trash")" ]'; stop

say_ "S4 Installed app of the same name is a different app, and running"; home s4; installed com.fmlab.s4.production; launch
PRESS="Open App" notify waiting "Lab Demo" "test it" task; refused "the installed Lab Demo is com.fmlab.s4.production, not com.fmlab.s4"
ck "other app still running" 'kill -0 $OLDPID'; ck "never asked to quit" '! grep -q "quit request" "$CALLS"'; stop

say_ "S5 Running app refuses to quit (unsaved changes)"; home s5; installed "$ID" true; launch
PRESS="Open App" notify waiting "Lab Demo" "test it" task; refused "the running Lab Demo could not be quit"
ck "was asked to quit" 'grep -q "quit request" "$CALLS"'; ck "same process still running, not killed" 'kill -0 $OLDPID'; stop

say_ "S6 Stale or wrong build"; home s6; installed; commit second
err=$(notify waiting "Plan" "approve?" task 2>&1); sleep 0.5; echo "   stderr: $err"; sed 's/^/   /' "$CALLS"; ck "stale: no Open App button, reason on stderr" '! grep -q "Open App" "$CALLS" && [[ "$err" == *"stale test build"* ]]'
desc "$(git -C "$H/wt" rev-parse HEAD)"; : >"$CALLS"
BEFORE_PRESS="git -C '$H/wt' -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m third" PRESS="Open App" notify waiting "Plan" "approve?" task
refused "stale test build"

say_ "S7 Copy fails half way (unreadable file in the build)"; home s7; installed; echo x >"$BUILD/Contents/zz"; chmod 000 "$BUILD/Contents/zz"
PRESS="Open App" notify waiting "Lab Demo" "test it" task; refused "the test build could not be copied"; ck "restored app signature valid" 'codesign --verify "$APP"'
chmod 600 "$BUILD/Contents/zz"

t kill-server; echo; echo "failed checks: $FAILS"; exit $FAILS
