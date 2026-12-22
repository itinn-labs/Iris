#!/bin/bash
set -euo pipefail
app=$1
shift
sign=(codesign --force "$@")
framework="$app/Contents/Frameworks/Sparkle.framework"
parts="$framework/Versions/B"
"${sign[@]}" "$parts/XPCServices/Installer.xpc"
"${sign[@]}" --preserve-metadata=entitlements "$parts/XPCServices/Downloader.xpc"
"${sign[@]}" "$parts/Autoupdate"
"${sign[@]}" "$parts/Updater.app"
"${sign[@]}" "$framework"
"${sign[@]}" "$app/Contents/MacOS/iris-ib"
"${sign[@]}" "$app/Contents/MacOS/iris-ib-paper"
"${sign[@]}" "$app"
