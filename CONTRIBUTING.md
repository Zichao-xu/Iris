# Contributing

Issues and pull requests are welcome.

Before submitting a change:

1. Follow the [Mac build instructions](docs/macos.md#build-from-source) to set up dependencies and build Iris.
2. Run `swift test`.

Do not commit disc images, decrypted media, subtitles, MakeMKV components,
VLC binaries, build products, or personally identifying paths. Integration
tests that need a physical disc must use environment variables and skip cleanly
when the requested fixture is unavailable.
