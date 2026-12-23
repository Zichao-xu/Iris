# Iris for iOS

Requires iOS 17 or later. The interface is in Simplified Chinese.

## Install

Download the IPA from [GitHub Releases](https://github.com/Zichao-xu/Iris/releases?q=ios-v). Sign it with your own iOS signing identity before installing, or build it in Xcode.

## Play a disc

1. Iris opens in landscape on iPhone. In the player's source panel, tap **添加 NAS** and enter the WebDAV address, including the scheme and port. Prefer HTTPS and a read-only account.
2. With one saved server, Iris opens its directory automatically. Tap **播放蓝光原盘** in a folder containing `BDMV`, or select an individual `.m2ts`, `.mts` or `.ts` file. A single disc on a supported optical share can be played directly. The folder button beside it opens its files.
3. Tap menu items or use the directional controls. During playback, tap the picture and use the folder icon to browse sources. Close the panel to keep watching or choose another title to switch. Closing playback returns to the same directory.
4. Go back to **我的 NAS** to add another server or use its **…** menu to remove a saved connection from this device.

Use unencrypted media. The IPA does not include the optional BD-J runtime. Iris tries the main feature when a Java menu cannot run. The Mac external subtitle library is not included.

## Chinese subtitles

During playback, tap the picture and open **字幕**. Use the switch to show or hide subtitles. **自动匹配中文** selects an attached Simplified or Traditional Chinese subtitle for the current disc and playlist. If neither matches, Iris prefers a Chinese track on the disc, then follows the disc's selection. Choose **跟随原盘** to use the original selection.

On iPhone, use **字号** and **位置** to adjust external text subtitles while watching. **恢复默认** restores the system-scaled default (20 pt at standard text size) and bottom placement. Bitmap subtitles keep their original layout. Iris remembers visibility, source preference, size and position on this device across launches. It matches the subtitle file separately for each disc and playlist.

For a Seikou server, the [optional WebDAV adapter](../scripts/iris-subtitle-view.py) exposes existing chapter attachments under `.iris-subtitles` at the share root. The adapter needs a read-only Seikou subtitle store mounted at `/attached`, the disc at `/drive/disc`, an empty private temporary filesystem at `/view`, and rclone at `/bin/rclone`. Pass the existing authenticated HTTPS server options and `--read-only`. Keep the raw store outside the share.

To display recognized disc titles, mount the disc agent's state directory read-only at `/recognition`. The adapter publishes only the confirmed title for each agent fingerprint as a UTF-8 `.title` file. Iris uses the same stream listing for the title and the subtitle lookup. Without a match the player shows the selected folder name. Changing discs and reopening the folder starts a fresh lookup.

Iris identifies a disc from its stream sizes. Each disc folder contains files named `playlist.language.chapter.offsetMs.ass` (also `.ssa` or `.srt`). Chapters start at zero. The two optional Noto CJK subsets use the same filename followed by `.NotoSansCJKsc-Regular.otf` or `.NotoSansCJKsc-Bold.otf`. Iris keeps each track and its fonts together during playback and removes them on close. It does not search third-party subtitle sites.

## Build from source

Install Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen). From the repository root, run the following commands.

```sh
cd iOS
xcodegen generate
open Iris.xcodeproj
```

Select the Iris scheme, choose your signing team and run on a device or simulator. The project uses the local [IrisKit](../Core/Package.swift) package and MPVKit 1.1.1.

The [Core tests](../Core/Tests) run with `swift test` from `Core/` on macOS. Set `IRIS_TEST_DISCS` to a local synthetic disc fixture directory to enable disc tests. The Java menu test needs the optional runtime. Fallback tests run without it.

[Third-party notices](../THIRD_PARTY_NOTICES.md) · [MPVKit and license texts](Notices/)
