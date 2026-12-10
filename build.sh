#!/bin/bash
# Build locally by default. Pass an explicit .app path to choose a destination.
set -euo pipefail
cd "$(dirname "$0")"
APP="${1:-$PWD/TouchBarLyrics.app}"
if [[ "$APP" != /* ]]; then APP="$PWD/$APP"; fi
if [[ "$APP" != *.app ]]; then echo "输出路径必须以 .app 结尾" >&2; exit 1; fi
PARENT="$(dirname "$APP")"
mkdir -p "$PARENT"
STAGE="$(mktemp -d "$PARENT/.tbl-build.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
BUNDLE="$STAGE/TouchBarLyrics.app"
mkdir -p "$BUNDLE/Contents/MacOS"
clang -fobjc-arc -O2 -Wall -Wextra -Werror -mmacosx-version-min=13.0 \
    -framework AppKit -framework CoreGraphics -framework QuartzCore -lsqlite3 \
    src/*.m -o "$BUNDLE/Contents/MacOS/TouchBarLyrics"
cat > "$BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>TouchBarLyrics</string>
    <key>CFBundleIdentifier</key><string>com.github.alty.touchbarlyrics</string>
    <key>CFBundleName</key><string>TouchBarLyrics</string>
    <key>CFBundleDisplayName</key><string>TouchBarLyrics</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.1.1</string>
    <key>LSUIElement</key><true/>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>个人学习用途</string>
</dict></plist>
PLIST
plutil -lint "$BUNDLE/Contents/Info.plist" >/dev/null
codesign --force --sign - "$BUNDLE"
codesign --verify --strict "$BUNDLE"
# Keep an existing installation until the replacement has compiled and signed successfully.
BACKUP="$STAGE/previous.app"
if [[ -e "$APP" ]]; then mv "$APP" "$BACKUP"; fi
if ! mv "$BUNDLE" "$APP"; then
    if [[ -e "$BACKUP" ]]; then mv "$BACKUP" "$APP"; fi
    exit 1
fi
echo "构建完成: $APP"
