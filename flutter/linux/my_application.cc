#include "my_application.h"

#include "bump_mouse.h"
#include "cm_status_bar.h"
#include "wayland_gtk_clipboard.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif
#if defined(__aarch64__) && defined(GDK_WINDOWING_WAYLAND) && defined(GDK_WINDOWING_X11)
#include <gdk/gdkwayland.h>
#define HAS_ARM64_XWAYLAND_FALLBACK
#endif
#if defined(GDK_WINDOWING_WAYLAND) && defined(HAS_KEYBOARD_SHORTCUTS_INHIBIT)
#include "wayland_shortcuts_inhibit.h"
#endif

#include <desktop_multi_window/desktop_multi_window_plugin.h>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* main_window;
  FlMethodChannel* host_channel;
  CmStatusBar* cm_status_bar;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

void host_channel_call_handler(FlMethodChannel* channel, FlMethodCall* method_call, gpointer user_data);

GtkWidget *find_gl_area(GtkWidget *widget);
GtkWidget *find_event_box(GtkWidget *widget);
void try_set_transparent(GtkWindow* window, GdkScreen* screen, FlView* view);

struct HostDragState {
  GtkWidget* event_box;
  bool is_dragging;
  bool has_button_press;
  gdouble press_x;
  gdouble press_y;
  guint press_button;
  guint32 press_time;
};

static void host_drag_state_destroy(gpointer data) {
  HostDragState* state = static_cast<HostDragState*>(data);
  if (state == nullptr) return;
  if (state->event_box != nullptr) {
    g_object_remove_weak_pointer(G_OBJECT(state->event_box),
                                 reinterpret_cast<gpointer*>(&state->event_box));
  }
  g_free(state);
}

static gboolean on_host_drag_event_box_after(GtkWidget* widget,
                                             GdkEvent* event,
                                             gpointer user_data) {
  HostDragState* state = static_cast<HostDragState*>(user_data);
  if (state == nullptr || event == nullptr) return FALSE;
  if (event->type == GDK_BUTTON_PRESS && event->button.button == 1) {
    state->press_x = event->button.x;
    state->press_y = event->button.y;
    state->press_button = event->button.button;
    state->press_time = event->button.time;
    state->has_button_press = true;
  } else if (event->type == GDK_BUTTON_RELEASE && event->button.button == 1) {
    state->is_dragging = false;
  }
  return FALSE;
}

static gboolean on_host_drag_window_after(GtkWidget* widget,
                                          GdkEvent* event,
                                          gpointer user_data) {
  HostDragState* state = static_cast<HostDragState*>(user_data);
  if (state == nullptr || event == nullptr) return FALSE;
  if (event->type == GDK_ENTER_NOTIFY && state->is_dragging) {
    state->is_dragging = false;
    if (state->event_box != nullptr) {
      GdkEventButton* release =
          reinterpret_cast<GdkEventButton*>(gdk_event_new(GDK_BUTTON_RELEASE));
      release->window = gtk_widget_get_window(state->event_box);
      if (release->window != nullptr) {
        g_object_ref(release->window);
      }
      release->send_event = TRUE;
      release->time = event->crossing.time;
      release->x = state->press_x;
      release->y = state->press_y;
      release->button = state->press_button != 0 ? state->press_button : 1;
      release->type = GDK_BUTTON_RELEASE;
      gboolean handled = FALSE;
      g_signal_emit_by_name(state->event_box, "button-release-event", release,
                            &handled);
      gdk_event_free(reinterpret_cast<GdkEvent*>(release));
    }
  }
  return FALSE;
}

static void host_drag_init_for_window(GtkWindow* window, FlView* view) {
  if (g_object_get_data(G_OBJECT(window), "host-drag-state") != nullptr) return;
  HostDragState* state = g_new0(HostDragState, 1);
  state->event_box = find_event_box(GTK_WIDGET(view));
  if (state->event_box != nullptr) {
    g_object_add_weak_pointer(G_OBJECT(state->event_box),
                              reinterpret_cast<gpointer*>(&state->event_box));
    g_signal_connect(state->event_box, "event-after",
                     G_CALLBACK(on_host_drag_event_box_after), state);
  } else {
    g_signal_connect(window, "event-after",
                     G_CALLBACK(on_host_drag_event_box_after), state);
  }
  g_signal_connect(window, "event-after",
                   G_CALLBACK(on_host_drag_window_after), state);
  g_object_set_data_full(G_OBJECT(window), "host-drag-state", state,
                         host_drag_state_destroy);
}

// Added in Flutter 3.27. Declared weak so that this builds with Flutter 3.24,
// where it is NULL.
extern "C" void fl_view_set_background_color(FlView* view,
                                             const GdkRGBA* color)
    __attribute__((weak));

extern bool gIsConnectionManager;

// --- Side mouse button support (back/forward) ---
// Flutter's Linux embedder doesn't deliver X11 button 8/9 events to Dart.
// We intercept them via GDK and forward through a dedicated platform channel.

static const char* kSideButtonChannelName = "org.rustdesk.rustdesk/side_buttons";

static gboolean on_side_button_event(GtkWidget* widget, GdkEventButton* event, gpointer user_data) {
  if (event->button != 8 && event->button != 9) {
    return FALSE;
  }
  // Ignore GDK_2BUTTON_PRESS / GDK_3BUTTON_PRESS (double/triple-click synthetic
  // events) - only handle real press and release.
  if (event->type != GDK_BUTTON_PRESS && event->type != GDK_BUTTON_RELEASE) {
    return FALSE;
  }

  FlMethodChannel* channel = FL_METHOD_CHANNEL(user_data);
  if (channel == NULL) return FALSE;

  g_autoptr(FlValue) args = fl_value_new_map();
  fl_value_set_string_take(args, "button",
    fl_value_new_string(event->button == 8 ? "back" : "forward"));
  fl_value_set_string_take(args, "type",
    fl_value_new_string(event->type == GDK_BUTTON_PRESS ? "down" : "up"));

  fl_method_channel_invoke_method(channel, "onSideMouseButton", args,
    NULL, NULL, NULL);

  return TRUE;
}

static FlMethodChannel* side_buttons_create_channel(FlEngine* engine) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  return fl_method_channel_new(
    fl_engine_get_binary_messenger(engine),
    kSideButtonChannelName,
    FL_METHOD_CODEC(codec));
}

static void side_buttons_channel_destroy(gpointer data) {
  g_object_unref(data);
}

static void side_buttons_init_for_window(GtkWindow* window, FlMethodChannel* channel) {
  // Guard against double-initialization (would leave dangling signal user_data).
  if (g_object_get_data(G_OBJECT(window), "side-buttons-channel") != NULL) return;

  gtk_widget_add_events(GTK_WIDGET(window),
    GDK_BUTTON_PRESS_MASK | GDK_BUTTON_RELEASE_MASK);
  // Store channel on the window so it stays alive and is freed with the window.
  g_object_set_data_full(G_OBJECT(window), "side-buttons-channel",
    g_object_ref(channel), side_buttons_channel_destroy);
  g_signal_connect(window, "button-press-event",
    G_CALLBACK(on_side_button_event), channel);
  g_signal_connect(window, "button-release-event",
    G_CALLBACK(on_side_button_event), channel);
}

static void on_subwindow_created(FlPluginRegistry* registry) {
#if defined(GDK_WINDOWING_WAYLAND) && defined(HAS_KEYBOARD_SHORTCUTS_INHIBIT)
  wayland_shortcuts_inhibit_register_channel(FL_VIEW(registry));
#endif
  // Set up side button forwarding for sub-windows.
  if (registry == NULL || !FL_IS_VIEW(registry)) return;
  FlView* view = FL_VIEW(registry);
  GtkWidget* toplevel = gtk_widget_get_toplevel(GTK_WIDGET(view));
  if (toplevel != NULL && GTK_IS_WINDOW(toplevel)) {
    wayland_gtk_clipboard_track_window(GTK_WINDOW(toplevel));
    FlMethodChannel* channel = side_buttons_create_channel(fl_view_get_engine(view));
    if (channel == NULL) return;
    side_buttons_init_for_window(GTK_WINDOW(toplevel), channel);
    g_object_unref(channel);  // window now owns a ref via g_object_set_data_full
  }
}

GtkWidget *find_gl_area(GtkWidget *widget);

#ifdef HAS_ARM64_XWAYLAND_FALLBACK
// On headless Raspberry Pi 5 desktops GTK can lack an EGL config for the
// window's visual (#17574). Check before Flutter realizes its GL area, or
// Dart (including --cm IPC) never starts. GDK caches the paint context.
static void try_xwayland_for_missing_gl_config(GtkWindow* window) {
  GtkWidget* widget = GTK_WIDGET(window);
  const char* display = g_getenv("DISPLAY");
  if (!display || !*display || g_getenv("GDK_BACKEND") ||
      !GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(widget))) {
    return;
  }

  g_autoptr(GError) error = nullptr;
  g_autoptr(GdkGLContext) context =
      gdk_window_create_gl_context(gtk_widget_get_window(widget), &error);
  if (context || !g_error_matches(error, GDK_GL_ERROR, GDK_GL_ERROR_UNSUPPORTED_FORMAT)) {
    return;
  }

  GdkDisplay* x11 = gdk_display_open(display);
  if (x11 && GDK_IS_X11_DISPLAY(x11)) {
    gdk_display_manager_set_default_display(gdk_display_manager_get(), x11);
    gtk_window_set_screen(window, gdk_display_get_default_screen(x11));
  }
}
#endif

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  self->main_window = window;
  g_object_add_weak_pointer(G_OBJECT(window),
                            reinterpret_cast<gpointer*>(&self->main_window));
  gtk_window_set_decorated(window, FALSE);
  // try setting icon for rustdesk, which uses the system cache
  GtkIconTheme* theme = gtk_icon_theme_get_default();
  gint icons[4] = {256, 128, 64, 32};
  for (int i = 0; i < 4; i++) {
    GdkPixbuf* icon = gtk_icon_theme_load_icon(theme, "rustdesk", icons[i], GTK_ICON_LOOKUP_NO_SVG, NULL);
    if (icon != nullptr) {
      gtk_window_set_icon(window, icon);
    }
  }
  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
  GdkScreen* screen = NULL;
#ifdef GDK_WINDOWING_X11
  screen = gtk_window_get_screen(window);
  if (screen != NULL && GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "rustdesk");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "rustdesk");
  }

  // auto bdw = bitsdojo_window_from(window); // <--- add this line
  // bdw->setCustomFrame(true);               // <-- add this line
  int width = 800, height = 600;
  if (gIsConnectionManager) {
    // Match kCmBadgeWindowSize before Mutter places the first mapped window.
    width = 216;
    height = 44;
  }
  gtk_window_set_default_size(window, width, height);   // <-- comment this line
  // gtk_widget_show(GTK_WIDGET(window));
  gtk_widget_set_opacity(GTK_WIDGET(window), 0);

  wayland_gtk_clipboard_init(window, gIsConnectionManager);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  try_set_transparent(window, gtk_window_get_screen(window), view);
  gtk_widget_show(GTK_WIDGET(window));
#ifdef HAS_ARM64_XWAYLAND_FALLBACK
  try_xwayland_for_missing_gl_config(window);
#endif
  gtk_widget_show(GTK_WIDGET(view));

  // Register callback for sub-windows created by desktop_multi_window plugin.
  // Handles both Wayland shortcuts inhibition (guarded inside) and side button
  // forwarding. Safe to call on X11-only builds - the plugin just stores the
  // callback pointer regardless of windowing system.
  desktop_multi_window_plugin_set_window_created_callback(
      (WindowCreatedCallback)on_subwindow_created);

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->host_channel = fl_method_channel_new(
    fl_engine_get_binary_messenger(fl_view_get_engine(view)),
    "org.rustdesk.rustdesk/host",
    FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
    self->host_channel,
    host_channel_call_handler,
    self,
    nullptr);

  if (gIsConnectionManager) {
    self->cm_status_bar = cm_status_bar_new(self->host_channel);
  }

  // Forward side mouse button events (back/forward) to Dart on the main window.
  FlMethodChannel* side_channel = side_buttons_create_channel(fl_view_get_engine(view));
  side_buttons_init_for_window(window, side_channel);
  g_object_unref(side_channel);

  // Track primary button press timestamps and synthesize button release after WM move drags.
  host_drag_init_for_window(window, view);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application, gchar*** arguments, int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
     g_warning("Failed to register: %s", error->message);
     *exit_status = 1;
     return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  wayland_gtk_clipboard_shutdown();
  if (self->main_window != nullptr) {
    g_object_remove_weak_pointer(G_OBJECT(self->main_window),
                                 reinterpret_cast<gpointer*>(&self->main_window));
    self->main_window = nullptr;
  }
  if (self->cm_status_bar != nullptr) {
    cm_status_bar_destroy(self->cm_status_bar);
    self->cm_status_bar = nullptr;
  }
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->host_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     "flags", G_APPLICATION_NON_UNIQUE,
                                     nullptr));
}

void host_channel_call_handler(FlMethodChannel* channel, FlMethodCall* method_call, gpointer user_data)
{
  if (strcmp(fl_method_call_get_name(method_call), "bumpMouse") == 0) {
    FlValue *args = fl_method_call_get_args(method_call);

    FlValue *dxValue = nullptr;
    FlValue *dyValue = nullptr;

    switch (fl_value_get_type(args))
    {
      case FL_VALUE_TYPE_MAP:
      {
        dxValue = fl_value_lookup_string(args, "dx");
        dyValue = fl_value_lookup_string(args, "dy");

        break;
      }
      case FL_VALUE_TYPE_LIST:
      {
        int listSize = fl_value_get_length(args);

        dxValue = (listSize >= 1) ? fl_value_get_list_value(args, 0) : nullptr;
        dyValue = (listSize >= 2) ? fl_value_get_list_value(args, 1) : nullptr;

        break;
      }

      default: break;
    }

    int dx = 0, dy = 0;

    if (dxValue && (fl_value_get_type(dxValue) == FL_VALUE_TYPE_INT)) {
      dx = fl_value_get_int(dxValue);
    }

    if (dyValue && (fl_value_get_type(dyValue) == FL_VALUE_TYPE_INT)) {
      dy = fl_value_get_int(dyValue);
    }

    bool result = bump_mouse(dx, dy);

    FlValue *result_value = fl_value_new_bool(result);

    GError *error = nullptr;

    if (!fl_method_call_respond_success(method_call, result_value, &error)) {
      g_warning("Failed to send Flutter Platform Channel response: %s", error->message);
      g_error_free(error);
    }

    fl_value_unref(result_value);
  } else if (strcmp(fl_method_call_get_name(method_call), "setCmBounds") == 0) {
    bool applied = false;
#ifdef GDK_WINDOWING_X11
    FlValue* args = fl_method_call_get_args(method_call);
    GList* windows = gtk_application_get_windows(GTK_APPLICATION(user_data));
    if (gIsConnectionManager && windows && args &&
        fl_value_get_type(args) == FL_VALUE_TYPE_INT32_LIST && fl_value_get_length(args) == 4) {
      GdkWindow* window = gtk_widget_get_window(GTK_WIDGET(windows->data));
      const int32_t* rect = fl_value_get_int32_list(args);
      if (window && GDK_IS_X11_WINDOW(window) && rect[2] > 0 && rect[3] > 0) {
        // A separate move is clamped to the old, expanded size by Mutter.
        // Submit one X11 configure request so the bottom-right anchor stays put.
        gdk_window_move_resize(window, rect[0], rect[1], rect[2], rect[3]);
        applied = true;
      }
    }
#endif
    g_autoptr(FlValue) result = fl_value_new_bool(applied);
    fl_method_call_respond_success(method_call, result, nullptr);
  } else if (strcmp(fl_method_call_get_name(method_call), "startDragging") == 0) {
    bool ok = false;
    MyApplication* self = MY_APPLICATION(user_data);
    GList* windows =
        self != nullptr ? gtk_application_get_windows(GTK_APPLICATION(self)) : nullptr;
    GtkWindow* window =
        (windows != nullptr && GTK_IS_WINDOW(windows->data)) ? GTK_WINDOW(windows->data) : nullptr;
    if (window != nullptr) {
      GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
      GdkScreen* screen = gtk_window_get_screen(window);
      GdkDisplay* display = screen != nullptr ? gdk_screen_get_display(screen) : nullptr;
      GdkSeat* seat = display != nullptr ? gdk_display_get_default_seat(display) : nullptr;
      GdkDevice* device = seat != nullptr ? gdk_seat_get_pointer(seat) : nullptr;
      if (gdk_window != nullptr && device != nullptr) {
        gint root_x = 0, root_y = 0;
        gdk_device_get_position(device, nullptr, &root_x, &root_y);
        // window_manager truncates g_get_monotonic_time() (microseconds) to guint32,
        // which can lag behind the X11 server millisecond clock and cause Mutter to
        // ignore _NET_WM_MOVERESIZE. Prefer the recorded button-press timestamp,
        // falling back to GTK event time or X11 server time.
        HostDragState* drag_state = static_cast<HostDragState*>(
            g_object_get_data(G_OBJECT(window), "host-drag-state"));
        guint32 timestamp = GDK_CURRENT_TIME;
        if (drag_state != nullptr && drag_state->has_button_press &&
            drag_state->press_time != GDK_CURRENT_TIME) {
          timestamp = drag_state->press_time;
        } else {
          timestamp = gtk_get_current_event_time();
        }
#ifdef GDK_WINDOWING_X11
        if (timestamp == GDK_CURRENT_TIME && GDK_IS_X11_WINDOW(gdk_window)) {
          timestamp = gdk_x11_get_server_time(gdk_window);
        }
#endif
        if (drag_state != nullptr) {
          drag_state->is_dragging = true;
        }
        gtk_window_begin_move_drag(window, 1, root_x, root_y, timestamp);
        ok = true;
      }
    }
    g_autoptr(FlValue) result_value = fl_value_new_bool(ok);
    GError* error = nullptr;
    if (!fl_method_call_respond_success(method_call, result_value, &error)) {
      g_warning("Failed to send Flutter Platform Channel response: %s", error->message);
      g_error_free(error);
    }
  } else if (strcmp(fl_method_call_get_name(method_call), "presentMainWindow") == 0) {
    bool ok = false;
    MyApplication* self = MY_APPLICATION(user_data);
    GtkWindow* window = self != nullptr ? self->main_window : nullptr;
    if (window == nullptr && self != nullptr) {
      GList* windows = gtk_application_get_windows(GTK_APPLICATION(self));
      if (windows != nullptr && GTK_IS_WINDOW(windows->data)) {
        window = GTK_WINDOW(windows->data);
      }
    }
    if (window != nullptr) {
      const gchar* startup_id = nullptr;
      FlValue* args = fl_method_call_get_args(method_call);
      if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
        FlValue* sid = fl_value_lookup_string(args, "startupId");
        if (sid != nullptr && fl_value_get_type(sid) == FL_VALUE_TYPE_STRING) {
          startup_id = fl_value_get_string(sid);
        }
      }
      gtk_window_deiconify(window);
      gtk_widget_show(GTK_WIDGET(window));
      if (startup_id != nullptr && startup_id[0] != '\0') {
        gtk_window_set_startup_id(window, startup_id);
        gtk_window_present(window);
      } else {
#ifdef GDK_WINDOWING_X11
        GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
        if (gdk_window != nullptr && GDK_IS_X11_WINDOW(gdk_window)) {
          gtk_window_present_with_time(window, gdk_x11_get_server_time(gdk_window));
        } else {
          gtk_window_present(window);
        }
#else
        gtk_window_present(window);
#endif
      }
      ok = true;
    }
    g_autoptr(FlValue) result = fl_value_new_bool(ok);
    fl_method_call_respond_success(method_call, result, nullptr);
  } else if (strcmp(fl_method_call_get_name(method_call), "initCmStatusBar") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    cm_status_bar_handle_init(self != nullptr ? self->cm_status_bar : nullptr,
                              method_call);
  } else if (strcmp(fl_method_call_get_name(method_call), "updateCmStatusBar") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    cm_status_bar_handle_update(self != nullptr ? self->cm_status_bar : nullptr,
                                method_call);
  } else if (strcmp(fl_method_call_get_name(method_call), "clearCmStatusBar") == 0) {
    MyApplication* self = MY_APPLICATION(user_data);
    cm_status_bar_handle_clear(self != nullptr ? self->cm_status_bar : nullptr,
                               method_call);
  } else {
    g_autoptr(FlMethodResponse) response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
    fl_method_call_respond(method_call, response, nullptr);
  }
}

GtkWidget *find_event_box(GtkWidget *widget)
{
  if (GTK_IS_EVENT_BOX(widget)) {
    return widget;
  }

  if (GTK_IS_CONTAINER(widget)) {
    GList *children = gtk_container_get_children(GTK_CONTAINER(widget));
    for (GList *iter = children; iter != NULL; iter = g_list_next(iter)) {
      GtkWidget *child = GTK_WIDGET(iter->data);
      GtkWidget *event_box = find_event_box(child);
      if (event_box != NULL) {
        g_list_free(children);
        return event_box;
      }
    }
    g_list_free(children);
  }

  return NULL;
}

GtkWidget *find_gl_area(GtkWidget *widget)
{
  if (GTK_IS_GL_AREA(widget)) {
    return widget;
  }

  if (GTK_IS_CONTAINER(widget)) {
    GList *children = gtk_container_get_children(GTK_CONTAINER(widget));
    for (GList *iter = children; iter != NULL; iter = g_list_next(iter)) {
      GtkWidget *child = GTK_WIDGET(iter->data);
      GtkWidget *gl_area = find_gl_area(child);
      if (gl_area != NULL) {
        g_list_free(children);
        return gl_area;
      }
    }
    g_list_free(children);
  }

  return NULL;
}

// https://github.com/flutter/flutter/issues/152154
// Remove this workaround when flutter version is updated.
void try_set_transparent(GtkWindow* window, GdkScreen* screen, FlView* view)
{
  GtkWidget *gl_area = NULL;

  printf("Try setting transparent\n");

  gl_area = find_gl_area(GTK_WIDGET(view));
  if (gl_area != NULL) {
    gtk_gl_area_set_has_alpha(GTK_GL_AREA(gl_area), TRUE);
  }

  // Flutter >= 3.27 sets up its GtkGLArea for transparency itself (newer
  // versions do not use one), but fills the view with an opaque black
  // background unless a transparent background color is set.
  if (fl_view_set_background_color != NULL) {
    const GdkRGBA transparent = {0.0, 0.0, 0.0, 0.0};
    fl_view_set_background_color(view, &transparent);
  }

  if (screen != NULL) {
    GdkVisual *visual = NULL;
    gtk_widget_set_app_paintable(GTK_WIDGET(window), TRUE);
    visual = gdk_screen_get_rgba_visual(screen);
    if (visual != NULL && gdk_screen_is_composited(screen)) {
      gtk_widget_set_visual(GTK_WIDGET(window), visual);
    }
  }
}
