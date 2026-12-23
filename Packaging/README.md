# Building Iris for macOS

Follow the [prerequisites](../README.md#build-and-run) and [tests](../CONTRIBUTING.md). Run from the repository root.

- `./build.sh` builds an app for this Mac.
- `./build.sh --universal` builds both Apple silicon and Intel slices, checks executable paths and verifies the local signature.
- `./build.sh --development` uses the older development profile. It is intended for maintainers who already have that profile.

Each command prints a fresh path under `.build/distribution.*`. To start in Studio use `open /path/to/Iris.app --args --studio`. Quit any copy using the same profile first. The regular bundle identifier is `eu.itinn.Iris.Charts`. It keeps preferences, Keychain items and the Iris Paper journal separate from development. Both helpers, the GPL and the third-party notices are bundled.

Locally built copies are ad hoc signed. Distribution signing requires your own Apple credentials. Keep secrets and signing materials outside the repository. When distributing binaries, include the applicable notices and offer matching corresponding source under GPLv3, including the build and generation scripts and required dependency sources.

## Signed Sparkle updates

When an update feed is configured, [BuildAutoupdate.sh](BuildAutoupdate.sh) rebuilds the universal Autoupdate helper from a temporary copy of the SwiftPM checkout before signing. It corrects [Sparkle 2.11.0’s inverted bookmark warning](https://github.com/sparkle-project/Sparkle/blob/2.11.0/Autoupdate/AppInstaller.m#L545-L547). The archive, path and signature checks are unchanged. Remove the workaround once the pinned framework includes the correction. The helper inside the currently installed app handles each update, so the first upgrade from an older app may still log the warning.

SwiftPM pins Sparkle. The build bundles the framework, nested services and license. Use the same public key and feed URL across releases. Without both settings, an ordinary source build uses manual release-page checks. Never ship a local test key or use it for production.

For a new product feed, use Sparkle’s `generate_keys --account eu.itinn.Iris.Charts` once and back up the signing key securely. Use the tools in `.build/artifacts/sparkle/Sparkle/bin` after resolving the package. Keep signing keys outside the repository. Set `IRIS_UPDATE_PUBLIC_KEY` to the public value and `IRIS_UPDATE_FEED` to an HTTPS URL ending in `/appcast.xml` before building. For isolated tests use a separate key, set `SPARKLE_KEY_FILE` for the feed tool and use `http://127.0.0.1:PORT/appcast.xml`. Serve only the staging files on loopback.

Use a strictly increasing CFBundleVersion across both channels. After preparing the final signed ZIP, stage one release at a time with the original archive and plain-text notes.

```sh
bash Packaging/Appcast.sh stable /path/to/Iris.zip /path/to/notes.txt /path/to/feed
bash Packaging/Appcast.sh experimental /path/to/newer.zip /path/to/preview.txt /path/to/feed
```

Keep earlier archives, notes and the signed appcast together between runs. The stable item uses Sparkle’s default channel. Previews add an experimental channel tag. Verify the signed feed and both channel choices with a disposable copy. The scripts do not upload the feed. A future release needs the matching archives, source and notices available before the signed appcast is published.
