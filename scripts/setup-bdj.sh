#!/bin/bash
# Assemble the optional offline runtime from a local Seikou checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
S=$(cd "${SEIKOU:-../seikou}" && pwd)
P="$S/packages"
dest=Core/Sources/IrisCore/BDJ
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
"$S/node_modules/.bin/esbuild" Core/BDJ/bdj.ts --bundle --minify-syntax --format=iife --target=es2022 --outfile="$temp/bdj.js" \
  --alias:@seikou/bdj="$P/bdj/src" --alias:@seikou/bdj-classlib/intrinsics="$P/bdj-classlib/intrinsics/index.ts" \
  --alias:@seikou/engine="$P/engine/src" --alias:@seikou/bdmv="$P/bdmv/src" --alias:@seikou/ass="$P/ass/src"
cp "$P"/bdj-classlib/*.jar "$P/engine/wasm/freetype/freetype.wasm" "$P/ass/src/default-font.ttf" "$temp/"
for pkg in bdj bdj-classlib engine bdmv ass engine/wasm/freetype; do
    mkdir -p "$temp/licenses/$pkg"
    for f in COPYING NOTICE LICENSE LICENSES ASSEMBLY_EXCEPTION SAX_NOTICE THIRD_PARTY_APACHE THIRD_PARTY_ICU FTL.TXT; do
        if [[ -e "$P/$pkg/$f" ]]; then cp -R "$P/$pkg/$f" "$temp/licenses/$pkg/"; fi
    done
done
git -C "$S" rev-parse HEAD > "$temp/licenses/Seikou-revision.txt"
mkdir -p "$dest"
cp -R "$temp/" "$dest/"
