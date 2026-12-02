#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
case "$MODE" in
  run|--debug|debug|--logs|logs|--verify|verify|--package|package)
    ;;
  *)
    echo "usage: $0 [run|--debug|--logs|--verify|--package]" >&2
    exit 2
    ;;
esac

APP_NAME="OracleFreeApp"
APP_DISPLAY_NAME="Oracle Free App"
BUNDLE_ID="com.gvenzl.OracleFreeApp"
MIN_SYSTEM_VERSION="14.0"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_VERSION="$(bash "$ROOT_DIR/script/read_version.sh")"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_DISPLAY_NAME.app"

cd "$ROOT_DIR"

assemble_bundle() {
  local bundle="$1" build_dir contents resources info_plist
  swift build
  build_dir="$(swift build --show-bin-path)"
  contents="$bundle/Contents"
  resources="$contents/Resources"
  info_plist="$contents/Info.plist"

  rm -rf "$bundle"
  mkdir -p "$contents/MacOS" "$resources"
  cp "$build_dir/$APP_NAME" "$contents/MacOS/$APP_NAME"
  chmod +x "$contents/MacOS/$APP_NAME"
  cp "$ROOT_DIR/Sources/OracleFreeKit/Resources/OracleFreeAppIcon."{icns,png} "$resources/"

  cat >"$info_plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>$APP_NAME</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleName</key>
  <string>$APP_DISPLAY_NAME</string>
  <key>CFBundleDisplayName</key>
  <string>$APP_DISPLAY_NAME</string>
  <key>CFBundleIconFile</key>
  <string>OracleFreeAppIcon</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>$APP_VERSION</string>
  <key>CFBundleVersion</key>
  <string>$APP_VERSION</string>
  <key>LSMinimumSystemVersion</key>
  <string>$MIN_SYSTEM_VERSION</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

  plutil -lint "$info_plist" >/dev/null
  codesign --force --deep --sign - "$bundle"
  codesign --verify --deep --strict "$bundle"
}

open_app() {
  open -n "$APP_BUNDLE"
}

package_app() (
  if ! python3 -c "import dmgbuild" >/dev/null 2>&1; then
    echo "Install the packaging dependency with: python3 -m pip install -r script/requirements-dmgbuild.txt" >&2
    exit 2
  fi

  mkdir -p "$DIST_DIR"
  stage="$(mktemp -d "$DIST_DIR/.package.XXXXXX")"
  trap 'rm -rf "$stage"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  bundle="$stage/$APP_DISPLAY_NAME.app"
  background="$stage/dmg-background.png"
  image_name="$APP_DISPLAY_NAME-$APP_VERSION.dmg"
  assemble_bundle "$bundle"
  swift "$ROOT_DIR/script/generate_dmg_background.swift" "$background"
  python3 -m dmgbuild \
    -s "$ROOT_DIR/script/dmg_settings.py" \
    -D "app=$bundle" \
    -D "background=$background" \
    "$APP_DISPLAY_NAME" \
    "$stage/$image_name"

  bash "$ROOT_DIR/script/verify_dmg.sh" "$stage/$image_name" "$APP_VERSION"
  mv -f "$stage/$image_name" "$DIST_DIR/$image_name"
  echo "$DIST_DIR/$image_name"
)

if [[ "$MODE" == --package || "$MODE" == package ]]; then
  package_app
  exit
fi

pkill -x "$APP_NAME" >/dev/null 2>&1 || true
assemble_bundle "$APP_BUNDLE"

case "$MODE" in
  run)
    open_app
    ;;
  --debug|debug)
    lldb -- "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
    ;;
  --logs|logs)
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
    ;;
  --verify|verify)
    open_app
    sleep 1
    pgrep -x "$APP_NAME" >/dev/null
    ;;
esac
