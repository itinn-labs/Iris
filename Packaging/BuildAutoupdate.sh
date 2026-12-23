#!/bin/bash
# Sparkle 2.11.0 logs the stale-bookmark warning when isStale is false.
# Rebuild only this helper in the staging area. Never edit SwiftPM's checkout.
set -euo pipefail
checkout=$1
work=$2
framework=$3
sourceDir="$work/Sparkle"
mkdir "$sourceDir"
git -C "$checkout" archive HEAD | tar -xf - -C "$sourceDir"
installer="$sourceDir/Autoupdate/AppInstaller.m"
if [[ $(grep -Fc 'if (!isStale) {' "$installer") != 1 ]]; then
    echo "Review Sparkle's bookmark check and retire the workaround if fixed upstream." >&2
    exit 1
fi
sed -i '' 's/if (!isStale) {/if (isStale) {/' "$installer"

xcodebuild -quiet -project "$sourceDir/Sparkle.xcodeproj" -target Autoupdate \
    -configuration Release -sdk macosx ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
    CODE_SIGNING_ALLOWED=NO GCC_GENERATE_DEBUGGING_SYMBOLS=NO \
    SYMROOT="$work/products" OBJROOT="$work/objects" build
helper="$work/products/Release/Autoupdate"
architectures=" $(lipo -archs "$helper") "
[[ $architectures == *" arm64 "* && $architectures == *" x86_64 "* ]]
install -m 755 "$helper" "$framework/Versions/B/Autoupdate"
