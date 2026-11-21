#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
case "$MODE" in
  run|--debug|--logs|--telemetry|--verify|--sample-data) ;;
  *) echo "usage: $0 [--debug|--logs|--telemetry|--verify|--sample-data]" >&2; exit 2 ;;
esac

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Periodic"
BUNDLE_ID="local.lhg.Periodic.dev"
DERIVED_DATA="$PROJECT_ROOT/build/DerivedData"
APP_BUNDLE="$DERIVED_DATA/Build/Products/Debug/$APP_NAME.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/$APP_NAME"

debug_app_pids() {
  local pid command
  for pid in $(pgrep -x "$APP_NAME" || true); do
    command="$(ps -p "$pid" -o command=)"
    case "$command" in
      "$APP_BINARY"|"$APP_BINARY "*) echo "$pid" ;;
    esac
  done
}

stop_debug_app() {
  local pid
  while IFS= read -r pid; do
    [[ -n "$pid" ]] || continue
    kill "$pid"
  done < <(debug_app_pids)
}
cd "$PROJECT_ROOT"

# Stop only this Debug product; a running installed release has the same process name.
stop_debug_app

xcodebuild -quiet \
  -project "$PROJECT_ROOT/Periodic.xcodeproj" \
  -scheme Periodic \
  -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)" \
  -derivedDataPath "$DERIVED_DATA" \
  build

open_app() {
  /usr/bin/open -n "$APP_BUNDLE"
}

case "$MODE" in
  run)
    open_app
    ;;
  --debug)
    xcrun lldb -- "$APP_BINARY"
    ;;
  --logs)
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\" AND subsystem == \"$BUNDLE_ID\""
    ;;
  --telemetry)
    open_app
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
    ;;
  --verify)
    open_app
    for attempt in {1..10}; do
      if debug_app_pids | grep -q .; then
        sleep 1
        debug_app_pids | grep -q .
        echo "Build and launch verified: $APP_BUNDLE"
        exit 0
      fi
      sleep 0.5
    done
    echo "Build succeeded, but $APP_NAME did not stay running." >&2
    exit 1
    ;;
  --sample-data)
    /usr/bin/open -n "$APP_BUNDLE" --args \
      -store-in-memory \
      -seed-test-data \
      -enable-test-notifications
    ;;
esac
