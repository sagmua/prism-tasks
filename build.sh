#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
final_app="$project_dir/Prism Tasks.app"
identity=-
oauth_client=
architectures=("$(uname -m)")

while [[ $# -gt 0 ]]; do
    case "$1" in
        --universal)
            architectures=(arm64 x86_64)
            shift
            ;;
        --output|--identity|--oauth-client)
            if [[ $# -lt 2 || -z "$2" ]]; then
                printf 'A value is required for %s.\n' "$1" >&2
                exit 2
            fi
            case "$1" in
                --output) final_app="$2" ;;
                --identity) identity="$2" ;;
                --oauth-client) oauth_client="$2" ;;
            esac
            shift 2
            ;;
        *)
            printf 'Usage: %s [--universal] [--output APP_PATH] [--identity SIGNING_IDENTITY] [--oauth-client FILE]\n' "$0" >&2
            exit 2
            ;;
    esac
done
if [[ -n "$oauth_client" ]]; then
    if [[ "$oauth_client" != /* ]]; then oauth_client="$PWD/$oauth_client"; fi
    if [[ ! -f "$oauth_client" || ! -r "$oauth_client" ]]; then
        printf '%s\n' 'The Google Desktop app client JSON is unreadable.' >&2
        exit 2
    fi
fi
cd "$project_dir"
if [[ "$final_app" != /* ]]; then final_app="$project_dir/$final_app"; fi
if [[ "$final_app" != *.app ]]; then
    printf '%s\n' 'The output path must end in .app.' >&2
    exit 2
fi

build_dir="$project_dir/.build"
stage_dir="$(mktemp -d "$build_dir.XXXXXXXX")"
trap 'rm -rf "$stage_dir"' EXIT
app="$stage_dir/Prism Tasks.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources" "$build_dir" "$(dirname "$final_app")"

module_cache="$build_dir/modules"
export CLANG_MODULE_CACHE_PATH="$module_cache"
if [[ -n "$oauth_client" ]]; then
    /usr/bin/xcrun swiftc -module-cache-path "$module_cache" -swift-version 5 \
        -target "$(uname -m)-apple-macos14.0" Sources/Models.swift Sources/GoogleAuth.swift \
        Sources/GoogleTasksAPI.swift Tools/PackReleaseOAuth.swift -o "$stage_dir/PackReleaseOAuth"
    "$stage_dir/PackReleaseOAuth" "$oauth_client" "$resources/PrismReleaseOAuth.json"
fi
swift_flags=()
if [[ "${PRISM_NESTED_SANDBOX:-0}" == "1" ]]; then
    swift_flags+=(-disable-sandbox)
fi
app_slices=()
cli_slices=()
for architecture in "${architectures[@]}"; do
    /usr/bin/xcrun swiftc "${swift_flags[@]+${swift_flags[@]}}" -module-cache-path "$module_cache" -swift-version 5 \
        -target "$architecture-apple-macos14.0" -O Sources/*.swift -o "$stage_dir/PrismTasks-$architecture"
    /usr/bin/xcrun swiftc -module-cache-path "$module_cache" -swift-version 5 \
        -target "$architecture-apple-macos14.0" -O Sources/Models.swift Sources/CLIProtocol.swift \
        Sources/CLISocket.swift CLI/*.swift -o "$stage_dir/prism-$architecture"
    app_slices+=("$stage_dir/PrismTasks-$architecture")
    cli_slices+=("$stage_dir/prism-$architecture")
done
if [[ ${#architectures[@]} -eq 1 ]]; then
    mv "${app_slices[0]}" "$app/Contents/MacOS/PrismTasks"
    mv "${cli_slices[0]}" "$app/Contents/MacOS/prism"
else
    /usr/bin/lipo -create "${app_slices[@]}" -output "$app/Contents/MacOS/PrismTasks"
    /usr/bin/lipo -create "${cli_slices[@]}" -output "$app/Contents/MacOS/prism"
fi
/usr/bin/xcrun swift -module-cache-path "$module_cache" Tools/DrawIcon.swift "$resources"
cp Tools/Info.plist "$app/Contents/Info.plist"
cp LICENSE "$resources/LICENSE"
/usr/bin/plutil -lint "$app/Contents/Info.plist" >/dev/null

sign_flags=(--force --sign "$identity")
if [[ "$identity" != - ]]; then sign_flags+=(--options runtime --timestamp); fi
/usr/bin/codesign "${sign_flags[@]}" --identifier com.prismtasks.desktop.cli "$app/Contents/MacOS/prism"
/usr/bin/codesign "${sign_flags[@]}" "$app"
/usr/bin/codesign --verify --deep --strict "$app"

if [[ -e "$final_app" || -L "$final_app" ]]; then
    backup="$stage_dir/previous.app"
    mv "$final_app" "$backup"
    if ! mv "$app" "$final_app"; then
        mv "$backup" "$final_app"
        exit 1
    fi
else
    mv "$app" "$final_app"
fi
printf 'Built %s\n' "$final_app"
