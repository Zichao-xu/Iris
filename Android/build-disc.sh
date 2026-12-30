#!/bin/sh
# Build the same disc navigation code used on iOS, without the optional Java VM.
set -eu
cd "$(dirname "$0")"
ndk=$1
api=$2
shift 2
bin=$(echo "$ndk"/toolchains/llvm/prebuilt/*/bin)
root=$PWD/build/disc
core=$PWD/../Core/Sources/CIrisDisc
version=1.5.0
name=libbluray-$version
archive=$PWD/../Downloads/$name.tar.xz
mkdir -p ../Downloads "$root/notices" "$root/res/drawable-nodpi"
if [ ! -f "$archive" ]; then
    curl -fL --retry 3 "https://download.videolan.org/pub/videolan/libbluray/$version/$name.tar.xz" -o "$archive.part"
    mv "$archive.part" "$archive"
fi
echo "f676408e91a5d321abf8b8d4dfdae36205c297dab5c54c3ec519639025f474a2  $archive" | shasum -a 256 -c -
[ -d "$root/$name" ] || tar -xf "$archive" -C "$root"
cp ../Resources/Iris.xcassets/AppIcon.appiconset/Iris-Black.png "$root/res/drawable-nodpi/iris.png"
cp ../LICENSE ../THIRD_PARTY_NOTICES.md "$root/notices/"
cp "$root/$name/COPYING" "$root/notices/LGPL-2.1.txt"
for abi in "$@"; do
    case "$abi" in
        arm64-v8a) family=aarch64; target=aarch64-linux-android ;;
        armeabi-v7a) family=arm; target=armv7a-linux-androideabi ;;
        *) exit 2 ;;
    esac
    cc=$bin/$target$api-clang
    out=$root/$abi
    mkdir -p "$root/libs/$abi"
    cat > "$root/$abi.ini" <<CROSS
[binaries]
c = '$cc'
ar = '$bin/llvm-ar'
strip = '$bin/llvm-strip'
[host_machine]
system = 'android'
cpu_family = '$family'
cpu = '$family'
endian = 'little'
[built-in options]
c_args = ['-D_FILE_OFFSET_BITS=64']
CROSS
    meson setup --cross-file "$root/$abi.ini" --buildtype=release --default-library=static \
        --wrap-mode=nodownload -Denable_tools=false -Dbdj_jar=disabled -Dfreetype=disabled \
        -Dfontconfig=disabled -Dlibxml2=disabled "$out" "$root/$name"
    meson compile -C "$out"
    mkdir -p "$out/include/Libbluray"
    cp "$out"/src/libbluray/*.h "$out/include/Libbluray/"
    "$cc" -std=gnu11 -O2 -shared -fPIC -fvisibility=hidden -Wl,--no-undefined,-z,max-page-size=16384 \
        -I"$out/include" -I"$core/include" -I"$core" "$core/iris_disc.c" src/main/cpp/disc.c \
        "$out/src/libbluray.a" "$out/contrib/libudfread/src/libudfread.a" -ldl -lm -ljnigraphics \
        -o "$root/libs/$abi/libiris.so"
done
