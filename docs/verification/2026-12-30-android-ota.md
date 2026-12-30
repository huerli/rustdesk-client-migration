# Android ARM64 应用更新验证

2026-12-30，客户端基线 `c2befb315d58b52a8e14c6888bfbdd78f3951822`（V1.5.33），公共库 `8d2ed58ba9c317cbd9f27e71fdeda9d2c9cac421`，工作区基线 `9412e9b5c3a1fe7b46d2721ce00e61e8f955e7c4`。本次验证只读线上清单和公开包，未上传、打标签、修改服务或切换版本。原版 V1.5.33 尚无本功能，用户需要先用相同签名的新版覆盖一次。

## 构建范围

- 通过临时索引导出在改的 18 个客户端文件及完整源码，包含 Android 的 Rust/JNI、Kotlin、Flutter、语言项、依赖和发布说明，桌面只抽取共同更新源。客户端源码树 `5932fa660739eeb412df879effb92137eb34e9ee`，工作区快照树 `74bce4210d5cf92779c6149a6788343c5c95f7e8`。共享更新库清单和实现的 Git blob 为 `9847cfbc35aeb1409313bb53d43c2bf8e4107f7c` 和 `b8a9ed117d5baf1d8f59f86475ddf890d0baaca2`，只有开启 `android-abi-apk` 的客户端按 ABI 选包。打包期间工作区另行提交的通用包支持未改变本轮两个共享库文件或 RustDesk 打包脚本。后续桌面样式变更另行验证。
- 完整源码归档 SHA-256 为 `0d9d9f403895b2f4f59d3e0fc699d48bfb445937d534ad342e9e819a0e052e7f`。低版本升级演练仅在临时副本下调 Cargo.toml、Cargo.lock、flutter/pubspec.yaml 为 1.5.32，归档 SHA-256 为 `563468baa9db5e7d8fa1207ace8f4bb8751f05cf07791c7eb60d3abeb0c4d51b`。桥接包 SHA-256 为 `03198cc21d9c8e57a6327a32e870a6b4f7c85d525eef7499c17c0b5751503e50`。新接口直接用 JNI，未变更生成桥接接口。
- Windows 本机和 Linux 构建机均从空输出目录执行 `node --require ../trace.cjs release-publisher/publish.mjs rustdesk-client-migration --target <平台> --arch <架构> --build-only --clean`，预加载脚本仅跟踪实际命令和退出码。未跳过 Cargo，未关闭 DRM。包路径相对各自客户端根目录的 `target/release/bundle/`，均为本地验证包。

| 平台 | 交付物 | 字节 | SHA-256 |
| --- | --- | ---: | --- |
| Android ARM64 | `apk/rustdesk-client-migration-1.5.33-android-arm64.apk` | 31718811 | `22773c5b33b1b40a5ee44d8132dd10755d43b035aa255a9c0497c2b49fa88f18` |
| Android ARM64 升级起点 | `apk/rustdesk-client-migration-1.5.32-android-arm64.apk` | 31720422 | `8ef1b082a55ff92ec035ff6f3d170546ab1d6b02e91bd93f978485b528bb8744` |
| Windows x64 | `msi/rustdesk-client-migration-1.5.33.msi` | 27115843 | `c0e62b8b18c2a1234151cf44f800d5f37f9cfddcfa4bd05ac2aff2088ead7ef5` |
| Linux x64 | `deb/rustdesk-client-migration-1.5.33.deb` | 28594576 | `6d6c252dfbfdf12df7985362035146566b6e1dc1aed363f230dcd2380d4f4b5f` |

- Android 执行 `cargo ndk --bindgen --platform 21 --target aarch64-linux-android build --locked --config <本轮生成配置> --lib --release --features flutter,hwcodec`，Flutter 执行 `build apk --release --no-pub --target-platform android-arm64 --split-per-abi` 并传入对应名称和构建号。核对 rustdesk、scrap、toolbox-updater 特性和三个 JNI 符号，包中 4 个原生库均为 ARM64。aapt、apksigner 和 ZIP 检查通过。两包同为 `com.carriez.flutter_hbb`，最低 API 22、目标 36，版本码 1007032 和 1007033，签名与正式包一致，v1/v2 通过。只请求安装来源权限，结果接收器未导出。
- Windows 预检 `python build.py --flutter --hwcodec --portable --skip-portable-pack --vram --print-features` 返回 `hwcodec,vram,flutter`。本机本轮实际启用 VRAM。Release 日志包含虚拟显示库构建、`cargo build --locked --features hwcodec,vram,flutter --lib --release`、`flutter build windows --release` 和 MSBuild Release x64。rustdesk 与 scrap 特性符合要求。MSI 产品版本 1.5.33.29976951，文件表 96 项，管理解包后核对主程序、原生库、虚拟显示库、Flutter 引擎和 app.so 与本轮编译输出逐字节一致。
- 本机 192.168.1.108，Linux 由 192.168.1.9 在隔离目录构建。预检 `python3 build.py --flutter --hwcodec --unix-file-copy-paste --print-features` 输出 `hwcodec,flutter,unix-file-copy-paste,drm,drm-wake`。实际 `cargo build --locked --features hwcodec,flutter,unix-file-copy-paste,drm,drm-wake --lib --release` 与 `flutter build linux --release` 完成，指纹中 rustdesk 含上述全部特性，scrap 含 hwcodec 和 drm。amd64 DEB 内 ELF 与 Flutter 目录正常，`libdrmtap.so.0` 指向同 SONAME 的 `libdrmtap.so.0.6.5`。

## 更新和安装验证

- 共享库对 Windows、Android 默认及分架构特性执行 Cargo 检查。临时探针读取正式清单，验证高版本、同版本和已超前版本，拒绝不存在的架构、重复项和缺失校验文件。实包下载和安装前复核通过，修改副本 1 字节后拒绝，主动取消能终止下载。Flutter 分析仅报告 main.dart 已有的 6 条废弃 API 提示。隔离组件验证两组各 3 项通过，覆盖 35 次打开／展开／返回、25 次取消／重试／错误及过期文件，浅深色、横竖屏、小屏、安全区和 155% 字号。
- 在新建 Android 12 实例上运行 ARM64 正式签名包。设备为 x86_64 加 libnb ARM 转译，分辨率 1080×2400，密度 480。先用早期验证包做一次升级，再用表中 1.5.32 临时版本从启动提示、取消下载、忽略提示到设置手动检查。关闭面板后下载继续，校验完成，开启屏幕共享后点击安装被暂缓。通过界面停止共享，再次检查后直接继续，无需重复下载。
- 退出系统授权页可见未授权提示。允许此来源后出现 Android 更新确认，取消后可再次安装。最终点击系统「更新」完成覆盖，首次安装时间保留 15:52:31，更新后为 16:01:09，安装来源为客户端本身。两轮通过系统安装的 base.apk 均为 31486320 字节，SHA-256 `92ec60db44e93400e6fb57c6885c127e56b52f0bd07a54dc53bb0e77ad38d6c8`，与线上正式包一致。
- 随后用表中 1.5.33 候选包手动覆盖线上同版本，保留首次安装时间，启动无更新提示。反复手动检查显示最新，关闭「启动时检查软件更新」重启后，关于页仍允许手动检查，结果仍为最新。
- 还需在原生 ARM64 手机和不同厂商的安装器上重复首次授权、拒绝、覆盖安装和退出检查。在授权的真实远控及文件传输会话中再检查安装暂缓。上述共享服务拦截和组件模拟未覆盖每种实体设备和连接类型。

## 资源与硬件回归

Android 采样次序为 RSS KiB / PSS KiB / 线程。进程 FD 列表权限不足，FDSize 仅代表容量，未作为实际 FD 数。下载事件仅在下载期间监听，完成后注销。安装回调、超时、Session、文件流和活动引用覆盖取消、失败、离开和销毁路径。

- 低版本预热 268316/159952/33，打开详情并返回累计 4、8、12 次后分别为 273056/164692/33、273832/165468/31、274388/166022/32。三次下载取消后分别为 276040/167673/32、275556/167185/32、275936/167565/32。
- 结束共享、取消一次安装后为 286888/183583/45，随后三次重试并取消后为 282920/182198/45、280392/180012/45、281640/184185/45，Activity 和 View 从临时 2/11 回到 1/7。共享服务切换后线程基线发生变化，后续安装重试未逐轮增加。
- 同版本候选预热 282496/194449/34，手动检查 1、3、5、7 次后为 274432/185605/34、277372/188540/32、274424/185626/32、277696/188900/32。各轮回收后 1 个 Activity、7 个 View、0 个 WebView、0 个子进程。两次停止应用后均无 PID 和未结束的安装会话。
- Windows 管理解包后用临时用户目录执行 8 次 `--version`，每次最大工作集 KiB / 句柄为 16376/183、16380/183、16368/185、16368/162、16376/173、16400/183、16336/183、16368/175，线程峰值均为 4。每次退出后进程、子进程和临时残留均为 0。未覆盖用户正在使用的桌面。真实 MSI 安装、授权、重启、硬件编码和解码及关闭硬件后的软件回退仍需在独立 Windows 桌面用动态画面双向复核。
- Linux 从候选包解出被控端和控制端。在隔离回环网络的两个 Xvfb 桌面中使用测试会话信息和点击批准，NVIDIA GeForce GTX 1050 驱动 580.196.07。硬件与软件各 3 轮，每轮约 10 秒，发送 43 至 45 帧色块，接收端每轮均识别全部 5 种颜色。日志分别确认 H.264 h264_nvenc 编码、CUDA 解码和关闭硬件后 VP9 软件编解码。未在用户自己的 Wayland 桌面上操作。
- Linux 数据按所有 RustDesk 进程汇总，次序为 RSS KiB / FD / 线程 / 子进程。硬件 3 轮空闲基线 220828/38/54/2、221180/38/54/2、234396/38/54/2，传输中 1330024/224/182/5、1331348/224/184/5、1340484/224/183/5。关闭后均为零。软件基线 245124/38/54/2、234060/38/54/2、244976/38/54/2，传输中 1214760/156/177/5、1204888/158/175/6、1213616/156/175/5。关闭会话后剩余服务和托盘分别为 352344/48/56/1、341324/48/56/1、352104/48/56/1，退出沙箱前均已回收，sync_file 一直为零。客户端为 Flutter，未使用 WebKitGTK。抽样未发现持续资源累积。
