# Iris for Android and Android TV

[下载 Android 0.2.0（APK）](https://github.com/Zichao-xu/Iris/releases/download/android-v0.2.0/Iris-Android-v0.2.0.apk) · [校验值](https://github.com/Zichao-xu/Iris/releases/download/android-v0.2.0/SHA256SUMS)

支持搭载 Android 8.0 或更高版本的 ARM 32 位和 64 位设备。手机、Android TV 和 Google TV 使用同一个简体中文安装包，沿用 0.1.x 的签名。本次发布未做界面对照、设备或播放测试。

## 连接和选片

1. 输入 WebDAV 地址和端口，或粘贴完整网址，例如 `https://nas.example.com:5006/movies/`。支持匿名访问和 HTTP Basic 认证。建议使用 HTTPS 和只读账号。HTTP 会明文传输账号和密码。服务器须支持按字节范围读取。
2. 「记住密码」默认勾选。连接成功后，密码由 Android Keystore 管理的密钥加密保存在本机。再次打开会尝试自动连接。取消勾选并成功连接会移除已存密码。本次运行仍可使用。地址旁的时钟可选择或忘记连接。
3. 选择含有 `BDMV` 的文件夹并打开「播放蓝光原盘」，也可以播放 `.m2ts`、`.mts` 或 `.ts` 文件。支持未加密媒体和原盘 HDMV 菜单。需要 BD-J 的光盘会尝试直接播放正片。不支持 ISO。
4. 手机也可从首页右上角「连接设置」打开本机文件夹。电视如有系统文件选择器，首页会提供该入口。

## 手机播放

- 首页竖屏，片源和播放页默认横屏。播放时轻点画面显示控制栏。左上返回登录页，右上「…」打开设置。「片源」可以边播边选，关闭面板继续观看。「返回目录」回到开播位置。
- 双击左右两侧快退或快进，双击中间暂停或继续。按住画面临时倍速，双指缩放。横向拖动定位，左侧上下调亮度，右侧上下调音量。右侧锁键可防止误触。
- 点击悬浮方向键可操作菜单。拖到屏幕两侧停靠，长按打开快捷设置。画幅设为「适应」时可以识别黑边。菜单显示时恢复完整画面。
- 「音频」和「字幕」面板可选择轨道、调整同步和添加字幕。手机和 NAS 支持 ASS、SSA、SRT，单份上限 5 MiB。添加的副本存在本机。在线搜索只在点击搜索后请求 Anime Tosho，请勿在搜索框中填写服务器地址和账号。
- 与 iOS 使用同一套 [Seikou 字幕目录约定](../iOS/README.md#chinese-subtitles)。当前播放列表有评论或副音轨附件时可打开「角色评论模式」，调整正片与评论两套字幕及其位置。同步的双声道 LPCM 音轨可以混入背景声。普通副字幕支持外挂文字搭配内嵌字幕。播放原盘时可以选择第二条 HDMV 图形字幕，直接播放单个视频文件时仅使用一条内嵌字幕。
- 系统投屏入口由 Android 提供。DLNA 支持单文件和可定位至单片段的原盘标题。输入电视局域网地址查找设备，确认后从头投送整个文件。关闭投屏面板会停止转发。画质切换和拖动缩略图依赖设备的媒体读取能力。

## 使用电视遥控器

| 场景 | 操作 |
| --- | --- |
| 选片 | 方向键移动高亮，确认键打开，返回键回到上一级 |
| 原盘菜单 | 方向键选择，短按确认键进入，长按确认键调出播放控制栏 |
| 正片 | 确认键调出控制栏，左右键按设置的时长快退或快进，默认 10 秒 |
| 控制栏 | 方向键选择播放、音频、字幕或「…」中的菜单和片源，确认键执行 |
| 返回 | 先收起面板或控制栏，全屏时退出播放，回到原目录 |

## Build from source

Use JDK 17, Gradle 8.14.3, Android SDK 36, NDK 28.2.13676358, Meson, Ninja, curl and shasum. Set `ANDROID_HOME` to the SDK path. From this directory on macOS or Linux, run:

```sh
gradle assembleRelease
```

Gradle builds both ARM variants into a single unsigned APK under `build/outputs/apk/release/`. Sign the APK with your own Android keystore using `apksigner`. A different signing key cannot update an existing installation in place.

[build-disc.sh](build-disc.sh) verifies the VideoLAN source archive and builds libbluray with its bundled libudfread. It links them to [CIrisDisc](../Core/Sources/CIrisDisc/) and the Android adapter. To relink against a modified library, substitute your sources under `build/disc/libbluray-1.5.0/` after the initial build and run `gradle assembleRelease --rerun-tasks`. For LibVLC, replace the Maven dependency with a compatible AAR and rebuild. See [third-party notices](../THIRD_PARTY_NOTICES.md).

The Android build reuses the iPhone font assets and the shared DualASS layout script. Pair styling runs locally in Android System WebView with network, content and file access disabled. If the device has no WebView, Iris falls back to the primary subtitle. The native adapter links the LibVLC AAR's libass symbols against the project's pinned public headers. The disc reader uses the matching libbluray graphics controller for a second HDMV presentation graphics track.
