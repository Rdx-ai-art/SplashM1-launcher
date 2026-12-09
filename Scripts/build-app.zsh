#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
icon='Sources/SplashLauncher/Resources/Splash.icns'
mark='Sources/SplashLauncher/SplashMark.swift'
# Regenerate the icon when it is missing or the shared mark has changed.
if [[ ! -s "$icon" || "$mark" -nt "$icon" || Scripts/make-icon/main.swift -nt "$icon" ]]; then
  mkdir -p Sources/SplashLauncher/Resources .build
  swiftc -O Scripts/make-icon/main.swift "$mark" -o .build/make-icon
  .build/make-icon
  iconutil -c icns .build/Splash.iconset -o "$icon"
fi
swift build -c release --product SplashLauncher
app='dist/Splash Launcher.app'
# Release builds pass the version from the git tag. Local builds default to the
# latest git tag (leading "v" stripped) so the installed app reports a version at
# least equal to the newest public release — otherwise the in-app update checker
# (which compares against GitHub releases) would permanently claim an update.
if [[ -n "${SPLASH_LAUNCHER_VERSION:-}" ]]; then
  version="$SPLASH_LAUNCHER_VERSION"
else
  latest_tag="$(git describe --tags --abbrev=0 2>/dev/null)"
  version="${latest_tag#v}"
  [[ -n "$version" ]] || version="0.1.0"
fi
build="${SPLASH_LAUNCHER_BUILD:-1}"
[[ "$version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' && "$build" =~ '^[0-9]+$' ]] || { print -u2 "Invalid version or build number."; exit 1; }
# Start from an empty bundle so files from earlier builds can't linger in the app.
rm -rf -- "dist/Splash Launcher.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Sources/SplashLauncher/Resources/Splash.icns "$app/Contents/Resources/Splash.icns"
cp .build/release/SplashLauncher "$app/Contents/MacOS/SplashLauncher"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>SplashLauncher</string>
  <key>CFBundleIdentifier</key><string>io.github.alphaexposure.SplashLauncher</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleIconFile</key><string>Splash.icns</string>
  <key>CFBundleName</key><string>Splash Launcher</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
test -s "$app/Contents/Resources/Splash.icns"
# Refresh the bundle date so macOS notices resources changed during an in-place build.
touch "$app"
codesign --force --sign - "$app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$PWD/$app"
print -r -- "$PWD/$app"
