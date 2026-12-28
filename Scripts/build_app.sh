#!/bin/zsh
# Build an ad-hoc-signed bundle in this checkout only.
set -euo pipefail
cd "${0:A:h:h}"
APP_NAME="CodexPeek Community.app"
ARCHS=()
case "${1:-}" in
  --universal) ARCHS=(--arch arm64 --arch x86_64) ;;
  "") ;;
  *) print -u2 "Usage: $0 [--universal]"; exit 2 ;;
esac
for tool in swift sips iconutil codesign strip; do
  command -v "$tool" >/dev/null || { print -u2 "Missing tool: $tool"; exit 1; }
done
swift build -c release "${ARCHS[@]}" --jobs 2
BIN_DIR=$(swift build -c release "${ARCHS[@]}" --show-bin-path)
STAGE=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$APP_NAME"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
BIN="$APP/Contents/MacOS/CodexPeek"
cp "$BIN_DIR/CodexPeek" "$BIN"
strip -S -x "$BIN"
cp AppResources/Info.plist "$APP/Contents/"
cp LICENSE "$APP/Contents/Resources/"
ICONSET="$STAGE/AppIcon.iconset"
mkdir "$ICONSET"
SOURCE="$STAGE/AppLogo.png"
swift Scripts/render_icon.swift AppResources/AppLogo.svg "$SOURCE"
[[ -s "$SOURCE" ]] || { print -u2 "Could not render AppLogo.svg."; exit 1; }
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$SOURCE" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  retina=$((size * 2))
  sips -z "$retina" "$retina" "$SOURCE" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
plutil -lint "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --strict --deep "$APP"
# Replace only a previous local build, after the new bundle has passed verification.
DEST="$PWD/.build/$APP_NAME"
if [[ -e "$DEST" ]]; then
  [[ ! -L "$DEST" && -f "$DEST/Contents/MacOS/CodexPeek" ]] || { print -u2 "Unexpected build destination: $DEST"; exit 1; }
  mv "$DEST" "$STAGE/old.app"
fi
mv "$APP" "$DEST"
print "Built $DEST"
