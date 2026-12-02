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
