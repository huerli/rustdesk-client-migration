#ifndef RUSTDESK_WAYLAND_GTK_CLIPBOARD_H_
#define RUSTDESK_WAYLAND_GTK_CLIPBOARD_H_

#include <gtk/gtk.h>

// Initializes the native GTK Wayland clipboard bridge when the desktop GUI runs
// natively on a Wayland compositor without ext_data_control_v1 or
// zwlr_data_control_v1 (such as Ubuntu GNOME Mutter 46). No-op on X11, XWayland,
// --cm, or compositors that support Wayland data-control protocols.
void wayland_gtk_clipboard_init(GtkWindow* main_window, bool is_cm);

// Attaches focus and lifecycle listeners to a newly created top-level window
// (such as desktop_multi_window remote desktop, terminal, or file transfer
// windows) so clipboard sync reacts immediately whenever any window gains focus.
void wayland_gtk_clipboard_track_window(GtkWindow* window);

// Unregisters callbacks from librustdesk.so and tears down all GLib timers,
// signal handlers, and cached payloads.
void wayland_gtk_clipboard_shutdown();

#endif  // RUSTDESK_WAYLAND_GTK_CLIPBOARD_H_
