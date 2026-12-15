#!/usr/bin/env bash
# Runs Ganymede XCUITests on macOS and iPad/iPhone Simulators (#919).
#
# Starts an isolated `ganymede serve` instance outside the test runner's
# sandbox for connected-machine tests (`TEST_RUNNER_UITEST_REMOTE_*`) on macOS
# and iOS Simulators.
set -euo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd)
apple="$repo/apple"
project="$apple/Ganymede.xcodeproj"
derived=${DERIVED_DATA:-"$apple/build/DerivedData"}
platform=${1:-all}
result_dir=${UITEST_RESULT_DIR:-"$apple/build/uitest-results"}

usage() {
  cat <<'EOF'
Usage: apple/scripts/run-uitests.sh [all|macos|ipad|iphone|ios]

Environment:
  DERIVED_DATA       Xcode DerivedData path (default: apple/build/DerivedData)
  UITEST_RESULT_DIR  Directory for .xcresult bundles (default: apple/build/uitest-results)
  UITEST_GAN_CLI     Path to ganymede CLI for test servers
  IPAD_UDID          Specific iPad Simulator UDID (default: newest iPad Pro)
  IPHONE_UDID        Specific iPhone Simulator UDID (default: newest iPhone Pro)
  UITEST_ONLY        Comma-separated test classes or Class/method to run
                     (default: all); the target name is added per platform
  UITEST_ITERATIONS  Run the selected tests this many times (default: 1)
EOF
}

case "$platform" in
  all|macos|ios|ipad|iphone) ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac

only=${UITEST_ONLY:-}
iterations=${UITEST_ITERATIONS:-1}
# Both come from a workflow_dispatch input: accept only test identifiers.
if [ -n "$only" ] && ! [[ "$only" =~ ^[A-Za-z0-9_]+(/[A-Za-z0-9_]+)?(,[A-Za-z0-9_]+(/[A-Za-z0-9_]+)?)*$ ]]; then
  echo "error: UITEST_ONLY must be Class or Class/method, comma-separated: $only" >&2
  exit 2
fi
if ! [[ "$iterations" =~ ^[1-9][0-9]?$ ]]; then
  echo "error: UITEST_ITERATIONS must be 1-99: $iterations" >&2
  exit 2
fi

# selection_args TARGET: -only-testing and -test-iterations for xcodebuild.
selection_args() {
  local target=$1 item
  local -a items
  if [ -n "$only" ]; then
    IFS=, read -r -a items <<<"$only"
    for item in "${items[@]}"; do
      printf '%s\n' "-only-testing:$target/$item"
    done
  fi
  if [ "$iterations" -gt 1 ]; then
    printf '%s\n' -test-iterations "$iterations"
  fi
}

mkdir -p "$derived" "$result_dir"

xc_common=(
  -project "$project"
  -derivedDataPath "$derived"
  -skipPackagePluginValidation
  -onlyUsePackageVersionsFromResolvedFile
  CODE_SIGN_IDENTITY=-
  CODE_SIGN_STYLE=Manual
  DEVELOPMENT_TEAM=
)

pick_device() {
  local regex=$1
  xcrun simctl list -j devices available | python3 -c '
import json, re, sys
devs = json.load(sys.stdin)["devices"]
found = [d for r, ds in devs.items() if "iOS" in r for d in ds if re.search(sys.argv[1], d["name"])]
found.sort(key=lambda d: [int(x) for x in re.findall(r"\d+", d["name"])])
if not found:
    sys.exit(f"no available simulator matching {sys.argv[1]!r}")
print(found[-1]["udid"])' "$regex"
}

find_cli() {
  if [ -n "${UITEST_GAN_CLI:-}" ] && [ -x "${UITEST_GAN_CLI}" ]; then
    python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$UITEST_GAN_CLI"
    return
  fi
  for c in \
    "$derived/Build/Products/Debug/Ganymede.app/Contents/Helpers/ganymede" \
    "$apple/build/cli/ganymede" \
    "$(command -v ganymede 2>/dev/null || true)" \
    "$HOME/.local/bin/ganymede"; do
    if [ -n "$c" ] && [ -x "$c" ]; then
      python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$c"
      return
    fi
  done
  echo "error: could not locate ganymede CLI (set UITEST_GAN_CLI or run apple/scripts/bootstrap.sh)" >&2
  exit 1
}

remote_tmp=""
server_pid=""
sampler_pid=""
cleanup() {
  if [ -n "$sampler_pid" ] && kill -0 "$sampler_pid" 2>/dev/null; then
    kill "$sampler_pid" 2>/dev/null || true
    wait "$sampler_pid" 2>/dev/null || true
  fi
  if [ -n "$server_pid" ] && kill -0 "$server_pid" 2>/dev/null; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  if [ -n "$remote_tmp" ] && [ -d "$remote_tmp" ]; then
    rm -rf "$remote_tmp"
  fi
}
trap cleanup EXIT

start_remote_server() {
  local cli
  cli=$(find_cli)
  remote_tmp=$(mktemp -d "${TMPDIR:-/tmp}/ganymede-ios-uitest-server.XXXXXX")
  mkdir -p "$remote_tmp/root" "$remote_tmp/runtime" "$remote_tmp/data" "$remote_tmp/config"
  local token="ios-uitest-$(python3 -c 'import uuid; print(uuid.uuid4().hex)')"

  JUPYTER_RUNTIME_DIR="$remote_tmp/runtime" \
  JUPYTER_DATA_DIR="$remote_tmp/data" \
  JUPYTER_PATH="${JUPYTER_PATH:+$JUPYTER_PATH:}$HOME/Library/Jupyter" \
  GANYMEDE_DATA_DIR="$remote_tmp/data" \
  GANYMEDE_CONFIG_DIR="$remote_tmp/config" \
    "$cli" serve --ip 127.0.0.1 --port 0 --root-dir "$remote_tmp/root" \
    --token "$token" --notary-dir "$remote_tmp/data/notary" --quiet &
  server_pid=$!

  local url
  url=$(python3 - "$remote_tmp/runtime/jpserver-${server_pid}.json" "$server_pid" <<'PY'
import json, os, sys, time
info_path, pid = sys.argv[1], int(sys.argv[2])
deadline = time.time() + 15
while time.time() < deadline:
    if os.path.exists(info_path):
        with open(info_path) as f:
            data = json.load(f)
        if data.get("port"):
            print(f"http://127.0.0.1:{data['port']}")
            sys.exit(0)
    try:
        os.kill(pid, 0)
    except OSError:
        sys.exit("ganymede serve exited unexpectedly")
    time.sleep(0.05)
sys.exit("timed out waiting for ganymede serve info file")
PY
  )
  export TEST_RUNNER_UITEST_REMOTE_URL="$url"
  export TEST_RUNNER_UITEST_REMOTE_TOKEN="$token"
  export TEST_RUNNER_UITEST_REMOTE_ROOT="$remote_tmp/root"
}

# A test that sees the app stop answering asks for samples of its processes
# (#1230): it writes NAME.request into TEST_RUNNER_UITEST_SAMPLE_DIR, and this
# loop, outside the Simulator, samples the app and every Simulator WebKit
# process for 3 s each, prints the app's main thread, and writes NAME.done.
# The files land in the results folder, which CI keeps when a test fails.
sample_app() {
  local name=$1 pid out
  for pid in $(pgrep -f '/Ganymede\.app/(Contents/MacOS/)?Ganymede$' || true); do
    out="$sample_dir/$name-app-$pid.txt"
    sudo -n sample "$pid" 3 -file "$out" >/dev/null 2>&1 \
      || sample "$pid" 3 -file "$out" >/dev/null 2>&1 || true
    if [ -s "$out" ]; then
      echo "==> Sample '$name' of Ganymede ($pid), main thread:"
      awk '/^Call graph:/{on=1} on && n++ < 80' "$out" || true
    else
      echo "==> Sample '$name' of Ganymede ($pid) failed"
    fi
  done
  ps -axo pid,ppid,%cpu,stat,command | grep -E 'Ganymede\.app/(Contents/MacOS/)?Ganymede$|CoreSimulator.*WebKit' \
    | grep -v grep >"$sample_dir/$name-ps.txt" || true
  echo "==> Processes at sample '$name':"
  cat "$sample_dir/$name-ps.txt"
  for pid in $(pgrep -f 'CoreSimulator.*WebKit.*(WebContent|GPU|Networking)' || true); do
    out="$sample_dir/$name-webkit-$pid.txt"
    sudo -n sample "$pid" 3 -file "$out" >/dev/null 2>&1 \
      || sample "$pid" 3 -file "$out" >/dev/null 2>&1 || true
    if [ -s "$out" ]; then
      echo "==> Sample '$name' of WebKit process $pid:"
      awk '/^Call graph:/{on=1} on && n++ < 30' "$out" || true
    fi
  done
}

start_sampler() {
  sample_dir="$result_dir/samples"
  mkdir -p "$sample_dir"
  export TEST_RUNNER_UITEST_SAMPLE_DIR="$sample_dir"
  (
    shopt -s nullglob
    while :; do
      for request in "$sample_dir"/*.request; do
        name=$(basename "$request" .request)
        rm -f "$request"
        # Test names only: anything else in the folder isn't a request.
        [[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || continue
        sample_app "$name"
        : >"$sample_dir/$name.done"
      done
      sleep 1
    done
  ) &
  sampler_pid=$!
}

run_macos() {
  local bundle="$result_dir/GanymedeUITests-macOS.xcresult"
  rm -rf "$bundle"
  local cli_env=()
  if cli=$(find_cli 2>/dev/null); then
    cli_env=("TEST_RUNNER_UITEST_GAN_CLI=$cli")
  fi
  local selection=()
  while IFS= read -r arg; do selection+=("$arg"); done < <(selection_args GanymedeUITests)
  echo "==> Running GanymedeUITests (macOS)"
  xcodebuild test "${xc_common[@]}" \
    -scheme GanymedeUITests \
    -destination platform=macOS \
    -resultBundlePath "$bundle" \
    ${selection[@]+"${selection[@]}"} \
    ${cli_env[@]+"${cli_env[@]}"}
}

run_sim() {
  local label=$1 udid=$2
  local bundle="$result_dir/GanymedeUITests-${label}.xcresult"
  local was_booted=0 status=0
  rm -rf "$bundle" || return $?
  if xcrun simctl list devices booted 2>/dev/null | grep -Fq "$udid"; then
    was_booted=1
  fi
  xcrun simctl boot "$udid" 2>/dev/null || true
  # Read the status in an else branch: after `if ! cmd`, $? is the negated
  # result (0), so a failed boot would be reported as a pass.
  if xcrun simctl bootstatus "$udid" -b >/dev/null; then
    :
  else
    status=$?
    if [ "$was_booted" -eq 0 ]; then
      xcrun simctl shutdown "$udid" 2>/dev/null || true
    fi
    return "$status"
  fi
  local selection=()
  while IFS= read -r arg; do selection+=("$arg"); done < <(selection_args GanymedeUITests-iOS)
  echo "==> Running GanymedeUITests-iOS on $label ($udid)"
  xcodebuild test "${xc_common[@]}" \
    -scheme GanymedeUITests-iOS \
    -destination "platform=iOS Simulator,id=$udid" \
    -destination-timeout 180 \
    -resultBundlePath "$bundle" \
    ${selection[@]+"${selection[@]}"} \
    ARCHS=arm64 || status=$?
  # Shut down simulators we booted so back-to-back iPad -> iPhone runs do not
  # exhaust CI memory or stall CoreSimulatorService enumeration (#920).
  if [ "$was_booted" -eq 0 ]; then
    xcrun simctl shutdown "$udid" 2>/dev/null || true
  fi
  return "$status"
}

run_sim_target() {
  local label=$1 regex=$2 override=$3
  local udid
  if [ -n "$override" ]; then
    udid=$override
  else
    udid=$(pick_device "$regex") || return $?
  fi
  run_sim "$label" "$udid"
}

# Multi-platform runs (`all`, `ios`) execute each target independently so a
# failure on one platform does not skip the rest (#920). Single-platform
# invocations (`macos`, `ipad`, `iphone`) stay strict under `set -e`.
run_target() {
  local name=$1
  shift
  local status=0
  if "$@"; then
    status=0
  else
    status=$?
  fi
  target_names+=("$name")
  target_statuses+=("$status")
  if [ "$status" -ne 0 ]; then
    overall_status=1
  fi
}

print_summary() {
  local i name status result
  echo ""
  echo "==> XCUITest summary"
  printf "  %-10s %-8s %s\n" "Platform" "Result" "Exit"
  printf "  %-10s %-8s %s\n" "--------" "------" "----"
  for i in "${!target_names[@]}"; do
    name="${target_names[$i]}"
    status="${target_statuses[$i]}"
    if [ "$status" -eq 0 ]; then
      result="PASS"
    else
      result="FAIL"
    fi
    printf "  %-10s %-8s %s\n" "$name" "$result" "$status"
  done
}

start_remote_server
start_sampler

case "$platform" in
  macos)
    run_macos
    ;;
  ipad)
    run_sim_target "ipad" '^iPad Pro 13' "${IPAD_UDID:-}"
    ;;
  iphone)
    run_sim_target "iphone" '^iPhone .* Pro$' "${IPHONE_UDID:-}"
    ;;
  all|ios)
    target_names=()
    target_statuses=()
    overall_status=0
    if [ "$platform" = "all" ]; then
      run_target "macOS" run_macos
    fi
    run_target "iPad" run_sim_target "ipad" '^iPad Pro 13' "${IPAD_UDID:-}"
    run_target "iPhone" run_sim_target "iphone" '^iPhone .* Pro$' "${IPHONE_UDID:-}"
    print_summary
    exit "$overall_status"
    ;;
esac
