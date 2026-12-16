#!/usr/bin/env bash

set -euo pipefail

# cd to project root in case script is run from under tool/
caller_pwd="$PWD"
project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_dir"

# Default to Linux release build's usual location
if [[ -n "${BUNDLE_DIR:-}" && "$BUNDLE_DIR" != /* ]]; then
  BUNDLE_DIR="$caller_pwd/$BUNDLE_DIR"
fi
BUNDLE_DIR=${BUNDLE_DIR:-"$project_dir/build/linux/x64/release/bundle"}

# Check that build exists at given path
if ! test -f "$BUNDLE_DIR/matter" || ! test -x "$BUNDLE_DIR/matter" || ! test -d "$BUNDLE_DIR/lib" || ! test -d "$BUNDLE_DIR/data"; then
  {
    echo "ERROR: No Linux build found at $BUNDLE_DIR"
    echo "Build the project first with \"flutter build linux --release\""
    echo "Or point to an existing bundle dir with the BUNDLE_DIR env variable"
  } >&2
  exit 1
fi

# Check that required tools are available
for cmd in python3 patchelf; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Required tool '$cmd' not found in PATH" >&2
    exit 1
  fi
done

# build/ is in Gitignore so we use it for convenience
APPDIR_ROOT="$project_dir/build/custom/linux-appimage"

# Delete old AppDir
rm -rf "$APPDIR_ROOT"

# The executable hardcodes the data path and presets lib via an RPATH.
# While lib paths can be diverted, data cannot. It is therefore more
# convenient to just keep the original bundle structure as-is, and
# symlink as needed.
# Is this cursed? Yes.
# Does it work? *awkward silence* I think?
mkdir -p "$APPDIR_ROOT/opt/matter"
mkdir -p "$APPDIR_ROOT/usr"/{bin,share/{applications,metainfo,icons/hicolor/512x512/apps}}
cp linux/assets/matter.png "$APPDIR_ROOT/moe.aks.matter.png"
cp linux/assets/matter.png "$APPDIR_ROOT/usr/share/icons/hicolor/512x512/apps/moe.aks.matter.png"

# Generate size variants if ImageMagick is available
icon_resize_tool=""
if command -v magick >/dev/null 2>&1; then
  icon_resize_tool="magick"
elif command -v convert >/dev/null 2>&1; then
  icon_resize_tool="convert"
fi
if [[ -n "$icon_resize_tool" ]]; then
  for size in 16 24 32 48 64 128 256; do
    mkdir -p "$APPDIR_ROOT/usr/share/icons/hicolor/${size}x${size}/apps"
    "$icon_resize_tool" linux/assets/matter.png -resize "${size}x${size}" \
      "$APPDIR_ROOT/usr/share/icons/hicolor/${size}x${size}/apps/moe.aks.matter.png"
  done
fi

cp -a "$BUNDLE_DIR"/. "$APPDIR_ROOT/opt/matter/"
cp linux/assets/moe.aks.matter.desktop "$APPDIR_ROOT/usr/share/applications/"
# https://www.freedesktop.org/software/appstream/docs/chap-Metadata.html#spec-component-location
# Both .metainfo.xml and .appdata.xml are acceptable, but appimagetool only supports the latter.
cp linux/assets/moe.aks.matter.metainfo.xml "$APPDIR_ROOT/usr/share/metainfo/moe.aks.matter.appdata.xml"

ln -s usr/bin/matter "$APPDIR_ROOT/AppRun"
ln -s usr/share/applications/moe.aks.matter.desktop "$APPDIR_ROOT/moe.aks.matter.desktop"
ln -s moe.aks.matter.png "$APPDIR_ROOT/.DirIcon"
ln -s ../../opt/matter/matter "$APPDIR_ROOT/usr/bin/matter"

# Gather and copy in non-system dependencies.
APPDIR_ROOT="$APPDIR_ROOT" BUNDLE_DIR="$BUNDLE_DIR" python3 tool/lib_dependencies.py

# Ensure owner-writable permissions before patchelf (copied system libs may be 0444/0555,
# and Flutter's build/ folder leaves .so files at 0644 which causes ldd warnings).
find "$APPDIR_ROOT/opt/matter/lib" -maxdepth 1 -type f -name '*.so*' -exec chmod 755 {} +

# Patch all bundled .so files to resolve sibling libs from $ORIGIN, and rewrite
# any absolute DT_NEEDED paths (e.g. /usr/lib/libmujs.so) to bundled basenames.
for sofile in "$APPDIR_ROOT"/opt/matter/lib/*.so* ; do
  [[ -f "$sofile" && ! -L "$sofile" ]] || continue
  while IFS= read -r needed; do
    if [[ "$needed" == */* ]]; then
      needed_base="$(basename "$needed")"
      if [[ -e "$APPDIR_ROOT/opt/matter/lib/$needed_base" ]]; then
        patchelf --replace-needed "$needed" "$needed_base" "$sofile"
      fi
    fi
  done < <(patchelf --print-needed "$sofile")
  patchelf --set-rpath '$ORIGIN' "$sofile"
done

# Only prompt for now
echo "===AppDir ready==="
echo "To build AppImage, run: \"/path/to/appimagetool.appimage $APPDIR_ROOT\""

# TODO: Maybe switch to linuxdeploy?
# The following command now builds a running AppImage, but is running into
# the same issue with lib and data locating.

# NO_STRIP is required because linuxdeploy ships an older version of
# strip that cannot handle binaries built against newer binutils.
# https://github.com/linuxdeploy/linuxdeploy/issues/311
# FIXME: The current list of --exclude-library is gathered from local
# testing, and almost certainly needs further tweaking.
# Word splitting the -l list is intended behavior here.
# # shellcheck disable=SC2046
# NO_STRIP=1 /path/to/linuxdeploy.appimage \
# -e build/linux/x64/release/bundle/matter \
# $(for i in build/linux/x64/release/bundle/lib/*.so ; do echo -l "$i"; done) \
# --exclude-library="libopenh264.so.*" \
# --exclude-library="libunibreak.so.*" \
# --exclude-library="libzimg.so.*" \
# -d linux/assets/moe.aks.matter.desktop \
# -i linux/assets/matter.png \
# --appdir $APPIMAGE_DIR \
# --output appimage
