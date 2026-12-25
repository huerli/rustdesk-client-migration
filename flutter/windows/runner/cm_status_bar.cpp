#include "cm_status_bar.h"

#include <shellapi.h>

#include <algorithm>
#include <cmath>
#include <cstring>

namespace {

constexpr UINT kCmTrayCallbackMessage = WM_APP + 0x2C4;
constexpr UINT kCmTrayIconId = 0x434D;

struct RgbaColor {
  double r;
  double g;
  double b;
  double a;
};

void BlendOver(RgbaColor& dst, const RgbaColor& src) noexcept {
  if (src.a <= 0.0) return;
  const double out_a = src.a + dst.a * (1.0 - src.a);
  if (out_a <= 0.0) {
    dst = {0.0, 0.0, 0.0, 0.0};
    return;
  }
  dst.r = (src.r * src.a + dst.r * dst.a * (1.0 - src.a)) / out_a;
  dst.g = (src.g * src.a + dst.g * dst.a * (1.0 - src.a)) / out_a;
  dst.b = (src.b * src.a + dst.b * dst.a * (1.0 - src.a)) / out_a;
  dst.a = out_a;
}

uint8_t ClampByte(double v) noexcept {
  if (v <= 0.0) return 0;
  if (v >= 1.0) return 255;
  return static_cast<uint8_t>(std::lround(v * 255.0));
}

int QuerySmallIconPixelSize(HWND hwnd) noexcept {
  int size = 0;
  HMODULE user32 = ::GetModuleHandleW(L"User32.dll");
  if (user32 != nullptr && hwnd != nullptr) {
    using GetDpiForWindowFn = UINT(WINAPI*)(HWND);
    using GetSystemMetricsForDpiFn = int(WINAPI*)(int, UINT);
    auto get_dpi = reinterpret_cast<GetDpiForWindowFn>(
        ::GetProcAddress(user32, "GetDpiForWindow"));
    auto get_metrics_dpi = reinterpret_cast<GetSystemMetricsForDpiFn>(
        ::GetProcAddress(user32, "GetSystemMetricsForDpi"));
    if (get_dpi != nullptr && get_metrics_dpi != nullptr) {
      const UINT dpi = get_dpi(hwnd);
      if (dpi > 0) {
        size = get_metrics_dpi(SM_CXSMICON, dpi);
      }
    }
  }
  if (size <= 0) {
    size = ::GetSystemMetrics(SM_CXSMICON);
  }
  if (size < 16) size = 16;
  if (size > 64) size = 64;
  return size;
}

HICON CreateStatusIcon(int kind_index, int size) noexcept {
  BITMAPV5HEADER bi{};
  bi.bV5Size = sizeof(BITMAPV5HEADER);
  bi.bV5Width = size;
  bi.bV5Height = -size;
  bi.bV5Planes = 1;
  bi.bV5BitCount = 32;
  bi.bV5Compression = BI_BITFIELDS;
  bi.bV5RedMask = 0x00FF0000;
  bi.bV5GreenMask = 0x0000FF00;
  bi.bV5BlueMask = 0x000000FF;
  bi.bV5AlphaMask = 0xFF000000;

  void* bits = nullptr;
  HDC screen_dc = ::GetDC(nullptr);
  HBITMAP color_bmp = ::CreateDIBSection(
      screen_dc, reinterpret_cast<BITMAPINFO*>(&bi), DIB_RGB_COLORS, &bits,
      nullptr, 0);
  ::ReleaseDC(nullptr, screen_dc);
  if (color_bmp == nullptr || bits == nullptr) {
    if (color_bmp != nullptr) {
      ::DeleteObject(color_bmp);
    }
    return nullptr;
  }

  RgbaColor core{34.0 / 255.0, 197.0 / 255.0, 94.0 / 255.0, 1.0};
  RgbaColor rim{21.0 / 255.0, 128.0 / 255.0, 61.0 / 255.0, 0.92};
  bool hollow = false;
  bool unread_pip = false;

  switch (kind_index) {
    case 0:  // kConnected
      core = {34.0 / 255.0, 197.0 / 255.0, 94.0 / 255.0, 1.0};
      rim = {21.0 / 255.0, 128.0 / 255.0, 61.0 / 255.0, 0.92};
      break;
    case 1:  // kConnectedUnread
      core = {34.0 / 255.0, 197.0 / 255.0, 94.0 / 255.0, 1.0};
      rim = {21.0 / 255.0, 128.0 / 255.0, 61.0 / 255.0, 0.92};
      unread_pip = true;
      break;
    case 2:  // kPending
      core = {245.0 / 255.0, 158.0 / 255.0, 11.0 / 255.0, 1.0};
      rim = {180.0 / 255.0, 83.0 / 255.0, 9.0 / 255.0, 0.92};
      break;
    case 3:  // kVoice
      core = {59.0 / 255.0, 130.0 / 255.0, 246.0 / 255.0, 1.0};
      rim = {29.0 / 255.0, 78.0 / 255.0, 216.0 / 255.0, 0.92};
      break;
    default:  // kDisconnected
      core = {148.0 / 255.0, 163.0 / 255.0, 184.0 / 255.0, 1.0};
      rim = {100.0 / 255.0, 116.0 / 255.0, 139.0 / 255.0, 0.92};
      hollow = true;
      break;
  }

  const double s = static_cast<double>(size);
  const double cx = s * 0.5;
  const double cy = s * 0.5;
  const double halo_r = s * 0.44;
  const double core_r = s * 0.28;
  const double rim_inner_r = std::max(0.0, core_r - std::max(1.0, s * 0.05));
  const double inner_hole_r = s * 0.15;
  const double highlight_cx = cx - s * 0.06;
  const double highlight_cy = cy - s * 0.07;
  const double highlight_r = s * 0.10;

  const double pip_cx = s * 0.76;
  const double pip_cy = s * 0.24;
  const double pip_ring_r = s * 0.20;
  const double pip_r = s * 0.15;

  constexpr int kSamples = 4;
  constexpr double kInvSamples = 1.0 / static_cast<double>(kSamples * kSamples);

  uint32_t* pixels = static_cast<uint32_t*>(bits);
  for (int y = 0; y < size; ++y) {
    for (int x = 0; x < size; ++x) {
      double acc_r = 0.0;
      double acc_g = 0.0;
      double acc_b = 0.0;
      double acc_a = 0.0;

      for (int sy = 0; sy < kSamples; ++sy) {
        for (int sx = 0; sx < kSamples; ++sx) {
          const double px =
              static_cast<double>(x) + (static_cast<double>(sx) + 0.5) / kSamples;
          const double py =
              static_cast<double>(y) + (static_cast<double>(sy) + 0.5) / kSamples;
          const double dx = px - cx;
          const double dy = py - cy;
          const double dist = std::sqrt(dx * dx + dy * dy);

          RgbaColor sample{0.0, 0.0, 0.0, 0.0};

          if (hollow) {
            if (dist <= core_r && dist >= inner_hole_r) {
              BlendOver(sample, dist >= rim_inner_r ? rim : core);
            }
          } else {
            if (dist <= halo_r) {
              const double t = 1.0 - (dist / halo_r);
              const double halo_a = 0.34 * t * t;
              BlendOver(sample, {core.r, core.g, core.b, halo_a});
            }
            if (dist <= core_r) {
              BlendOver(sample, dist >= rim_inner_r ? rim : core);
              const double hdx = px - highlight_cx;
              const double hdy = py - highlight_cy;
              const double hdist = std::sqrt(hdx * hdx + hdy * hdy);
              if (hdist <= highlight_r) {
                const double ht = 1.0 - (hdist / highlight_r);
                BlendOver(sample, {1.0, 1.0, 1.0, 0.28 * ht});
              }
            }
          }

          if (unread_pip) {
            const double pdx = px - pip_cx;
            const double pdy = py - pip_cy;
            const double pdist = std::sqrt(pdx * pdx + pdy * pdy);
            if (pdist <= pip_ring_r) {
              sample = {0.0, 0.0, 0.0, 0.0};
            }
            if (pdist <= pip_r) {
              BlendOver(sample,
                        {239.0 / 255.0, 68.0 / 255.0, 68.0 / 255.0, 1.0});
            }
          }

          acc_r += sample.r * sample.a;
          acc_g += sample.g * sample.a;
          acc_b += sample.b * sample.a;
          acc_a += sample.a;
        }
      }

      const double avg_a = acc_a * kInvSamples;
      const uint8_t out_a = ClampByte(avg_a);
      uint8_t out_r = 0;
      uint8_t out_g = 0;
      uint8_t out_b = 0;
      if (acc_a > 1e-6) {
        out_r = ClampByte(acc_r / acc_a);
        out_g = ClampByte(acc_g / acc_a);
        out_b = ClampByte(acc_b / acc_a);
      }
      pixels[y * size + x] = (static_cast<uint32_t>(out_a) << 24) |
                             (static_cast<uint32_t>(out_r) << 16) |
                             (static_cast<uint32_t>(out_g) << 8) |
                             static_cast<uint32_t>(out_b);
    }
  }

  const size_t mask_stride = static_cast<size_t>(((size + 15) / 16) * 2);
  std::vector<uint8_t> mask_bits(mask_stride * static_cast<size_t>(size), 0);
  HBITMAP mask_bmp = ::CreateBitmap(size, size, 1, 1, mask_bits.data());
  if (mask_bmp == nullptr) {
    ::DeleteObject(color_bmp);
    return nullptr;
  }

  ICONINFO ii{};
  ii.fIcon = TRUE;
  ii.hbmMask = mask_bmp;
  ii.hbmColor = color_bmp;
  HICON icon = ::CreateIconIndirect(&ii);
  ::DeleteObject(color_bmp);
  ::DeleteObject(mask_bmp);
  return icon;
}

std::wstring WideFromUtf8(const std::string& utf8) {
  if (utf8.empty()) return std::wstring();
  const int wide_len = ::MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (wide_len <= 0) return std::wstring();
  std::wstring wide(static_cast<size_t>(wide_len), L'\0');
  const int converted = ::MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), wide.data(),
      wide_len);
  if (converted <= 0) return std::wstring();
  return wide;
}

std::wstring EscapeWin32MenuLabel(const std::string& utf8) {
  std::string escaped;
  escaped.reserve(utf8.size() + 4);
  for (char c : utf8) {
    if (c == '&') {
      escaped.push_back('&');
    }
    escaped.push_back(c);
  }
  return WideFromUtf8(escaped);
}

void CopyWideTruncated(wchar_t* dst, size_t dst_cap, const std::wstring& src) {
  if (dst == nullptr || dst_cap == 0) return;
  size_t copy_len = std::min(src.size(), dst_cap - 1);
  if (copy_len > 0 && src[copy_len - 1] >= 0xD800 &&
      src[copy_len - 1] <= 0xDBFF) {
    --copy_len;
  }
  if (copy_len > 0) {
    std::memcpy(dst, src.data(), copy_len * sizeof(wchar_t));
  }
  dst[copy_len] = L'\0';
}

const flutter::EncodableValue* LookupMapField(const flutter::EncodableMap& map,
                                              const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  return it != map.end() ? &it->second : nullptr;
}

std::string ReadStringField(const flutter::EncodableMap& map, const char* key) {
  const auto* val = LookupMapField(map, key);
  if (val == nullptr) return std::string();
  if (const auto* s = std::get_if<std::string>(val)) {
    return *s;
  }
  return std::string();
}

bool ReadBoolField(const flutter::EncodableMap& map,
                   const char* key,
                   bool fallback) {
  const auto* val = LookupMapField(map, key);
  if (val == nullptr) return fallback;
  if (const auto* b = std::get_if<bool>(val)) {
    return *b;
  }
  return fallback;
}

int32_t ReadIntField(const flutter::EncodableMap& map,
                     const char* key,
                     int32_t fallback) {
  const auto* val = LookupMapField(map, key);
  if (val == nullptr) return fallback;
  if (const auto* i32 = std::get_if<int32_t>(val)) {
    return *i32;
  }
  if (const auto* i64 = std::get_if<int64_t>(val)) {
    return static_cast<int32_t>(*i64);
  }
  return fallback;
}

}  // namespace

CmStatusBar::CmStatusBar(
    HWND hwnd,
    flutter::MethodChannel<flutter::EncodableValue>* host_channel)
    : hwnd_(hwnd),
      host_channel_(host_channel),
      alive_(std::make_shared<bool>(true)),
      taskbar_created_message_(::RegisterWindowMessageW(L"TaskbarCreated")) {
  EnsureIconsForCurrentDpi();
}

CmStatusBar::~CmStatusBar() {
  *alive_ = false;
  if (menu_open_) {
    ::EndMenu();
  }
  RemoveTrayIcon();
  DestroyIcons();
}

void CmStatusBar::EnsureIconsForCurrentDpi() {
  const int next_size = QuerySmallIconPixelSize(hwnd_);
  if (next_size == icon_px_size_ && icons_[0] != nullptr) {
    return;
  }
  DestroyIcons();
  icon_px_size_ = next_size;
  for (int i = 0; i < 5; ++i) {
    icons_[i] = CreateStatusIcon(i, icon_px_size_);
  }
}

void CmStatusBar::DestroyIcons() noexcept {
  for (int i = 0; i < 5; ++i) {
    if (icons_[i] != nullptr) {
      ::DestroyIcon(icons_[i]);
      icons_[i] = nullptr;
    }
  }
}

void CmStatusBar::HandleInit(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  result->Success(flutter::EncodableValue(hwnd_ != nullptr));
}

void CmStatusBar::HandleUpdate(
    const flutter::EncodableValue* arguments,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const auto* args_map =
      arguments != nullptr ? std::get_if<flutter::EncodableMap>(arguments)
                           : nullptr;
  if (args_map != nullptr) {
    const bool next_visible = ReadBoolField(*args_map, "visible", false);
    const std::string next_label = ReadStringField(*args_map, "label");
    const std::string icon_name = ReadStringField(*args_map, "icon");

    IconKind next_icon = IconKind::kConnected;
    if (icon_name == "connected_unread") {
      next_icon = IconKind::kConnectedUnread;
    } else if (icon_name == "pending") {
      next_icon = IconKind::kPending;
    } else if (icon_name == "voice") {
      next_icon = IconKind::kVoice;
    } else if (icon_name == "disconnected") {
      next_icon = IconKind::kDisconnected;
    }

    auto parse_list = [](const auto& self,
                         const flutter::EncodableList& list,
                         std::vector<MenuNode>* out) -> void {
      out->reserve(list.size());
      for (const auto& elem : list) {
        const auto* item = std::get_if<flutter::EncodableMap>(&elem);
        if (item == nullptr) continue;
        MenuNode node;
        node.id = ReadIntField(*item, "id", 0);
        node.action = ReadStringField(*item, "action");
        node.label = ReadStringField(*item, "label");
        node.type = ReadStringField(*item, "type");
        if (node.type.empty()) node.type = "standard";
        node.enabled = ReadBoolField(*item, "enabled", true);
        node.toggle_type = ReadStringField(*item, "toggleType");
        node.toggle_state = ReadIntField(*item, "toggleState", -1);

        if (const auto* children_val = LookupMapField(*item, "children")) {
          if (const auto* children_list =
                  std::get_if<flutter::EncodableList>(children_val)) {
            self(self, *children_list, &node.children);
          }
        }
        out->push_back(std::move(node));
      }
    };

    std::vector<MenuNode> next_menu;
    if (const auto* menu_val = LookupMapField(*args_map, "menu")) {
      if (const auto* menu_list = std::get_if<flutter::EncodableList>(menu_val)) {
        parse_list(parse_list, *menu_list, &next_menu);
      }
    }

    const std::wstring next_tooltip =
        next_label.empty() ? L"RustDesk"
                           : WideFromUtf8("RustDesk - " + next_label);

    const bool icon_changed = next_icon != icon_kind_;
    const bool tooltip_changed = next_tooltip != tooltip_;
    const bool visible_changed = next_visible != visible_;

    icon_kind_ = next_icon;
    label_ = next_label;
    tooltip_ = next_tooltip;
    visible_ = next_visible;
    menu_items_ = std::move(next_menu);

    if (!visible_) {
      RemoveTrayIcon();
    } else if (!icon_added_ || visible_changed || icon_changed ||
               tooltip_changed) {
      SyncTrayIcon(false);
    }
  }

  result->Success(flutter::EncodableValue(hwnd_ != nullptr));
}

void CmStatusBar::HandleClear(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  visible_ = false;
  label_.clear();
  tooltip_.clear();
  menu_items_.clear();
  RemoveTrayIcon();
  result->Success(flutter::EncodableValue(true));
}

bool CmStatusBar::SyncTrayIcon(bool force_add) noexcept {
  if (hwnd_ == nullptr || !visible_) return false;
  EnsureIconsForCurrentDpi();

  const int idx = static_cast<int>(icon_kind_);
  HICON icon = (idx >= 0 && idx < 5 && icons_[idx] != nullptr)
                   ? icons_[idx]
                   : ::LoadIconW(nullptr, IDI_APPLICATION);

  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(NOTIFYICONDATAW);
  nid.hWnd = hwnd_;
  nid.uID = kCmTrayIconId;
  nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  nid.uCallbackMessage = kCmTrayCallbackMessage;
  nid.hIcon = icon;
  CopyWideTruncated(nid.szTip, sizeof(nid.szTip) / sizeof(nid.szTip[0]),
                    tooltip_.empty() ? std::wstring(L"RustDesk") : tooltip_);

  if (force_add || !icon_added_) {
    icon_added_ = ::Shell_NotifyIconW(NIM_ADD, &nid) == TRUE;
    return icon_added_;
  }
  if (::Shell_NotifyIconW(NIM_MODIFY, &nid) == TRUE) {
    return true;
  }
  icon_added_ = ::Shell_NotifyIconW(NIM_ADD, &nid) == TRUE;
  return icon_added_;
}

void CmStatusBar::RemoveTrayIcon() noexcept {
  if (!icon_added_ || hwnd_ == nullptr) return;
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(NOTIFYICONDATAW);
  nid.hWnd = hwnd_;
  nid.uID = kCmTrayIconId;
  ::Shell_NotifyIconW(NIM_DELETE, &nid);
  icon_added_ = false;
}

bool CmStatusBar::HandleWindowMessage(HWND /*hwnd*/,
                                      UINT message,
                                      WPARAM wparam,
                                      LPARAM lparam) noexcept {
  if (taskbar_created_message_ != 0 && message == taskbar_created_message_) {
    icon_added_ = false;
    if (visible_) {
      SyncTrayIcon(true);
    }
    return false;
  }

  if (message == WM_DPICHANGED) {
    if (visible_ && icon_added_) {
      EnsureIconsForCurrentDpi();
      SyncTrayIcon(false);
    }
    return false;
  }

  if (message != kCmTrayCallbackMessage ||
      static_cast<UINT>(wparam) != kCmTrayIconId) {
    return false;
  }

  const UINT mouse_msg = LOWORD(static_cast<DWORD>(lparam));
  if (mouse_msg == WM_LBUTTONUP || mouse_msg == WM_MBUTTONUP) {
    NotifyAction("toggle_card");
    return true;
  }
  if (mouse_msg == WM_RBUTTONUP || mouse_msg == WM_CONTEXTMENU) {
    ShowContextMenu();
    return true;
  }
  return false;
}

void CmStatusBar::ShowContextMenu() noexcept {
  if (menu_open_ || hwnd_ == nullptr || menu_items_.empty()) return;

  std::map<UINT, std::string> local_actions;
  UINT next_cmd_id = 1000;

  auto build_menu = [&](const auto& self,
                        const std::vector<MenuNode>& items) -> HMENU {
    HMENU menu = ::CreatePopupMenu();
    if (menu == nullptr) return nullptr;

    UINT pos = 0;
    for (const auto& node : items) {
      if (node.type == "separator") {
        ::AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        ++pos;
        continue;
      }

      const std::wstring wlabel = EscapeWin32MenuLabel(node.label);
      if (node.type == "submenu" || !node.children.empty()) {
        HMENU sub = self(self, node.children);
        if (sub != nullptr) {
          const UINT flags =
              MF_POPUP | MF_STRING |
              (node.enabled ? MF_ENABLED : (MF_DISABLED | MF_GRAYED));
          if (::AppendMenuW(menu, flags, reinterpret_cast<UINT_PTR>(sub),
                            wlabel.c_str()) == FALSE) {
            ::DestroyMenu(sub);
          } else {
            ++pos;
          }
        }
        continue;
      }

      const UINT cmd_id = next_cmd_id++;
      if (!node.action.empty()) {
        local_actions[cmd_id] = node.action;
      }

      std::vector<wchar_t> mutable_label(wlabel.begin(), wlabel.end());
      mutable_label.push_back(L'\0');

      MENUITEMINFOW mii{};
      mii.cbSize = sizeof(MENUITEMINFOW);
      mii.fMask = MIIM_ID | MIIM_FTYPE | MIIM_STATE | MIIM_STRING;
      mii.fType = MFT_STRING |
                  (node.toggle_type == "radio" ? MFT_RADIOCHECK : 0);
      mii.fState = (node.enabled ? MFS_ENABLED : MFS_DISABLED) |
                   (node.toggle_state == 1 ? MFS_CHECKED : MFS_UNCHECKED) |
                   (node.action == "toggle_card" ? MFS_DEFAULT : 0);
      mii.wID = cmd_id;
      mii.dwTypeData = mutable_label.data();
      if (::InsertMenuItemW(menu, pos, TRUE, &mii) != FALSE) {
        ++pos;
      }
    }
    return menu;
  };

  HMENU popup = build_menu(build_menu, menu_items_);
  if (popup == nullptr) return;

  POINT pt{};
  ::GetCursorPos(&pt);

  std::shared_ptr<bool> alive = alive_;
  menu_open_ = true;
  ::SetForegroundWindow(hwnd_);
  const UINT selected = static_cast<UINT>(::TrackPopupMenu(
      popup,
      TPM_RIGHTBUTTON | TPM_BOTTOMALIGN | TPM_LEFTALIGN | TPM_RETURNCMD |
          TPM_NONOTIFY,
      pt.x, pt.y, 0, hwnd_, nullptr));
  ::DestroyMenu(popup);

  if (!*alive) {
    return;
  }
  menu_open_ = false;
  ::PostMessageW(hwnd_, WM_NULL, 0, 0);

  if (selected != 0) {
    auto it = local_actions.find(selected);
    if (it != local_actions.end()) {
      NotifyAction(it->second);
    }
  }
}

void CmStatusBar::NotifyAction(const std::string& action) {
  if (host_channel_ == nullptr || action.empty()) return;
  flutter::EncodableMap args;
  args.emplace(flutter::EncodableValue("action"),
               flutter::EncodableValue(action));
  host_channel_->InvokeMethod(
      "onCmStatusBarAction",
      std::make_unique<flutter::EncodableValue>(std::move(args)));
}
