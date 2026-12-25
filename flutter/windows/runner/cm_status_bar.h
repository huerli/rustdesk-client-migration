#ifndef RUNNER_CM_STATUS_BAR_H_
#define RUNNER_CM_STATUS_BAR_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>
#include <windows.h>

#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <vector>

class CmStatusBar {
 public:
  CmStatusBar(HWND hwnd,
              flutter::MethodChannel<flutter::EncodableValue>* host_channel);
  ~CmStatusBar();

  CmStatusBar(const CmStatusBar&) = delete;
  CmStatusBar& operator=(const CmStatusBar&) = delete;

  void HandleInit(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleUpdate(
      const flutter::EncodableValue* arguments,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleClear(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  bool HandleWindowMessage(HWND hwnd,
                           UINT message,
                           WPARAM wparam,
                           LPARAM lparam) noexcept;

 private:
  enum class IconKind : int {
    kConnected = 0,
    kConnectedUnread = 1,
    kPending = 2,
    kVoice = 3,
    kDisconnected = 4,
  };

  struct MenuNode {
    int32_t id = 0;
    std::string action;
    std::string label;
    std::string type;
    bool enabled = true;
    std::string toggle_type;
    int32_t toggle_state = -1;
    std::vector<MenuNode> children;
  };

  void EnsureIconsForCurrentDpi();
  void DestroyIcons() noexcept;
  bool SyncTrayIcon(bool force_add) noexcept;
  void RemoveTrayIcon() noexcept;
  void ShowContextMenu() noexcept;
  void NotifyAction(const std::string& action);

  HWND hwnd_ = nullptr;
  flutter::MethodChannel<flutter::EncodableValue>* host_channel_ = nullptr;
  std::shared_ptr<bool> alive_;
  UINT taskbar_created_message_ = 0;

  bool icon_added_ = false;
  bool visible_ = false;
  bool menu_open_ = false;
  IconKind icon_kind_ = IconKind::kConnected;
  std::string label_;
  std::wstring tooltip_;
  std::vector<MenuNode> menu_items_;

  int icon_px_size_ = 0;
  HICON icons_[5] = {nullptr, nullptr, nullptr, nullptr, nullptr};
};

#endif  // RUNNER_CM_STATUS_BAR_H_
