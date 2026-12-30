#!/bin/zsh
# Draws the screens of the app into a folder: tools/shots.sh FOLDER [en|fr]
set -e
out=${1:A} lang=${2:-en}
cd "${0:A:h}/.."
swift build --product panel-shots 2>&1 | grep -E "error|Build complete"
cp -R Resources/*.lproj .build/debug/
mkdir -p $out
.build/debug/panel-shots $out -AppleLanguages "($lang)"
