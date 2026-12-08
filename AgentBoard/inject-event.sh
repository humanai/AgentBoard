#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
helper="$project_dir/AgentBoard.app/Contents/Helpers/hook-helper"
if [[ ! -x "$helper" ]]; then
    printf '请先运行 bash build.sh，生成 AgentBoard.app 和 hook-helper。\n' >&2
    exit 1
fi

state="${1:-running}"
case "$state" in
    running|waitingApproval|waitingAnswer|completed|failed|cancelled|unknown) ;;
    *)
        printf '用法：bash inject-event.sh [running|waitingApproval|waitingAnswer|completed|failed|cancelled|unknown]\n' >&2
        exit 1
        ;;
esac

event_id="$(/usr/bin/uuidgen)"
printf '{"provider":"codex","providerSessionID":"s3-smoke","turnID":"s3-turn","requestID":"s3-request","eventKind":"stateObserved","normalizedState":"%s","displayTitle":"S3 模拟任务","projectLabel":"本机 IPC 测试","eventID":"%s"}\n' \
    "$state" "$event_id" | "$helper"
