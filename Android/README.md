# Iris for Android TV

[下载 Android TV 0.1.1（APK）](https://github.com/Zichao-xu/Iris/releases/download/android-v0.1.1/Iris-Android-TV-v0.1.1.apk) · [校验值](https://github.com/Zichao-xu/Iris/releases/download/android-v0.1.1/SHA256SUMS)

适用 Android TV 和 Google TV，要求 Android 8.0 以上（含 8.0），支持 ARM 32 位和 64 位。界面为简体中文。同一安装包在电视上使用横屏双栏布局，在手机上保留触控界面。

将 APK 复制到电视或机顶盒，通过文件管理器打开并安装。首次安装时可能需要允许该文件管理器安装应用。新版与 0.1.0 使用同一签名，可直接覆盖安装。安装后在电视的应用列表中打开 Iris。本次发布未做实机和播放测试。

## 使用遥控器

| 场景 | 操作 |
| --- | --- |
| 选片 | 方向键移动高亮，确认键打开，返回键回到上一级 |
| 原盘菜单 | 方向键选择，短按确认键进入，长按确认键调出播放控制栏 |
| 正片 | 确认键调出控制栏，左右键后退或前进 10 秒 |
| 控制栏 | 方向键移动到播放、菜单、音轨、字幕等选项，按确认键执行 |
| 返回 | 控制栏打开时先收起，画面全屏时退出播放，回到原目录 |

## 打开影片

- **本机**　选择「打开本机文件夹」，用系统文件选择器授权读取包含 `BDMV` 的文件夹，或选择它的上级目录。
- **NAS**　填写 WebDAV 共享目录的完整地址，例如 `https://nas.example.com:5006/movies/`。支持匿名访问和 HTTP Basic 认证。建议使用 HTTPS 和只读账号。HTTP 会明文传输账号与密码。应用不将密码写入本地存储。
- 在含有 `BDMV` 的目录选择「播放蓝光原盘」，也可以直接打开 `.m2ts`、`.mts` 或 `.ts`。服务器需要支持按字节范围读取。
- 有菜单键的遥控器也可按菜单键切换控制栏。手机上可轻触原盘菜单，点画面空白处显示控制栏。

仅支持未加密媒体。使用原盘 HDMV 导航。需要 BD-J 的光盘会尝试直接播放正片。当前不支持 ISO、外挂字幕库、角色评论混音或进度续播。部分电视没有系统文件选择器，可使用 WebDAV。

## Build from source

Use JDK 17, Gradle 8.14.3, Android SDK 36, NDK 28.2.13676358, Meson, Ninja, curl and shasum. Set `ANDROID_HOME` to the SDK path. From this directory on macOS or Linux, run:

```sh
gradle assembleRelease
```

Gradle builds both ARM variants into a single unsigned APK under `build/outputs/apk/release/`. Sign the APK with your own Android keystore using `apksigner`. A different signing key cannot update an existing installation in place.

[build-disc.sh](build-disc.sh) verifies the VideoLAN source archive and builds libbluray with its bundled libudfread. It links them to [CIrisDisc](../Core/Sources/CIrisDisc/) and the Android adapter. To relink against a modified library, substitute your sources under `build/disc/libbluray-1.5.0/` after the initial build and run `gradle assembleRelease --rerun-tasks`. For LibVLC, replace the Maven dependency with a compatible AAR and rebuild. See [third-party notices](../THIRD_PARTY_NOTICES.md).
