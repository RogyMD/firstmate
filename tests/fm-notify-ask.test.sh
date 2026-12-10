#!/usr/bin/env bash
# Tests for bin/fm-notify-ask.sh, the AskUserQuestion hook that mirrors a
# question as a `choose` notification and clears it once answered.
#
# The hook payload is a recorded fixture of the hook input shape; the hook
# drives the real bin/fm-notify.sh against a temp FM_HOME with a recording
# alerter shim on PATH, so nothing is ever posted.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

HOOK="$ROOT/bin/fm-notify-ask.sh"
TMP_ROOT=$(fm_test_tmproot fm-notify-ask)
HOME_DIR="$TMP_ROOT/home"
FAKEBIN="$TMP_ROOT/fakebin"
CALLS="$TMP_ROOT/calls.log"
mkdir -p "$HOME_DIR/state" "$FAKEBIN"
: >"$CALLS"
ln -s "$(command -v jq)" "$FAKEBIN/jq"
# shellcheck disable=SC2016
for tool in alerter afplay say osascript open tmux; do
  printf '#!/bin/sh\nprintf "%%s\\n" "%s $*" >> "$CALLS"\n' "$tool" >"$FAKEBIN/$tool"
done
chmod +x "$FAKEBIN"/*

run_hook() {
  printf '%s' "$1" | env -u TMUX_PANE -u NOTIFY_TMUX_TARGET FM_HOME="$HOME_DIR" CALLS="$CALLS" \
    PATH="$FAKEBIN:/usr/bin:/bin:/usr/sbin:/sbin" bash "$HOOK" ${2:+"$2"}
}

wait_for_call() {
  local needle=$1 i=0
  while [ "$i" -lt 100 ]; do
    grep -qF -- "$needle" "$CALLS" 2>/dev/null && return 0
    sleep 0.05
    i=$((i + 1))
  done
  fail "timed out waiting for: $needle"$'\n'"--- calls ---"$'\n'"$(cat "$CALLS")"
}

LONG_Q=$(printf 'q%.0s' $(seq 1 200))
PAYLOAD=$(jq -cn --arg q "$LONG_Q" '{
  tool_use_id: "toolu_1",
  tool_input: {questions: [
    {header: "Deploy", question: $q, options: [{label: "Yes"}, {label: "No"}]},
    {header: "Second", question: "x", options: []},
    {header: "Third", question: "y", options: []}
  ]}
}')

test_question_posts_choose() {
  local rc=0 cut
  run_hook "$PAYLOAD" || rc=$?
  expect_code 0 "$rc" "hook exit"
  cut=$(printf '%s' "$LONG_Q" | cut -c1-160)
  wait_for_call "alerter --title Firstmate: choose an option --subtitle Deploy (+2 more) --message $cut Options: Yes | No --actions Open --close-label Later --group fm-choose-ask-toolu_1"
  pass "fm-notify-ask: a question posts a choose notification keyed by its tool use id"
}

test_answered_clears_that_ref() {
  printf '%s\n' fm-choose-ask-toolu_1 fm-choose-ask-other >"$HOME_DIR/state/notify-groups"
  run_hook '{"tool_use_id":"toolu_1"}' answered || fail "answered exit"
  assert_equals "fm-choose-ask-other" "$(cat "$HOME_DIR/state/notify-groups")" "only the answered ref cleared"
  wait_for_call "alerter --remove fm-choose-ask-toolu_1"
  pass "fm-notify-ask: answered clears only that question's notification"
}

test_malformed_input_exits_zero() {
  local rc=0
  run_hook 'not json' || rc=$?
  expect_code 0 "$rc" "malformed pre hook"
  rc=0
  run_hook 'not json' answered || rc=$?
  expect_code 0 "$rc" "malformed post hook"
  pass "fm-notify-ask: malformed input never fails the hook"
}

fm_test_run \
  test_question_posts_choose \
  test_answered_clears_that_ref \
  test_malformed_input_exits_zero
