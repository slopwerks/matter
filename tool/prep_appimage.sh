#!/usr/bin/env bash

set -euo pipefail

# cd to project root in case script is run from under tool/
project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_dir"

# Check that there is an existing build
if ! test -x build/linux/x64/release/bundle ; then
  echo "ERROR: release Linux build does not exist"
  echo "Build the project first with \"flutter build linux --release\""
  exit 1
fi

# build/ is in Gitignore so we use it for convenience
APPIMAGE_DIR="build/linux-appimage"

rm -rf $APPIMAGE_DIR

# The executable hardcodes the data path and presets lib via an RPATH.
# While lib paths can be diverted, data cannot. It is therefore more
# convenient to just keep the original bundle structure as-is, and
# symlink as needed.
# Is this cursed? Yes.
# Does it work? *awkward silence* I think?
mkdir -p $APPIMAGE_DIR/opt/matter
mkdir -p $APPIMAGE_DIR/usr/{bin,share/applications}
cp linux/assets/matter.png $APPIMAGE_DIR/matter.png
# TODO: Figure out how to include the intermediate dependencies
cp -a build/linux/x64/release/bundle/* $APPIMAGE_DIR/opt/matter
cp linux/assets/moe.aks.matter.desktop $APPIMAGE_DIR/usr/share/applications/

ln -s usr/bin/matter $APPIMAGE_DIR/AppRun
ln -s usr/share/applications/moe.aks.matter.desktop $APPIMAGE_DIR/moe.aks.matter.desktop
ln -s matter.png $APPIMAGE_DIR/.DirIcon
ln -s ../../opt/matter/matter $APPIMAGE_DIR/usr/bin/matter

# Only prompt for now
echo "===AppDir ready==="
echo "To build AppImage, run: \"/path/to/appimagetool.appimage $APPIMAGE_DIR\""

# TODO: Maybe switch to linuxdeploy?
# The following script should work in theory, but the build product
# is segfaulting on libopenh264 in my testing.

# linuxdeploy requires a `-l` for each .so file, so we generate the
# list on the run.
# NO_STRIP is required because linuxdeploy ships an older version of
# strip that cannot handle binaries built against newer binutils.
# https://github.com/linuxdeploy/linuxdeploy/issues/311

# for i in $(ls build/linux/x64/release/bundle/lib/) ; do
# echo -l build/linux/x64/release/bundle/lib/$i;
# done > tool/libs.txt
# NO_STRIP=1 linuxdeploy.appimage -e build/linux/x64/release/bundle/matter "$(cat tool/libs.txt)" -d linux/assets/moe.aks.matter.desktop -i linux/assets/matter.png --appdir $APPIMAGE_DIR --output appimage
