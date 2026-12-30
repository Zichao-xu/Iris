# Iris for Android

[下载 Android 0.1.0](https://github.com/Zichao-xu/Iris/releases/tag/android-v0.1.0) · Android 8.0 及以上 · ARM 32 位和 64 位 · 简体中文界面

首版 APK 已签名。安装时如有提示，请允许当前下载工具安装应用。本次未做设备、播放或兼容性测试。

## 打开影片

- **本机**　点「打开本机文件夹」，用系统文件选择器授权读取包含 `BDMV` 的文件夹，或选择它的上级目录。
- **NAS**　填写 WebDAV 共享目录的完整地址，例如 `https://nas.example.com:5006/movies/`。支持匿名访问和 HTTP Basic 认证。建议使用 HTTPS 和只读账号。HTTP 会明文传输账号与密码。应用不将密码写入本地存储。
- 在含有 `BDMV` 的目录点「播放蓝光原盘」，也可以直接打开 `.m2ts`、`.mts` 或 `.ts`。服务器需要支持按字节范围读取。
- 轻触原盘菜单选项，或用方向键和确认键选择。点画面空白处或按遥控器菜单键可显示控制栏。横向滑动控制栏可选择音轨和字幕。返回后可在同一目录选片。

仅支持未加密媒体。使用原盘 HDMV 导航。需要 BD-J 的光盘会尝试直接播放正片。首版不支持 ISO、外挂字幕库、角色评论混音或进度续播。部分电视没有系统文件选择器，可使用 WebDAV。

## Build from source

Use JDK 17, Gradle 8.14.3, Android SDK 36, NDK 28.2.13676358, Meson, Ninja, curl and shasum. Set `ANDROID_HOME` to the SDK path. From this directory on macOS or Linux, run:

```sh
gradle assembleRelease
```

Gradle builds both ARM variants into a single unsigned APK under `build/outputs/apk/release/`. Sign the APK with your own Android keystore using `apksigner`. A different signing key cannot update an existing installation in place.

[build-disc.sh](build-disc.sh) verifies the VideoLAN source archive and builds libbluray with its bundled libudfread. It links them to [CIrisDisc](../Core/Sources/CIrisDisc/) and the Android adapter. To relink against a modified library, substitute your sources under `build/disc/libbluray-1.5.0/` after the initial build and run `gradle assembleRelease --rerun-tasks`. For LibVLC, replace the Maven dependency with a compatible AAR and rebuild. See [third-party notices](../THIRD_PARTY_NOTICES.md).
