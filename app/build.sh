#!/bin/zsh
# Build "Scale Log.app" (Apple silicon + Intel, macOS 14+) and install it to ~/Applications.
# Needs the Xcode Command Line Tools: xcode-select --install
#   ./app/build.sh               build and install to ~/Applications
#   ./app/build.sh --no-install  only build app/build/Scale Log.app (used by the Homebrew formula)
#   ARCHS=arm64 ./app/build.sh   build for one architecture only
set -euo pipefail
VERSION=1.4.0
ARCHS=(${=ARCHS:-arm64 x86_64})
cd "$(dirname "$0")"
APP="build/Scale Log.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# one binary for Apple silicon and Intel Macs
for arch in $ARCHS; do
  swiftc -O -swift-version 5 -target $arch-apple-macos14 main.swift -o build/ScaleLog-$arch
done
lipo -create build/ScaleLog-*(N) -output "$APP/Contents/MacOS/ScaleLog"
rm build/ScaleLog-*(N)
cp dashboard_template.html AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
 <key>CFBundleName</key><string>Scale Log</string>
 <key>CFBundleDisplayName</key><string>Scale Log</string>
 <key>CFBundleIdentifier</key><string>io.github.timu.scalelog</string>
 <key>CFBundleExecutable</key><string>ScaleLog</string>
 <key>CFBundleIconFile</key><string>AppIcon</string>
 <key>CFBundlePackageType</key><string>APPL</string>
 <key>CFBundleShortVersionString</key><string>VERSION</string>
 <key>CFBundleVersion</key><string>1</string>
 <key>LSMinimumSystemVersion</key><string>14.0</string>
 <key>LSUIElement</key><true/>
 <key>NSBluetoothAlwaysUsageDescription</key>
 <string>Scale Log listens for your Mi Body Composition Scale's weigh-in broadcasts.</string>
</dict></plist>
EOF
sed -i '' "s/>VERSION</>$VERSION</" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
[[ "${1:-}" == "--no-install" ]] && { echo "built app/$APP"; exit 0 }
mkdir -p ~/Applications
rm -rf ~/Applications/"Scale Log.app"
cp -R "$APP" ~/Applications/
echo "installed ~/Applications/Scale Log.app"
