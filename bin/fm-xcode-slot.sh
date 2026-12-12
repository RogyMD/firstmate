#!/usr/bin/env bash
# fm-xcode-slot.sh - shared Xcode build/test slots for workers on this Mac.
#
# Usage:
#   fm-xcode-slot.sh acquire <task-id>   wait in a FIFO queue until a slot is free, then hold it
#   fm-xcode-slot.sh release <task-id>   give the slot back and leave the queue
#   fm-xcode-slot.sh status              print max=<n>, the holders and the queue
#
# A task keeps its slot across many builds until it releases it, normally when its PR is ready.
# Acquiring a slot the task already holds succeeds at once.
# The limit is XCODE_SLOT_MAX, else the number in <dir>/max, else 2; 0 or a non-number means 2.
# <dir> is XCODE_SLOT_DIR, else <FM_HOME>/state/xcode-slots; it holds held/<task-id>,
# queue/<task-id> and a mkdir lock that records its owner pid; a lock whose owner is gone is broken.
# An acquire that is interrupted while waiting leaves the queue.
# A waiting acquire re-checks every XCODE_SLOT_POLL_SECS seconds (default 15).
# Exit codes: 0 success; 2 usage error.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_HOME="${FM_HOME:-$(cd "$SCRIPT_DIR/.." && pwd)}"
DIR=${XCODE_SLOT_DIR:-${FM_STATE_OVERRIDE:-$FM_HOME/state}/xcode-slots}
MAX=${XCODE_SLOT_MAX:-$(cat "$DIR/max" 2>/dev/null || echo 2)}
case "$MAX" in '' | *[!0-9]* | 0) MAX=2 ;; esac
POLL=${XCODE_SLOT_POLL_SECS:-15}
case "$POLL" in '' | *[!0-9.]*) POLL=15 ;; esac
mkdir -p "$DIR/held" "$DIR/queue"
LOCK="$DIR/.lock"

usage() {
  echo "usage: $0 acquire|release <task-id> | status" >&2
  exit 2
}

break_stale_lock() {
  local owner
  owner=$(cat "$LOCK/pid" 2>/dev/null) || return 0
  case "$owner" in '' | *[!0-9]*) return 0 ;; esac
  kill -0 "$owner" 2>/dev/null && return 0
  [ "$(cat "$LOCK/pid" 2>/dev/null)" != "$owner" ] || rm -rf "$LOCK"
}

with_lock() {
  until mkdir "$LOCK" 2>/dev/null; do
    break_stale_lock
    sleep 0.2
  done
  echo $$ >"$LOCK/pid"
  local rc=0
  "$@" || rc=$?
  rm -rf "$LOCK"
  return $rc
}

held_count() { find "$DIR/held" -type f | wc -l | tr -d ' '; }

clock() { date -r "$1" +%H:%M 2>/dev/null || date -d "@$1" +%H:%M 2>/dev/null || printf '%s' "$1"; }

try_take() {
  local id=$1 first
  [ -f "$DIR/held/$id" ] && return 0
  [ -f "$DIR/queue/$id" ] || date +%s.%N >"$DIR/queue/$id"
  first=$(for f in "$DIR"/queue/*; do [ -f "$f" ] && printf '%s %s\n' "$(cat "$f")" "$(basename "$f")"; done | sort -n | head -1 | cut -d' ' -f2)
  if [ "$first" = "$id" ] && [ "$(held_count)" -lt "$MAX" ]; then
    date +%s >"$DIR/held/$id"
    rm -f "$DIR/queue/$id"
    return 0
  fi
  return 1
}

do_release() { rm -f "$DIR/held/$1" "$DIR/queue/$1"; }

status() {
  set +e
  echo "max=$MAX"
  echo "held:"
  for f in "$DIR"/held/*; do [ -f "$f" ] && echo "  $(basename "$f") since $(clock "$(cat "$f")")"; done
  echo "queue:"
  for f in "$DIR"/queue/*; do [ -f "$f" ] && printf '%s %s\n' "$(cat "$f")" "$(basename "$f")"; done | sort -n | awk '{print "  "$2}'
  return 0
}

valid_id() {
  case "$1" in '' | .* | *[!A-Za-z0-9._-]*) usage ;; esac
}

cmd=${1:-status}
id=${2:-}
case "$cmd" in
  acquire)
    valid_id "$id"
    trap '[ -f "$DIR/held/$id" ] || rm -f "$DIR/queue/$id"; [ "$(cat "$LOCK/pid" 2>/dev/null)" != $$ ] || rm -rf "$LOCK"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    announced=0
    until with_lock try_take "$id"; do
      [ $announced = 1 ] || {
        echo "xcode-slot: $id queued; waiting for a free slot"
        status
        announced=1
      }
      sleep "$POLL"
    done
    trap - EXIT INT TERM HUP
    echo "xcode-slot: $id holds a slot"
    ;;
  release)
    valid_id "$id"
    with_lock do_release "$id"
    echo "xcode-slot: $id released"
    ;;
  status) status ;;
  *) usage ;;
esac
