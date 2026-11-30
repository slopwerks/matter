#include <cstring>
#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif
#include <libayatana-appindicator/app-indicator.h>

#define private public
#include "../linux_tray.cc"
#undef private

namespace {
GtkApplication *application;

struct Fixture {
  GtkApplication *app;
  GtkWindow *window;
  FlEngine *engine;
  LinuxTray *tray;
};

void setup(Fixture *f, gconstpointer) {
  f->app = application;
  f->window = GTK_WINDOW(gtk_application_window_new(f->app));
  g_object_ref_sink(f->window);
  restore_window_state(f->window);
  g_autoptr(FlDartProject) project = fl_dart_project_new();
  f->engine = fl_engine_new_headless(project);
  f->tray = new LinuxTray(f->window, fl_engine_get_binary_messenger(f->engine),
                          "/tmp");
  gtk_widget_show(GTK_WIDGET(f->window));
}

void teardown(Fixture *f, gconstpointer) {
  // Window destruction also releases the indicator, channel and callbacks.
  gtk_widget_destroy(GTK_WIDGET(f->window));
  g_object_unref(f->window);
  g_object_unref(f->engine);
}

void themed_icon(Fixture *f, gconstpointer) {
  g_assert_cmpstr(app_indicator_get_icon(f->tray->indicator_), ==, "matter");
}

void no_host(Fixture *f, gconstpointer) {
  g_assert_false(LinuxTray::close(nullptr, nullptr, f->tray));
  g_assert_true(gtk_widget_get_visible(GTK_WIDGET(f->window)));
  LinuxTray::toggle(nullptr, f->tray);
  g_assert_true(gtk_widget_get_visible(GTK_WIDGET(f->window)));
}

void hide_restore(Fixture *f, gconstpointer) {
  LinuxTray::connection(nullptr, TRUE, f->tray);
  g_assert_true(LinuxTray::close(nullptr, nullptr, f->tray));
  g_assert_false(gtk_widget_get_visible(GTK_WIDGET(f->window)));
  g_autofree gchar *state = g_build_filename(
      g_get_user_config_dir(), APPLICATION_ID, "window.ini", nullptr);
  g_assert_true(g_file_test(state, G_FILE_TEST_IS_REGULAR));
  g_assert_cmpstr(gtk_menu_item_get_label(GTK_MENU_ITEM(f->tray->toggle_)), ==,
                  "显示主窗口");
  LinuxTray::activate(nullptr, 0, 0, f->tray);
  g_assert_true(gtk_widget_get_visible(GTK_WIDGET(f->window)));
  g_assert_cmpstr(gtk_menu_item_get_label(GTK_MENU_ITEM(f->tray->toggle_)), ==,
                  "隐藏主窗口");
  LinuxTray::toggle(nullptr, f->tray);
  g_assert_false(gtk_widget_get_visible(GTK_WIDGET(f->window)));
  LinuxTray::connection(nullptr, FALSE, f->tray);
  g_assert_true(gtk_widget_get_visible(GTK_WIDGET(f->window)));
}

void restore_render_surface(Fixture *f, gconstpointer) {
#ifdef GDK_WINDOWING_WAYLAND
  if (!GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(GTK_WIDGET(f->window)))) {
    g_test_skip("Wayland parent surface ordering");
    return;
  }
  auto *content = gtk_drawing_area_new();
  gtk_container_add(GTK_CONTAINER(f->window), content);
  gtk_widget_show(content);
  bool surface_ready = false;
  g_signal_connect(content, "map",
                   G_CALLBACK(+[](GtkWidget *widget, gpointer data) {
                     auto *toplevel = gtk_widget_get_toplevel(widget);
                     auto *window = gtk_widget_get_window(toplevel);
                     *static_cast<bool *>(data) =
                         gdk_wayland_window_get_wl_surface(window) != nullptr;
                   }),
                   &surface_ready);
  LinuxTray::connection(nullptr, TRUE, f->tray);
  for (int attempt = 0; attempt < 2; attempt++) {
    g_assert_true(f->tray->hide());
    surface_ready = false;
    f->tray->show();
    g_assert_true(surface_ready);
    g_assert_true(gtk_widget_get_mapped(content));
  }
  g_assert_true(f->tray->hide());
  surface_ready = false;
  // A second process activates the existing window through GtkWindow::present.
  gtk_window_present(f->window);
  g_assert_true(surface_ready);
  g_assert_true(f->tray->hide());
  surface_ready = false;
  LinuxTray::settings(nullptr, f->tray);
  g_assert_true(surface_ready);
  g_assert_true(f->tray->hide());
  surface_ready = false;
  LinuxTray::connection(nullptr, FALSE, f->tray);
  g_assert_true(surface_ready);
#else
  g_test_skip("Wayland is not available");
#endif
}

void settings_menu(Fixture *f, gconstpointer) {
  g_assert_false(gtk_widget_get_sensitive(f->tray->settings_));
  LinuxTray::connection(nullptr, TRUE, f->tray);
  f->tray->hide();
  LinuxTray::settings(nullptr, f->tray);
  g_assert_true(gtk_widget_get_visible(GTK_WIDGET(f->window)));
  GList *items = gtk_container_get_children(GTK_CONTAINER(f->tray->menu_));
  g_assert_cmpuint(g_list_length(items), ==, 4);
  g_assert_cmpstr(
      gtk_menu_item_get_label(GTK_MENU_ITEM(g_list_nth_data(items, 3))), ==,
      "退出 Matter");
  g_list_free(items);
}

void quit_activate(GApplication *app, gpointer) {
  auto *window = GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(app)));
  g_autoptr(FlDartProject) project = fl_dart_project_new();
  g_autoptr(FlEngine) engine = fl_engine_new_headless(project);
  auto *tray =
      new LinuxTray(window, fl_engine_get_binary_messenger(engine), "/tmp");
  LinuxTray::connection(nullptr, TRUE, tray);
  g_assert_true(tray->hide());
  // Quit must terminate even while the window is hidden, not run close again.
  LinuxTray::quit(nullptr, tray);
}

void quit_hidden() {
  g_signal_connect(application, "activate", G_CALLBACK(quit_activate), nullptr);
  g_assert_cmpint(g_application_run(G_APPLICATION(application), 0, nullptr), ==,
                  0);
  GList *windows = gtk_application_get_windows(application);
  if (windows)
    gtk_widget_destroy(GTK_WIDGET(windows->data));
}
} // namespace

int main(int argc, char **argv) {
  g_test_init(&argc, &argv, nullptr);
  g_log_set_always_fatal(
      static_cast<GLogLevelFlags>(G_LOG_LEVEL_ERROR | G_LOG_LEVEL_CRITICAL));
  if (!gtk_init_check(&argc, &argv))
    return 77;
  application = gtk_application_new(nullptr, G_APPLICATION_NON_UNIQUE);
  g_assert_true(
      g_application_register(G_APPLICATION(application), nullptr, nullptr));
  g_test_add("/tray/themed-icon", Fixture, nullptr, setup, themed_icon,
             teardown);
  g_test_add("/tray/no-host-keeps-close", Fixture, nullptr, setup, no_host,
             teardown);
  g_test_add("/tray/hide-restore-host-loss", Fixture, nullptr, setup,
             hide_restore, teardown);
  g_test_add("/tray/restore-render-surface", Fixture, nullptr, setup,
             restore_render_surface, teardown);
  g_test_add("/tray/settings-menu", Fixture, nullptr, setup, settings_menu,
             teardown);
  g_test_add_func("/tray/quit-hidden", quit_hidden);
  int result = g_test_run();
  g_object_unref(application);
  return result;
}
