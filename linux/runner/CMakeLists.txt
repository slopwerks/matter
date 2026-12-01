cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "window_state.cc"
  "linux_ime_bridge.cc"
  "system_font.cc"
  "linux_tray.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE
  "-Wl,--no-as-needed" gcc_s "-Wl,--as-needed"
  flutter
)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

# Keep builds usable on systems without an indicator development package.
pkg_check_modules(AYATANA QUIET IMPORTED_TARGET ayatana-appindicator3-0.1)
if(AYATANA_FOUND)
  target_compile_definitions(
    ${BINARY_NAME} PRIVATE MATTER_HAS_APPINDICATOR MATTER_USE_AYATANA)
  target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::AYATANA)
else()
  pkg_check_modules(APPINDICATOR QUIET IMPORTED_TARGET appindicator3-0.1)
  if(APPINDICATOR_FOUND)
    target_compile_definitions(${BINARY_NAME} PRIVATE MATTER_HAS_APPINDICATOR)
    target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::APPINDICATOR)
  else()
    message(WARNING "AppIndicator not found; Linux tray is disabled")
  endif()
endif()

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
