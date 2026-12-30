#!/bin/zsh
# Makes dist/Salon Remote.app and dist/salon-remote-VERSION.dmg, for Apple and Intel Macs. Needs only Apple's command line tools.
set -e
cd "${0:A:h}/.."
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)

mkdir -p .build # Not there yet in a fresh copy.
# Both processors at the same time, each in its own folder.
build() {
    swift build -c release --product SalonRemote --triple $1-apple-macosx14.0 --scratch-path .build/$1 > .build/$1.log 2>&1 || { cat .build/$1.log; return 1 }
}
build arm64 & first=$!
build x86_64 & second=$!
# On two lines, because "&&" would hide a failure of the first one from "set -e".
wait $first
wait $second

app=".build/app/Salon Remote.app"
rm -rf .build/app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create .build/{arm64,x86_64}/release/SalonRemote -output "$app/Contents/MacOS/Salon Remote"
strip -x "$app/Contents/MacOS/Salon Remote"
cp Resources/Info.plist "$app/Contents/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
swift tools/icon.swift .build/AppIcon.iconset
iconutil -c icns .build/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
# Without a paid Apple developer account the app can only be signed "ad hoc". See the README.
codesign --force --options runtime --sign "${SIGN_AS:--}" "$app"
codesign --verify --strict "$app"

mkdir -p dist
ln -s /Applications .build/app/Applications
dmg=dist/salon-remote-$version.dmg
hdiutil create -quiet -ov -volname "Salon Remote" -srcfolder .build/app -format UDZO -fs HFS+ $dmg
rm .build/app/Applications
rm -rf "dist/Salon Remote.app"
ditto "$app" "dist/Salon Remote.app"
ls -lh $dmg | awk '{print $9, $5}'
shasum -a 256 $dmg
