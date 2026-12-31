#include <dlfcn.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#ifdef HAS_WAYLAND_CLIENT
#include <wayland-client.h>
#endif
#include "my_application.h"

#define RUSTDESK_LIB_PATH "librustdesk.so"
typedef bool (*RustDeskCoreMain)();
bool gIsConnectionManager = false;

void print_help_install_pkg(const char* so);

// The bundle keeps the core library at lib/librustdesk.so next to the
// executable. Resolve that path explicitly instead of relying on the
// runner's RPATH, which repackaged installs may strip.
// https://github.com/rustdesk/rustdesk/discussions/14407
static void* dlopen_bundled_lib() {
  char exe_path[PATH_MAX];
  ssize_t len = readlink("/proc/self/exe", exe_path, sizeof(exe_path) - 1);
  if (len <= 0 || len >= (ssize_t)(sizeof(exe_path) - 1)) return nullptr;
  exe_path[len] = '\0';
  char* last_slash = strrchr(exe_path, '/');
  if (last_slash == nullptr) return nullptr;
  *last_slash = '\0';
  char lib_path[PATH_MAX + sizeof("/lib/" RUSTDESK_LIB_PATH)];
  snprintf(lib_path, sizeof(lib_path), "%s/lib/%s", exe_path, RUSTDESK_LIB_PATH);
  if (access(lib_path, F_OK) != 0) return nullptr;
  void* librustdesk = dlopen(lib_path, RTLD_LAZY);
  if (!librustdesk) {
    char* error = dlerror();
    if (error != nullptr) {
      fprintf(stderr, "Failed to load \"%s\": %s\n", lib_path, error);
    }
  }
  return librustdesk;
}

bool flutter_rustdesk_core_main() {
   void* librustdesk = dlopen_bundled_lib();
   if (!librustdesk) {
      librustdesk = dlopen(RUSTDESK_LIB_PATH, RTLD_LAZY);
   }
   if (!librustdesk) {
      fprintf(stderr,"Failed to load \"librustdesk.so\"\n");
      char* error;
      if ((error = dlerror()) != nullptr) {
        fprintf(stderr, "%s\n", error);
        char* libmissed = strstr(error, ": cannot open shared object file: No such file or directory");
        if (libmissed != nullptr) {
          *libmissed = '\0';
          char* so = strdup(error);
          print_help_install_pkg(so);
          free(so);
        }
      }
     return false;
   }
   auto core_main = (RustDeskCoreMain) dlsym(librustdesk,"rustdesk_core_main");
   char* error;
   if ((error = dlerror()) != nullptr) {
       fprintf(stderr, "Program entry \"rustdesk_core_main\" is not found: %s\n", error);
       return false;
   }
   return core_main();
}

#ifdef HAS_WAYLAND_CLIENT
static void wayland_registry_global(void* data,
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

static void wayland_registry_global_remove(void* data,
                                           struct wl_registry* registry,
                                           uint32_t name) {
  (void)data;
  (void)registry;
  (void)name;
}

static bool wayland_has_data_control() {
  struct wl_display* display = wl_display_connect(nullptr);
  if (display == nullptr) {
    return false;
  }
  bool has_data_control = false;
  struct wl_registry* registry = wl_display_get_registry(display);
  if (registry != nullptr) {
    static const struct wl_registry_listener listener = {
        wayland_registry_global,
        wayland_registry_global_remove,
    };
    wl_registry_add_listener(registry, &listener, &has_data_control);
    wl_display_roundtrip(display);
    wl_registry_destroy(registry);
  }
  wl_display_disconnect(display);
  return has_data_control;
}
#endif

int main(int argc, char** argv) {
  gIsConnectionManager = argc > 1 && strcmp(argv[1], "--cm") == 0;
  if (!flutter_rustdesk_core_main()) {
      return 0;
  }
  const char* gdk_backend = g_getenv("GDK_BACKEND");
  const bool has_explicit_gdk_backend =
      gdk_backend != nullptr && *gdk_backend != '\0';
  if (!has_explicit_gdk_backend && g_getenv("WAYLAND_DISPLAY") &&
      g_getenv("DISPLAY")) {
    // Wayland toplevels cannot set their global position (for --cm).
    // On Wayland compositors without ext_data_control_v1 or zwlr_data_control_v1
    // (such as Ubuntu GNOME Mutter), RustDesk's clipboard backend falls back to
    // X11 (XWayland), and Mutter only bridges Wayland <-> XWayland clipboards
    // while an XWayland window holds focus. Prefer XWayland unless the user
    // explicitly sets GDK_BACKEND.
    bool prefer_xwayland = gIsConnectionManager;
#ifdef HAS_WAYLAND_CLIENT
    if (!prefer_xwayland && !wayland_has_data_control()) {
      prefer_xwayland = true;
    }
#endif
    if (prefer_xwayland) {
      gdk_set_allowed_backends("x11,*");
    }
  }
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}

typedef struct {
  const char* mgr;
  const char* search;
} PkgMgrSearch;

const PkgMgrSearch g_mgrs[] = {
  {
    "apt",
    "apt-file search",
  },
  {
    "dnf",
    "dnf provides",
  },
  {
    "yum",
    "yum provides",
  },
  {
    "zypper",
    "zypper wp",
  },
  {
    "pacman",
    "pacman -Qo",
  },
  {
    NULL,
    NULL,
  },
};

int is_command_exists(const char* command) {
    char* path = getenv("PATH");
    char* path_copy = strdup(path);
    char* dir = strtok(path_copy, ":");

    while (dir != NULL) {
        char command_path[256];
        snprintf(command_path, sizeof(command_path), "%s/%s", dir, command);
        if (access(command_path, X_OK) == 0) {
            free(path_copy);
            return 1;
        }
        dir = strtok(NULL, ":");
    }

    free(path_copy);
    return 0;
}

// We do not automatically search pkg 
// as the search process can be time consuming and update may be required.
void print_help_install_pkg(const char* so)
{
  if (strcmp(so, "libnsl.so.1") == 0) {
    const char* mgr[] = {"yum", "dnf", NULL};
    const char** m = mgr;
    while (*m != NULL) {
      if (is_command_exists(*m)) {
        fprintf(stderr, "Please run \"%s install libnsl\" to install the required package.\n", *m);
        return;
      }
      m++;
    }
  }

  const PkgMgrSearch *mgr_search = g_mgrs;
  while (mgr_search->mgr != NULL) {
      if (is_command_exists(mgr_search->mgr) == 1) {
        fprintf(stderr, "Please run \"%s %s\" to search and install the pkg.\n", mgr_search->search, so);
        break;
      }
      mgr_search++;
  }
}
