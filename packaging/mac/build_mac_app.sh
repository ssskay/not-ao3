#!/bin/bash
# Build, sign and notarize "Not AO3.app" and its DMG.
#
#   packaging/mac/build_mac_app.sh            # build + sign + notarize (if the AC_NOTARY login works)
#   NOTARIZE=0 packaging/mac/build_mac_app.sh # build + sign only, for testing
#
# Output: packaging/build/Not AO3.app and packaging/build/Not-AO3-<version>-macOS.dmg
# Log:    packaging/build/build.log
# The app carries its own Python (python-build-standalone via uv, arm64 + x86_64) with markdown and pypdf,
# so people don't need Python installed. Signing: Developer ID Sara Kay (AH785WYH3F), keychain profile AC_NOTARY.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
BUILD="$REPO/packaging/build"
APP="$BUILD/Not AO3.app"
IDENTITY="${NOTAO3_SIGN_IDENTITY:-Developer ID Application: Sara Kay (AH785WYH3F)}"
PROFILE="${NOTAO3_NOTARY_PROFILE:-AC_NOTARY}"
PYVER="${NOTAO3_PYTHON:-3.13}"
NOTARIZE="${NOTARIZE:-1}"
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:/Library/Frameworks/Python.framework/Versions/3.12/bin:$PATH"

mkdir -p "$BUILD"
export PYTHONDONTWRITEBYTECODE=1   # no .pyc files written into the app while building
LOG="$BUILD/build.log"
exec > >(tee -a "$LOG") 2>&1
step() { echo; echo "$(date '+%F %T') == $*"; }

VERSION=$(grep -m1 '^VERSION = ' "$REPO/notao3.py" | sed 's/VERSION = "\(.*\)"/\1/')
BUILDNO=$(date +%Y%m%d%H%M)
DMG="$BUILD/Not-AO3-$VERSION-macOS.dmg"
step "Not AO3 $VERSION (build $BUILDNO)"

# Releases are built with stable Xcode: a beta toolchain once shipped a crashing build of another app.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
if xcrun swiftc --version 2>&1 | grep -qi beta || [[ "$DEVELOPER_DIR" == *beta* ]]; then
  echo "refusing to build with a beta toolchain ($DEVELOPER_DIR)"; exit 1
fi
xcrun swiftc --version 2>&1 | head -1

step "Python $PYVER runtimes (arm64 + x86_64)"
PYS="$BUILD/pythons"
export UV_PYTHON_INSTALL_DIR="$PYS"
uv python install "cpython-$PYVER-macos-aarch64-none" "cpython-$PYVER-macos-x86_64-none"
PY_ARM=$(ls -d "$PYS"/cpython-$PYVER*-macos-aarch64-none | sort -V | tail -1)
PY_X86=$(ls -d "$PYS"/cpython-$PYVER*-macos-x86_64-none | sort -V | tail -1)
echo "arm64:  $PY_ARM"; echo "x86_64: $PY_X86"

step "Assembling the app"
rm -rf "$APP"
RES="$APP/Contents/Resources"
mkdir -p "$APP/Contents/MacOS" "$RES"
copy_python() {   # src dest
  rsync -a --delete \
    --exclude 'test/' --exclude 'tests/' --exclude 'idlelib/' --exclude 'tkinter/' --exclude 'turtledemo/' \
    --exclude 'ensurepip/' --exclude 'lib2to3/' --exclude '__pycache__/' --exclude 'config-*-darwin/' \
    --exclude 'lib-dynload/_tkinter*' --exclude 'lib/tcl*' --exclude 'lib/tk*' --exclude 'lib/itcl*' \
    --exclude 'lib/thread*' --exclude 'include/' --exclude 'share/' --exclude 'lib/pkgconfig/' \
    --exclude 'site-packages/pip*' --exclude 'bin/idle*' --exclude 'bin/pip*' --exclude 'bin/pydoc*' \
    --exclude 'bin/*-config' --exclude '*.a' \
    "$1/" "$2/"
}
copy_python "$PY_ARM" "$RES/python-arm64"
copy_python "$PY_X86" "$RES/python-x86_64"
"$RES/python-arm64/bin/python3" -c "import sys, ssl, sqlite3, zipfile, xml.etree.ElementTree; print('python ok', sys.version.split()[0])"

step "markdown + pypdf"
uv pip install --quiet --python "$PY_ARM/bin/python3" --target "$RES/site-packages" -r "$REPO/requirements.txt"
find "$RES/site-packages" -name '*.so' -print | grep . && { echo "unexpected compiled module in site-packages"; exit 1; } || true
ls "$RES/site-packages"

step "notao3"
mkdir -p "$RES/notao3"
rsync -a --exclude '.DS_Store' --exclude '__pycache__/' --exclude '.clean/' \
  "$REPO/notao3.py" "$REPO/assets" "$REPO/data" "$REPO/demo-shelf" "$REPO/LICENSE" "$REPO/README.md" "$RES/notao3/"
# a clean copy of the demo shelf without the cleanup cache; the app copies it to ~/not-ao3 and builds it there
PYTHONPATH="$RES/site-packages" NOTAO3_HOME="$BUILD/check-home" "$RES/python-arm64/bin/python3" \
  "$RES/notao3/notao3.py" build >/dev/null 2>&1 && echo "demo shelf builds with the bundled python"
rm -rf "$BUILD/check-home"

step "Swift app (universal)"
SRC="$HERE/NotAO3.swift"
for arch in arm64 x86_64; do
  xcrun swiftc -O -target "$arch-apple-macos12.0" -framework Cocoa -framework WebKit \
    "$SRC" -o "$BUILD/NotAO3-$arch"
done
lipo -create "$BUILD/NotAO3-arm64" "$BUILD/NotAO3-x86_64" -output "$APP/Contents/MacOS/Not AO3"
lipo -info "$APP/Contents/MacOS/Not AO3"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILDNO/" "$HERE/Info.plist" > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"

step "Icon"
ICONSET="$BUILD/AppIcon.iconset"
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$HERE/icon-1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s*2)); sips -z $d $d "$HERE/icon-1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$RES/AppIcon.icns"
chmod -R u+rwX,go+rX,go-w "$APP"
/usr/bin/xattr -cr "$APP" 2>/dev/null || echo "some file tags could not be cleared (fine for signing)"

step "Signing (nested code first, the app last)"
COUNT=0
while IFS= read -r -d '' f; do
  if file "$f" | grep -q 'Mach-O'; then
    codesign -f -o runtime --timestamp -s "$IDENTITY" "$f" >/dev/null 2>&1 || { echo "failed to sign $f"; exit 1; }
    COUNT=$((COUNT+1))
  fi
done < <(find "$RES" -type f -print0)
echo "signed $COUNT binaries inside Resources"
codesign -f -o runtime --timestamp -s "$IDENTITY" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
du -sh "$APP"

if [ "$NOTARIZE" = "1" ]; then
  if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    echo; echo "The $PROFILE notarization login isn't working. Double-click ~/Code/scripts/Fix Notary Login.command, then run this again."
    echo "The signed (not yet notarized) app is at: $APP"
    exit 2
  fi
  step "Notarizing the app"
  ZIP="$BUILD/NotAO3-notarize.zip"
  rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --wait --keychain-profile "$PROFILE" | tee "$BUILD/notary-app.txt"
  grep -q "status: Accepted" "$BUILD/notary-app.txt" || {
    ID=$(grep -m1 '  id:' "$BUILD/notary-app.txt" | awk '{print $2}')
    xcrun notarytool log "$ID" --keychain-profile "$PROFILE"; exit 1; }
  xcrun stapler staple "$APP"
  rm -f "$ZIP"
fi

step "DMG"
STAGE="$BUILD/dmg"
rm -rf "$STAGE" "$DMG"; mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Not AO3.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Not AO3" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
codesign -f --timestamp -s "$IDENTITY" "$DMG"
if [ "$NOTARIZE" = "1" ]; then
  step "Notarizing the DMG"
  xcrun notarytool submit "$DMG" --wait --keychain-profile "$PROFILE" | tee "$BUILD/notary-dmg.txt"
  grep -q "status: Accepted" "$BUILD/notary-dmg.txt" || exit 1
  xcrun stapler staple "$DMG"
  spctl -a -vv -t install "$DMG" || true
  spctl -a -vv "$APP"
fi
(cd "$BUILD" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
ls -la "$DMG"
step "done: $DMG"
