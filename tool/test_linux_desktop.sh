#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
flutter_sdk="$(dirname "$(dirname "$(readlink -f "$(command -v flutter)")")")"
engine_dir="$flutter_sdk/bin/cache/artifacts/engine/linux-x64"
test_dir="$project_dir/build/linux-desktop-test"
mkdir -p "$test_dir"
read -r -a gtk_flags <<< "$(pkg-config --cflags --libs gtk+-3.0)"

# Match linux/runner/CMakeLists.txt: prefer Ayatana, then legacy, then no tray.
tray_flags=()
if pkg-config --exists ayatana-appindicator3-0.1; then
  read -r -a tray_flags <<< "$(pkg-config --cflags --libs ayatana-appindicator3-0.1)"
  tray_flags+=(-DMATTER_HAS_APPINDICATOR -DMATTER_USE_AYATANA)
elif pkg-config --exists appindicator3-0.1; then
  read -r -a tray_flags <<< "$(pkg-config --cflags --libs appindicator3-0.1)"
  tray_flags+=(-DMATTER_HAS_APPINDICATOR)
fi

common_flags=(-std=c++17 -Wall -Werror '-DAPPLICATION_ID="moe.aks.matter"'
  -I"$engine_dir" -I"$project_dir/linux" -I"$project_dir/linux/runner")
engine_flags=(-L"$engine_dir" -Wl,-rpath,"$engine_dir" -lflutter_linux_gtk)

"${CXX:-clang++}" "${common_flags[@]}" \
  "$project_dir/linux/runner/test/desktop_integration_test.cc" \
  "$project_dir/linux/runner/my_application.cc" \
  "$project_dir/linux/runner/window_state.cc" \
  "$project_dir/linux/runner/linux_ime_bridge.cc" \
  "$project_dir/linux/runner/system_font.cc" \
  "$project_dir/linux/runner/linux_tray.cc" \
  "${engine_flags[@]}" "${gtk_flags[@]}" "${tray_flags[@]}" \
  -o "$test_dir/desktop_integration_test"

if ((${#tray_flags[@]})); then
  # linux_tray_test.cc includes linux_tray.cc to exercise its private callbacks.
  "${CXX:-clang++}" "${common_flags[@]}" \
    "$project_dir/linux/runner/test/linux_tray_test.cc" \
    "$project_dir/linux/runner/window_state.cc" \
    "${engine_flags[@]}" "${gtk_flags[@]}" "${tray_flags[@]}" \
    -o "$test_dir/linux_tray_test"
else
  echo 'SKIP linux_tray_test: AppIndicator development package not found (tray disabled)'
fi

config_dir="$(mktemp -d "$test_dir/config.XXXXXX")"
trap 'rm -rf "$config_dir"' EXIT
run_test() {
  XDG_CONFIG_HOME="$config_dir" GSETTINGS_BACKEND=memory NO_AT_BRIDGE=1 \
    GIO_USE_VFS=local GTK_USE_PORTAL=0 GDK_BACKEND=x11 \
    dbus-run-session -- xvfb-run -a -s '-screen 0 1280x1024x24' "$1"
}
run_test "$test_dir/desktop_integration_test"
if ((${#tray_flags[@]})); then
  run_test "$test_dir/linux_tray_test"
fi
