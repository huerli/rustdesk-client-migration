# UNRELEASED

> 每次完成一个功能项、交互调整或问题修复后，立即在下方对应分组追加一条说明；版本发布时将全部内容归档到 `docs/releases/V<版本号>.md` 并重置本文件。

## 新增与改进

- 将以下常用客户端选项调整为默认开启（支持手动关闭并持久化为 `N`）：Windows 使用 D3D 渲染（`allow-d3d-render`）、自动更新（`allow-auto-update`）、会话间同步剪贴板（`allow-sync-clipboard-between-sessions`）、IP 直接访问（`direct-server`）、允许远程修改配置（`allow-remote-config-modification`），以及自建服务器下的 UDP 打洞（`enable-udp-punch`）、IPv6 P2P 连接（`enable-ipv6-punch`）与 WebRTC P2P 连接（`enable-webrtc`）。
- 桌面端「账户设备」与主页共用大卡片、小卡片和列表视图，支持搜索、排序、标签筛选和多选。卡片显示在线状态、共享权限与免密提示，右键和更多菜单可按权限连接或管理设备，侧栏入口与弹窗同步更新。

## 问题修复

- 修复在 Ubuntu 26.04（glibc 2.43）等高版本系统构建的 Linux x64 客户端因 `librustdesk.so` 绑定 `acosf@GLIBC_2.43` 等新符号版本，导致在 Ubuntu 24.04（glibc 2.39）上无法启动的问题。

## 升级与使用说明

- （待补充）
