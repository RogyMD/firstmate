#!/usr/bin/env bash
# fm-notify-ask.sh - Claude Code hook that mirrors an AskUserQuestion prompt as a notification.
#
# Usage (the hook payload JSON arrives on stdin):
#   fm-notify-ask.sh            PreToolUse: post a `choose` notification with ref ask-<tool_use_id>
#                               showing the first question's header, its text (first 160
#                               characters), the option labels and "(+N more)" for extra questions
#   fm-notify-ask.sh answered   PostToolUse: clear that same notification
#
# Wire both from a local, gitignored .claude/settings.local.json; see docs/notify.md.
# It always exits 0 so a notification failure never blocks the question.
set -u
payload="$(cat)"
id="$(printf '%s' "$payload" | jq -r '.tool_use_id // empty' 2>/dev/null)"
notify="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-notify.sh"
if [ "${1:-}" = answered ]; then
  [ -z "$id" ] || bash "$notify" clear "ask-$id" >/dev/null 2>&1
  exit 0
fi
header="$(printf '%s' "$payload" | jq -r '.tool_input.questions[0].header // "Question"' 2>/dev/null)"
question="$(printf '%s' "$payload" | jq -r '.tool_input.questions[0].question // ""' 2>/dev/null | cut -c1-160)"
options="$(printf '%s' "$payload" | jq -r '[.tool_input.questions[0].options[]?.label] | join(" | ")' 2>/dev/null)"
count="$(printf '%s' "$payload" | jq -r '.tool_input.questions | length' 2>/dev/null)"
extra=""
[ "${count:-1}" -gt 1 ] 2>/dev/null && extra=" (+$((count - 1)) more)"
bash "$notify" choose "${header:-Question}${extra}" "${question} Options: ${options}" "ask-${id:-$(date +%s)}" >/dev/null 2>&1 || true
exit 0
