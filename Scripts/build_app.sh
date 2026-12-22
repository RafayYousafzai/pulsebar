#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJECT_DIR/build"
APP_BUNDLE="$BUILD_DIR/PulseBar.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

# Universal: the same app runs on Apple silicon and Intel Macs. Building for both needs Xcode;
# with only the Command Line Tools the app is built for this Mac's chip.
ARCHS=(--arch arm64 --arch x86_64)
xcodebuild -version >/dev/null 2>&1 || ARCHS=()

echo "==> Building PulseBar (release)..."
cd "$PROJECT_DIR"
swift build -c release $ARCHS --disable-sandbox

BIN_PATH="$(swift build -c release $ARCHS --show-bin-path)/PulseBar"

echo "==> Assembling PulseBar.app bundle..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/PulseBar"
chmod +x "$MACOS_DIR/PulseBar"
cp "$PROJECT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"
printf "APPL????" > "$CONTENTS_DIR/PkgInfo"

# App icon: compile the Icon Composer document so macOS draws it in every icon style
# (Default, Dark, Clear, Tinted). Needs Xcode 26+; without it the build uses the flat fallback.
# Both files come from barkit/scripts/generate-icons.swift in the website repo.
if ! xcrun actool "$PROJECT_DIR/Resources/AppIcon.icon" --compile "$RESOURCES_DIR" \
    --platform macosx --target-device mac --minimum-deployment-target 15.0 \
    --app-icon AppIcon --output-partial-info-plist "$BUILD_DIR/AppIcon-partial.plist" --optimization space >/dev/null 2>&1; then
    echo "    actool unavailable: using the flat icon (install Xcode 26+ for the adaptive one)"
    cp "$PROJECT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

echo "==> Signing PulseBar.app..."
codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Built successfully at: $APP_BUNDLE"
