#!/bin/zsh
# Build the one transitive dependency whose installed bottle targets macOS 27.
# Private prefix only; do not downgrade or rewrite the user's Homebrew install.
set -euo pipefail
project_dir="${0:A:h:h}"
prefix="$project_dir/Dependencies/Compat"
[[ -f "$prefix/lib/libpcre2-8.0.dylib" && -f "$prefix/LICENCE.md" ]] && exit 0
version="10.49"
checksum="53c156e1ba416a20da8e65395daa132da0d80e76910424caca3fcdae7831d384"
archive="$project_dir/Downloads/pcre2-$version.tar.bz2"
mkdir -p "$project_dir/Downloads" "$project_dir/Dependencies"
[[ -f "$archive" ]] || curl --fail --location "https://github.com/PCRE2Project/pcre2/releases/download/pcre2-$version/pcre2-$version.tar.bz2" -o "$archive"
[[ "$(shasum -a 256 "$archive" | awk '{print $1}')" == "$checksum" ]] || { echo "PCRE2 source checksum mismatch" >&2; exit 1; }
[[ -d "$project_dir/Dependencies/pcre2-$version" ]] || tar -xf "$archive" -C "$project_dir/Dependencies"
cd "$project_dir/Dependencies/pcre2-$version"
export MACOSX_DEPLOYMENT_TARGET=26.0
export CFLAGS="-O2 -arch arm64 -mmacosx-version-min=26.0"
export LDFLAGS="-arch arm64 -mmacosx-version-min=26.0"
./configure --prefix="$prefix" --disable-static --enable-shared --disable-pcre2-16 --disable-pcre2-32
make -j 4
make install
cp LICENCE.md "$prefix/LICENCE.md"
cp COPYING "$prefix/COPYING"
