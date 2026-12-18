# UNRELEASED

> 每次完成一个功能项、交互调整或问题修复后，立即在下方对应分组追加一条说明；版本发布时将全部内容归档到 `docs/releases/V<版本号>.md` 并重置本文件。

## 新增与改进

- Windows、Linux 和 macOS 客户端检测到 Clash 或 Mihomo 的 TUN 网卡时，默认为新建的远程连接、打洞及中继选择物理网络出口，无需 Flow 常驻。保留显式代理设置，不修改系统路由或 Clash 配置。

## 问题修复

- 修复 Linux 客户端反复切换远端显示器或关闭远程窗口后，视频帧仍占用内存的问题。快速切屏时也会忽略已关闭画面的迟到回调。
- 修复 Linux GNOME Wayland 环境下 `arboard` 回退到 X11 剪贴板时虽广播 `text/plain;charset=utf-8` 等格式却拒绝响应数据请求的问题，解决从远端机器复制文本后无法直接粘贴进原生 Wayland 版 Google Chrome 等应用的问题，并消除剪贴板所有权切换时的读写竞态。

## 升级与使用说明

- 如需沿用系统路由，可在 RustDesk2.toml 的 `[options]` 下设置 `enable-tun-bypass = 'N'` 并重启客户端。未找到对应地址族的物理默认出口时沿用系统路由。
