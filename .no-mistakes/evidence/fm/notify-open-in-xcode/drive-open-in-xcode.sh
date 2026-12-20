#!/usr/bin/env bash
# Drives the real bin/fm-notify.sh with recording shims (no real notification, sound, simulator or Xcode).
# usage: drive-open-in-xcode.sh <path-to-fm-notify.sh> <repo-root>
set -u
NOTIFY=$1 ROOT=$2; LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-xcode-lab.XXXXXX"); trap 'rm -rf "$LAB"' EXIT
FAILS=0; B=$LAB/bin; mkdir -p "$B"
ln -s "$(command -v jq)" "$B/jq"; ln -s "$(command -v git)" "$B/git"
for t in afplay say osascript nohup tmux; do printf '#!/bin/sh\nprintf "%%s\\n" "%s $*" >>"$CALLS"\n' $t >"$B/$t"; done
cat >"$B/alerter" <<'E'
#!/bin/sh
l=alerter; for a; do l="$l [$a]"; done; printf '%s\n' "$l" >>"$CALLS"
# The operator can only press a button this notification offers.
acts=; prev=; for a; do [ "$prev" = --actions ] && acts=$a; prev=$a; done
case ",$acts," in *",${PRESS:-none},"*) [ -z "${RM_FIRST:-}" ] || rm -rf "$RM_FIRST"; printf '%s' "$PRESS";; esac
E
cat >"$B/open" <<'E'
#!/bin/sh
l=open; for a; do l="$l [$a]"; done; printf '%s\n' "$l" >>"$CALLS"
[ "$2" != Xcode ] || exit "${XCODE_RC:-0}"; [ "$1" != -Ra ]
E
cat >"$B/xcrun" <<'E'
#!/bin/sh
echo "xcrun $*" >>"$CALLS"
[ "$2" != list ] || echo '{"devices":{"rt":[{"udid":"SIM-1","state":"Shutdown"}]}}'
E
printf '#!/bin/sh\nshift\nexec "$@"\n' >"$B/timeout"; chmod +x "$B"/*
new() { H=$LAB/h$RANDOM$RANDOM; mkdir -p "$H"/{user,state,data/$1,config,Applications}; CALLS=$H/calls; : >"$CALLS"
  WT="$H/wt [\$a] it's $1"; mkdir -p "$WT"; git init -q "$WT"; git -C "$WT" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m i
  echo "worktree=$WT" >"$H/state/$1.meta"; SHA=$(git -C "$WT" rev-parse HEAD)
  printf '{"udid":"SIM-1","bundle_id":"com.example.app","sha":"%s","launch_args":[]}' "$SHA" >"$H/data/$1/sim-review.json"; }
proj() { mkdir -p "$WT/$1"; }
n() { env -i HOME="$H/user" TMPDIR="$LAB" FM_HOME="$H" CALLS="$CALLS" NOTIFY_APPLICATIONS_DIR="$H/Applications" NOTIFY_TMUX_TARGET=lab:pane \
  PATH="$B:/usr/bin:/bin:/usr/sbin:/sbin" "${ENVV[@]}" bash "$NOTIFY" "$@" 2>&1 | sed "s|$LAB|<lab>|g"; echo "   exit ${PIPESTATUS[0]}"; ENVV=(X=1); }
ENVV=(X=1)
waitc() { for _ in $(seq 100); do grep -qF -- "$1" "$CALLS" && return; sleep .05; done; }
has() { waitc "$1"; if grep -qF -- "$1" "$CALLS"; then echo "   OK   recorded: ${1//$LAB/<lab>}"; else echo "   FAIL missing: ${1//$LAB/<lab>}"; FAILS=$((FAILS+1)); fi; }
hasnt() { if grep -qF -- "$1" "$CALLS"; then echo "   FAIL unexpected: $1"; FAILS=$((FAILS+1)); else echo "   OK   absent: $1"; fi; }
dump() { echo "   --- everything the script asked macOS/tmux to do"; sed "s|$LAB|<lab>|g;s/^/   | /" "$CALLS"; }
PR=https://github.com/example/app/pull/1

echo "1. sim notification, task with an Xcode project"; new t1; proj App.xcodeproj
n sim Login "Try it" t1; has "[Open Simulator,Open in Xcode,You drive,Remind in 15 min]"; dump
echo "2. waiting notification with PR and review simulator"; new t2; proj App.xcodeproj
n waiting Login "Ready" t2 $PR; has "[Open PR,Open Simulator,Open in Xcode]"; dump
echo "3. press Open in Xcode on sim; workspace and project both present"; new t3; proj A.xcodeproj; proj Z.xcworkspace
ENVV=(PRESS="Open in Xcode"); n sim Login "Try it" t3; has "open [-a] [Xcode] [$WT/Z.xcworkspace]"; has "send-keys -t lab:pane -l Xcode opened via notification: t3"; has "send-keys -t lab:pane Enter"
[ ! -e "$H/data/t3/sim-review.hold" ] && echo "   OK   no simulator review hold" || { echo "   FAIL hold written"; FAILS=$((FAILS+1)); }; dump
echo "4. press Open in Xcode on waiting; only a project; starts no simulator"; new t4; proj A.xcodeproj
ENVV=(PRESS="Open in Xcode"); n waiting Login "Ready" t4 $PR; has "open [-a] [Xcode] [$WT/A.xcodeproj]"; has "send-keys -t lab:pane Enter"; hasnt "xcrun"; hasnt "[Simulator]"; dump
echo "5. no Open Simulator => no Open in Xcode"; new t5; proj A.xcodeproj
n waiting Plan "Approve?" t5; has "[--actions] [Approve]"; rm "$H/data/t5/sim-review.json"; n waiting PR r t5 $PR; has "[--actions] [Open PR]"; n sim T m t5; hasnt "Open in Xcode"; dump
echo "6. worktree without an Xcode project (a plain file named like one does not count)"; new t6; touch "$WT/Fake.xcodeproj"
n sim T m t6; has "[Open Simulator,You drive,Remind in 15 min]"; n waiting T m t6 $PR; has "[Open PR,Open Simulator]"; hasnt "Open in Xcode"; dump
echo "7a. Xcode refuses to open"; new t7; proj A.xcodeproj
ENVV=(PRESS="Open in Xcode" XCODE_RC=1); n sim T m t7; has "[Open in Xcode failed] [--message] [Xcode could not open $WT/A.xcodeproj]"; sleep .5; hasnt "Xcode opened via"; dump
echo "7b. project deleted between posting and press"; new t8; proj A.xcodeproj
ENVV=(PRESS="Open in Xcode" RM_FIRST="$WT/A.xcodeproj"); n waiting T m t8 $PR; has "[Open in Xcode failed] [--message] [no Xcode project in the worktree of t8]"; sleep .5; hasnt "[Xcode]"; hasnt "Xcode opened via"; dump
echo "8. Open Simulator and You drive still work beside the new button"; new t9; proj A.xcodeproj
ENVV=(PRESS="Open Simulator"); n sim T m t9; has "-l Sim opened via notification: t9"; ENVV=(PRESS="You drive"); n sim T m t9; has "-l Sim drive via notification: t9"; hasnt "[Xcode]"; dump
echo "9. Remind, then the reposted notification still offers Open in Xcode"; new t10; proj A.xcodeproj
ENVV=(PRESS="Remind in 1 min" NOTIFY_REMIND_SECS=1); n sim T m t10; for _ in $(seq 100); do [ -f "$H/state/notify-reminders/t10.rem" ] && break; sleep .05; done
until [ "$(date +%s)" -ge "$(sed -n 's/^due=//p' "$H/state/notify-reminders/t10.rem")" ]; do sleep .1; done; : >"$CALLS"; n remind-due; has "[Open Simulator,Open in Xcode,You drive,Remind in 15 min]"; dump
echo; echo "failed checks: $FAILS"; exit $((FAILS>0))
