#!/usr/bin/env bash
# Tests for bin/fm-notify.sh, the local priority notifier.
#
# Every external effect is a recording shim on PATH (alerter, afplay, say,
# osascript, open, tmux, xcrun, ditto, plutil, nohup, timeout) and FM_HOME, HOME
# and NOTIFY_APPLICATIONS_DIR are temp folders, so no case posts a real
# notification, plays a sound, types into a pane, boots a simulator, opens Xcode or touches
# an installed app or the Trash. Button presses are simulated by the alerter shim printing the
# reply named in ALERTER_REPLY; the handler runs in the background, so those
# cases wait for its recorded effect with a bounded poll.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

NOTIFY="$ROOT/bin/fm-notify.sh"
TMP_ROOT=$(fm_test_tmproot fm-notify)
SYS_PATH=/usr/bin:/bin:/usr/sbin:/sbin
CASE=0

# shellcheck disable=SC2016
make_shims() {
  local bin=$1 tool real
  mkdir -p "$bin"
  for tool in jq git; do
    real=$(command -v "$tool") || fail "host tool missing: $tool"
    ln -s "$real" "$bin/$tool"
  done
  for tool in afplay say nohup; do
    printf '#!/bin/sh\nprintf "%%s\\n" "%s $*" >> "$CALLS"\n' "$tool" >"$bin/$tool"
  done
  printf '#!/bin/sh\nprintf "%%s\\n" "alerter $*" >> "$CALLS"\ncase "$*" in --remove*) exit 0 ;; esac\nprintf "%%s" "${ALERTER_REPLY:-}"\n' >"$bin/alerter"
  printf '#!/bin/sh\nprintf "%%s\\n" "tmux $*" >> "$CALLS"\nexit "${TMUX_RC:-0}"\n' >"$bin/tmux"
  printf '#!/bin/sh\nprintf "%%s\\n" "open $*" >> "$CALLS"\n[ "$2" != Xcode ] || exit "${XCODE_RC:-0}"\n[ "$1" != -Ra ]\n' >"$bin/open"
  printf '#!/bin/sh\nshift\nexec "$@"\n' >"$bin/timeout"
  # APP_PIDS_FILE holds the pids of the running app; QUIT_WORKS=0 is an app that ignores quit.
  cat >"$bin/osascript" <<'EOF'
#!/bin/sh
case "$*" in
  *NSRunningApplication*)
    [ -f "${APP_PIDS_FILE:-}" ] || exit "${PIDS_RC:-0}"
    while read -r p; do kill -0 "$p" 2>/dev/null && echo "$p"; done <"$APP_PIDS_FILE"
    exit 0 ;;
esac
printf '%s\n' "osascript $*" >> "$CALLS"
case "$*" in *"to quit"*) [ "${QUIT_WORKS:-1}" = 0 ] || rm -f "$APP_PIDS_FILE" ;; esac
EOF
  printf '#!/bin/sh\nprintf "%%s\\n" "ditto $*" >> "$CALLS"\ncp -R "$1" "$2"\nexit "${DITTO_RC:-0}"\n' >"$bin/ditto"
  printf '#!/bin/sh\nfor f; do :; done\ncat "$f"\n' >"$bin/plutil"
  cat >"$bin/xcrun" <<'EOF'
#!/bin/sh
printf '%s\n' "xcrun $*" >> "$CALLS"
case "$2" in
  list) printf '{"devices":{"rt":[{"udid":"%s","state":"%s"}]}}\n' "${SIM_UDID_KNOWN:-SIM-1}" "${SIM_STATE:-Shutdown}" ;;
  get_app_container) exit "${XC_APP_RC:-0}" ;;
  launch) exit "${XC_LAUNCH_RC:-0}" ;;
esac
exit 0
EOF
  chmod +x "$bin"/*
}

# shellcheck disable=SC2016
new_home() {
  CASE=$((CASE + 1))
  HOME_DIR="$TMP_ROOT/home$CASE"
  mkdir -p "$HOME_DIR/user/.Trash" "$HOME_DIR/Applications" "$HOME_DIR/state" "$HOME_DIR/config" "$HOME_DIR/data" "$HOME_DIR/bin"
  CALLS="$HOME_DIR/calls.log"
  : >"$CALLS"
  FAKEBIN="$HOME_DIR/fakebin"
  make_shims "$FAKEBIN"
  printf '#!/bin/sh\nprintf "%%s\\n" "inbox $*" >> "$CALLS"\n' >"$HOME_DIR/bin/fm-inbox.sh"
  chmod +x "$HOME_DIR/bin/fm-inbox.sh"
}

# Fail unless every operator-visible tool resolves to this case's shim.
# alerter may instead be absent: the osascript fallback case removes it.
assert_effects_stubbed() {
  local tool found
  for tool in alerter afplay say osascript open tmux xcrun ditto plutil; do
    found=$(PATH="$FAKEBIN:$SYS_PATH" command -v "$tool" || true)
    [ "$found" = "$FAKEBIN/$tool" ] || { [ "$tool" = alerter ] && [ -z "$found" ]; } ||
      fail "a real $tool would run: ${found:-missing}"
  done
}

run_notify() {
  assert_effects_stubbed
  env -u TMUX_PANE -u NOTIFY_TMUX_TARGET -u NOTIFY_TERM_APP -u NOTIFY_VOICE -u NOTIFY_REMIND_SECS \
    -u FM_STATE_OVERRIDE -u FM_CONFIG_OVERRIDE \
    HOME="$HOME_DIR/user" NOTIFY_APPLICATIONS_DIR="$HOME_DIR/Applications" \
    FM_HOME="$HOME_DIR" CALLS="$CALLS" PATH="$FAKEBIN:$SYS_PATH" "$@" bash "$NOTIFY" "${NOTIFY_ARGS[@]}"
}

notify() {
  NOTIFY_ARGS=("$@")
  run_notify
}

wait_for_call() {
  local needle=$1 i=0
  while [ "$i" -lt 300 ]; do
    grep -qF -- "$needle" "$CALLS" 2>/dev/null && return 0
    sleep 0.05
    i=$((i + 1))
  done
  fail "timed out waiting for: $needle"$'\n'"--- calls ---"$'\n'"$(cat "$CALLS")"
}

write_descriptor() {
  local id=$1 sha=${2:-abc}
  mkdir -p "$HOME_DIR/data/$id"
  printf '{"udid":"SIM-1","bundle_id":"com.example.app","sha":"%s","launch_args":["-flag","on"]}\n' "$sha" \
    >"$HOME_DIR/data/$id/sim-review.json"
}

# A task with a current worktree, a built Demo.app and its descriptor. The plutil
# shim reads the bundle id as the whole Info.plist.
write_mac_build() {
  local id=$1 sha=${2:-}
  [ -d "$HOME_DIR/wt" ] || fm_git_init_commit "$HOME_DIR/wt"
  printf 'worktree=%s\n' "$HOME_DIR/wt" >"$HOME_DIR/state/$id.meta"
  MAC_BUILD="$HOME_DIR/build/Demo.app"
  mkdir -p "$MAC_BUILD/Contents" "$HOME_DIR/data/$id"
  printf 'com.example.demo\n' >"$MAC_BUILD/Contents/Info.plist"
  printf 'new\n' >"$MAC_BUILD/version"
  [ -n "$sha" ] || sha=$(git -C "$HOME_DIR/wt" rev-parse --short=10 HEAD)
  printf '{"app_path":"%s","bundle_id":"com.example.demo","sha":"%s"}\n' "$MAC_BUILD" "$sha" \
    >"$HOME_DIR/data/$id/mac-review.json"
}

install_old_app() {
  mkdir -p "$HOME_DIR/Applications/Demo.app/Contents"
  printf '%s\n' "${1:-com.example.demo}" >"$HOME_DIR/Applications/Demo.app/Contents/Info.plist"
  printf 'old\n' >"$HOME_DIR/Applications/Demo.app/version"
}

test_unknown_level_exits_2() {
  new_home
  local rc=0 err
  err=$(notify bogus t m 2>&1) || rc=$?
  expect_code 2 "$rc" "unknown level"
  assert_contains "$err" "unknown level: bogus" "names the bad level"
  assert_no_grep "alerter" "$CALLS" "nothing posted"
  pass "fm-notify: unknown level exits 2 and posts nothing"
}

test_info_posts_once_per_group_with_neutral_title() {
  new_home
  notify info "Build" "done" r1 || fail "info failed"
  notify info "Build" "again" r1 || fail "info failed"
  wait_for_call "alerter --title Firstmate --subtitle Build --message again --timeout 30 --group fm-info-r1"
  assert_grep "afplay /System/Library/Sounds/Pop.aiff" "$CALLS" "info plays Pop"
  assert_equals 1 "$(grep -c '^fm-info-r1$' "$HOME_DIR/state/notify-groups")" "group recorded once"
  pass "fm-notify: info posts with the default title and records its group once"
}

test_config_and_env_precedence() {
  new_home
  cat >"$HOME_DIR/config/notify" <<'EOF'
# comment
title = Bosun
urgent_phrase=Hear ye.
voice=Alex
term_app=ConfigTerm
tmux_target=cfg:pane
EOF
  NOTIFY_ARGS=(urgent "Fire" "now" r2)
  run_notify NOTIFY_TERM_APP=EnvTerm TMUX_PANE=%9 || fail "urgent failed"
  wait_for_call "alerter --title Bosun: needs you now --subtitle Fire --message now --actions Show in terminal --close-label Later --ignore-dnd --group fm-urgent-r2"
  wait_for_call "say -v Alex [[volm 0.8]] Hear ye. Fire"
  assert_grep "open -a EnvTerm" "$CALLS" "env beats config for the terminal app"
  assert_grep "tmux select-window -t cfg:pane" "$CALLS" "config tmux target beats the caller pane"
  pass "fm-notify: config/notify values apply and environment overrides them"
}

test_waiting_variants() {
  new_home
  notify waiting "Plan" "approve?" w1 || fail "waiting failed"
  wait_for_call "--actions Approve --close-label Later --group fm-waiting-w1"
  notify waiting "PR" "ready" w2 "https://github.com/example/app/pull/1" || fail "waiting url failed"
  wait_for_call "--actions Open PR --close-label Later --group fm-waiting-w2"
  write_descriptor w3
  notify waiting "PR" "ready" w3 "https://github.com/example/app/pull/2" || fail "waiting sim failed"
  wait_for_call "--actions Open PR,Open Simulator --dropdown-label Open --close-label Later --group fm-waiting-w3"
  notify waiting "Post" "preview" w4 "https://github.com/example/app/blob/main/pull/1" || fail "waiting page failed"
  wait_for_call "--actions Open in browser --close-label Later --group fm-waiting-w4"
  write_descriptor w5
  notify waiting "Site" "preview" w5 "http://localhost:4000/post" || fail "waiting page sim failed"
  wait_for_call "--actions Open in browser,Open Simulator --dropdown-label Open --close-label Later --group fm-waiting-w5"
  assert_grep "afplay /System/Library/Sounds/Hero.aiff" "$CALLS" "waiting plays Hero"
  pass "fm-notify: waiting offers Approve, Open PR or Open in browser, plus Open Simulator with a descriptor"
}

test_waiting_url_labels() {
  new_home
  printf 'github.example.com\n' >"$HOME_DIR/config/github-hosts"
  local n=0 label url
  while read -r label url; do
    n=$((n + 1))
    notify waiting "Link" "ready" "u$n" "$url" || fail "waiting failed: $url"
    wait_for_call "--actions $(printf '%s' "$label" | tr _ ' ') --close-label Later --group fm-waiting-u$n"
  done <<'EOF'
Open_PR https://github.com/example/app/pull/3/files
Open_PR https://github.com/example/app/pull/3?w=1#discussion_r1
Open_PR https://gitlab.com/group/sub/app/-/merge_requests/3
Open_PR https://gitlab.example.com/group/app/-/merge_requests/3/diffs?tab=a/b
Open_PR https://github.example.com/example/app/pull/3
Open_PR https://codeberg.org/example/app/pulls/3
Open_PR https://review.example.com/c/example/app/+/3
Open_in_browser https://github.com/example/app/pulls
Open_in_browser https://example.invalid/?next=https://github.com/example/app/pull/3
Open_in_browser file:///tmp/preview/index.html
Open_in_browser /tmp/preview/index.html
Open_in_browser index.html
EOF
  pass "fm-notify: waiting labels every supported forge's review URL Open PR and any other URL Open in browser"
}

test_approve_types_into_pane_or_falls_back_to_inbox() {
  new_home
  NOTIFY_ARGS=(waiting "Plan" "approve?" a1)
  run_notify ALERTER_REPLY=Approve NOTIFY_TMUX_TARGET=s:w || fail "waiting failed"
  wait_for_call "tmux send-keys -t s:w Enter"
  assert_grep "tmux send-keys -t s:w -l Approved via notification: a1" "$CALLS" "approve typed into pane"
  NOTIFY_ARGS=(waiting "Plan" "approve?" a2)
  run_notify ALERTER_REPLY=Approve TMUX_RC=1 || fail "waiting failed"
  wait_for_call "inbox note -- Approved via notification: a2"
  pass "fm-notify: Approve types into the supervisor pane, else leaves an inbox note"
}

test_open_pr_opens_the_url() {
  new_home
  NOTIFY_ARGS=(waiting "PR" "ready" o1 "https://github.com/example/app/pull/9")
  run_notify "ALERTER_REPLY=Open PR" || fail "waiting failed"
  wait_for_call "open https://github.com/example/app/pull/9"
  assert_no_grep "tmux send-keys" "$CALLS" "opening a PR types nothing"
  pass "fm-notify: Open PR opens the URL"
}

test_open_in_browser_opens_the_url() {
  new_home
  NOTIFY_ARGS=(waiting "Post" "preview" o2 "https://example.invalid/blog/post")
  run_notify "ALERTER_REPLY=Open in browser" || fail "waiting failed"
  wait_for_call "--actions Open in browser --close-label Later --group fm-waiting-o2"
  wait_for_call "open https://example.invalid/blog/post"
  assert_no_grep "tmux send-keys" "$CALLS" "opening a page types nothing"
  pass "fm-notify: Open in browser opens the URL"
}

test_clear_scopes() {
  new_home
  printf '%s\n' fm-info-x fm-choose-x fm-waiting-y fm-urgent-z fm-sim-t1 fm-info-q >"$HOME_DIR/state/notify-groups"
  notify clear x || fail "clear ref"
  assert_equals "fm-waiting-y fm-urgent-z fm-sim-t1 fm-info-q" "$(tr '\n' ' ' <"$HOME_DIR/state/notify-groups" | sed 's/ $//')" "clear by ref"
  wait_for_call "alerter --remove fm-choose-x"
  notify clear || fail "clear pending"
  assert_equals "fm-info-q" "$(tr '\n' ' ' <"$HOME_DIR/state/notify-groups" | sed 's/ $//')" "default clear removes pending levels only"
  printf '%s\n' fm-info-a fm-choose-b fm-info-q >"$HOME_DIR/state/notify-groups"
  notify clear info || fail "clear level"
  assert_equals "fm-choose-b" "$(tr '\n' ' ' <"$HOME_DIR/state/notify-groups" | sed 's/ $//')" "clear by level"
  notify clear all || fail "clear all"
  assert_equals "" "$(cat "$HOME_DIR/state/notify-groups")" "clear all"
  pass "fm-notify: clear removes one ref, pending levels, one level, or all"
}

test_sim_refusals() {
  new_home
  local rc=0
  notify sim "T" "m" "../x" 2>/dev/null || rc=$?
  expect_code 2 "$rc" "invalid task id"
  rc=0
  notify sim "T" "m" t1 2>/dev/null || rc=$?
  expect_code 3 "$rc" "no descriptor"

  write_descriptor t1 deadbeef00
  fm_git_init_commit "$HOME_DIR/wt"
  printf 'worktree=%s\n' "$HOME_DIR/wt" >"$HOME_DIR/state/t1.meta"
  rc=0
  notify sim "T" "m" t1 2>/dev/null || rc=$?
  expect_code 5 "$rc" "stale install"

  write_descriptor t1 "$(git -C "$HOME_DIR/wt" rev-parse --short=10 HEAD)"
  NOTIFY_ARGS=(sim "T" "m" t1)
  rc=0
  run_notify XC_APP_RC=1 2>/dev/null || rc=$?
  expect_code 4 "$rc" "app missing"

  printf 'base_sims=OTHER, SIM-1\n' >"$HOME_DIR/config/notify"
  : >"$CALLS"
  rc=0
  notify sim "T" "m" t1 2>/dev/null || rc=$?
  expect_code 4 "$rc" "base simulator refused"
  assert_no_grep "xcrun" "$CALLS" "base simulator never touched"
  assert_grep "sim refused: SIM-1 is a base simulator" "$HOME_DIR/state/notify.log" "refusal logged"
  assert_no_grep "alerter" "$CALLS" "refusals post nothing"
  pass "fm-notify: sim refuses bad ids, missing descriptors, stale installs, missing apps and base simulators"
}

test_sim_boots_launches_and_posts() {
  new_home
  write_descriptor t2
  printf 'remind_secs=600\n' >"$HOME_DIR/config/notify"
  notify sim "Try it" "ready" t2 || fail "sim failed"
  assert_grep "xcrun simctl boot SIM-1" "$CALLS" "boots a shutdown simulator"
  assert_grep "xcrun simctl launch SIM-1 com.example.app -flag on" "$CALLS" "launches with descriptor args"
  wait_for_call "--actions Open Simulator,You drive,Remind in 10 min --dropdown-label Test --close-label Later --group fm-sim-t2"
  pass "fm-notify: sim starts the review app and offers a configurable reminder"
}

test_open_simulator_writes_hold_and_sim_done_clears() {
  new_home
  write_descriptor t3
  NOTIFY_ARGS=(sim "T" "m" t3)
  run_notify "ALERTER_REPLY=Open Simulator" SIM_STATE=Booted || fail "sim failed"
  wait_for_call "tmux send-keys -t firstmate:firstmate -l Sim opened via notification: t3"
  assert_grep "open -a Simulator --args -CurrentDeviceUDID SIM-1" "$CALLS" "opens the simulator app"
  assert_present "$HOME_DIR/data/t3/sim-review.hold" "hold written"
  notify sim-done t3 || fail "sim-done failed"
  assert_absent "$HOME_DIR/data/t3/sim-review.hold" "hold removed"
  assert_no_grep "fm-sim-t3" "$HOME_DIR/state/notify-groups" "group cleared"
  local rc=0
  notify sim-done "a/b" 2>/dev/null || rc=$?
  expect_code 2 "$rc" "sim-done rejects a path"
  pass "fm-notify: Open Simulator writes the hold and sim-done clears it"
}

test_remind_schedules_and_reposts_or_drops() {
  new_home
  write_descriptor t4
  NOTIFY_ARGS=(sim "Later" "msg" t4)
  run_notify "ALERTER_REPLY=Remind in 15 min" || fail "sim failed"
  wait_for_call "nohup bash -c"
  local rem="$HOME_DIR/state/notify-reminders/t4.rem"
  assert_present "$rem" "reminder written"
  assert_grep "level=sim" "$rem" "reminder keeps the level"
  sed 's/^due=.*/due=1/' "$rem" >"$rem.x" && mv "$rem.x" "$rem"
  : >"$CALLS"
  notify remind-due || fail "remind-due failed"
  assert_absent "$rem" "due reminder consumed"
  assert_grep "remind dropped: t4 is gone" "$HOME_DIR/state/notify.log" "dropped without task meta"
  assert_no_grep "alerter" "$CALLS" "dropped reminder posts nothing"

  printf 'due=1\ntarget=s:w\nlevel=waiting\nref=t5\nurl=\ntitle=Again\nmsg=hello\n' >"$rem.999999"
  : >"$HOME_DIR/state/t5.meta"
  : >"$CALLS"
  notify info "other" "call" o5 || fail "info failed"
  wait_for_call "nohup bash $NOTIFY remind-due"
  assert_present "$rem.999999" "a normal call leaves the sweep to the detached run"
  notify remind-due || fail "remind-due failed"
  wait_for_call "alerter --title Firstmate: waiting for you --subtitle Again --message hello --actions Approve"
  assert_absent "$rem" "reposted reminder consumed"
  assert_absent "$rem.999999" "orphaned claim reclaimed"
  pass "fm-notify: Remind schedules a reminder that reposts while the task exists, reclaiming orphaned claims"
}

test_clear_matches_exact_refs_and_drops_their_reminders() {
  new_home
  mkdir -p "$HOME_DIR/state/notify-reminders"
  printf '%s\n' fm-waiting-notify-infra-pr fm-sim-infra-pr fm-info-keep >"$HOME_DIR/state/notify-groups"
  : >"$HOME_DIR/state/notify-reminders/infra-pr.rem"
  : >"$HOME_DIR/state/notify-reminders/notify-infra-pr.rem"
  notify sim-done infra-pr || fail "sim-done failed"
  assert_equals "fm-waiting-notify-infra-pr fm-info-keep" "$(tr '\n' ' ' <"$HOME_DIR/state/notify-groups" | sed 's/ $//')" "only the exact ref cleared"
  assert_present "$HOME_DIR/state/notify-reminders/notify-infra-pr.rem" "other ref keeps its reminder"
  notify clear || fail "clear pending failed"
  assert_absent "$HOME_DIR/state/notify-reminders/notify-infra-pr.rem" "pending clear drops reminders of cleared refs"
  : >"$HOME_DIR/state/notify-reminders/x.rem"
  notify clear all || fail "clear all failed"
  assert_absent "$HOME_DIR/state/notify-reminders/x.rem" "clear all drops every reminder"
  pass "fm-notify: clear matches exact refs and drops the cleared refs' reminders"
}

test_tmux_target_config_beats_caller_pane() {
  new_home
  printf 'tmux_target=sup:main\n' >"$HOME_DIR/config/notify"
  NOTIFY_ARGS=(waiting "Plan" "approve?" p1)
  run_notify ALERTER_REPLY=Approve TMUX_PANE=%7 || fail "waiting failed"
  wait_for_call "tmux send-keys -t sup:main -l Approved via notification: p1"
  rm "$HOME_DIR/config/notify"
  NOTIFY_ARGS=(waiting "Plan" "approve?" p2)
  run_notify ALERTER_REPLY=Approve TMUX_PANE=%7 || fail "waiting failed"
  wait_for_call "tmux send-keys -t %7 -l Approved via notification: p2"
  pass "fm-notify: config tmux_target beats the caller's pane, which beats the default"
}

test_short_sha_and_failed_drive() {
  new_home
  fm_git_init_commit "$HOME_DIR/wt"
  printf 'worktree=%s\n' "$HOME_DIR/wt" >"$HOME_DIR/state/t6.meta"
  write_descriptor t6 "$(git -C "$HOME_DIR/wt" rev-parse --short=7 HEAD)"
  NOTIFY_ARGS=(sim "T" "m" t6)
  run_notify SIM_STATE=Booted || fail "a 7-character sha prefix of HEAD must be current"
  write_descriptor t6 "$(git -C "$HOME_DIR/wt" rev-parse HEAD | cut -c1-6)"
  local rc=0
  notify sim "T" "m" t6 2>/dev/null || rc=$?
  expect_code 5 "$rc" "a sha under 7 characters is not trusted"

  write_descriptor t7
  NOTIFY_ARGS=(waiting "PR" "ready" t7 "https://github.com/example/app/pull/3")
  : >"$CALLS"
  run_notify "ALERTER_REPLY=You drive" XC_APP_RC=1 || fail "waiting failed"
  wait_for_call "xcrun simctl get_app_container"
  sleep 0.3
  assert_no_grep "Sim drive via notification" "$CALLS" "a failed open is not reported as driving"
  pass "fm-notify: sim accepts a short sha prefix and You drive reports only a real open"
}

test_osascript_fallback_passes_text_as_arguments() {
  new_home
  rm "$FAKEBIN/alerter"
  notify info 'Say "hi"' 'quote " and \ slash' f1 || fail "info failed"
  assert_grep 'osascript -e on run argv' "$CALLS" "osascript used without alerter"
  assert_grep 'end run quote " and \ slash Firstmate Say "hi"' "$CALLS" "text passed as argv"
  assert_absent "$HOME_DIR/state/notify-groups" "no group recorded without alerter"
  pass "fm-notify: without alerter it posts a plain banner with text as arguments"
}

# A task with a review simulator and a worktree whose path contains a space.
write_xcode_task() {
  local id=$1
  shift
  XCODE_WT="$HOME_DIR/wt $id"
  mkdir -p "$XCODE_WT"
  local project
  for project in "$@"; do mkdir "$XCODE_WT/$project"; done
  printf 'worktree=%s\n' "$XCODE_WT" >"$HOME_DIR/state/$id.meta"
  write_descriptor "$id"
}

test_open_in_xcode_button_needs_a_simulator_and_a_project() {
  new_home
  local url=https://github.com/example/app/pull/1
  write_xcode_task x1 "My App.xcodeproj"
  notify sim "T" "m" x1 || fail "sim failed"
  wait_for_call "--actions Open Simulator,Open in Xcode,You drive,Remind in 15 min --dropdown-label Test --close-label Later --group fm-sim-x1"
  notify waiting "PR" "ready" x1 "$url" || fail "waiting failed"
  wait_for_call "--actions Open PR,Open Simulator,Open in Xcode --dropdown-label Open --close-label Later --group fm-waiting-x1"
  : >"$CALLS"
  notify waiting "Plan" "approve?" x1 || fail "waiting without url failed"
  wait_for_call "--actions Approve --close-label Later --group fm-waiting-x1"
  rm "$HOME_DIR/data/x1/sim-review.json"
  notify waiting "PR" "ready" x1 "$url" || fail "waiting without simulator failed"
  wait_for_call "--actions Open PR --close-label Later --group fm-waiting-x1"

  write_xcode_task x2
  notify sim "T" "m" x2 || fail "sim without project failed"
  wait_for_call "--actions Open Simulator,You drive,Remind in 15 min --dropdown-label Test --close-label Later --group fm-sim-x2"
  notify waiting "PR" "ready" x2 "$url" || fail "waiting without project failed"
  wait_for_call "--actions Open PR,Open Simulator --dropdown-label Open --close-label Later --group fm-waiting-x2"

  write_mac_build x3
  write_descriptor x3
  mkdir "$HOME_DIR/wt/Demo.xcodeproj"
  notify waiting "PR" "ready" x3 "$url" || fail "waiting with both builds failed"
  wait_for_call "--actions Open PR,Open Simulator,Open in Xcode,Open App --dropdown-label Open --close-label Later --group fm-waiting-x3"
  pass "fm-notify: Open in Xcode follows Open Simulator when the worktree has an Xcode project"
}

test_open_in_xcode_opens_the_project() {
  new_home
  write_xcode_task x4 "A App.xcodeproj" "My App.xcworkspace"
  NOTIFY_ARGS=(waiting "PR" "ready" x4 "https://github.com/example/app/pull/1")
  run_notify "ALERTER_REPLY=Open in Xcode" || fail "waiting failed"
  wait_for_call "tmux send-keys -t firstmate:firstmate -l Xcode opened via notification: x4"
  assert_grep "open -a Xcode $XCODE_WT/My App.xcworkspace" "$CALLS" "the workspace wins over the project"
  assert_no_grep "xcrun" "$CALLS" "no simulator is touched"

  write_xcode_task x5 "My App.xcodeproj"
  NOTIFY_ARGS=(sim "T" "m" x5)
  run_notify "ALERTER_REPLY=Open in Xcode" || fail "sim failed"
  wait_for_call "tmux send-keys -t firstmate:firstmate -l Xcode opened via notification: x5"
  assert_grep "open -a Xcode $XCODE_WT/My App.xcodeproj" "$CALLS" "the project opens without a workspace"
  assert_absent "$HOME_DIR/data/x5/sim-review.hold" "no review hold"
  pass "fm-notify: Open in Xcode opens the workspace, else the project, then tells the supervisor"
}

test_open_in_xcode_failure_is_reported() {
  new_home
  write_xcode_task x6 "My App.xcodeproj"
  cat >"$FAKEBIN/alerter" <<'EOF'
#!/bin/sh
printf '%s\n' "alerter $*" >> "$CALLS"
case "$*" in
  *",Open in Xcode"*) [ -z "${REMOVE_PROJECT:-}" ] || rm -rf "$REMOVE_PROJECT"; printf 'Open in Xcode' ;;
esac
EOF
  NOTIFY_ARGS=(sim "T" "m" x6)
  run_notify XCODE_RC=1 || fail "sim failed"
  wait_for_call "--subtitle Open in Xcode failed --message Xcode could not open $XCODE_WT/My App.xcodeproj --timeout 30 --group fm-info-x6"

  : >"$CALLS"
  run_notify REMOVE_PROJECT="$XCODE_WT/My App.xcodeproj" || fail "sim failed"
  wait_for_call "--subtitle Open in Xcode failed --message no Xcode project in the worktree of x6"
  assert_no_grep "open -a Xcode" "$CALLS" "nothing to open"
  assert_no_grep "Xcode opened via notification" "$CALLS" "a failure is not reported as opened"
  pass "fm-notify: Open in Xcode says why when the project is gone or does not open"
}

test_open_app_button_needs_a_valid_descriptor() {
  new_home
  write_mac_build m1
  notify waiting "Plan" "approve?" m1 || fail "waiting failed"
  wait_for_call "--actions Approve,Open App --dropdown-label Choose --close-label Later --group fm-waiting-m1"
  notify waiting "PR" "ready" m1 "https://github.com/example/app/pull/1" || fail "waiting url failed"
  wait_for_call "--actions Open PR,Open App --dropdown-label Open --close-label Later --group fm-waiting-m1"
  write_descriptor m1
  notify waiting "PR" "ready" m1 "https://github.com/example/app/pull/1" || fail "waiting both failed"
  wait_for_call "--actions Open PR,Open Simulator,Open App --dropdown-label Open --close-label Later"

  local err
  write_mac_build m2 deadbeef00
  err=$(notify waiting "Plan" "approve?" m2 2>&1) || fail "waiting stale failed"
  assert_contains "$err" "stale test build (deadbeef00" "stale build reported"
  wait_for_call "--actions Approve --close-label Later --group fm-waiting-m2"
  write_mac_build m3 "$(git -C "$HOME_DIR/wt" rev-parse HEAD | cut -c1-6)"
  err=$(notify waiting "Plan" "approve?" m3 2>&1) || fail "waiting short sha failed"
  assert_contains "$err" "stale test build" "a sha under 7 characters is not trusted"
  write_mac_build m4
  rm "$HOME_DIR/state/m4.meta"
  err=$(notify waiting "Plan" "approve?" m4 2>&1) || fail "waiting without worktree failed"
  assert_contains "$err" "worktree is at unknown" "a build that cannot be compared is not offered"
  pass "fm-notify: waiting offers Open App only with a valid Mac test build"
}

test_open_app_installs_and_opens() {
  new_home
  write_mac_build n1
  install_old_app
  sleep 60 &
  local pid=$!
  printf '%s\n' "$pid" >"$HOME_DIR/pids"
  NOTIFY_ARGS=(waiting "PR" "ready" n1 "https://github.com/example/app/pull/1")
  run_notify "ALERTER_REPLY=Open App" APP_PIDS_FILE="$HOME_DIR/pids" || fail "waiting failed"
  wait_for_call "tmux send-keys -t firstmate:firstmate -l App opened via notification: n1"
  assert_grep "to quit" "$CALLS" "asks the running app to quit"
  kill -0 "$pid" 2>/dev/null || fail "an app that quits must not be killed"
  kill "$pid"
  assert_grep "ditto $MAC_BUILD $HOME_DIR/Applications/Demo.app" "$CALLS" "copies the build"
  assert_grep "open $HOME_DIR/Applications/Demo.app" "$CALLS" "opens the installed copy"
  assert_equals new "$(cat "$HOME_DIR/Applications/Demo.app/version")" "new build installed"
  assert_equals old "$(cat "$HOME_DIR/user/.Trash/Demo "*.app/version)" "old app is in the Trash"
  assert_present "$MAC_BUILD/version" "build left in place"

  : >"$CALLS"
  rm -rf "$HOME_DIR/Applications/Demo.app"
  NOTIFY_ARGS=(waiting "Plan" "approve?" n1)
  run_notify "ALERTER_REPLY=Open App" TMUX_RC=1 || fail "waiting failed"
  wait_for_call "inbox note -- App opened via notification: n1"
  assert_no_grep "to quit" "$CALLS" "an app that is not running is not asked to quit"
  pass "fm-notify: Open App quits, trashes, installs and opens, then tells the supervisor"
}

# Press Open App on a posted notification after shell command $2 changed the
# world under it, and expect the refusal $1. Further arguments are environment.
press_open_app_after() {
  local want=$1 change=$2
  shift 2
  : >"$CALLS"
  cat >"$FAKEBIN/alerter" <<EOF
#!/bin/sh
printf '%s\\n' "alerter \$*" >> "\$CALLS"
case "\$*" in
  *",Open App"*) $change; printf 'Open App' ;;
esac
EOF
  NOTIFY_ARGS=(waiting "Plan" "approve?" r1)
  run_notify X=1 "$@" || fail "waiting failed"
  wait_for_call "--subtitle Open App failed --message $want"
  assert_equals old "$(cat "$HOME_DIR/Applications/Demo.app/version")" "installed app kept: $want"
  assert_equals "" "$(ls "$HOME_DIR/user/.Trash")" "nothing left in the Trash: $want"
  assert_no_grep "App opened via notification" "$CALLS" "refusal is not reported as opened: $want"
}

test_open_app_refuses_and_says_why() {
  new_home
  install_old_app
  write_mac_build r1
  press_open_app_after "the test build is missing: $MAC_BUILD" "rm -rf '$MAC_BUILD'"
  write_mac_build r1
  press_open_app_after "the test build is com.other, not com.example.demo" \
    "echo com.other >'$MAC_BUILD/Contents/Info.plist'"
  write_mac_build r1
  press_open_app_after "stale test build" \
    "git -C '$HOME_DIR/wt' -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m next"
  write_mac_build r1
  press_open_app_after "the test build descriptor is gone" "rm '$HOME_DIR/data/r1/mac-review.json'"
  write_mac_build r1
  press_open_app_after "the running Demo could not be quit" : PIDS_RC=1
  press_open_app_after "the test build could not be copied" : DITTO_RC=1
  assert_no_grep "open $HOME_DIR" "$CALLS" "a failed copy opens nothing"
  pass "fm-notify: Open App refuses a missing, mismatched or stale build and restores after a failed copy"
}

test_open_app_leaves_a_different_installed_app_alone() {
  new_home
  install_old_app com.example.demo.production
  write_mac_build r1
  sleep 60 &
  local pid=$!
  printf '%s\n' "$pid" >"$HOME_DIR/pids"
  press_open_app_after "the installed Demo is com.example.demo.production, not com.example.demo" : \
    APP_PIDS_FILE="$HOME_DIR/pids"
  assert_no_grep "to quit" "$CALLS" "nothing is quit before the refusal"
  rm "$HOME_DIR/Applications/Demo.app/Contents/Info.plist"
  press_open_app_after "the installed Demo is unidentified, not com.example.demo" : \
    APP_PIDS_FILE="$HOME_DIR/pids"
  assert_no_grep "to quit" "$CALLS" "nothing is quit before the refusal"
  kill "$pid"
  pass "fm-notify: Open App does not replace an installed app with another bundle id"
}

test_open_app_refuses_when_the_app_does_not_quit() {
  new_home
  install_old_app
  write_mac_build r1
  sleep 60 &
  local pid=$!
  printf '%s\n' "$pid" >"$HOME_DIR/pids"
  press_open_app_after "the running Demo could not be quit" : APP_PIDS_FILE="$HOME_DIR/pids" QUIT_WORKS=0
  assert_grep "to quit" "$CALLS" "asks the running app to quit"
  # A terminated child still answers kill -0 until it is reaped, so check its state.
  case "$(ps -o stat= -p "$pid")" in
    "" | Z*) fail "an app that ignores quit must be left running" ;;
  esac
  kill "$pid"
  pass "fm-notify: Open App leaves an app that does not quit running and says why"
}

fm_test_run \
  test_unknown_level_exits_2 \
  test_info_posts_once_per_group_with_neutral_title \
  test_config_and_env_precedence \
  test_waiting_variants \
  test_waiting_url_labels \
  test_approve_types_into_pane_or_falls_back_to_inbox \
  test_open_pr_opens_the_url \
  test_open_in_browser_opens_the_url \
  test_clear_scopes \
  test_sim_refusals \
  test_sim_boots_launches_and_posts \
  test_open_simulator_writes_hold_and_sim_done_clears \
  test_remind_schedules_and_reposts_or_drops \
  test_clear_matches_exact_refs_and_drops_their_reminders \
  test_tmux_target_config_beats_caller_pane \
  test_short_sha_and_failed_drive \
  test_osascript_fallback_passes_text_as_arguments \
  test_open_in_xcode_button_needs_a_simulator_and_a_project \
  test_open_in_xcode_opens_the_project \
  test_open_in_xcode_failure_is_reported \
  test_open_app_button_needs_a_valid_descriptor \
  test_open_app_installs_and_opens \
  test_open_app_refuses_and_says_why \
  test_open_app_leaves_a_different_installed_app_alone \
  test_open_app_refuses_when_the_app_does_not_quit
