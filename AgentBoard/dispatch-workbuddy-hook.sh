#!/bin/bash
set -euo pipefail

if [[ $# -ne 1 || ! -x "$1" ]]; then
    exit 0
fi

"$1" --workbuddy-hook > /dev/null 2>&1 || true
exit 0
