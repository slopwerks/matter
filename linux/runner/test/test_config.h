#ifndef RUNNER_TEST_TEST_CONFIG_H_
#define RUNNER_TEST_TEST_CONFIG_H_

#include <glib/gstdio.h>

// Isolate even direct binary execution, before GTK can cache the config path.
class TestConfig {
 public:
  TestConfig() {
    g_autoptr(GError) error = nullptr;
    directory_ = g_dir_make_tmp("matter-native-test-XXXXXX", &error);
    g_assert_no_error(error);
    g_assert_nonnull(directory_);
    g_assert_true(g_setenv("XDG_CONFIG_HOME", directory_, TRUE));
  }

  ~TestConfig() {
    g_autofree gchar* app_dir =
        g_build_filename(directory_, APPLICATION_ID, nullptr);
    g_autofree gchar* state =
        g_build_filename(app_dir, "window.ini", nullptr);
    g_remove(state);
    g_rmdir(app_dir);
    g_rmdir(directory_);
    g_free(directory_);
  }

 private:
  gchar* directory_;
};

#endif  // RUNNER_TEST_TEST_CONFIG_H_
