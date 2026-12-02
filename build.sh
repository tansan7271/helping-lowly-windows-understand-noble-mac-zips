#!/bin/zsh
# Builds the app with plain swiftc (Command Line Tools are enough; Xcode is not needed).
# It is a universal app: it runs on both Apple Silicon and Intel Macs.
#   ./build.sh          build into build/
#   ./build.sh install  build, move it to /Applications, and open it once (this registers the Finder menu item)
#   ./build.sh release  build and pack build/<name>.zip for a GitHub release
set -euo pipefail
cd "$(dirname "$0")"

NAME="helping-lowly-windows-understand-noble-mac-zips"
APP="build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" build/obj
cp Info.plist "$APP/Contents/Info.plist"

for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 -target "$arch-apple-macos13.0" -o "build/obj/$arch" Sources/*.swift
done
lipo -create -output "$APP/Contents/MacOS/$NAME" build/obj/arm64 build/obj/x86_64
rm -rf build/obj

# Ad hoc signature. The app asks for no permissions, so a stable signature is not needed.
codesign --force --sign - "$APP"
echo "✅ $APP"

if [[ "${1:-}" == "install" ]]; then
    DEST="/Applications/$NAME.app"
    pkill -x "$NAME" 2>/dev/null && sleep 0.5 || true
    rm -rf "$DEST"
    mv "$APP" "$DEST"
    open "$DEST"
    echo "✅ Installed: $DEST"
fi

if [[ "${1:-}" == "release" ]]; then
    # ditto keeps the app bundle intact (this is for Macs, so a Mac-style zip is right here)
    rm -f "build/$NAME.zip"
    ditto -c -k --keepParent "$APP" "build/$NAME.zip"
    echo "✅ build/$NAME.zip"
fi
