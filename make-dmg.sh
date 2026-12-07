#!/bin/zsh
# Builds the app, then packs it into a .dmg with a shortcut to Applications, for a GitHub release.
set -e
cd "${0:A:h}"
./build-app.sh
app=(*.app(N))
[[ ${#app} == 1 ]] || { echo "Expected one .app here, found ${#app}"; exit 1 }
plist=$app/Contents/Info.plist
name=$(/usr/libexec/PlistBuddy -c 'Print CFBundleName' $plist)
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' $plist)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto $app "$stage/$app"
ln -s /Applications "$stage/Applications"
dmg=$name-$version.dmg
rm -f $dmg
hdiutil create -quiet -volname "$name $version" -srcfolder "$stage" -format UDZO -ov $dmg
echo "Made ${0:A:h}/$dmg"
shasum -a 256 $dmg
