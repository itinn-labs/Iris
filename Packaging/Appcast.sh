#!/bin/bash
# Add one previously archived build and its release notes to a local staging feed.
set -euo pipefail
[[ $# == 4 ]] || { echo "Usage: bash Packaging/Appcast.sh stable|experimental Iris.zip notes.txt staging-directory" >&2; exit 2; }
channel=()
case "$1" in
    stable) ;;
    experimental) channel=(--channel experimental) ;;
    *) echo "Choose stable or experimental." >&2; exit 2 ;;
esac
root=$(cd "$(dirname "$0")/.." && pwd -P)
tools="$root/.build/artifacts/sparkle/Sparkle/bin"
if [[ ! -x "$tools/generate_appcast" ]]; then tools="$root/.build/package-arm64/artifacts/sparkle/Sparkle/bin"; fi
key=(--account eu.itinn.Iris.Charts)
if [[ -n ${SPARKLE_KEY_FILE:-} ]]; then key=(--ed-key-file "$SPARKLE_KEY_FILE"); fi
[[ -s "$2" && -s "$3" ]]
mkdir -p "$4"
out=$(cd "$4" && pwd -P)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ditto -x -k "$2" "$work"
app="$work/Iris.app"
info="$app/Contents/Info.plist"
codesign --verify --deep --strict --all-architectures "$app"
feed=$(plutil -extract SUFeedURL raw "$info")
build=$(plutil -extract CFBundleVersion raw "$info")
[[ "$feed" == */appcast.xml && "$build" =~ ^[0-9]+$ ]]
[[ $(plutil -extract SUPublicEDKey raw "$info") == "${IRIS_UPDATE_PUBLIC_KEY:?Supply the public key for this feed}" ]]
[[ $(plutil -extract CFBundleIdentifier raw "$info") == eu.itinn.Iris.Charts ]]
[[ ! -e "$out/Iris-$build.zip" ]] || { echo "Already staged build $build." >&2; exit 1; }
cp "$2" "$out/Iris-$build.zip"
cp "$3" "$out/Iris-$build.txt"
"$tools/generate_appcast" "${key[@]}" ${channel[@]+"${channel[@]}"} --maximum-deltas 0 --embed-release-notes \
    --download-url-prefix "${feed%appcast.xml}" "$out"
"$tools/sign_update" "${key[@]}" --verify "$out/appcast.xml"
