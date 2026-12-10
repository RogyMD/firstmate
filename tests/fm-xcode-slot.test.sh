#!/usr/bin/env bash
# Tests for bin/fm-xcode-slot.sh, the FIFO build-slot limiter.
#
# Each case uses its own slot directory. Waiters run in the background with a
# short XCODE_SLOT_POLL_SECS and are observed through the held/ and queue/
# files with a bounded poll, never a full 15-second cycle.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SLOT="$ROOT/bin/fm-xcode-slot.sh"
TMP_ROOT=$(fm_test_tmproot fm-xcode-slot)
CASE=0

new_dir() {
  CASE=$((CASE + 1))
  DIR="$TMP_ROOT/slots$CASE"
  mkdir -p "$DIR"
}

slot() {
  env -u XCODE_SLOT_MAX XCODE_SLOT_DIR="$DIR" XCODE_SLOT_POLL_SECS=0.1 "$@"
}

wait_held() {
  local id=$1 i=0
  while [ "$i" -lt 100 ]; do
    [ -f "$DIR/held/$id" ] && return 0
    sleep 0.05
    i=$((i + 1))
  done
  fail "timed out waiting for $id to hold a slot"
}

test_acquire_release_and_idempotence() {
  new_dir
  local out
  out=$(slot bash "$SLOT" acquire a) || fail "acquire a"
  assert_contains "$out" "xcode-slot: a holds a slot" "acquire reports"
  slot bash "$SLOT" acquire a >/dev/null || fail "re-acquire a"
  assert_equals 1 "$(find "$DIR/held" -type f | wc -l | tr -d ' ')" "re-acquire holds one slot"
  out=$(slot bash "$SLOT" release a) || fail "release a"
  assert_contains "$out" "xcode-slot: a released" "release reports"
  assert_absent "$DIR/held/a" "slot freed"
  pass "fm-xcode-slot: acquire, idempotent re-acquire and release"
}

test_limit_sources() {
  new_dir
  assert_contains "$(slot bash "$SLOT" status)" "max=2" "default limit"
  printf '3\n' >"$DIR/max"
  assert_contains "$(slot bash "$SLOT" status)" "max=3" "limit from max file"
  assert_contains "$(slot XCODE_SLOT_MAX=5 bash "$SLOT" status)" "max=5" "env beats max file"
  assert_contains "$(slot XCODE_SLOT_MAX=0 bash "$SLOT" status)" "max=2" "a zero limit falls back to 2"
  pass "fm-xcode-slot: limit from env, then the max file, then 2"
}

test_fifo_order_and_status() {
  new_dir
  local pid_b pid_a out
  slot XCODE_SLOT_MAX=1 bash "$SLOT" acquire x >/dev/null || fail "acquire x"
  mkdir -p "$DIR/queue"
  printf '1\n' >"$DIR/queue/a"
  slot XCODE_SLOT_MAX=1 bash "$SLOT" acquire b >"$TMP_ROOT/b.out" 2>&1 &
  pid_b=$!
  local i=0
  until [ -f "$DIR/queue/b" ] || [ "$i" -ge 100 ]; do sleep 0.05; i=$((i + 1)); done
  assert_present "$DIR/queue/b" "b queued"
  out=$(slot XCODE_SLOT_MAX=1 bash "$SLOT" status)
  assert_contains "$out" "  x since " "status lists the holder"
  assert_contains "$out" "queue:"$'\n'"  a"$'\n'"  b" "status lists the queue in order"

  slot bash "$SLOT" release x >/dev/null || fail "release x"
  sleep 0.5
  assert_absent "$DIR/held/b" "b must not jump ahead of a"
  slot XCODE_SLOT_MAX=1 bash "$SLOT" acquire a >"$TMP_ROOT/a.out" 2>&1 &
  pid_a=$!
  wait_held a
  wait "$pid_a" || fail "acquire a"
  assert_absent "$DIR/held/b" "b waits while a holds the only slot"
  slot bash "$SLOT" release a >/dev/null || fail "release a"
  wait_held b
  wait "$pid_b" || fail "acquire b"
  assert_grep "b queued; waiting for a free slot" "$TMP_ROOT/b.out" "waiter announced once"
  assert_equals 1 "$(grep -c 'queued; waiting' "$TMP_ROOT/b.out")" "announced only once"
  pass "fm-xcode-slot: waiters take free slots in FIFO order"
}

test_release_leaves_queue() {
  new_dir
  mkdir -p "$DIR/queue"
  printf '1\n' >"$DIR/queue/q"
  slot bash "$SLOT" release q >/dev/null || fail "release q"
  assert_absent "$DIR/queue/q" "release leaves the queue"
  pass "fm-xcode-slot: release also leaves the queue"
}

test_interrupted_waiter_leaves_queue() {
  new_dir
  local pid i=0
  slot XCODE_SLOT_MAX=1 bash "$SLOT" acquire x >/dev/null || fail "acquire x"
  env -u XCODE_SLOT_MAX XCODE_SLOT_DIR="$DIR" XCODE_SLOT_POLL_SECS=0.1 XCODE_SLOT_MAX=1 \
    bash "$SLOT" acquire w >/dev/null 2>&1 &
  pid=$!
  until [ -f "$DIR/queue/w" ] || [ "$i" -ge 100 ]; do sleep 0.05; i=$((i + 1)); done
  assert_present "$DIR/queue/w" "w queued"
  kill -TERM "$pid"
  wait "$pid" 2>/dev/null || true
  assert_absent "$DIR/queue/w" "an interrupted waiter leaves the queue"
  slot bash "$SLOT" release x >/dev/null || fail "release x"
  slot XCODE_SLOT_MAX=1 bash "$SLOT" acquire y >/dev/null || fail "acquire y after the interrupted waiter"
  pass "fm-xcode-slot: an interrupted waiter never blocks the queue"
}

test_stale_lock_is_broken() {
  new_dir
  local dead
  bash -c 'exit 0' &
  dead=$!
  wait "$dead"
  mkdir -p "$DIR/.lock"
  printf '%s\n' "$dead" >"$DIR/.lock/pid"
  slot bash "$SLOT" acquire s >/dev/null || fail "acquire with a stale lock"
  assert_present "$DIR/held/s" "slot taken past a dead owner's lock"
  assert_absent "$DIR/.lock" "lock released"
  pass "fm-xcode-slot: a lock left by a dead process is broken"
}

test_usage_errors() {
  new_dir
  local rc=0
  slot bash "$SLOT" acquire 2>/dev/null || rc=$?
  expect_code 2 "$rc" "acquire without id"
  rc=0
  slot bash "$SLOT" release "../x" 2>/dev/null || rc=$?
  expect_code 2 "$rc" "release with a path"
  rc=0
  slot bash "$SLOT" bogus 2>/dev/null || rc=$?
  expect_code 2 "$rc" "unknown command"
  pass "fm-xcode-slot: usage errors exit 2"
}

fm_test_run \
  test_acquire_release_and_idempotence \
  test_limit_sources \
  test_fifo_order_and_status \
  test_release_leaves_queue \
  test_interrupted_waiter_leaves_queue \
  test_stale_lock_is_broken \
  test_usage_errors
