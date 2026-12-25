# UNRELEASED

> 每次完成一个功能项、交互调整或问题修复后，立即在下方对应分组追加一条说明；版本发布时将全部内容归档到 `docs/releases/V<版本号>.md` 并重置本文件。

## 新增与改进

- 优化高帧率远程桌面画面流畅度：Linux 控制端纹理渲染改为最新帧覆盖投递并在直连突发队列积压时跳过已过期的中间非关键帧 RGBA 拷贝，同时将 Windows 被控端 DXGI `>= 60 FPS` 采集等待由半周期单次探针改为预算期内 1ms 步进轮询以贴合 DWM 垂直同步节奏、减少掉帧卡顿。

## 问题修复

- 修复 Linux 远端静默升级调用 `systemd-run --property=Type=oneshot` 未传入 `--no-block` 导致 `install_as_root` 阻塞至 `prerm` 停止 `rustdesk.service`、控制端在收到 `installing` 状态前提前看到“连接被对方关闭”的时序问题，并将卸载重启前置等待调整为 2 秒以确保状态回传完成。
- 修复 Linux 远程会话子窗口销毁时纹理插件在已释放的 `GdkGLContext` 上调用 `gdk_gl_context_make_current` 触发崩溃（`SIGSEGV`）的问题。

## 升级与使用说明

- （待补充）
