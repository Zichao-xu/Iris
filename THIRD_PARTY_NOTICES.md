# Third-party notices

Iris interoperates with the following third-party components. They
are not authored by this project and remain subject to their own licenses.

## Android

- The subtitle overlay uses libass exported by the Android LibVLC distribution through the same [CASSBridge](Sources/CASSBridge/) adapter as the Mac app. [libass](https://github.com/libass/libass) is ISC licensed. Its license is packaged as `libass-LICENSE.txt`.
- The Android app and iOS app use the same [LXGW WenKai Lite](iOS/Notices/LXGWWenKaiLite.txt), [Noto Sans SC and Noto Serif SC](iOS/Notices/NotoSC.txt) files under the SIL Open Font License 1.1. The APK includes both notices.
- [XZ for Java 1.10](https://github.com/tukaani-project/xz-java) decompresses user-selected subtitle attachments and is distributed under the 0BSD license.
- [LibVLC Android 3.7.8](https://code.videolan.org/videolan/libvlcjni) and its bundled playback libraries use the official [VideoLAN AAR](https://repo.maven.apache.org/maven2/org/videolan/android/libvlc-all/3.7.8/). See [VLC sources](https://www.videolan.org/vlc/download-sources.html) and the [LGPL 2.1](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html).
- [libbluray 1.5.0 with libudfread 1.2.0](https://download.videolan.org/pub/videolan/libbluray/1.5.0/libbluray-1.5.0.tar.xz) is built from the unmodified source archive under LGPL 2.1 or later. Its license is included in the APK. [Build instructions](Android/README.md) and the [native build script](Android/build-disc.sh) allow rebuilding and relinking the native library.
- [Kotlin](https://kotlinlang.org/), [AndroidX](https://developer.android.com/jetpack/androidx), [OkHttp](https://square.github.io/okhttp/) and [Okio](https://square.github.io/okio/) are distributed under the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0).

## iOS

Iris for iOS uses the [MPVKit 1.1.1](https://github.com/mpvkit/MPVKit/tree/1.1.1) package, including libmpv, FFmpeg and libbluray. The build uses the LGPL v3 MPVKit product. See its [dependency manifest](https://github.com/mpvkit/MPVKit/blob/1.1.1/Package.swift), the [license texts](iOS/Notices/), and the [build instructions](iOS/README.md#build-from-source). The release IPA omits the optional BD-J runtime and its assets.

The iOS app bundles [LXGW WenKai Lite](iOS/Notices/LXGWWenKaiLite.txt), [Noto Sans SC and Noto Serif SC](iOS/Notices/NotoSC.txt) under the SIL Open Font License 1.1.

## macOS

### VLC / LibVLC

- Project: [VideoLAN VLC](https://www.videolan.org/vlc/)
- Runtime used by the release build: VLC 3.0.23 for Apple Silicon
- License information: [VideoLAN legal page](https://www.videolan.org/legal.html)
- Source: [VideoLAN source downloads](https://www.videolan.org/vlc/download-sources.html)

The application release bundle contains the official LibVLC runtime and
plugins. No modified VideoLAN binaries are distributed by this project.

### libbluray

- Project: [VideoLAN libbluray](https://www.videolan.org/developers/libbluray.html)
- License: LGPL-2.1-or-later
- Source: [VideoLAN libbluray repository](https://code.videolan.org/videolan/libbluray)

libbluray and its runtime dependencies are bundled in the release archive.
They are installed through Homebrew only for local builds.

### MakeMKV / libmmbd

- Project: [MakeMKV](https://www.makemkv.com/)
- License: proprietary; see the vendor's terms

MakeMKV is optional and user-installed. It is detected at runtime for discs
that require an AACS or BD+ backend. It is never bundled or redistributed by
this project.

### libass and text shaping dependencies

- libass 0.17.5: [upstream](https://github.com/libass/libass), ISC license.
  Built from the pinned official source with a macOS 26 deployment target and
  the CoreText font provider; `libass-LICENSE.txt` is included in the app.
- FreeType: [upstream](https://freetype.org/), FreeType License (FTL).
- HarfBuzz: [upstream](https://github.com/harfbuzz/harfbuzz), MIT-style license.
- FriBidi: [upstream](https://github.com/fribidi/fribidi), LGPL-2.1-or-later.
- Transitive dependencies bundled in this build include libpng (libpng
  license), GLib (LGPL-2.1-or-later), PCRE2 (BSD-3-Clause), libintl/gettext
  (LGPL-2.1-or-later), Fontconfig (MIT-style), Graphite2 (LGPL/GPL/MPL tri-license)
  and libudfread (LGPL-2.1-or-later). Available package license files are copied
  to `ThirdPartyLicenses/` in the app resources. PCRE2 10.49 is rebuilt privately
  with a macOS 26 deployment target; the system Homebrew library is not rewritten.
  System CoreText/Core Animation frameworks are not bundled.

User-imported fonts retain their original licenses and are not installed system-wide.
