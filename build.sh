#!/bin/bash
# アプリをビルドして build/PicsRenga.app を作る
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
if ! swift build -c release > build/build.log 2>&1; then
    grep -E "error:|note:" build/build.log | cut -c1-300
    echo "ビルドに失敗しました。詳細: build/build.log"
    exit 1
fi
bin="$(swift build -c release --show-bin-path)"
"$bin/CoreChecks"
app="build/PicsRenga.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp Resources/Info.plist "$app/Contents/Info.plist"
# 起動中のアプリを壊さないよう、上書きせずに差し替える
rm -f "$app/Contents/MacOS/MacImageViewer"
cp "$bin/MacImageViewer" "$app/Contents/MacOS/MacImageViewer"
codesign --force --sign - "$app"
echo "できました: $PWD/$app"
