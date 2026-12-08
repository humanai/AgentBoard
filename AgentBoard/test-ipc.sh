#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
test_dir="$(mktemp -d "/private/tmp/agentboard-ipc-tests.XXXXXXXX")"
trap 'rm -rf -- "$test_dir"' EXIT

sdk_path="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
common_flags=(
    -parse-as-library
    -target arm64-apple-macosx14.0
    -sdk "$sdk_path"
    -module-cache-path "$test_dir/ModuleCache"
)

/usr/bin/xcrun --sdk macosx swiftc "${common_flags[@]}" \
    "$project_dir/src/IPC/IPCEvent.swift" \
    "$project_dir/helper/hook-helper.swift" \
    -o "$test_dir/hook-helper"

offline_output="$(printf '%s\n' '{"hook_event_name":"PermissionRequest","session_id":"offline-session","turn_id":"offline-turn","tool_name":"Bash"}' | AGENTBOARD_SOCKET_PATH="$test_dir/offline.sock" "$project_dir/dispatch-codex-hook.sh" "$test_dir/hook-helper")"
if [[ -n "$offline_output" ]]; then
    printf 'FAIL offline Codex Hook dispatch must not emit stdout\n' >&2
    exit 1
fi
printf 'PASS offline Codex Hook dispatch is silent and leaves the Hook undecided\n'

offline_output="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"offline-session","generation_id":"offline-turn"}' | AGENTBOARD_SOCKET_PATH="$test_dir/offline.sock" /bin/bash "$project_dir/dispatch-workbuddy-hook.sh" "$test_dir/hook-helper" 2>&1)"
if [[ -n "$offline_output" ]]; then
    printf 'FAIL offline WorkBuddy Hook dispatch must be silent\n' >&2
    exit 1
fi
printf 'PASS offline WorkBuddy Hook dispatch is silent and leaves the Hook undecided\n'

/usr/bin/xcrun --sdk macosx swiftc "${common_flags[@]}" \
    "$project_dir"/src/Core/*.swift \
    "$project_dir/src/Providers/AgentProvider.swift" \
    "$project_dir/src/Providers/CodexLocalSessionCatalog.swift" \
    "$project_dir/src/Providers/CodexStartupSnapshot.swift" \
    "$project_dir/src/IPC/IPCEvent.swift" \
    "$project_dir/src/IPC/SocketServer.swift" \
    "$project_dir/tests/SocketIntegration.swift" \
    -o "$test_dir/socket-tests"

mkdir "$test_dir/runtime"
"$test_dir/socket-tests" "$test_dir/hook-helper" "$test_dir/runtime" \
    "$project_dir/dispatch-codex-hook.sh" "$project_dir/dispatch-workbuddy-hook.sh"
