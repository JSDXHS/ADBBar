#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

# WHY: 允许 GitHub Actions Release 工作流通过环境变量从 tag 自动注入版本号。
APP_VERSION="${APP_VERSION:-1.1.0}"
APP_BUILD="${APP_BUILD:-2}"
RUN_AFTER_BUILD=false
INSTALL_TO_APPLICATIONS=false
BUILD_DMG=false
BUILD_UNIVERSAL=false
TARGET_ARCH=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --run)
      RUN_AFTER_BUILD=true
      ;;
    --install)
      INSTALL_TO_APPLICATIONS=true
      ;;
    --dmg)
      BUILD_DMG=true
      ;;
    --universal)
      BUILD_UNIVERSAL=true
      ;;
    --arch)
      if [[ $# -lt 2 ]]; then
        echo "Error: --arch requires a value (arm64 or x86_64)" >&2
        exit 1
      fi
      TARGET_ARCH="$2"
      shift
      ;;
    --arch=*)
      TARGET_ARCH="${1#*=}"
      ;;
    *)
      echo "Usage: ./scripts/build_app.sh [--arch arm64|x86_64] [--universal] [--install] [--run] [--dmg]" >&2
      exit 1
      ;;
  esac
  shift
done

if [[ "$BUILD_UNIVERSAL" == true && -n "$TARGET_ARCH" ]]; then
  echo "Error: --universal and --arch cannot be used together" >&2
  exit 1
fi

if [[ -n "$TARGET_ARCH" && "$TARGET_ARCH" != "arm64" && "$TARGET_ARCH" != "x86_64" ]]; then
  echo "Error: unsupported arch '$TARGET_ARCH' (expected arm64 or x86_64)" >&2
  exit 1
fi

BUILD_ARCH_FLAGS=()
DMG_SUFFIX=""
if [[ "$BUILD_UNIVERSAL" == true ]]; then
  BUILD_ARCH_FLAGS=(--arch arm64 --arch x86_64)
  DMG_SUFFIX="-universal"
  echo "==> 1. Compiling ADBBar (release, universal arm64 + x86_64)..."
elif [[ -n "$TARGET_ARCH" ]]; then
  BUILD_ARCH_FLAGS=(--arch "$TARGET_ARCH")
  DMG_SUFFIX="-${TARGET_ARCH}"
  echo "==> 1. Compiling ADBBar (release, ${TARGET_ARCH})..."
else
  echo "==> 1. Compiling ADBBar (release)..."
fi

# GOTCHA: macOS 自带的 bash 3.2 在 `set -u` 下直接展开空数组 `"${arr[@]}"` 会报 unbound variable。
swift build -c release ${BUILD_ARCH_FLAGS[@]+"${BUILD_ARCH_FLAGS[@]}"}

# GOTCHA: SwiftPM 指定 `--arch`（尤其双架构）时产物目录不同，
# 查询 `--show-bin-path` 时必须携带一致的架构参数才能定位到目标可执行文件。
BIN_DIR="$(swift build -c release ${BUILD_ARCH_FLAGS[@]+"${BUILD_ARCH_FLAGS[@]}"} --show-bin-path)"
EXECUTABLE="$BIN_DIR/ADBBar"
if [[ ! -f "$EXECUTABLE" ]]; then
  echo "Error: executable not found at $EXECUTABLE" >&2
  exit 1
fi

APP_BUNDLE="$ROOT_DIR/build/ADBBar.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

echo "==> 2. Generating AppIcon.icns..."
ICONSET_DIR="$ROOT_DIR/build/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR"

echo "==> 3. Assembling ADBBar.app bundle..."
cp "$EXECUTABLE" "$MACOS_DIR/ADBBar"
chmod +x "$MACOS_DIR/ADBBar"

# WHY: 使用非引用 heredoc 注入 APP_VERSION/APP_BUILD，避免发版时脚本顶部与 Info.plist 版本号漂移。
cat > "$CONTENTS_DIR/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>ADBBar</string>
    <key>CFBundleExecutable</key>
    <string>ADBBar</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.adbbar.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ADBBar</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "==> 4. Ad-hoc signing ADBBar.app..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Done: $APP_BUNDLE"

if [[ "$BUILD_DMG" == true ]]; then
  DMG_PATH="$ROOT_DIR/build/ADBBar-${APP_VERSION}${DMG_SUFFIX}.dmg"
  DMG_STAGING="$ROOT_DIR/build/dmg-staging"
  echo "==> 5. Packaging DMG ($DMG_PATH)..."
  rm -rf "$DMG_STAGING" "$DMG_PATH"
  mkdir -p "$DMG_STAGING"
  cp -R "$APP_BUNDLE" "$DMG_STAGING/ADBBar.app"
  ln -s /Applications "$DMG_STAGING/Applications"
  hdiutil create -volname "ADBBar" -srcfolder "$DMG_STAGING" -ov -format UDZO "$DMG_PATH"
  rm -rf "$DMG_STAGING"
  echo "==> DMG ready: $DMG_PATH"
fi

LAUNCH_TARGET="$APP_BUNDLE"

if [[ "$INSTALL_TO_APPLICATIONS" == true ]]; then
  INSTALL_DEST="/Applications/ADBBar.app"
  echo "==> Installing to $INSTALL_DEST..."
  pkill -x ADBBar 2>/dev/null || true
  rm -rf "$INSTALL_DEST"
  cp -R "$APP_BUNDLE" "$INSTALL_DEST"
  LAUNCH_TARGET="$INSTALL_DEST"
  echo "==> Installed to: $INSTALL_DEST"
fi

if [[ "$RUN_AFTER_BUILD" == true ]]; then
  echo "==> Launching $LAUNCH_TARGET..."
  pkill -x ADBBar 2>/dev/null || true
  open "$LAUNCH_TARGET"
fi
