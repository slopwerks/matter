#include "linux_tray.h"

#ifdef MATTER_HAS_APPINDICATOR
#ifdef MATTER_USE_AYATANA
#include <libayatana-appindicator/app-indicator.h>
#else
#include <libappindicator/app-indicator.h>
#endif

#include <cstring>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#endif

#include "window_state.h"

namespace {
class LinuxTray {
public:
  LinuxTray(GtkWindow *window, FlBinaryMessenger *messenger,
            const gchar *icon_directory)
      : window_(window) {
    indicator_ = APP_INDICATOR(g_object_new(
        APP_INDICATOR_TYPE, "id", "matter", "category", "Communications",
        "icon-name", "matter", "icon-theme-path", icon_directory, nullptr));
    menu_ = gtk_menu_new();
    g_object_ref_sink(menu_);
    toggle_ = add_item("隐藏主窗口", G_CALLBACK(toggle));
    settings_ = add_item("打开设置", G_CALLBACK(settings));
    gtk_widget_set_sensitive(settings_, FALSE);
    gtk_menu_shell_append(GTK_MENU_SHELL(menu_), gtk_separator_menu_item_new());
    add_item("退出 Matter", G_CALLBACK(quit));
    gtk_widget_show_all(menu_);
    app_indicator_set_title(indicator_, "Matter");
    app_indicator_set_menu(indicator_, GTK_MENU(menu_));
    app_indicator_set_secondary_activate_target(indicator_, toggle_);
    g_signal_connect(indicator_, "connection-changed", G_CALLBACK(connection),
                     this);
    // Some SNI hosts open the menu on primary click instead of Activate.
    if (g_signal_lookup("activate", G_OBJECT_TYPE(indicator_)) != 0) {
      g_signal_connect(indicator_, "activate", G_CALLBACK(activate), this);
    }
    g_signal_connect(window_, "delete-event", G_CALLBACK(close), this);
    g_signal_connect(window_, "show", G_CALLBACK(visibility), this);
    g_signal_connect(window_, "hide", G_CALLBACK(visibility), this);
    g_signal_connect_after(window_, "map", G_CALLBACK(mapped), this);
    g_signal_connect(window_, "destroy", G_CALLBACK(destroy), this);
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    channel_ = fl_method_channel_new(messenger, "moe.aks.matter/tray",
                                     FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(channel_, method, this, nullptr);
    app_indicator_set_status(indicator_, APP_INDICATOR_STATUS_ACTIVE);
  }

  ~LinuxTray() {
    g_signal_handlers_disconnect_by_data(window_, this);
    fl_method_channel_set_method_call_handler(channel_, nullptr, nullptr,
                                              nullptr);
    g_object_unref(channel_);
    g_signal_handlers_disconnect_by_data(indicator_, this);
    app_indicator_set_status(indicator_, APP_INDICATOR_STATUS_PASSIVE);
    g_object_unref(indicator_);
    gtk_widget_destroy(menu_);
    g_object_unref(menu_);
  }

private:
  GtkWindow *window_;
  AppIndicator *indicator_;
  GtkWidget *menu_;
  GtkWidget *toggle_;
  GtkWidget *settings_;
  FlMethodChannel *channel_;
  bool connected_ = false;
  bool ready_ = false;
  bool mapped_once_ = false;

  GtkWidget *add_item(const gchar *label, GCallback callback) {
    auto *item = gtk_menu_item_new_with_label(label);
    gtk_menu_shell_append(GTK_MENU_SHELL(menu_), item);
    g_signal_connect(item, "activate", callback, this);
    return item;
  }

  void show() {
    gtk_widget_show(GTK_WIDGET(window_));
    gtk_window_deiconify(window_);
    gtk_window_present(window_);
  }

  bool hide() {
    // Never leave a background process with no usable way to restore it.
    if (!connected_)
      return false;
    save_window_state(window_);
    gtk_widget_hide(GTK_WIDGET(window_));
    return true;
  }

  static void toggle(GtkMenuItem *, gpointer data) {
    auto *self = static_cast<LinuxTray *>(data);
    if (gtk_widget_get_visible(GTK_WIDGET(self->window_))) {
      self->hide();
    } else {
      self->show();
    }
  }

  static void activate(AppIndicator *, gint, gint, gpointer data) {
    toggle(nullptr, data);
  }

  static void settings(GtkMenuItem *, gpointer data) {
    auto *self = static_cast<LinuxTray *>(data);
    self->show();
    if (self->ready_) {
      fl_method_channel_invoke_method(self->channel_, "openSettings", nullptr,
                                      nullptr, nullptr, nullptr);
    }
  }

  static void quit(GtkMenuItem *, gpointer data) {
    auto *self = static_cast<LinuxTray *>(data);
    g_application_quit(
        G_APPLICATION(gtk_window_get_application(self->window_)));
  }

  static gboolean close(GtkWidget *, GdkEvent *, gpointer data) {
    return static_cast<LinuxTray *>(data)->hide();
  }

  static void connection(AppIndicator *, gboolean connected, gpointer data) {
    auto *self = static_cast<LinuxTray *>(data);
    self->connected_ = connected;
    if (!connected && !gtk_widget_get_visible(GTK_WIDGET(self->window_))) {
      self->show();
    }
  }

  static void mapped(GtkWidget *window, gpointer data) {
#ifdef GDK_WINDOWING_WAYLAND
    auto *self = static_cast<LinuxTray *>(data);
    const bool restoring = self->mapped_once_;
    self->mapped_once_ = true;
    if (!restoring ||
        !GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(window)))
      return;
    // GTK maps children before recreating the toplevel Wayland surface.
    // Remap the content once that surface exists so Flutter can rebind it.
    auto *content = gtk_bin_get_child(GTK_BIN(window));
    if (content && gtk_widget_get_mapped(content)) {
      gtk_widget_unmap(content);
      gtk_widget_map(content);
    }
#endif
  }

  static void visibility(GtkWidget *, gpointer data) {
    auto *self = static_cast<LinuxTray *>(data);
    gtk_menu_item_set_label(GTK_MENU_ITEM(self->toggle_),
                            gtk_widget_get_visible(GTK_WIDGET(self->window_))
                                ? "隐藏主窗口"
                                : "显示主窗口");
  }

  static void method(FlMethodChannel *, FlMethodCall *call, gpointer data) {
    auto *self = static_cast<LinuxTray *>(data);
    const gchar *name = fl_method_call_get_name(call);
    if (strcmp(name, "show") == 0) {
      self->show();
    } else if (strcmp(name, "ready") == 0 || strcmp(name, "dispose") == 0) {
      self->ready_ = strcmp(name, "ready") == 0;
      gtk_widget_set_sensitive(self->settings_, self->ready_);
    } else {
      fl_method_call_respond_not_implemented(call, nullptr);
      return;
    }
    fl_method_call_respond_success(call, nullptr, nullptr);
  }

  static void destroy(GtkWidget *, gpointer data) {
    delete static_cast<LinuxTray *>(data);
  }
};
} // namespace
#endif

void linux_tray_attach(GtkWindow *window, FlView *view) {
#ifdef MATTER_HAS_APPINDICATOR
  g_autofree gchar *executable = g_file_read_link("/proc/self/exe", nullptr);
  if (!executable)
    return;
  g_autofree gchar *directory = g_path_get_dirname(executable);
  g_autofree gchar *icons =
      g_build_filename(directory, "data", "icons", nullptr);
  g_autofree gchar *icon = g_build_filename(icons, "matter.png", nullptr);
  if (!g_file_test(icon, G_FILE_TEST_IS_REGULAR)) {
    g_warning("Tray icon is missing: %s; closing the window will exit", icon);
    return;
  }
  new LinuxTray(
      window, fl_engine_get_binary_messenger(fl_view_get_engine(view)), icons);
#endif
}
