#include "wayland_gtk_clipboard.h"

#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include <algorithm>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#if defined(GDK_WINDOWING_WAYLAND) && defined(HAS_WAYLAND_CLIENT)
#include <gdk/gdkwayland.h>
#include <wayland-client.h>
#endif

extern void* flutter_rustdesk_get_lib_handle();

#if defined(GDK_WINDOWING_WAYLAND) && defined(HAS_WAYLAND_CLIENT)

namespace {

constexpr const char* kOwnerMime = "dyn.com.rustdesk.owner";
constexpr size_t kMaxItemBytes = 64 * 1024 * 1024;  // 64 MiB safety cap per MIME item
constexpr guint kReadTimeoutMs = 2000;

struct RustDeskGtkClipboardItem {
  const char* mime;
  const uint8_t* data;
  size_t len;
};

using RustDeskGtkClipboardSetFn = void (*)(const RustDeskGtkClipboardItem* items,
                                           size_t count);
using RustDeskGtkClipboardClearFn = void (*)();
using RegisterFn = void (*)(RustDeskGtkClipboardSetFn set_fn,
                            RustDeskGtkClipboardClearFn clear_fn);
using UnregisterFn = void (*)();
using OnLocalDataFn = bool (*)(const RustDeskGtkClipboardItem* items,
                               size_t count);
using OnRemoteAppliedFn = void (*)();

struct ClipboardEntry {
  std::string mime;
  std::vector<uint8_t> data;
};

struct ClipboardPayload {
  std::vector<ClipboardEntry> items;
};

struct TrackedWindow {
  GtkWindow* window = nullptr;
  gulong focus_in_id = 0;
  gulong focus_out_id = 0;
  gulong destroy_id = 0;
};

struct ReadSession {
  uint64_t seq = 0;
  bool completed = false;
  guint timeout_id = 0;
  size_t pending_reads = 0;
  std::vector<ClipboardEntry> items;
};

struct Bridge {
  bool initialized = false;
  bool active = false;
  bool setting_clipboard = false;
  bool owns_clipboard = false;

  GtkClipboard* clipboard = nullptr;
  gulong owner_change_id = 0;

  RegisterFn register_fn = nullptr;
  UnregisterFn unregister_fn = nullptr;
  OnLocalDataFn on_local_data_fn = nullptr;
  OnRemoteAppliedFn on_remote_applied_fn = nullptr;

  std::vector<TrackedWindow> windows;
  GtkWindow* focused_window = nullptr;

  guint read_idle_id = 0;
  uint64_t current_seq = 0;
  std::shared_ptr<ReadSession> active_read;

  // Owned by GtkClipboard while active; freed in on_clipboard_clear.
  ClipboardPayload* active_owned_payload = nullptr;
  // Latest remote clipboard received while unfocused; flushed on focus-in if
  // local clipboard did not change in the meantime.
  std::unique_ptr<ClipboardPayload> pending_remote;
};

Bridge g_bridge;

void wayland_registry_global(void* data,
                             struct wl_registry* registry,
                             uint32_t name,
                             const char* interface,
                             uint32_t version) {
  (void)registry;
  (void)name;
  (void)version;
  bool* has_data_control = static_cast<bool*>(data);
  if (strcmp(interface, "ext_data_control_manager_v1") == 0 ||
      strcmp(interface, "zwlr_data_control_manager_v1") == 0) {
    *has_data_control = true;
  }
}

void wayland_registry_global_remove(void* data,
                                    struct wl_registry* registry,
                                    uint32_t name) {
  (void)data;
  (void)registry;
  (void)name;
}

bool wayland_display_has_data_control(GdkDisplay* display) {
  struct wl_display* wl_display = gdk_wayland_display_get_wl_display(display);
  if (wl_display == nullptr) {
    return false;
  }
  struct wl_registry* registry = wl_display_get_registry(wl_display);
  if (registry == nullptr) {
    return false;
  }
  bool has_data_control = false;
  static const struct wl_registry_listener listener = {
      wayland_registry_global,
      wayland_registry_global_remove,
  };
  wl_registry_add_listener(registry, &listener, &has_data_control);
  wl_display_roundtrip(wl_display);
  wl_registry_destroy(registry);
  return has_data_control;
}

bool has_any_focused_window() {
  if (g_bridge.focused_window != nullptr) {
    return true;
  }
  for (const auto& tw : g_bridge.windows) {
    if (tw.window != nullptr &&
        (gtk_window_has_toplevel_focus(tw.window) ||
         gtk_window_is_active(tw.window))) {
      return true;
    }
  }
  return false;
}

void cancel_active_read() {
  if (g_bridge.read_idle_id != 0) {
    g_source_remove(g_bridge.read_idle_id);
    g_bridge.read_idle_id = 0;
  }
  if (g_bridge.active_read) {
    if (g_bridge.active_read->timeout_id != 0) {
      g_source_remove(g_bridge.active_read->timeout_id);
      g_bridge.active_read->timeout_id = 0;
    }
    g_bridge.active_read->completed = true;
    g_bridge.active_read.reset();
  }
  ++g_bridge.current_seq;
}

void on_clipboard_get(GtkClipboard* /*clipboard*/,
                      GtkSelectionData* selection_data,
                      guint info,
                      gpointer user_data) {
  auto* payload = static_cast<ClipboardPayload*>(user_data);
  if (payload == nullptr || info >= payload->items.size()) {
    return;
  }
  const auto& item = payload->items[info];
  GdkAtom target = gtk_selection_data_get_target(selection_data);
  if (target == GDK_NONE) {
    target = gdk_atom_intern(item.mime.c_str(), FALSE);
  }
  gtk_selection_data_set(
      selection_data,
      target,
      8,
      item.data.empty() ? reinterpret_cast<const guchar*>("") : item.data.data(),
      static_cast<gint>(item.data.size()));
}

void schedule_async_read();

void on_clipboard_clear(GtkClipboard* /*clipboard*/, gpointer user_data) {
  auto* payload = static_cast<ClipboardPayload*>(user_data);
  bool lost_active_ownership = false;
  if (payload != nullptr && g_bridge.active_owned_payload == payload) {
    g_bridge.active_owned_payload = nullptr;
    g_bridge.owns_clipboard = false;
    lost_active_ownership = true;
  }
  delete payload;
  if (lost_active_ownership && g_bridge.active && !g_bridge.setting_clipboard &&
      has_any_focused_window()) {
    schedule_async_read();
  }
}

bool apply_remote_payload(std::unique_ptr<ClipboardPayload> payload) {
  if (!g_bridge.active || g_bridge.clipboard == nullptr || !payload ||
      payload->items.empty()) {
    return false;
  }

  std::vector<GtkTargetEntry> targets;
  targets.reserve(payload->items.size());
  for (size_t i = 0; i < payload->items.size(); ++i) {
    GtkTargetEntry entry;
    entry.target = const_cast<gchar*>(payload->items[i].mime.c_str());
    entry.flags = 0;
    entry.info = static_cast<guint>(i);
    targets.push_back(entry);
  }

  ClipboardPayload* raw_payload = payload.release();
  g_bridge.setting_clipboard = true;
  gboolean ok = gtk_clipboard_set_with_data(
      g_bridge.clipboard,
      targets.data(),
      static_cast<guint>(targets.size()),
      on_clipboard_get,
      on_clipboard_clear,
      raw_payload);
  g_bridge.setting_clipboard = false;

  if (!ok) {
    delete raw_payload;
    return false;
  }

  g_bridge.active_owned_payload = raw_payload;
  g_bridge.owns_clipboard = true;
  if (g_bridge.on_remote_applied_fn != nullptr) {
    g_bridge.on_remote_applied_fn();
  }
  return true;
}

void flush_pending_remote_if_focused() {
  if (!g_bridge.active || !g_bridge.pending_remote || !has_any_focused_window()) {
    return;
  }
  auto pending = std::move(g_bridge.pending_remote);
  apply_remote_payload(std::move(pending));
}

void finish_read_session(const std::shared_ptr<ReadSession>& session) {
  if (!session || session->completed) {
    return;
  }
  session->completed = true;
  if (session->timeout_id != 0) {
    g_source_remove(session->timeout_id);
    session->timeout_id = 0;
  }
  if (g_bridge.active_read.get() == session.get()) {
    g_bridge.active_read.reset();
  }
  if (!g_bridge.active || session->seq != g_bridge.current_seq ||
      g_bridge.on_local_data_fn == nullptr) {
    return;
  }

  std::vector<RustDeskGtkClipboardItem> c_items;
  c_items.reserve(session->items.size());
  for (const auto& item : session->items) {
    c_items.push_back(RustDeskGtkClipboardItem{
        item.mime.c_str(),
        item.data.empty() ? nullptr : item.data.data(),
        item.data.size(),
    });
  }

  const bool allow_flush_pending_remote =
      g_bridge.on_local_data_fn(c_items.empty() ? nullptr : c_items.data(),
                                c_items.size());
  if (allow_flush_pending_remote) {
    flush_pending_remote_if_focused();
  } else {
    // Local user copied fresh content; discard any deferred remote clipboard.
    g_bridge.pending_remote.reset();
  }
}

gboolean on_read_timeout(gpointer user_data) {
  auto* holder = static_cast<std::shared_ptr<ReadSession>*>(user_data);
  if (holder != nullptr) {
    auto session = *holder;
    if (session) {
      session->timeout_id = 0;
      if (!session->completed) {
        session->completed = true;
        if (g_bridge.active_read.get() == session.get()) {
          g_bridge.active_read.reset();
        }
      }
    }
  }
  return G_SOURCE_REMOVE;
}

void free_read_session_holder(gpointer user_data) {
  delete static_cast<std::shared_ptr<ReadSession>*>(user_data);
}

struct ContentRequestCtx {
  std::shared_ptr<ReadSession> session;
  std::string mime;
};

void on_contents_received(GtkClipboard* /*clipboard*/,
                          GtkSelectionData* selection_data,
                          gpointer user_data) {
  std::unique_ptr<ContentRequestCtx> ctx(
      static_cast<ContentRequestCtx*>(user_data));
  if (!ctx || !ctx->session) {
    return;
  }
  auto& session = ctx->session;
  if (session->completed || !g_bridge.active ||
      session->seq != g_bridge.current_seq) {
    return;
  }

  if (selection_data != nullptr) {
    const gint raw_len = gtk_selection_data_get_length(selection_data);
    if (raw_len > 0 && static_cast<size_t>(raw_len) <= kMaxItemBytes) {
      const guchar* raw_data = gtk_selection_data_get_data(selection_data);
      if (raw_data != nullptr) {
        ClipboardEntry entry;
        entry.mime = std::move(ctx->mime);
        entry.data.assign(raw_data, raw_data + raw_len);
        session->items.push_back(std::move(entry));
      }
    }
  }

  if (session->pending_reads > 0) {
    --session->pending_reads;
  }
  if (session->pending_reads == 0) {
    finish_read_session(session);
  }
}

bool atom_list_contains(const std::vector<std::string>& names,
                        const char* target) {
  for (const auto& n : names) {
    if (n == target) {
      return true;
    }
  }
  return false;
}

void add_first_matching(const std::vector<std::string>& available,
                        const char* const* candidates,
                        size_t candidate_count,
                        std::vector<std::string>& out) {
  for (size_t i = 0; i < candidate_count; ++i) {
    if (atom_list_contains(available, candidates[i])) {
      if (std::find(out.begin(), out.end(), candidates[i]) == out.end()) {
        out.emplace_back(candidates[i]);
      }
      return;
    }
  }
}

void on_targets_received(GtkClipboard* clipboard,
                         GdkAtom* atoms,
                         gint n_atoms,
                         gpointer user_data) {
  std::unique_ptr<std::shared_ptr<ReadSession>> holder(
      static_cast<std::shared_ptr<ReadSession>*>(user_data));
  if (!holder || !(*holder)) {
    return;
  }
  auto session = *holder;
  if (session->completed || !g_bridge.active ||
      session->seq != g_bridge.current_seq) {
    return;
  }

  if (atoms == nullptr || n_atoms <= 0) {
    finish_read_session(session);
    return;
  }

  std::vector<std::string> available;
  available.reserve(static_cast<size_t>(n_atoms));
  for (gint i = 0; i < n_atoms; ++i) {
    gchar* name = gdk_atom_name(atoms[i]);
    if (name != nullptr) {
      if (strcmp(name, kOwnerMime) == 0) {
        g_free(name);
        // RustDesk's own clipboard: skip reading and allow flushing any newer
        // remote payload.
        session->completed = true;
        if (session->timeout_id != 0) {
          g_source_remove(session->timeout_id);
          session->timeout_id = 0;
        }
        if (g_bridge.active_read.get() == session.get()) {
          g_bridge.active_read.reset();
        }
        flush_pending_remote_if_focused();
        return;
      }
      available.emplace_back(name);
      g_free(name);
    }
  }

  static const char* const kFileTargets[] = {
      "x-special/gnome-copied-files",
      "x-special/nautilus-clipboard",
      "text/uri-list",
  };
  static const char* const kTextTargets[] = {
      "text/plain;charset=utf-8",
      "UTF8_STRING",
      "text/plain;charset=UTF-8",
      "text/plain",
      "STRING",
  };
  static const char* const kRasterImageTargets[] = {
      "image/png",
      "image/bmp",
      "image/x-bmp",
      "image/jpeg",
      "image/tiff",
      "image/webp",
  };

  std::vector<std::string> to_request;
  add_first_matching(available, kFileTargets,
                     sizeof(kFileTargets) / sizeof(kFileTargets[0]),
                     to_request);
  add_first_matching(available, kTextTargets,
                     sizeof(kTextTargets) / sizeof(kTextTargets[0]),
                     to_request);
  if (atom_list_contains(available, "text/html")) {
    to_request.emplace_back("text/html");
  }
  if (atom_list_contains(available, "text/rtf")) {
    to_request.emplace_back("text/rtf");
  }
  add_first_matching(available, kRasterImageTargets,
                     sizeof(kRasterImageTargets) / sizeof(kRasterImageTargets[0]),
                     to_request);
  if (atom_list_contains(available, "image/svg+xml")) {
    to_request.emplace_back("image/svg+xml");
  }
  if (atom_list_contains(available, "XML Spreadsheet")) {
    to_request.emplace_back("XML Spreadsheet");
  }

  if (to_request.empty()) {
    finish_read_session(session);
    return;
  }

  session->pending_reads = to_request.size();
  for (const auto& mime : to_request) {
    auto* ctx = new ContentRequestCtx{session, mime};
    GdkAtom atom = gdk_atom_intern(mime.c_str(), FALSE);
    gtk_clipboard_request_contents(clipboard, atom, on_contents_received, ctx);
  }
}

void start_async_read_now() {
  if (!g_bridge.active || g_bridge.clipboard == nullptr) {
    return;
  }
  if (g_bridge.setting_clipboard) {
    return;
  }
  if (g_bridge.owns_clipboard) {
    // RustDesk owns the current selection; flush any newer remote payload if
    // queued while unfocused and never echo back to remote.
    flush_pending_remote_if_focused();
    return;
  }
  if (!has_any_focused_window()) {
    return;
  }

  cancel_active_read();

  auto session = std::make_shared<ReadSession>();
  session->seq = g_bridge.current_seq;
  session->timeout_id = g_timeout_add_full(
      G_PRIORITY_DEFAULT,
      kReadTimeoutMs,
      on_read_timeout,
      new std::shared_ptr<ReadSession>(session),
      free_read_session_holder);
  g_bridge.active_read = session;

  gtk_clipboard_request_targets(
      g_bridge.clipboard,
      on_targets_received,
      new std::shared_ptr<ReadSession>(session));
}

gboolean on_scheduled_read_idle(gpointer /*user_data*/) {
  g_bridge.read_idle_id = 0;
  start_async_read_now();
  return G_SOURCE_REMOVE;
}

void schedule_async_read() {
  if (!g_bridge.active || g_bridge.setting_clipboard) {
    return;
  }
  if (g_bridge.read_idle_id == 0) {
    g_bridge.read_idle_id = g_idle_add(on_scheduled_read_idle, nullptr);
  }
}

void on_clipboard_owner_change(GtkClipboard* /*clipboard*/,
                               GdkEventOwnerChange* /*event*/,
                               gpointer /*user_data*/) {
  if (!g_bridge.active || g_bridge.setting_clipboard ||
      g_bridge.owns_clipboard) {
    return;
  }
  if (has_any_focused_window()) {
    schedule_async_read();
  }
}

gboolean on_window_focus_in_after(GtkWidget* widget,
                                  GdkEventFocus* /*event*/,
                                  gpointer /*user_data*/) {
  if (!g_bridge.active || !GTK_IS_WINDOW(widget)) {
    return FALSE;
  }
  g_bridge.focused_window = GTK_WINDOW(widget);
  schedule_async_read();
  return FALSE;
}

gboolean on_window_focus_out_after(GtkWidget* widget,
                                   GdkEventFocus* /*event*/,
                                   gpointer /*user_data*/) {
  if (GTK_IS_WINDOW(widget) && g_bridge.focused_window == GTK_WINDOW(widget)) {
    g_bridge.focused_window = nullptr;
  }
  return FALSE;
}

void on_window_destroy(GtkWidget* widget, gpointer /*user_data*/) {
  if (!GTK_IS_WINDOW(widget)) {
    return;
  }
  GtkWindow* win = GTK_WINDOW(widget);
  if (g_bridge.focused_window == win) {
    g_bridge.focused_window = nullptr;
  }
  g_bridge.windows.erase(
      std::remove_if(g_bridge.windows.begin(), g_bridge.windows.end(),
                     [win](const TrackedWindow& tw) { return tw.window == win; }),
      g_bridge.windows.end());
}

gboolean on_set_clipboard_idle(gpointer user_data) {
  auto* payload = static_cast<ClipboardPayload*>(user_data);
  if (!g_bridge.active || payload == nullptr || payload->items.empty()) {
    return G_SOURCE_REMOVE;
  }
  // Move items out so GDestroyNotify still frees the outer struct safely.
  auto owned = std::make_unique<ClipboardPayload>();
  owned->items = std::move(payload->items);

  if (has_any_focused_window()) {
    cancel_active_read();
    g_bridge.pending_remote.reset();
    apply_remote_payload(std::move(owned));
  } else {
    g_bridge.pending_remote = std::move(owned);
  }
  return G_SOURCE_REMOVE;
}

void free_clipboard_payload(gpointer user_data) {
  delete static_cast<ClipboardPayload*>(user_data);
}

gboolean on_clear_clipboard_idle(gpointer /*user_data*/) {
  g_bridge.pending_remote.reset();
  if (g_bridge.active && g_bridge.clipboard != nullptr &&
      g_bridge.owns_clipboard) {
    g_bridge.setting_clipboard = true;
    gtk_clipboard_clear(g_bridge.clipboard);
    g_bridge.setting_clipboard = false;
  }
  return G_SOURCE_REMOVE;
}

// Invoked from Rust background threads. Must deep-copy items immediately and
// marshal onto the GTK main loop.
void rust_set_clipboard_callback(const RustDeskGtkClipboardItem* items,
                                 size_t count) {
  if (items == nullptr || count == 0) {
    return;
  }
  auto* payload = new ClipboardPayload();
  payload->items.reserve(count);
  for (size_t i = 0; i < count; ++i) {
    if (items[i].mime == nullptr) {
      continue;
    }
    ClipboardEntry entry;
    entry.mime = items[i].mime;
    if (items[i].len > 0 && items[i].data != nullptr) {
      entry.data.assign(items[i].data, items[i].data + items[i].len);
    }
    payload->items.push_back(std::move(entry));
  }
  if (payload->items.empty()) {
    delete payload;
    return;
  }
  g_idle_add_full(G_PRIORITY_DEFAULT_IDLE,
                  on_set_clipboard_idle,
                  payload,
                  free_clipboard_payload);
}

// Invoked from Rust background threads.
void rust_clear_clipboard_callback() {
  g_idle_add(on_clear_clipboard_idle, nullptr);
}

}  // namespace

void wayland_gtk_clipboard_init(GtkWindow* main_window, bool is_cm) {
  if (g_bridge.initialized || is_cm || main_window == nullptr) {
    return;
  }
  g_bridge.initialized = true;

  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(main_window));
  if (display == nullptr || !GDK_IS_WAYLAND_DISPLAY(display)) {
    return;
  }
  if (wayland_display_has_data_control(display)) {
    return;
  }

  void* lib = flutter_rustdesk_get_lib_handle();
  if (lib == nullptr) {
    return;
  }

  auto reg_fn = reinterpret_cast<RegisterFn>(
      dlsym(lib, "rustdesk_gtk_clipboard_register"));
  auto unreg_fn = reinterpret_cast<UnregisterFn>(
      dlsym(lib, "rustdesk_gtk_clipboard_unregister"));
  auto on_local_fn = reinterpret_cast<OnLocalDataFn>(
      dlsym(lib, "rustdesk_gtk_clipboard_on_local_data"));
  auto on_remote_fn = reinterpret_cast<OnRemoteAppliedFn>(
      dlsym(lib, "rustdesk_gtk_clipboard_on_remote_applied"));
  if (reg_fn == nullptr || unreg_fn == nullptr || on_local_fn == nullptr ||
      on_remote_fn == nullptr) {
    fprintf(stderr,
            "Native GTK Wayland clipboard symbols not found in librustdesk.so\n");
    return;
  }

  GtkClipboard* clipboard =
      gtk_clipboard_get_for_display(display, GDK_SELECTION_CLIPBOARD);
  if (clipboard == nullptr) {
    return;
  }

  g_bridge.clipboard = clipboard;
  g_bridge.register_fn = reg_fn;
  g_bridge.unregister_fn = unreg_fn;
  g_bridge.on_local_data_fn = on_local_fn;
  g_bridge.on_remote_applied_fn = on_remote_fn;
  g_bridge.active = true;

  g_bridge.owner_change_id = g_signal_connect(
      clipboard,
      "owner-change",
      G_CALLBACK(on_clipboard_owner_change),
      nullptr);

  g_bridge.register_fn(rust_set_clipboard_callback,
                       rust_clear_clipboard_callback);
  wayland_gtk_clipboard_track_window(main_window);
}

void wayland_gtk_clipboard_track_window(GtkWindow* window) {
  if (!g_bridge.active || window == nullptr) {
    return;
  }
  for (const auto& tw : g_bridge.windows) {
    if (tw.window == window) {
      return;
    }
  }
  TrackedWindow tw;
  tw.window = window;
  tw.focus_in_id = g_signal_connect_after(
      window, "focus-in-event", G_CALLBACK(on_window_focus_in_after), nullptr);
  tw.focus_out_id = g_signal_connect_after(
      window, "focus-out-event", G_CALLBACK(on_window_focus_out_after), nullptr);
  tw.destroy_id = g_signal_connect(
      window, "destroy", G_CALLBACK(on_window_destroy), nullptr);
  g_bridge.windows.push_back(tw);

  if (gtk_window_has_toplevel_focus(window) || gtk_window_is_active(window)) {
    g_bridge.focused_window = window;
    schedule_async_read();
  }
}

void wayland_gtk_clipboard_shutdown() {
  if (!g_bridge.active) {
    return;
  }
  g_bridge.active = false;

  if (g_bridge.unregister_fn != nullptr) {
    g_bridge.unregister_fn();
  }

  cancel_active_read();
  g_bridge.pending_remote.reset();
  g_bridge.focused_window = nullptr;

  if (g_bridge.clipboard != nullptr && g_bridge.owner_change_id != 0) {
    g_signal_handler_disconnect(g_bridge.clipboard, g_bridge.owner_change_id);
    g_bridge.owner_change_id = 0;
  }

  for (const auto& tw : g_bridge.windows) {
    if (tw.window != nullptr) {
      if (tw.focus_in_id != 0) {
        g_signal_handler_disconnect(tw.window, tw.focus_in_id);
      }
      if (tw.focus_out_id != 0) {
        g_signal_handler_disconnect(tw.window, tw.focus_out_id);
      }
      if (tw.destroy_id != 0) {
        g_signal_handler_disconnect(tw.window, tw.destroy_id);
      }
    }
  }
  g_bridge.windows.clear();

  if (g_bridge.clipboard != nullptr && g_bridge.owns_clipboard) {
    g_bridge.setting_clipboard = true;
    gtk_clipboard_clear(g_bridge.clipboard);
    g_bridge.setting_clipboard = false;
  }
  g_bridge.clipboard = nullptr;
}

#else

void wayland_gtk_clipboard_init(GtkWindow* /*main_window*/, bool /*is_cm*/) {}
void wayland_gtk_clipboard_track_window(GtkWindow* /*window*/) {}
void wayland_gtk_clipboard_shutdown() {}

#endif
