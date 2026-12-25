# Third-party notices

Iris interoperates with the following third-party components. They
are not authored by this project and remain subject to their own licenses.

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
