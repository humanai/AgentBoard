#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
app_path="$project_dir/AgentBoard.app"

# Serialize builds without leaving a lock file in the project.
exec 9<"$project_dir"
if ! /usr/bin/lockf -t 0 9; then
    printf '已有构建正在运行，请稍后重试。\n' >&2
    exit 1
fi

staging_dir="$(mktemp -d "$project_dir/.agentboard-build.XXXXXXXX")"
staged_app="$staging_dir/AgentBoard.app"
backup_app="$staging_dir/previous.app"

cleanup() {
    local status=$?
    if [[ -d "$backup_app" && ! -e "$app_path" ]]; then
        if ! mv -- "$backup_app" "$app_path"; then
            printf '旧构建保留在 %s\n' "$backup_app" >&2
            exit 1
        fi
    fi
    rm -rf -- "$staging_dir"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p -- "$staged_app/Contents/MacOS"
mkdir -p -- "$staged_app/Contents/Helpers"
mkdir -p -- "$staged_app/Contents/Resources"
/usr/bin/plutil -lint "$project_dir/Info.plist"
cp -- "$project_dir/Info.plist" "$staged_app/Contents/Info.plist"
/usr/bin/install -m 644 "$project_dir/assets/AgentBoard.icns" "$staged_app/Contents/Resources/AgentBoard.icns"
/usr/bin/install -m 755 "$project_dir/dispatch-codex-hook.sh" "$staged_app/Contents/Resources/dispatch-codex-hook.sh"
/usr/bin/install -m 755 "$project_dir/dispatch-workbuddy-hook.sh" "$staged_app/Contents/Resources/dispatch-workbuddy-hook.sh"

find "$project_dir/src" -type f -name '*.swift' -print0 > "$staging_dir/sources"
sources=()
while IFS= read -r -d '' source; do
    sources+=("$source")
done < "$staging_dir/sources"

sdk_path="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
/usr/bin/xcrun --sdk macosx swiftc \
    -parse-as-library \
    -target arm64-apple-macosx14.0 \
    -sdk "$sdk_path" \
    -module-cache-path "$staging_dir/ModuleCache" \
    "${sources[@]}" \
    -o "$staged_app/Contents/MacOS/AgentBoard"

/usr/bin/xcrun --sdk macosx swiftc \
    -parse-as-library \
    -target arm64-apple-macosx14.0 \
    -sdk "$sdk_path" \
    -module-cache-path "$staging_dir/ModuleCache" \
    "$project_dir/src/IPC/IPCEvent.swift" \
    "$project_dir/helper/hook-helper.swift" \
    -o "$staged_app/Contents/Helpers/hook-helper"

/usr/bin/codesign --sign - "$staged_app/Contents/Helpers/hook-helper"
/usr/bin/codesign --sign - "$staged_app"
/usr/bin/codesign --verify --strict "$staged_app"
/usr/bin/codesign --verify --strict "$staged_app/Contents/Helpers/hook-helper"

if [[ -e "$app_path" || -L "$app_path" ]]; then
    bundle_id=$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$app_path/Contents/Info.plist" 2>/dev/null) || bundle_id=""
    if [[ -L "$app_path" || "$bundle_id" != "org.agentboard.app" ]]; then
        printf '构建目标已存在，请确认后移走该路径：%s\n' "$app_path" >&2
        exit 1
    fi
    executable="$app_path/Contents/MacOS/AgentBoard"
    if [[ -f "$executable" ]] && /usr/sbin/lsof -nP -t -a -d txt -- "$executable" > /dev/null; then
        printf '请先退出正在运行的 AgentBoard，再重新构建。\n' >&2
        exit 1
    fi
    mv -- "$app_path" "$backup_app"
fi
mv -- "$staged_app" "$app_path"
printf '已构建 %s\n' "$app_path"
