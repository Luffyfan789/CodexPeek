#!/bin/zsh
# Create a local ZIP only. This script never uploads anything.
set -euo pipefail
cd "${0:A:h:h}"
./Scripts/build_app.sh --universal
APP=".build/CodexPeek Community.app"
BIN="$APP/Contents/MacOS/CodexPeek"
for arch in arm64 x86_64; do
  lipo "$BIN" -verify_arch "$arch"
done
"$BIN" --self-test
if LC_ALL=C grep -aEq '/Users/[^ /]+/|/private/var/folders/' "$BIN"; then
  print -u2 "Found a local path in the executable. Refusing to package."
  exit 1
fi
VERSION=$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")
ARCHIVE="CodexPeek-$VERSION-universal.zip"
mkdir -p dist
ditto -c -k --norsrc --noextattr --keepParent "$APP" "dist/$ARCHIVE"
cd dist
unzip -tq "$ARCHIVE"
shasum -a 256 "$ARCHIVE" > "$ARCHIVE.sha256"
shasum -a 256 -c "$ARCHIVE.sha256"
print "Packaged $PWD/$ARCHIVE"
