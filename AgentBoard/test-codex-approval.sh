#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/agentboard-codex-approval.XXXXXXXX")"
trap 'rm -rf -- "$test_dir"' EXIT

sdk_path="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
/usr/bin/xcrun --sdk macosx swiftc \
    -parse-as-library \
    -target arm64-apple-macosx14.0 \
    -sdk "$sdk_path" \
    -module-cache-path "$test_dir/ModuleCache" \
    "$project_dir/src/Providers/AgentProvider.swift" \
    "$project_dir/src/Providers/ProviderCapabilities.swift" \
    "$project_dir/src/Providers/WorkBuddyProvider.swift" \
    "$project_dir/src/Core/TaskState.swift" \
    "$project_dir/src/Core/TaskItem.swift" \
    "$project_dir/src/Core/StateStore.swift" \
    "$project_dir/src/Core/Merger.swift" \
    "$project_dir/src/Core/CodexApprovalObservation.swift" \
    "$project_dir/src/Core/WorkBuddySessionObservation.swift" \
    "$project_dir/src/Providers/CodexLocalSessionCatalog.swift" \
    "$project_dir/src/Providers/CodexStartupSnapshot.swift" \
    "$project_dir/src/Providers/CodexApprovalLogReader.swift" \
    "$project_dir/src/App/BoardSimulation.swift" \
    "$project_dir/src/App/SessionJumper.swift" \
    "$project_dir/src/App/BoardStore.swift" \
    "$project_dir/tests/CodexApprovalTests.swift" \
    -o "$test_dir/codex-approval-tests"

mkdir "$test_dir/runtime"
cd "$test_dir/runtime"
TMPDIR="$test_dir/runtime" "$test_dir/codex-approval-tests"
if [[ -n "$(find . -mindepth 1 -print -quit)" ]]; then
    printf 'FAIL codex approval tests wrote files outside their temporary fixture directory\n' >&2
    exit 1
fi
printf 'PASS codex approval test runtime directory has no extra files\n'
