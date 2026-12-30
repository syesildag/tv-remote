#!/bin/zsh
# Runs all tests. Apple's command line tools hide their test library a little, hence the extra paths.
cd "${0:A:h}/.."
lib=$(xcode-select -p)/Library/Developer
extra=()
[[ -d $lib/Frameworks/Testing.framework ]] && extra=(-Xswiftc -F$lib/Frameworks -Xlinker -F$lib/Frameworks -Xlinker -rpath -Xlinker $lib/Frameworks)
exec swift test $extra "$@"
