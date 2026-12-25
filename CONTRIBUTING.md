# Contributing

Issues and pull requests are welcome.

Before submitting a change:

1. Follow the [Mac build instructions](docs/macos.md#build-from-source) to set up dependencies and build Iris.
2. Run `swift test`.

Do not commit disc images, decrypted media, subtitles, MakeMKV components,
VLC binaries, build products, or personally identifying paths. Integration
tests that need a physical disc must use environment variables and skip cleanly
when the requested fixture is unavailable.

## iOS releases

Use consecutive integer tags and matching release titles (`v2`, `v3`, `v4`, …). Publish each as a stable GitHub release with an unsigned `Iris-iOS-vN.ipa` and `SHA256SUMS`. Set the iOS marketing version to `N.0.0` and increment the internal build number independently. Update the iOS links in all three READMEs and the iOS guide. Keep Mac downloads linked to the release that contains the Mac package.
