# Iris for iOS

Requires iOS 17 or later. The interface is in Simplified Chinese.

## Install

Download the IPA from [GitHub Releases](https://github.com/Zichao-xu/Iris/releases?q=ios-v). Sign it with your own iOS signing identity before installing, or build it in Xcode.

## Play a disc

1. Tap **添加 NAS** (Add NAS). Enter the WebDAV address, including the scheme and port. Prefer HTTPS and a read-only account.
2. Open the folder containing `BDMV` and tap **播放蓝光原盘** (Play Blu-ray). You can also open an individual `.m2ts`, `.mts` or `.ts` file.
3. Tap menu items or use the directional controls. On discs with a pop-up menu, you can switch episodes during playback.

Use unencrypted media. The IPA does not include the optional BD-J runtime. Iris tries the main feature when a Java menu cannot run. The Mac external subtitle library is not included.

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
