#!/bin/zsh
set -euo pipefail
project_dir="${0:A:h:h}"
version="0.17.5"
checksum="2dca25c0e0c837ddf00b52011b3f82cac1e4ddd3ad018227806b0c2288864acc"
archive="$project_dir/Downloads/libass-$version.tar.xz"
source_dir="$project_dir/Dependencies/libass-$version"
prefix="$project_dir/Dependencies/ASS"
mkdir -p "$project_dir/Downloads" "$project_dir/Dependencies"
"$project_dir/scripts/setup-compat.sh"
if [[ ! -f "$archive" ]]; then
    curl --fail --location "https://github.com/libass/libass/releases/download/$version/libass-$version.tar.xz" -o "$archive"
fi
actual=$(shasum -a 256 "$archive" | awk '{print $1}')
[[ "$actual" == "$checksum" ]] || { echo "libass source checksum mismatch" >&2; exit 1; }
if [[ -f "$prefix/lib/libass.9.dylib" && -f "$prefix/build-version" && "$(cat "$prefix/build-version")" == "$version-macos26-arm64" ]]; then
    exit 0
fi
[[ -d "$source_dir" ]] || tar -xf "$archive" -C "$project_dir/Dependencies"
cd "$source_dir"
export MACOSX_DEPLOYMENT_TARGET=26.0
export CFLAGS="-O2 -arch arm64 -mmacosx-version-min=26.0"
export LDFLAGS="-arch arm64 -mmacosx-version-min=26.0"
./configure --prefix="$prefix" --disable-static --disable-fontconfig --enable-coretext --disable-libunibreak
make -j 4
make install
printf '%s' "$version-macos26-arm64" > "$prefix/build-version"
