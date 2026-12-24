# UNRELEASED

> 每次完成一个功能项、交互调整或问题修复后，立即在下方对应分组追加一条说明；版本发布时将全部内容归档到 `docs/releases/V<版本号>.md` 并重置本文件。

## 新增与改进

- （待补充）

## 问题修复

- 修复 Linux 远端静默升级调用 `systemd-run --property=Type=oneshot` 未传入 `--no-block` 导致 `install_as_root` 阻塞至 `prerm` 停止 `rustdesk.service`、控制端在收到 `installing` 状态前提前看到“连接被对方关闭”的时序问题，并将卸载重启前置等待调整为 2 秒以确保状态回传完成。

## 升级与使用说明

- （待补充）
