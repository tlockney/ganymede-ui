#!/usr/bin/env bash
# Checks that GanymedeMenuBar.app logs no CoreUI (CUICatalog) fault after its
# bundle is replaced on disk, as Sparkle does on an update (#1181). The icon's
# SF Symbols are loaded once at launch; a lookup inside a drawing handler made
# CoreUI reopen the replaced bundle's catalog on every redraw. ui-tests.yml
# runs this on the macOS build; it needs a macOS login session for `log show`.
#
#   apple/scripts/check-menubar-bundle-swap.sh path/to/GanymedeMenuBar.app
#
# The helper polls at most every 30 s while idle (MenuBarRefreshPolicy), so
# the default wait after the swap, 75 s, covers two or more polls
# (SWAP_WAIT_SECONDS overrides it). The helper exits itself after a swap only
# when launchd is its parent (getppid() == 1); launched from here it keeps
# running, but if it does exit, it must exit with status 0.
set -euo pipefail
src=${1:?usage: check-menubar-bundle-swap.sh path/to/GanymedeMenuBar.app}
wait_seconds=${SWAP_WAIT_SECONDS:-75}
[[ -d "$src" ]] || { echo "::error::$src: no app bundle" >&2; exit 1; }

work=$(mktemp -d)
pid=
cleanup() {
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

app=$work/GanymedeMenuBar.app
cp -R "$src" "$app"

"$app/Contents/MacOS/GanymedeMenuBar" >"$work/stdout.log" 2>&1 &
pid=$!
started=$(date '+%Y-%m-%d %H:%M:%S')
sleep 3
kill -0 "$pid" 2>/dev/null || {
  wait "$pid" || true
  cat "$work/stdout.log" >&2
  echo "::error::GanymedeMenuBar exited before the swap" >&2
  exit 1
}

# What an in-place update does: remove the bundle, put a new copy in its place.
rm -rf "$app"
cp -R "$src" "$app"

exited=
for ((i = 0; i < wait_seconds; i++)); do
  if ! kill -0 "$pid" 2>/dev/null; then
    exited=1
    break
  fi
  sleep 1
done
if [[ -n "$exited" ]]; then
  status=0
  wait "$pid" || status=$?
  [[ $status -eq 0 ]] || {
    cat "$work/stdout.log" >&2
    echo "::error::GanymedeMenuBar exited with status $status after the swap" >&2
    exit 1
  }
  echo "GanymedeMenuBar exited cleanly after the swap."
fi

# Give the log store a moment to flush before reading it.
sleep 2
log show --start "$started" \
  --predicate 'process == "GanymedeMenuBar" AND eventMessage CONTAINS "CUICatalog"' \
  >"$work/cuicatalog.log" 2>&1 || true
matches=$(grep -c 'CUICatalog' "$work/cuicatalog.log" || true)
if [[ "$matches" -gt 0 ]]; then
  grep 'CUICatalog' "$work/cuicatalog.log" | head -20 >&2
  echo "::error::GanymedeMenuBar logged $matches CUICatalog message(s) after its bundle was replaced" >&2
  exit 1
fi
echo "No CUICatalog fault in ${wait_seconds} s after the bundle swap."
