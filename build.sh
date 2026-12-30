#!/bin/zsh
set -eu
cd "$(dirname "$0")"
dst="${1:-$PWD/build}/语音静音.app"
if [[ -e "$dst" || -L "$dst" ]];then echo "目标已有应用，请选择空目录。";exit 2;fi
tmp=$(mktemp -d "${TMPDIR:-/tmp}/VoiceDuck.XXXXXXXX")
bundle="$tmp/语音静音.app"
mkdir -p "$bundle/Contents/MacOS"
plutil -convert binary1 -o "$bundle/Contents/Info.plist" Info.plist
clang -target arm64-apple-macos26 -fobjc-arc -fblocks -O2 -Wall -Wextra -Werror -framework Foundation -framework CoreAudio main.m -o "$bundle/Contents/MacOS/VoiceDuck"
codesign --force --sign - --options runtime --timestamp=none "$bundle"
codesign --verify --strict "$bundle"
mkdir -p "$(dirname "$dst")"
mv "$bundle" "$dst"
rmdir "$tmp"
codesign --verify --strict "$dst"
