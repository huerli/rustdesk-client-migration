// Linux implementation of the texture_rgba_renderer channel and its Rust FFI.
// Rust passes the opaque handle back from a decoder thread, potentially after
// the window that created the texture has already gone away.
#include <texture_rgba_renderer/texture_rgba_renderer_plugin.h>

#if defined(__GLIBC__)
#include <malloc.h>
#endif
#include <cstring>
#include <mutex>
#include <unordered_map>
#include <vector>

struct Frame {
  guint8* data;
  gsize length;
  guint32 width, height;
};

struct FrameTexture {
  FlPixelBufferTexture parent;
  FlTextureRegistrar* registrar;
  GdkGLContext* share_context;
  GMutex mutex;
  Frame displayed, pending;
  gboolean ready, closed;
};

struct FrameTextureClass {
  FlPixelBufferTextureClass parent;
};

G_DEFINE_TYPE(FrameTexture, frame_texture, fl_pixel_buffer_texture_get_type())

static gboolean copy_pixels(FlPixelBufferTexture* base, const uint8_t** pixels,
                            uint32_t* width, uint32_t* height, GError** error) {
  auto* texture = reinterpret_cast<FrameTexture*>(base);
  g_mutex_lock(&texture->mutex);
  // Flutter creates the GL texture on the raster thread. Remember its share
  // group, not the raster context itself, which may still be current there.
  if (!texture->share_context) {
    auto* current = gdk_gl_context_get_current();
    auto* shared = current ? gdk_gl_context_get_shared_context(current) : nullptr;
    if (shared) texture->share_context = GDK_GL_CONTEXT(g_object_ref(shared));
  }
  // Flutter reads the returned pointer after this callback. Only recycle that
  // buffer when the render thread comes back for the next frame.
  if (texture->ready) {
    std::swap(texture->displayed, texture->pending);
    texture->ready = FALSE;
  }
  const Frame frame = texture->displayed;
  g_mutex_unlock(&texture->mutex);
  if (!frame.data) {
    g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_PENDING, "Waiting for video");
    return FALSE;
  }
  *pixels = frame.data;
  *width = frame.width;
  *height = frame.height;
  return TRUE;
}

static void frame_texture_finalize(GObject* object) {
  auto* texture = reinterpret_cast<FrameTexture*>(object);
  g_free(texture->displayed.data);
  g_free(texture->pending.data);
  g_clear_object(&texture->share_context);
  g_mutex_clear(&texture->mutex);
  G_OBJECT_CLASS(frame_texture_parent_class)->finalize(object);
}

static void frame_texture_class_init(FrameTextureClass* klass) {
  FL_PIXEL_BUFFER_TEXTURE_CLASS(klass)->copy_pixels = copy_pixels;
  G_OBJECT_CLASS(klass)->finalize = frame_texture_finalize;
}

static void frame_texture_init(FrameTexture* texture) {
  g_mutex_init(&texture->mutex);
}

// get_next_texture_key() assigns process-wide keys. Never expose object addresses
// to late decoder callbacks, as a new texture might reuse the same address.
static std::mutex registry_mutex;
static std::unordered_map<int64_t, FrameTexture*> textures;

static int64_t create_texture(FlTextureRegistrar* registrar, int64_t key) {
  auto* texture = static_cast<FrameTexture*>(g_object_new(frame_texture_get_type(), nullptr));
  texture->registrar = registrar;
  if (!fl_texture_registrar_register_texture(registrar, FL_TEXTURE(texture))) {
    g_object_unref(texture);
    return -1;
  }
  {
    std::lock_guard<std::mutex> lock(registry_mutex);
    if (textures.emplace(key, texture).second)
      return fl_texture_get_id(FL_TEXTURE(texture));
  }
  fl_texture_registrar_unregister_texture(registrar, FL_TEXTURE(texture));
  g_object_unref(texture);
  return -1;
}

static bool gl_context_usable(GdkGLContext* context) {
  if (!context || !gdk_gl_context_get_display(context)) return false;
  auto* window = gdk_gl_context_get_window(context);
  return !window || !gdk_window_is_destroyed(window);
}

// Remove the handle first, then wait for a pending write/notification before
// unregistering. The final render reference controls the lifetime of both frames.
static void close_texture(FlTextureRegistrar* registrar, int64_t key) {
  FrameTexture* texture;
  bool last;
  {
    std::lock_guard<std::mutex> lock(registry_mutex);
    auto it = textures.find(key);
    if (it == textures.end() || it->second->registrar != registrar) return;
    texture = it->second;
    textures.erase(it);
    last = textures.empty();
  }
  g_mutex_lock(&texture->mutex);
  texture->closed = TRUE;
  auto* shared = texture->share_context;
  g_mutex_unlock(&texture->mutex);
  // FlPixelBufferTexture deletes its GL name in dispose(). GTK can have the
  // home window's unrelated context current here when closing a remote tab, or
  // already have disposed the subwindow's GL context before dispose_plugin runs.
  auto* previous = gdk_gl_context_get_current();
  const bool shared_usable = gl_context_usable(shared);
  const bool switch_context = shared_usable ? shared != previous : previous != nullptr;
  if (switch_context) {
    if (previous) g_object_ref(previous);
    if (shared_usable) {
      gdk_gl_context_make_current(shared);
    } else {
      gdk_gl_context_clear_current();
    }
  }
  fl_texture_registrar_unregister_texture(registrar, FL_TEXTURE(texture));
  g_object_unref(texture);
  if (switch_context) {
    if (gl_context_usable(previous)) {
      gdk_gl_context_make_current(previous);
    } else {
      gdk_gl_context_clear_current();
    }
    if (previous) g_object_unref(previous);
  }
#if defined(__GLIBC__)
  // Return free pages from the decoder and renderer arenas once all views
  // are closed. Never trim on a frame or while another texture is active.
  if (last) malloc_trim(0);
#else
  (void)last;
#endif
}

static bool submit(int64_t key, const uint8_t* pixels, size_t length, int width, int height) {
  if (!pixels || width <= 0 || height <= 0 || length < size_t(width) * height * 4)
    return false;
  FrameTexture* texture;
  {
    std::lock_guard<std::mutex> lock(registry_mutex);
    auto it = textures.find(key);
    if (it == textures.end()) return false;
    texture = it->second;
    g_object_ref(texture);
  }
  bool ready = false;
  g_mutex_lock(&texture->mutex);
  if (!texture->closed) {
    auto& frame = texture->pending;
    if (frame.length != length) {
      frame.data = static_cast<guint8*>(g_realloc(frame.data, length));
      frame.length = length;
    }
    memcpy(frame.data, pixels, length);
    frame.width = width;
    frame.height = height;
    if (fl_texture_registrar_mark_texture_frame_available(
            texture->registrar, FL_TEXTURE(texture))) {
      texture->ready = TRUE;
    }
    ready = texture->ready;
  }
  g_mutex_unlock(&texture->mutex);
  g_object_unref(texture);
  return ready;
}

void FlutterRgbaRendererPluginOnRgba(void* handle, const uint8_t* buffer,
                                     int len, int width, int height, int) {
  if (len > 0) submit(reinterpret_cast<intptr_t>(handle), buffer, len, width, height);
}

struct _TextureRgbaRendererPlugin {
  GObject parent;
  FlTextureRegistrar* registrar;
};

G_DEFINE_TYPE(TextureRgbaRendererPlugin, texture_rgba_renderer_plugin, G_TYPE_OBJECT)

static void handle_call(FlMethodChannel*, FlMethodCall* call, gpointer user_data) {
  auto* plugin = static_cast<TextureRgbaRendererPlugin*>(user_data);
  const char* method = fl_method_call_get_name(call);
  auto* args = fl_method_call_get_args(call);
  auto* value = args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                    ? fl_value_lookup_string(args, "key") : nullptr;
  if (!value || fl_value_get_type(value) != FL_VALUE_TYPE_INT) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  const auto key = fl_value_get_int(value);
  g_autoptr(FlValue) result = nullptr;
  if (!strcmp(method, "createTexture")) {
    result = fl_value_new_int(create_texture(plugin->registrar, key));
  } else if (!strcmp(method, "closeTexture")) {
    close_texture(plugin->registrar, key);
    result = fl_value_new_bool(TRUE);
  } else if (!strcmp(method, "getTexturePtr")) {
    std::lock_guard<std::mutex> lock(registry_mutex);
    auto it = textures.find(key);
    result = fl_value_new_int(it != textures.end() && it->second->registrar == plugin->registrar
                                  ? key : 0);
  } else if (!strcmp(method, "onRgba")) {
    auto* data = fl_value_lookup_string(args, "data");
    result = fl_value_new_bool(submit(key, fl_value_get_uint8_list(data), fl_value_get_length(data),
        fl_value_get_int(fl_value_lookup_string(args, "width")),
        fl_value_get_int(fl_value_lookup_string(args, "height"))));
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, result, nullptr);
}

static void dispose_plugin(GObject* object) {
  auto* plugin = reinterpret_cast<TextureRgbaRendererPlugin*>(object);
  // Window teardown can bypass Dart's closeTexture.
  std::vector<int64_t> keys;
  {
    std::lock_guard<std::mutex> lock(registry_mutex);
    for (const auto& item : textures)
      if (item.second->registrar == plugin->registrar) keys.push_back(item.first);
  }
  for (auto key : keys) close_texture(plugin->registrar, key);
  g_clear_object(&plugin->registrar);
  G_OBJECT_CLASS(texture_rgba_renderer_plugin_parent_class)->dispose(object);
}

static void texture_rgba_renderer_plugin_class_init(TextureRgbaRendererPluginClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = dispose_plugin;
}

static void texture_rgba_renderer_plugin_init(TextureRgbaRendererPlugin*) {}

void texture_rgba_renderer_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  auto* plugin = static_cast<TextureRgbaRendererPlugin*>(
      g_object_new(texture_rgba_renderer_plugin_get_type(), nullptr));
  plugin->registrar = FL_TEXTURE_REGISTRAR(
      g_object_ref(fl_plugin_registrar_get_texture_registrar(registrar)));
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      fl_plugin_registrar_get_messenger(registrar), "texture_rgba_renderer", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, handle_call, plugin, g_object_unref);
}
