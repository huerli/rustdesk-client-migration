# UNRELEASED

> 每次完成一个功能项、交互调整或问题修复后，立即在下方对应分组追加一条说明；版本发布时将全部内容归档到 `docs/releases/V<版本号>.md` 并重置本文件。

## 新增与改进

- （待补充）

## 问题修复

- 修复从 Windows 跨平台导出源码构建 Linux DEB 时可能混入 CRLF 换行符导致 `postinst`/`prerm` 脚本无法执行的问题：在 `.gitattributes` 强制锁定 Linux 打包脚本与 `.service`/`.desktop` 文件为 LF，并在 `build.py` 打包 DEB 前自动规范化为 LF。

## 升级与使用说明

- （待补充）
