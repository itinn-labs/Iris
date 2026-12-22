# Building Iris for macOS

Follow the [prerequisites](../README.md#build-and-run) and [tests](../CONTRIBUTING.md). Run from the repository root.

- `./build.sh` builds an app for this Mac.
- `./build.sh --universal` builds both Apple silicon and Intel slices, checks executable paths and verifies the local signature.
- `./build.sh --development` uses the older development profile. It is intended for maintainers who already have that profile.

Each command prints a fresh path under `.build/distribution.*`. To start in Studio use `open /path/to/Iris.app --args --studio`. Quit any copy using the same profile first. The regular bundle identifier is `eu.itinn.Iris.Charts`. It keeps preferences, Keychain items and the Iris Paper journal separate from development. Both helpers, the GPL and the third-party notices are bundled.

Locally built copies are ad hoc signed. Distribution signing requires your own Apple credentials. Keep secrets and signing materials outside the repository. When distributing binaries, include the applicable notices and offer matching corresponding source under GPLv3, including the build and generation scripts and required dependency sources.
