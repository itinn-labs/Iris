#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
work=$(mktemp -d "$PWD/.build/package.XXXXXX")
trap 'rm -rf "$work"' EXIT
programs=(Iris iris-ib iris-ib-paper)
output=$(mktemp -d "$PWD/.build/distribution.XXXXXX")
case "${1:-}" in
    ""|--development) archs=("$(uname -m)") ;;
    --universal) archs=(arm64 x86_64) ;;
    *) echo "Usage: ./build.sh [--universal|--development]" >&2; exit 2 ;;
esac
Bridge/prepare.sh
app="$work/Iris.app"
bin="$app/Contents/MacOS"
resources="$app/Contents/Resources"
mkdir -p "$bin" "$resources" "$work/Iris.iconset"
cp Packaging/Info.plist "$app/Contents/"
cp LICENSE.txt "$resources/"
if [[ -n ${IRIS_UPDATE_FEED:-} || -n ${IRIS_UPDATE_PUBLIC_KEY:-} ]]; then
    case "${IRIS_UPDATE_FEED:?Set a signed appcast URL}" in
        https://*|http://127.0.0.1:*/appcast.xml) ;;
        *) echo "Use HTTPS or a local test feed on 127.0.0.1." >&2; exit 1 ;;
    esac
    [[ $(printf %s "${IRIS_UPDATE_PUBLIC_KEY:?Set the Sparkle public key}" | base64 -D | wc -c) -eq 32 ]]
    plutil -insert SUFeedURL -string "$IRIS_UPDATE_FEED" "$app/Contents/Info.plist"
    plutil -insert SUPublicEDKey -string "$IRIS_UPDATE_PUBLIC_KEY" "$app/Contents/Info.plist"
fi
if [[ ${1:-} == --development ]]; then
    plutil -replace CFBundleIdentifier -string eu.itinn.Iris "$app/Contents/Info.plist"
fi
for arch in "${archs[@]}"; do
    thin="$work/$arch"
    mkdir "$thin"
    args=(-c release)
    if [[ ${#archs[@]} -gt 1 ]]; then
        args+=(--arch "$arch" --scratch-path ".build/package-$arch")
    fi
    swift build "${args[@]}" -Xlinker -rpath -Xlinker @executable_path/../Frameworks
    cp "$(swift build "${args[@]}" --show-bin-path)/Iris" "$thin/Iris"
    (
        cd Bridge
        export GOOS=darwin GOARCH="${arch/x86_64/amd64}" CGO_ENABLED=0
        go build -mod=vendor -buildvcs=false -trimpath -ldflags="-s -w" -o "$thin/iris-ib" .
        go build -mod=vendor -buildvcs=false -tags paper -trimpath -ldflags="-s -w" -o "$thin/iris-ib-paper" .
        bash ../Packaging/Notices.sh "$thin/iris-ib" "$thin/iris-ib-paper" > "$thin/notices"
    )
    if [[ -e "$resources/ThirdPartyNotices.txt" ]]; then
        cmp "$thin/notices" "$resources/ThirdPartyNotices.txt"
    else
        cp "$thin/notices" "$resources/ThirdPartyNotices.txt"
    fi
done
packages=.build
if [[ ${#archs[@]} -gt 1 ]]; then packages=.build/package-arm64; fi
sparkle="$packages/artifacts/sparkle/Sparkle"
framework="$app/Contents/Frameworks/Sparkle.framework"
ditto "$sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$framework"
if [[ -n ${IRIS_UPDATE_FEED:-} ]]; then
    bash Packaging/BuildAutoupdate.sh "$packages/checkouts/Sparkle" "$work" "$framework"
fi
printf '\nSparkle\n\n' >> "$resources/ThirdPartyNotices.txt"
cat "$sparkle/LICENSE" >> "$resources/ThirdPartyNotices.txt"
for name in "${programs[@]}"; do
    if [[ ${#archs[@]} -gt 1 ]]; then
        lipo -create "$work"/*/"$name" -output "$bin/$name"
    else
        cp "$thin/$name" "$bin/$name"
    fi
    built=" $(lipo -archs "$bin/$name") "
    for arch in "${archs[@]}"; do [[ $built == *" $arch "* ]] || exit 1; done
done
if [[ ${#archs[@]} -gt 1 ]]; then
    # Swift's linker debug map includes absolute paths to the build machine's object files.
    strip -S -x "$bin/Iris"
    if LC_ALL=C grep -aFq -e "$HOME/" -e "$PWD/" "$bin"/*; then
        echo "Local paths found in packaged executables." >&2
        exit 1
    fi
fi
swift Packaging/Icon.swift "$work/Iris.iconset"
iconutil -c icns "$work/Iris.iconset" -o "$resources/Iris.icns"
bash Packaging/Sign.sh "$app" --sign -
# The release CLI uses umask 077. Only the finished app is shared in /Applications.
chmod -R a+rX,go-w "$app"
codesign --verify --deep --strict --all-architectures "$app"
mv "$app" "$output/"
echo "$output/Iris.app"
