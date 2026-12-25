# Iris for iOS

Requires iOS 17 or later. The interface is in Simplified Chinese.

## Install

Download the IPA from [GitHub Releases](https://github.com/Zichao-xu/Iris/releases?q=ios-v). Sign it with your own iOS signing identity before installing, or build it in Xcode.

## Play a disc

1. On iPhone, enter the WebDAV address and port on the portrait home screen. Pasting a full URL sets the HTTPS switch automatically. Tap **连接** to open the directory in landscape. Prefer HTTPS and a read-only account.
2. Iris automatically opens the last successful connection at launch if its password was remembered. Otherwise it opens the login page. Cancel a pending connection with **返回登录页**, or use the clock beside the address to choose another. Tap **播放蓝光原盘** in a folder containing `BDMV`, or select an individual `.m2ts`, `.mts` or `.ts` file. A single disc on a supported optical share starts immediately after connection. Stopping it returns to the portrait home screen.
3. Tap menu items or use the directional controls. During playback, tap the picture and use the folder icon to browse sources. Close the panel to keep watching or choose another title to switch. The back arrow stops playback and returns to login without reconnecting. The close button in library playback returns to the same directory.
4. Return from the root directory to the home screen to add another server. Use **新建连接** for a blank form, or the clock menu and **忘记此连接** to remove a saved connection from this device.

Use unencrypted media. The IPA does not include the optional BD-J runtime. Iris tries the main feature when a Java menu cannot run. The Mac external subtitle library is not included.

## Playback position and quality

Iris saves one local position per disc every five seconds of playback, on a change of clip, on pause and on close. The bookmark identifies the title, playlist, play item, M2TS clip and elapsed time from the item's in-point. First Play and the top menu do not replace it. Reopening a supported title starts at the preceding decodable picture and keeps the disc's navigation. A disc without a valid bookmark follows its own startup sequence. Individual files use the server, account, folder, filename and size. Reaching the final second clears that position.

The phone reads the source streams over WebDAV and requests VideoToolbox decoding through mpv. Output depends on the screen and the active audio route. Launch with IRIS_LOG enabled for diagnostic samples of the active decoder, codecs, dropped frames and A/V synchronization. Keep diagnostic logs private.

## Login and saved passwords

**记住密码** takes effect on a successful connection. With it on, Iris stores the verified password in Keychain. With it off, Iris removes the saved password and keeps it only until the app quits. An unsuccessful attempt does not overwrite a working password.

The password stays on one line. Each character has a dot, with the newest typed character briefly visible. Long values scroll left to keep the end visible. Tap the eye to view a password. Typing replaces a saved password, and clearing the field leaves it empty. Changing the account, address or protocol clears the previous credentials from the form. Iris uses ordinary text entry so the selected input method can process newly typed passwords. The dots provide visual masking only. Stored passwords stay out of the keyboard buffer.

Run `scripts/check-iris-login.zsh <simulator-UDID>` with AXe and jq on a disposable, booted iPhone simulator with Iris installed. The script uses a temporary local WebDAV server. Optionally set IRIS_TEST_TS to a local test clip to exercise the player back button. For visual checks, compare short dot counts and enter 64 characters to verify single-line scrolling and clipping before and after moving focus. Use test credentials when checking visibility and backgrounding.

## Chinese subtitles

During playback, tap the picture and open **字幕**. Use the switch to show or hide subtitles. **自动匹配中文** selects an attached Simplified or Traditional Chinese subtitle for the current disc and playlist. If neither matches, Iris prefers a Chinese track on the disc, then follows the disc's selection. Choose **跟随原盘** to use the original selection.

On iPhone, use **字号** and **位置** to adjust external text subtitles while watching. **恢复默认** restores the system-scaled default (20 pt at standard text size) and bottom placement. Bitmap subtitles keep their original layout. Iris remembers visibility, source preference, size and position on this device across launches. It matches the subtitle file separately for each disc and playlist.

For a Seikou server, the [optional WebDAV adapter](../scripts/iris-subtitle-view.py) exposes existing chapter attachments under `.iris-subtitles` at the share root. The adapter needs a read-only Seikou subtitle store mounted at `/attached`, the disc at `/drive/disc`, an empty private temporary filesystem at `/view`, and rclone at `/bin/rclone`. Pass the existing authenticated HTTPS server options and `--read-only`. Keep the raw store outside the share.

To display recognized disc titles, mount the disc agent's state directory read-only at `/recognition`. The adapter publishes only the confirmed title for each agent fingerprint as a UTF-8 `.title` file. Iris uses the same stream listing for the title and the subtitle lookup. Without a match the player shows the selected folder name. Changing discs and reopening the folder starts a fresh lookup.

Iris identifies a disc from its stream sizes. Each disc folder contains files named `playlist.language.chapter.offsetMs.ass` (also `.ssa` or `.srt`). Chapters start at zero. The two optional Noto CJK subsets use the same filename followed by `.NotoSansCJKsc-Regular.otf` or `.NotoSansCJKsc-Bold.otf`. Iris keeps each track and its fonts together during playback and removes them on close. It does not search third-party subtitle sites.

For discs with several Chinese attachments, **自动匹配中文** keeps the main dialogue. Other available tracks such as **副音轨** are listed by name in **字幕**. Picking a track changes the subtitle only. Choose the corresponding audio separately under **音频**. The WebDAV adapter gives each alternate attachment and its fonts distinct names. Older clients keep seeing the primary attachment.

## Character commentary and remote control

Open **角色评论模式** for compatible discs. Select commentary audio and display commentary subtitles alongside the main dialogue. Adjust the size and position of each subtitle layer independently. The default styling keeps the original ASS colors.

With **适应** and **自动适配画幅** enabled, commentary uses the same automatic zoom and detection interval as regular playback. To check this, play a clip that switches between letterboxed and full-frame video. Turn commentary on and off, then reopen the title with commentary saved. Check that the picture follows each format change and both subtitle lines remain visible with dialogue at the bottom or top.

Tap the floating remote to open the disc controls. In landscape, the remote can dock in the side margins outside the movie. Controls near the camera move inward as the phone turns.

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

## Connection screen regression checks

- Select a third-party keyboard and focus the username and password in turn. Verify both retain the chosen input method, the password stays masked, and the eye toggles visibility without replacing the input field.
- Test **记住密码** with a disposable connection. Connect checked, relaunch and verify that dots appear without typing. Change the account or address and verify they disappear. Restore the account and verify reuse. Connect unchecked and verify browsing and playback in the current session. Relaunch and check that the password is required. Recheck, connect and verify persistence again.

- On an iPhone with no saved NAS, check the portrait layout. The three fields and **连接** share both edges. Focus the password field and verify that the keyboard leaves the connection button reachable.
- Open **连接设置**, select HTTPS, return, and paste a full HTTP URL. Verify the switch follows the URL. Toggle it again and check that the host, port and path stay unchanged.
- Sign in to a test share. Verify a landscape directory, return from its root to the portrait login form, then use the clock menu to select the saved connection. Cold launch with zero, one and multiple saved servers. All three must start on the same portrait form without connecting automatically.
- During playback, open the source panel, add a NAS and dismiss the panel. Playback should remain in landscape without restarting. Check both orientations on iPad.
