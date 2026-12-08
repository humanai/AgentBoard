#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/agentboard-tests.XXXXXXXX")"
trap 'rm -rf -- "$test_dir"' EXIT

/usr/bin/xcrun --sdk macosx swiftc \
    -parse-as-library \
    -module-cache-path "$test_dir/ModuleCache" \
    "$project_dir"/src/Core/*.swift \
    "$project_dir/src/Providers/AgentProvider.swift" \
    "$project_dir/src/Providers/ProviderCapabilities.swift" \
    "$project_dir/src/UI/Layout.swift" \
    "$project_dir/tests/StateTests.swift" \
    -o "$test_dir/state-tests"

mkdir "$test_dir/runtime"
cd "$test_dir/runtime"
TMPDIR="$test_dir/runtime" "$test_dir/state-tests"
if [[ -n "$(find . -mindepth 1 -print -quit)" ]]; then
    printf 'FAIL S1-8 归并测试运行后写入了文件\n' >&2
    exit 1
fi
printf 'PASS S1-8 归并测试运行目录无新增文件\n'
