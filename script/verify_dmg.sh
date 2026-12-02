#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
  echo "usage: $0 <disk-image> <expected-version>" >&2
  exit 2
fi
image="$1"
expected_version="$2"
if [[ ! -f "$image" ]]; then
  echo "Expected disk image at $image." >&2
  exit 1
fi

mount_dir="$(mktemp -d "${TMPDIR:-/tmp}/oracle-free-dmg.XXXXXX")"
attached=false
cleanup() {
  local status=$?
  if "$attached" && ! hdiutil detach "$mount_dir"; then
    echo "Could not detach the disk image at $mount_dir." >&2
    exit 1
  fi
  rmdir "$mount_dir" || status=1
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount_dir" "$image"
attached=true
bundle="$mount_dir/Oracle Free App.app"
contents="$bundle/Contents"
info_plist="$contents/Info.plist"
codesign --verify --deep --strict "$bundle"

for key in CFBundleShortVersionString CFBundleVersion; do
  actual_version="$(plutil -extract "$key" raw "$info_plist")"
  if [[ "$actual_version" != "$expected_version" ]]; then
    echo "$key is '$actual_version'; expected '$expected_version'." >&2
    exit 1
  fi
done

icon="$(plutil -extract CFBundleIconFile raw "$info_plist")"
if [[ "${icon%.icns}" != OracleFreeAppIcon ||
      ! -s "$contents/Resources/OracleFreeAppIcon.icns" ||
      ! -s "$contents/Resources/OracleFreeAppIcon.png" ]]; then
  echo "The application is missing its bundled icons." >&2
  exit 1
fi

if [[ ! -L "$mount_dir/Applications" || "$(readlink "$mount_dir/Applications")" != /Applications ]]; then
  echo "Expected an Applications symlink pointing to /Applications." >&2
  exit 1
fi

executable="$(plutil -extract CFBundleExecutable raw "$info_plist")"
architectures="$(lipo -archs "$contents/MacOS/$executable")"
printf 'Verified Oracle Free App %s (%s).\n' "$expected_version" "$architectures"
