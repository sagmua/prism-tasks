#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
output_dir="$project_dir/dist"
mode=
oauth_client=

usage() {
    printf '%s\n' \
        "Usage: $0 --local-test [--oauth-client FILE] [--output-dir DIRECTORY]" \
        "       $0 --release [--output-dir DIRECTORY]" \
        'Release DMGs let users import their own Google Desktop OAuth client.' \
        'The app and CLI are ad hoc signed; the DMG is unsigned and not notarized.'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h) usage; exit 0 ;;
        --local-test|--release)
            if [[ -n "$mode" ]]; then usage >&2; exit 2; fi
            mode="$1"
            shift
            ;;
        --oauth-client|--output-dir)
            if [[ $# -lt 2 || -z "$2" ]]; then usage >&2; exit 2; fi
            case "$1" in
                --oauth-client) oauth_client="$2" ;;
                --output-dir) output_dir="$2" ;;
            esac
            shift 2
            ;;
        *) usage >&2; exit 2 ;;
    esac
done

case "$mode" in
    --local-test)
        suffix=-local-test
        volume_name='Prism Tasks (Local Test)'
        ;;
    --release)
        if [[ -n "$oauth_client" ]]; then
            printf '%s\n' 'Release DMGs do not bundle OAuth credentials. Use --local-test to test a bundled client.' >&2
            exit 2
        fi
        suffix=
        volume_name='Prism Tasks'
        ;;
    *) usage >&2; exit 2 ;;
esac

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$project_dir/Tools/Info.plist")"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
    printf 'Invalid bundle version: %s\n' "$version" >&2
    exit 1
fi

mkdir -p "$output_dir"
output_dir="$(cd "$output_dir" && pwd)"
filename="Prism-Tasks-$version$suffix.dmg"
for path in "$output_dir/$filename" "$output_dir/$filename.sha256"; do
    if [[ -e "$path" || -L "$path" ]]; then
        printf 'Output already exists: %s\n' "$path" >&2
        exit 1
    fi
done

stage_dir="$(mktemp -d "$output_dir/.prism-dmg.XXXXXXXX")"
trap 'rm -rf "$stage_dir"' EXIT
contents="$stage_dir/contents"
mkdir "$contents"
build_args=(--universal --output "$contents/Prism Tasks.app")
if [[ -n "$oauth_client" ]]; then build_args+=(--oauth-client "$oauth_client"); fi
"$project_dir/build.sh" "${build_args[@]}"
ln -s /Applications "$contents/Applications"

image="$stage_dir/$filename"
/usr/bin/hdiutil create -quiet -volname "$volume_name" -format UDZO -fs HFS+ -srcfolder "$contents" "$image"

/usr/bin/hdiutil verify -quiet "$image"
(cd "$stage_dir" && /usr/bin/shasum -a 256 "$filename" > "$filename.sha256")

# Link the staged files so concurrent runs cannot replace existing release assets.
ln "$image" "$output_dir/$filename"
if ! ln "$stage_dir/$filename.sha256" "$output_dir/$filename.sha256"; then
    rm "$output_dir/$filename"
    exit 1
fi
printf 'Built %s\nSHA-256 %s\n' "$output_dir/$filename" "$output_dir/$filename.sha256"
