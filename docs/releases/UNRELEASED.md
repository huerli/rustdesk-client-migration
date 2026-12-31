# UNRELEASED

> 每次完成一个功能项、交互调整或问题修复后，立即在下方对应分组追加一条说明；版本发布时将全部内容归档到 `docs/releases/V<版本号>.md` 并重置本文件。

## 新增与改进

- 优化文件传输与终端会话建连速度：新增有界对端路由缓存（TTL 5 分钟、上限 64 条），同局域网设备免去重复 IPv6/NAT/WebRTC/多端口 STUN 探测直接快连；跨网对称 NAT 场景下为文件传输与终端启用 1.2 秒快速切中继窗口，并对已知走中继的同设备终端会话直接快速走中继（异常自动回退完整协商，全程保持端到端公钥验签）。

## 问题修复

- 修复 Ubuntu GNOME Wayland（尤其是搭配 NVIDIA 显卡与多刷新率显示器）环境下远程桌面画面频繁卡死的问题：取消主界面与远控窗口强制回退到 XWayland 的行为，恢复原生 Wayland 渲染；并新增基于原生 `GtkClipboard`（`wl_data_device`）的 Linux Wayland 剪贴板桥接，在不支持 `ext_data_control_v1` / `zwlr_data_control_manager_v1` 的合成器（如 Mutter 46）下无需切换 XWayland 即可正常同步文本、富文本、图片与文件剪贴板。

## 升级与使用说明

- （待补充）
