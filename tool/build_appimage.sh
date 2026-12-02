#!/usr/bin/env bash

set -euo pipefail

# Check that there is an existing build
stat build/linux/x64/release/bundle/matter > /dev/null

# The executable hardcodes the data path and presets lib via an RPATH.
# While lib paths can be diverted, data cannot. It is therefore more
# convenient to just keep the original bundle structure as-is, and
# symlink as needed.
# Is this cursed? Yes.
# Does it work? *awkward silence* I think?
mkdir -p AppDir/opt/matter
mkdir -p AppDir/usr/{bin,share/applications}
cp linux/assets/matter.png AppDir/matter.png
# TODO: Figure out how to include the intermediate dependencies
cp -r build/linux/x64/release/bundle/* AppDir/opt/matter
cp linux/assets/moe.aks.matter.desktop AppDir/usr/share/applications/

ln -s usr/bin/matter AppDir/AppRun
ln -s usr/share/applications/moe.aks.matter.desktop AppDir/Matter.desktop
ln -s matter.png AppDir/.DirIcon
ln -s ../../opt/matter/matter AppDir/usr/bin/matter

# Afterwards you can run appimagetool on `AppDir`.
# appimagetool.appimage ./AppDir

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
# NO_STRIP=1 linuxdeploy.appimage -e build/linux/x64/release/bundle/matter "$(cat tool/libs.txt)" -d linux/assets/moe.aks.matter.desktop -i linux/assets/matter.png --appdir ./AppDir --output appimage
