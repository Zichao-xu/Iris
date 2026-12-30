#!/bin/zsh

set -euo pipefail

project_dir="${0:A:h:h}"
app_dir="${IRIS_APP_DIR:-$project_dir/.build/Iris.app}"
vlc_dir="$project_dir/Dependencies/VLC"
ass_dir="$project_dir/Dependencies/ASS"

if [[ ! -f "$ass_dir/lib/libass.9.dylib" ]]; then
    echo "ASS runtime not found. Run scripts/setup-ass.sh first." >&2
    exit 1
fi

if [[ ! -f "$vlc_dir/lib/libvlc.dylib" ]]; then
    echo "VLC runtime not found. Run scripts/setup-vlc.sh first." >&2
    exit 1
fi

# The macOS 27 SDK declares SwiftUI's @State as a macro whose plugin ships only
# with Xcode. With Command Line Tools alone, fall back to the newest macOS 26
# SDK (still installed alongside), where @State is a plain property wrapper.
if [[ -z "${SDKROOT:-}" && "$(xcode-select -p)" == */CommandLineTools* ]]; then
    sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
    if [[ "${sdk_version%%.*}" -ge 27 ]]; then
        sdks_dir="$(dirname "$(xcrun --sdk macosx --show-sdk-path)")"
        fallback_sdks=("$sdks_dir"/MacOSX26*.sdk(Nn))
        if (( ${#fallback_sdks} == 0 )); then
            echo "macOS $sdk_version SDK needs Xcode's SwiftUI macro plugin, and no macOS 26 SDK was found. Install Xcode or set SDKROOT." >&2
            exit 1
        fi
        export SDKROOT="${fallback_sdks[-1]}"
        echo "Command Line Tools lack the SwiftUI macro plugin; building with ${SDKROOT:t}." >&2
    fi
fi

cd "$project_dir"
swift build -c release

mkdir -p "$app_dir/Contents/MacOS"
mkdir -p "$app_dir/Contents/Resources"

cp "$project_dir/.build/out/Products/Release/Iris" "$app_dir/Contents/MacOS/Iris"
cp "$project_dir/Resources/Info.plist" "$app_dir/Contents/Info.plist"
# Use the same square artwork as iOS. macOS applies the icon mask.
iconset="$project_dir/Resources/Iris.xcassets/AppIcon.appiconset"
artwork="$iconset/$(plutil -extract images.0.filename raw "$iconset/Contents.json")"
if [[ "$(sips -g pixelWidth -g pixelHeight -g hasAlpha "$artwork" | awk 'NR > 1 {print $2}')" != $'1024\n1024\nno' ]]; then
    echo "AppIcon must be a 1024 × 1024 square without alpha. The system supplies the corners." >&2
    exit 1
fi
icons="$project_dir/.build/AppIcon.iconset"
mkdir -p "$icons"
for size in 16 32 128 256 512; do
    sips -Z "$size" "$artwork" --out "$icons/icon_${size}x${size}.png" >/dev/null
    sips -Z "$((size * 2))" "$artwork" --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app_dir/Contents/Resources/AppIcon.icns"
cp "$project_dir/LICENSE" "$app_dir/Contents/Resources/LICENSE.txt"
cp "$project_dir/THIRD_PARTY_NOTICES.md" "$app_dir/Contents/Resources/THIRD_PARTY_NOTICES.md"

# SwiftPM embeds local build paths in symbols and adds a development rpath.
# Neither is needed by the self-contained application bundle.
strip -S -x "$app_dir/Contents/MacOS/Iris"
install_name_tool -delete_rpath "$project_dir/Dependencies/VLC/lib" \
    "$app_dir/Contents/MacOS/Iris" 2>/dev/null || true

install_name_tool -delete_rpath "$ass_dir/lib" "$app_dir/Contents/MacOS/Iris" 2>/dev/null || true
cp "$project_dir/Dependencies/libass-0.17.5/COPYING" "$app_dir/Contents/Resources/libass-LICENSE.txt"
ditto "$vlc_dir" "$app_dir/Contents/Resources/VLC"

# Bundle libbluray and its Homebrew dependency tree so the released app does
# not require users to install Homebrew packages.
licenses_dir="$app_dir/Contents/Resources/ThirdPartyLicenses"
mkdir -p "$licenses_dir"
frameworks_dir="$app_dir/Contents/Frameworks"
rm -rf "$frameworks_dir"
mkdir -p "$frameworks_dir"

external_deps() {
    otool -L "$1" | awk 'NR > 1 { print $1 }' | grep -E '^(/opt/homebrew/|.*Dependencies/(ASS|Compat)/)' || true
    # Some bottles (brotli) name their own siblings through @rpath.
    local sibling
    for sibling in $(otool -L "$1" | awk 'NR > 1 { print $1 }' | grep '^@rpath/' || true); do
        [[ -f "${1:A:h}/${sibling:t}" ]] && echo "${1:A:h}/${sibling:t}"
    done
    return 0
}

bundle_dylib() {
    local source="$1"
    local name="${source:t}"
    if [[ -f "$project_dir/Dependencies/Compat/lib/$name" ]]; then
        source="$project_dir/Dependencies/Compat/lib/$name"
    fi
    local target="$frameworks_dir/$name"
    [[ -f "$target" ]] && return
    local source_root="${source:A:h:h}"
    local package_name="${source_root:h:t}"
    local license
    for license in "$source_root"/LICENCE*(N) "$source_root"/LICENSE*(N) "$source_root"/COPYING*(N) "$source_root"/LGPL-*.txt(N) "$source_root"/share/doc/*/COPYING*(N) "$source_root"/share/doc/*/LICENSE*(N); do
        [[ -f "$license" ]] || continue
        mkdir -p "$licenses_dir/$package_name"
        cp "$license" "$licenses_dir/$package_name/${license:t}"
    done
    cp -L "$source" "$target"
    chmod u+w "$target"
    install_name_tool -id "@rpath/$name" "$target" 2>/dev/null
    local dep
    for dep in $(external_deps "$source"); do
        [[ "${dep:t}" == "$name" ]] && continue
        install_name_tool -change "$dep" "@rpath/${dep:t}" "$target" 2>/dev/null
        bundle_dylib "$dep"
    done
}

executable="$app_dir/Contents/MacOS/Iris"
for dep in $(external_deps "$executable"); do
    install_name_tool -change "$dep" "@rpath/${dep:t}" "$executable"
    bundle_dylib "$dep"
done
install_name_tool -add_rpath "@executable_path/../Frameworks" "$executable" 2>/dev/null || true

if otool -L "$executable" "$frameworks_dir"/*.dylib | grep -Eq '/opt/homebrew/|Dependencies/(ASS|Compat)/'; then
    echo "Unbundled development dependency remains:" >&2
    otool -L "$executable" "$frameworks_dir"/*.dylib | grep -E '/opt/homebrew/|Dependencies/(ASS|Compat)/' >&2
    exit 1
fi

python3 "$project_dir/scripts/check-bundle.py" "$app_dir"
python3 "$project_dir/scripts/check-subtitle-boundaries.py"
codesign --force --deep --sign - "$app_dir"
echo "$app_dir"
