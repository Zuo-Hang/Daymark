#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
build="$(mktemp -d)"
trap 'rm -f "$build/check" "$build/health.json"; rmdir "$build"' EXIT
swiftc -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/DaymarkSwiftCache}" Daymark/Core/*.swift Shared/WatchBridge/*.swift Tests/*.swift -o "$build/check"
DAYMARK_HEALTH_FIXTURE="$build/health.json" "$build/check"
python3 Tests/verify_health.py "$build/health.json"
