#include <d3d11.h>
#include <dxgi.h>
#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>
#include <wrl/client.h>

#include <atomic>
#include <chrono>
#include <memory>
#include <mutex>
#include <shared_mutex>
#include <unordered_map>

#include "include/flutter_gpu_texture_renderer/flutter_gpu_texture_renderer_plugin_c_api.h"

namespace {

using Microsoft::WRL::ComPtr;
using Value = flutter::EncodableValue;
using Clock = std::chrono::steady_clock;

int64_t AdapterLuid(IDXGIAdapter* adapter) {
  DXGI_ADAPTER_DESC desc{};
  if (!adapter || FAILED(adapter->GetDesc(&desc))) {
    return 0;
  }
  LARGE_INTEGER luid{};
  luid.HighPart = desc.AdapterLuid.HighPart;
  luid.LowPart = desc.AdapterLuid.LowPart;
  return luid.QuadPart;
}

// A hint for decoder setup only. Each output independently checks the
// adapter of its own view before submitting a shared texture.
std::atomic<int64_t> adapter_hint{0};

// Flutter can finish opening this frame after the decoder or tab has closed.
struct Frame {
  ComPtr<ID3D11Texture2D> texture;
  FlutterDesktopGpuSurfaceDescriptor descriptor{};
};

struct Output {
  flutter::TextureRegistrar* registrar;
  int64_t id;
  int64_t luid;
  std::mutex mutex;
  ComPtr<ID3D11Device> device;
  Frame latest;
  Clock::time_point since = Clock::now();
  int32_t submitted = 0;
  int32_t fps = 0;

  const FlutterDesktopGpuSurfaceDescriptor* Acquire() {
    std::lock_guard<std::mutex> lock(mutex);
    if (!latest.texture) {
      return nullptr;
    }
    auto* frame = new Frame(latest);
    frame->descriptor.release_context = frame;
    frame->descriptor.release_callback = [](void* context) {
      delete static_cast<Frame*>(context);
    };
    return &frame->descriptor;
  }

  bool Submit(ID3D11Texture2D* texture) {
    if (!texture) {
      return false;
    }
    Frame frame;
    frame.texture = texture;
    D3D11_TEXTURE2D_DESC desc{};
    texture->GetDesc(&desc);
    ComPtr<IDXGIResource> resource;
    auto& surface = frame.descriptor;
    if (desc.Format != DXGI_FORMAT_B8G8R8A8_UNORM ||
        FAILED(frame.texture.As(&resource)) ||
        FAILED(resource->GetSharedHandle(&surface.handle)) || !surface.handle) {
      return false;
    }
    surface.struct_size = sizeof(surface);
    surface.width = surface.visible_width = desc.Width;
    surface.height = surface.visible_height = desc.Height;
    surface.format = kFlutterDesktopPixelFormatBGRA8888;
    ComPtr<ID3D11Device> source;
    texture->GetDevice(&source);
    if (!source) {
      return false;
    }
    {
      std::lock_guard<std::mutex> lock(mutex);
      if (device.Get() != source.Get()) {
        ComPtr<IDXGIDevice> dxgi;
        ComPtr<IDXGIAdapter> adapter;
        if (FAILED(source.As(&dxgi)) || FAILED(dxgi->GetAdapter(&adapter)) ||
            AdapterLuid(adapter.Get()) != luid) {
          return false;
        }
        device = std::move(source);
      }
      latest = std::move(frame);
      ++submitted;
      const auto now = Clock::now();
      const auto ms =
          std::chrono::duration_cast<std::chrono::milliseconds>(now - since)
              .count();
      if (ms >= 1000) {
        fps = static_cast<int32_t>(submitted * 1000LL / ms);
        submitted = 0;
        since = now;
      }
    }
    return registrar->MarkTextureFrameAvailable(id);
  }
};

// Never pass object addresses across an asynchronous Dart registration.
// The token is unique even if a texture ID or native address is reused.
std::shared_mutex outputs_mutex;
uintptr_t next_token = 0;
std::unordered_map<uintptr_t, std::shared_ptr<Output>> outputs;

struct Registration {
  uintptr_t token;
  std::shared_ptr<flutter::TextureVariant> texture;
};

class GpuPlugin final : public flutter::Plugin {
 public:
  explicit GpuPlugin(flutter::PluginRegistrarWindows* registrar)
      : registrar_(registrar->texture_registrar()) {
    if (auto* view = registrar->GetView()) {
      ComPtr<IDXGIAdapter> adapter;
      // Flutter returns the owning reference from IDXGIDevice::GetAdapter.
      adapter.Attach(view->GetGraphicsAdapter());
      luid_ = AdapterLuid(adapter.Get());
      if (luid_) {
        adapter_hint.store(luid_);
      }
    }
    // The engine owns the handler and shuts down the messenger before it
    // destroys its plugins. Do not touch the messenger in the destructor.
    flutter::MethodChannel<Value> channel(
        registrar->messenger(), "flutter_gpu_texture_renderer",
        &flutter::StandardMethodCodec::GetInstance());
    channel.SetMethodCallHandler([this](const auto& call, auto result) {
      Handle(call, std::move(result));
    });
  }

  ~GpuPlugin() override {
    while (!registered_.empty()) {
      Unregister(registered_.begin()->first);
    }
  }

 private:
  int64_t Register() {
    if (!registrar_ || !luid_) {
      return -1;
    }
    auto output = std::make_shared<Output>();
    output->registrar = registrar_;
    output->luid = luid_;
    auto texture =
        std::make_shared<flutter::TextureVariant>(flutter::GpuSurfaceTexture(
            kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
            [weak = std::weak_ptr<Output>(output)](size_t, size_t) {
              auto active = weak.lock();
              return active ? active->Acquire() : nullptr;
            }));
    const auto id = registrar_->RegisterTexture(texture.get());
    if (id < 0) {
      return id;
    }
    output->id = id;
    std::unique_lock<std::shared_mutex> lock(outputs_mutex);
    const uintptr_t token = ++next_token;
    outputs.emplace(token, std::move(output));
    registered_.emplace(id, Registration{token, std::move(texture)});
    adapter_hint.store(luid_);
    return id;
  }

  void Unregister(int64_t id) {
    const auto it = registered_.find(id);
    if (it == registered_.end()) {
      return;
    }
    {
      // Wait out any concurrent submission before releasing this registrar.
      std::unique_lock<std::shared_mutex> lock(outputs_mutex);
      outputs.erase(it->second.token);
    }
    auto pending = std::move(it->second.texture);
    registered_.erase(it);
    // The callback object must outlive Flutter's asynchronous unregistration.
    registrar_->UnregisterTexture(id, [pending]() {});
  }

  void Handle(const flutter::MethodCall<Value>& call,
              std::unique_ptr<flutter::MethodResult<Value>> result) {
    const auto& method = call.method_name();
    if (method == "registerTexture") {
      return result->Success(Value(Register()));
    }
    if (method != "unregisterTexture" && method != "output" &&
        method != "fps") {
      return result->NotImplemented();
    }
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    if (!args) {
      return result->Error("arguments", "Missing texture ID");
    }
    const auto field = args->find(Value("id"));
    if (field == args->end() ||
        (!std::holds_alternative<int64_t>(field->second) &&
         !std::holds_alternative<int32_t>(field->second))) {
      return result->Error("arguments", "Invalid texture ID");
    }
    const auto id = field->second.LongValue();
    if (method == "unregisterTexture") {
      Unregister(id);
      return result->Success();
    }
    const auto it = registered_.find(id);
    if (it == registered_.end()) {
      return result->Success();
    }
    if (method == "output") {
      return result->Success(Value(static_cast<int64_t>(it->second.token)));
    }
    int32_t fps = 0;
    {
      std::shared_lock<std::shared_mutex> lock(outputs_mutex);
      const auto out = outputs.find(it->second.token);
      if (out != outputs.end()) {
        std::lock_guard<std::mutex> guard(out->second->mutex);
        fps = out->second->fps;
      }
    }
    return result->Success(Value(fps));
  }

  flutter::TextureRegistrar* registrar_;
  int64_t luid_ = 0;
  std::unordered_map<int64_t, Registration> registered_;
};

}  // namespace

extern "C" __declspec(dllexport) uintptr_t RustDeskGpuOutputToken(void* key) {
  const auto token = reinterpret_cast<uintptr_t>(key);
  std::shared_lock<std::shared_mutex> lock(outputs_mutex);
  return outputs.count(token) ? token : 0;
}

// 0 is a detached window. Only -1 means a live output needs a fallback.
extern "C" __declspec(dllexport) int32_t
RustDeskTrySetGpuTexture(uintptr_t token, void* texture) {
  std::shared_lock<std::shared_mutex> lock(outputs_mutex);
  const auto it = outputs.find(token);
  if (it == outputs.end()) {
    return 0;
  }
  return it->second->Submit(static_cast<ID3D11Texture2D*>(texture)) ? 1 : -1;
}

void FlutterGpuTextureRendererPluginCApiRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  auto* plugin = flutter::PluginRegistrarManager::GetInstance()
                     ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar);
  plugin->AddPlugin(std::make_unique<GpuPlugin>(plugin));
}

void FlutterGpuTextureRendererPluginCApiSetTexture(void* output,
                                                   void* texture) {
  RustDeskTrySetGpuTexture(reinterpret_cast<uintptr_t>(output), texture);
}

int64_t FlutterGpuTextureRendererPluginCApiGetAdapterLuid() {
  return adapter_hint.load();
}
