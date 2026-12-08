#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/agentboard-window-tests.XXXXXXXX")"
trap 'rm -rf -- "$test_dir"' EXIT

sdk_path="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
/usr/bin/xcrun --sdk macosx swiftc \
    -parse-as-library \
    -target arm64-apple-macosx14.0 \
    -sdk "$sdk_path" \
    -module-cache-path "$test_dir/ModuleCache" \
    "$project_dir/src/App/Preferences.swift" \
    "$project_dir/src/UI/Layout.swift" \
    "$project_dir/src/UI/BoardWindow.swift" \
    "$project_dir/tests/BoardWindowTests.swift" \
    -o "$test_dir/window-tests"

"$test_dir/window-tests"
