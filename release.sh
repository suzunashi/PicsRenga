#!/bin/bash
# 配布用のアプリを作り、dist/PicsRenga-<版>.zip にまとめる。
# Apple シリコンと Intel の両方で動くようにし、ビルドした人のフォルダ名を残さない。
set -euo pipefail
cd "$(dirname "$0")"
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
min="$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)"
mkdir -p build dist

build() { # 種類ごとに別の場所へビルドする
    swift build -c release -j 4 --triple "$1-apple-macosx$min" --scratch-path ".build/release-$1" \
        -Xswiftc -file-prefix-map -Xswiftc "$PWD=." > "build/release-$1.log" 2>&1
}
build arm64 & a=$!
build x86_64 & b=$!
failed=0
wait $a || { echo "ビルドに失敗しました。詳細: build/release-arm64.log"; failed=1; }
wait $b || { echo "ビルドに失敗しました。詳細: build/release-x86_64.log"; failed=1; }
[ $failed = 0 ] || exit 1

bins=()
for arch in arm64 x86_64; do
    dir="$(swift build -c release --triple "$arch-apple-macosx$min" --scratch-path ".build/release-$arch" --show-bin-path)"
    if [ "$arch" = "$(uname -m)" ]; then "$dir/CoreChecks"; fi
    bins+=("$dir/MacImageViewer")
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
app="$work/PicsRenga.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
lipo -create "${bins[@]}" -output "$app/Contents/MacOS/MacImageViewer"
strip -S -x "$app/Contents/MacOS/MacImageViewer"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"

if grep -raqF -e "$HOME" -e "$PWD" -e "/Users/" "$app"; then
    echo "アプリの中に、このMacのフォルダ名が残っています。zipは作りません。"
    exit 1
fi
zip="dist/PicsRenga-$version.zip"
rm -f "$zip"
ditto -c -k --norsrc --noextattr --noacl --keepParent "$app" "$zip"
echo "できました: $PWD/$zip"
shasum -a 256 "$zip"
