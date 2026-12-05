#!/bin/sh
# Builds the app (and dmktool) with the Command Line Tools - no Xcode needed.
#
#   Scripts/make-app.sh            -> dist/TRSDisk80.app, dist/dmktool
#   Scripts/make-app.sh --install  -> also copies the app to ~/Applications
#
# On the trsdisk80 branch the app is TRSDisk80 (MyDOS/80 MNFS, test
# version), with its own bundle identifier, next to TRSDisk.
set -e
cd "$(dirname "$0")/.."
NAME=$(/usr/libexec/PlistBuddy -c "Print CFBundleName" Scripts/Info.plist)

# Keep the build products out of iCloud Drive
BUILD="$HOME/Library/Caches/TRSDisk-build"

# The macOS 27 SDK makes SwiftUI's @State a macro whose plugin only ships with
# Xcode; with just the Command Line Tools, build against the macOS 26 SDK.
if [ -z "$SDKROOT" ] && ! xcode-select -p | grep -q Xcode.app; then
    for sdk in /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk; do
        [ -d "$sdk" ] && SDKROOT="$sdk"
    done
    export SDKROOT
fi

swift build -c release --scratch-path "$BUILD" --product TRSDisk
swift build -c release --scratch-path "$BUILD" --product dmktool
# dmkfs needs FUSE-T (https://www.fuse-t.org)
FUSE=no
if [ -f /usr/local/lib/libfuse-t.dylib ]; then
    swift build -c release --scratch-path "$BUILD" --product dmkfs
    FUSE=yes
fi
BIN="$(swift build -c release --scratch-path "$BUILD" --show-bin-path)"

# Assemble and sign outside iCloud Drive: its extended attributes make
# codesign refuse the bundle
APP="$BUILD/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/TRSDisk" "$APP/Contents/MacOS/TRSDisk"
cp Scripts/Info.plist "$APP/Contents/Info.plist"

ICONSET="$BUILD/AppIcon.iconset"
swift Scripts/make-icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

xattr -cr "$APP"
codesign --force --sign - "$APP"
codesign --verify "$APP"

mkdir -p dist
rm -rf "dist/$NAME.app"
ditto --norsrc --noextattr "$APP" "dist/$NAME.app"
cp "$BIN/dmktool" dist/dmktool
echo "built dist/$NAME.app and dist/dmktool"
if [ $FUSE = yes ]; then
    cp "$BIN/dmkfs" dist/dmkfs
    echo "built dist/dmkfs"
else
    echo "FUSE-T is not installed: skipped dmkfs"
fi

if [ "$1" = "--install" ]; then
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/$NAME.app"
    ditto "$APP" "$HOME/Applications/$NAME.app"
    echo "installed in ~/Applications"
fi
