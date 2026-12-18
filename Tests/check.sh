#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
build="$(mktemp -d)"
trap 'rm -f "$build/check"; rmdir "$build"' EXIT
swiftc -module-cache-path "${SWIFT_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/DaymarkSwiftCache}" Daymark/Core/*.swift Shared/WatchBridge/*.swift Tests/*.swift -o "$build/check"
"$build/check"
