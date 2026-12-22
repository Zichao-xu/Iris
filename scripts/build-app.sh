#!/bin/zsh

set -euo pipefail

project_dir="${0:A:h:h}"
app_dir="${BD_MENU_PLAYER_APP_DIR:-$project_dir/.build/BDMenuPlayer.app}"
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

cd "$project_dir"
swift build -c release

mkdir -p "$app_dir/Contents/MacOS"
mkdir -p "$app_dir/Contents/Resources"

cp "$project_dir/.build/out/Products/Release/BDMenuPlayer" "$app_dir/Contents/MacOS/BDMenuPlayer"
cp "$project_dir/Resources/Info.plist" "$app_dir/Contents/Info.plist"
cp "$project_dir/Resources/AppIcon.icns" "$app_dir/Contents/Resources/AppIcon.icns"
cp "$project_dir/LICENSE" "$app_dir/Contents/Resources/LICENSE.txt"
cp "$project_dir/THIRD_PARTY_NOTICES.md" "$app_dir/Contents/Resources/THIRD_PARTY_NOTICES.md"

# SwiftPM embeds local build paths in symbols and adds a development rpath.
# Neither is needed by the self-contained application bundle.
strip -S -x "$app_dir/Contents/MacOS/BDMenuPlayer"
install_name_tool -delete_rpath "$project_dir/Dependencies/VLC/lib" \
    "$app_dir/Contents/MacOS/BDMenuPlayer" 2>/dev/null || true

install_name_tool -delete_rpath "$ass_dir/lib" "$app_dir/Contents/MacOS/BDMenuPlayer" 2>/dev/null || true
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
    for license in "$source_root"/LICENCE*(N) "$source_root"/LICENSE*(N) "$source_root"/COPYING*(N) "$source_root"/share/doc/*/COPYING*(N) "$source_root"/share/doc/*/LICENSE*(N); do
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

executable="$app_dir/Contents/MacOS/BDMenuPlayer"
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
