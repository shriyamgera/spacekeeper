#!/bin/zsh
# Builds SpaceSmith.app next to this script. Needs only Apple's Command Line Tools. Downloads nothing.
set -e
cd "${0:A:h}"
swift build -c release --product SpaceSmith --disable-automatic-resolution
app=SpaceSmith.app
rm -rf $app
mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp .build/release/SpaceSmith $app/Contents/MacOS/
[[ -f .build/AppIcon.icns ]] || { swift tools/icon.swift .build/AppIcon.iconset && iconutil -c icns .build/AppIcon.iconset -o .build/AppIcon.icns }
cp .build/AppIcon.icns $app/Contents/Resources/
cat > $app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.spacesmith</string>
<key>CFBundleName</key><string>SpaceSmith</string>
<key>CFBundleExecutable</key><string>SpaceSmith</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1.0</string>
<key>CFBundleVersion</key><string>8</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSDesktopFolderUsageDescription</key><string>To find large, old and duplicate files on your Desktop.</string>
<key>NSDocumentsFolderUsageDescription</key><string>To find large, old and duplicate files in Documents.</string>
<key>NSDownloadsFolderUsageDescription</key><string>To find large, old and duplicate files in Downloads.</string>
</dict></plist>
PLIST
codesign --force --sign - $app
echo "Built ${0:A:h}/$app"
