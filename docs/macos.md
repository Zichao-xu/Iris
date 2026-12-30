# Iris for Mac

[Download for Mac](https://github.com/Zichao-xu/Iris/releases/tag/v0.4.0) · [Keyboard shortcuts](#keyboard-shortcuts) · [Build from source](#build-from-source)

## Getting started

Use an Apple Silicon Mac running macOS 26 or later. Unzip the download and open the app. The package includes libbluray.

Download `Iris-v0.4.0-arm64.zip`. Iris imports the subtitle library from its predecessor, BD Menu Player, on first launch. This build is not notarized by Apple. On first launch, macOS may ask you to confirm opening it in **System Settings → Privacy & Security**.

Insert a disc to open its menu. Move the pointer to show the controls. Select ⓘ for disc information and subtitle settings. The controls hide after two seconds of inactivity or when the pointer leaves the window.

HDMV discs can offer a pop-up menu during playback. BD-J menus depend on the Java environment available to VLC and libbluray, so compatibility varies.

## Keyboard shortcuts

| Action | Keys |
| --- | --- |
| Play or pause | `Space` |
| Go back or forward 10 seconds | `J` / `L` |
| Mute | `M` |
| Previous or next chapter | `Page Up` / `Page Down` |
| Stop | `⌘.` |
| Open the pop-up menu or go back | `P` / `Delete` |
| Toggle full screen | `F` |
| Navigate menus or seek during playback | Arrow keys |
| Select a menu item | `Return` |
| Choose a subtitle file | `⇧⌘O` |
| Show subtitles 0.5 seconds earlier or later | `G` / `H` |
| Show subtitles 5 seconds earlier or later | `⇧G` / `⇧H` |

## Subtitles

Load an SRT, ASS, or SSA file and adjust its timing during playback.

[Iris 0.4.0](../RELEASE_NOTES.md) uses libass for positioning, animation, drawing, and karaoke effects. Import the matching fonts to preserve the original appearance. Iris substitutes missing fonts and shows a warning. HDR subtitle colors have not been verified.

- Save the timing offset to recall it for the same disc and title. Only confirmed matches apply automatically.
- To combine episode files, confirm where each episode starts. Conflicting styles, font attachments, or canvas sizes prevent merging.
- Exporting a copy preserves the original encoding and non-timing fields. Iris rejects offsets that would create negative timestamps.

## Build from source

Use Xcode 26 or later, Swift 6.2 or later, and Homebrew with libbluray 1.5 or later.

```sh
git clone https://github.com/Zichao-xu/Iris.git
cd Iris
brew install libbluray freetype harfbuzz fribidi
scripts/setup-ass.sh
scripts/setup-vlc.sh
scripts/build-app.sh
open .build/Iris.app
```

The VLC setup script downloads the Apple Silicon build of VLC 3.0.23 from [VideoLAN](https://www.videolan.org/). To use a local copy, pass the path to `VLC.app` as the script's first argument. The runtime stays in the Git-ignored `Dependencies/` directory.

When building on a newer macOS, use dependencies targeting macOS 26 or earlier. The packager prefers matching dylib names under `Dependencies/Compat/lib/` and checks deployment targets before signing. For 0.4.0 we used FreeType 2.14.3, HarfBuzz 14.4.0, GLib 2.88.3, Fontconfig 2.18.3 and libpng 1.6.58. Set `FREETYPE_CFLAGS`, `FREETYPE_LIBS`, `HARFBUZZ_CFLAGS` and `HARFBUZZ_LIBS` to those prefixes when running `scripts/setup-ass.sh` if Homebrew points to newer versions.

Run `swift test` for the standard suite. To include physical disc tests, point `IRIS_TEST_DISC` at a mounted disc.

```sh
IRIS_TEST_DISC="/Volumes/your-disc" swift test
```

## Implementation notes

SwiftUI and AppKit host the player. LibVLC handles navigation and playback with VideoToolbox hardware acceleration. libbluray reads disc structure. The subtitle overlay uses libass, CoreText, and Core Animation.

The subtitle library lives in `~/Library/Application Support/Iris/SubtitleLibrary/`. Clearing an association keeps the original subtitles and fonts. The `Prepared/` cache holds up to 100 regenerable files. See [subtitle architecture](subtitle-architecture.md) for details.

## Media and licensing

Use media you have the right to play. Iris includes no movies, subtitles, decryption keys, or decryption components. Encrypted discs require a separate compatible backend. Drive, disc, and backend compatibility varies.

[MIT license](../LICENSE) · [Third-party notices](../THIRD_PARTY_NOTICES.md)
