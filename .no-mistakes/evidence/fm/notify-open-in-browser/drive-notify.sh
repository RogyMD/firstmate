#!/usr/bin/env bash
# Drives the real bin/fm-notify.sh from an operator's point of view.
# Recording shims replace every operator-visible tool; FM_HOME is temporary.
# The `open` shim fetches http://127.0.0.1 URLs so a press is shown reaching the page.
set -u
REPO=$1; BASE=$2
T=$(mktemp -d "${TMPDIR:-/tmp}/fm-notify-drive.XXXXXX"); SRV=
trap '[ -z "$SRV" ] || { kill "$SRV"; wait "$SRV"; } 2>/dev/null; rm -rf "$T"' EXIT
B=$T/shims; H=$T/home; CALLS=$T/calls; FAILS=0
mkdir -p "$B" "$H/state" "$H/config" "$H/data" "$H/bin" "$T/base/bin" "$T/site/blog"
ln -s "$(command -v jq)" "$B/jq"; ln -s "$(command -v git)" "$B/git"
for t in afplay say osascript tmux xcrun nohup; do printf '#!/bin/sh\necho "%s $*" >>"$CALLS"\n' $t >"$B/$t"; done
cat >"$B/alerter" <<'E'
#!/bin/sh
echo "alerter $*" >>"$CALLS"
printf '%s' "${PRESS:-}"
E
cat >"$B/open" <<'E'
#!/bin/sh
echo "open $*" >>"$CALLS"
case "$1" in http://127.0.0.1:*) echo "page  $(/usr/bin/curl -s "$1" | grep -o '<title>.*</title>')" >>"$CALLS" ;; esac
E
printf '#!/bin/sh\necho "inbox $*" >>"$CALLS"\n' >"$H/bin/fm-inbox.sh"
chmod +x "$B"/{afplay,say,osascript,tmux,xcrun,nohup,alerter,open} "$H/bin/fm-inbox.sh"
P="$B:/usr/bin:/bin:/usr/sbin:/sbin"
for t in alerter afplay say osascript open tmux xcrun; do
  [ "$(PATH=$P command -v $t)" = "$B/$t" ] || { echo "ABORT: real $t reachable"; exit 1; }
done
git -C "$REPO" show "$BASE:bin/fm-notify.sh" >"$T/base/bin/fm-notify.sh"
echo '<title>My new blog post</title>' >"$T/site/blog/post.html"
PORT=$((20000 + RANDOM % 20000))
python3 -m http.server $PORT --bind 127.0.0.1 --directory "$T/site" >/dev/null 2>&1 & SRV=$!
for _ in $(seq 50); do /usr/bin/curl -so /dev/null "http://127.0.0.1:$PORT/" && break; sleep .1; done
PAGE=http://127.0.0.1:$PORT/blog/post.html
echo github.corp.example >"$H/config/github-hosts"

# drive <script> <press> <expected buttons> <expected open target or -> <args...>
drive() {
  local s=$1 press=$2 want=$3 wopen=$4 got gopen rc; shift 4; : >"$CALLS"
  env -u TMUX_PANE -u NOTIFY_TMUX_TARGET -u FM_STATE_OVERRIDE -u FM_CONFIG_OVERRIDE \
    FM_HOME="$H" CALLS="$CALLS" PRESS="$press" PATH="$P" bash "$s" "$@"; rc=$?
  sleep 1.2
  got=$(sed -n 's/^alerter .*--actions \(.*\) --\(dropdown-label\|close-label\) .*/\1/p;' "$CALLS" | head -1)
  got=$(grep '^alerter' "$CALLS" | sed 's/.*--actions //; s/ --dropdown-label.*//; s/ --close-label.*//')
  gopen=$(sed -n 's/^open //p' "$CALLS" | head -1)
  printf '$ fm-notify.sh'; printf ' %q' "$@"; printf '\n  operator does: %s\n' "${press:-nothing (dismisses with Later)}"
  grep -v '^afplay' "$CALLS" | sed 's/^/  | /'
  if [ $rc = 0 ] && [ "$got" = "$want" ] && [ "${gopen:--}" = "$wopen" ]; then echo "  => OK buttons=[$got] opened=[${gopen:--}]"
  else echo "  => MISMATCH rc=$rc buttons=[$got] want=[$want] opened=[${gopen:--}] want=[$wopen]"; FAILS=$((FAILS+1)); fi
  echo
}
N=$REPO/bin/fm-notify.sh
echo "## 0 Before this change (base $BASE): blog post is mislabelled"
drive "$T/base/bin/fm-notify.sh" "" "Open PR" - waiting "Blog post" "Preview ready" post0 "$PAGE"
echo "## 1 Blog-post preview: button opens the page"
drive "$N" "Open in browser" "Open in browser" "$PAGE" waiting "Blog post" "Preview ready" post1 "$PAGE"
echo "## 2 Live site URL and local file preview"
drive "$N" "Open in browser" "Open in browser" "https://blog.example.com/2026/my-post?ref=a&b=c#top" waiting "Website" "Live" site1 "https://blog.example.com/2026/my-post?ref=a&b=c#top"
drive "$N" "Open in browser" "Open in browser" "file:///tmp/my preview/index.html" waiting "Website" "Preview" site2 "file:///tmp/my preview/index.html"
echo "## 3 Clicking the banner body opens the page; Later opens nothing"
drive "$N" "@CONTENTCLICKED" "Open in browser" "$PAGE" waiting "Blog post" "Preview ready" post2 "$PAGE"
drive "$N" "" "Open in browser" - waiting "Blog post" "Preview ready" post3 "$PAGE"
echo "## 4 Pull requests keep Open PR"
for u in https://github.com/a/b/pull/3 https://github.com/a/b/pull/3/files https://gitlab.com/a/b/-/merge_requests/3 https://github.corp.example/a/b/pull/3 https://codeberg.org/a/b/pulls/3; do
  drive "$N" "Open PR" "Open PR" "$u" waiting "PR" "Ready" pr1 "$u"; done
echo "## 5 Pages that look like PRs are still pages"
for u in "https://blog.example.com/?next=https://github.com/a/b/pull/3" "https://blog.example.com/post#https://github.com/a/b/pull/3" https://blog.example.com/pull/3 https://github.com/a/b/blob/main/pull/3 https://github.com/a/b/pulls https://github.com.evil.example/a/b/pull/3 https://a.github.io/pull/3; do
  drive "$N" "Open in browser" "Open in browser" "$u" waiting "Page" "Ready" pg1 "$u"; done
echo "## 6 No URL keeps Approve"
drive "$N" "" "Approve" - waiting "Plan" "Approve?" plan1
echo "## 7 Page plus review simulator offers both"
mkdir -p "$H/data/ios1"; echo '{"udid":"SIM-1","bundle_id":"com.example.app","sha":"abc"}' >"$H/data/ios1/sim-review.json"
drive "$N" "Open in browser" "Open in browser,Open Simulator" "$PAGE" waiting "Site and app" "Ready" ios1 "$PAGE"
echo "mismatches: $FAILS"
exit $FAILS
