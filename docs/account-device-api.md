# 桌面端账户设备接口

桌面端沿用现有 Flutter Rust Bridge。控制端的 `access_token` 只表示当前登录会话。未绑定时，登录框默认勾选同步绑定，可取消。已绑定时切换或退出登录不改变本机归属。

## 绑定与解绑

调用 `await bind.mainSetLocalOption(key: 'account-action', value: jsonEncode(request))`。方法返回后，用 `bind.mainGetLocalOption(key: 'account-action-result')` 读取最近一次动作的 JSON 结果。按顺序执行动作并读取结果，避免并发请求覆盖结果。动作和结果都不会写进本地选项文件。

| 操作 | request |
| --- | --- |
| 绑定到当前登录账户 | `{"action":"bind-self"}` |
| 设置别名及标签 | `{"action":"bind-self","alias":"工作站","tags":["办公"]}` |
| 显式确认划转 | `{"action":"bind-self","force_transfer":true}` |
| 解绑本机 | `{"action":"unbind-self"}` |
| 应用 API 下发的服务器配置 | `{"action":"apply-server-config","api_server":"...","id_server":"...","relay_server":"","key":"..."}` |
| 使用部署码/Key 自动获取配置并绑定 | `{"action":"enroll-token","api_server":"...","token":"RD-XXXX-XXXX"}` |

绑定可传入布尔值 `allow_account_conn` 与 `wait_for_registration`（刚通过 API 切换 ID 服务器与 Key 后等待 `hbbs` 完成公钥注册再绑定）。收到 `device_already_owned` 时可显示 `owner_hint`，只有用户确认后才发送划转请求。解绑使用本机密钥签名，无需登录。签名、设备 ID、UUID 和凭据由 Rust 获取。成功响应包含 `accepted: true` 和 `peer_id`，失败时读取 `error`。设备密钥需要先在相同的 hbbs 上注册成功。

自建 `account_api` 提供 `POST /api/client-config`（并在客户端 `/api/login` 响应中附带 `server_config`），鉴权支持账户会话 Bearer Token 或有效的部署短码/批量令牌（只读校验不提前扣减使用次数），返回 `id_server`、`relay_server` 与 `key`（由 `hbbs` 签名私钥派生公钥）。服务端支持 `--client-id-server` / `HBBS_CLIENT_ID_SERVER` 与 `--client-relay-server` / `HBBS_CLIENT_RELAY_SERVER` 显式覆盖下发地址，未设置时由请求 `Host` 与 `hbbs` 端口推导。

已安装客户端可用管理员权限执行 `rustdesk --assign --api-server <API地址> --token <部署令牌或一次性短码>`（若已配置服务器可省略 `--api-server`），自动向 API 拉取 ID 服务器与公钥、刷新注册并完成签名绑定。短码忽略首尾空白及大小写，部署令牌保留大小写。部署不会替换当前登录会话。

## 状态和设备列表

通过 `await bind.mainGetOption(key: 'account-state')` 获取本机服务的 JSON 快照。绑定或解绑成功后服务会在下一次心跳检查时刷新，界面可先显示动作响应。

| 字段 | 用途 |
| --- | --- |
| `bound_owner_id`、`bound_owner_name` | 本机归属，空字符串表示未绑定 |
| `bind_epoch` | 本机已知的最高绑定版本，解绑时保留 |
| `allow_account_conn` | 当前归属是否允许凭票连接 |
| `device_list_rev` | 当前登录会话的设备列表版本，未登录或尚未同步时为 null |

使用现有 `HttpService.sendRequest` 向当前自建 API 的 `/api/devices` 发起 GET 请求，携带当前会话的 Bearer 凭据。首次登录、切换账户或版本变化时重新获取列表。响应中的 `data` 含 `peer_id`、`relation`（`owner` 或 `shared`）、`allowed_scopes` 和 `allow_account_conn`。退出登录后清空界面列表。设备列表版本与设备归属版本独立。

桌面端只在账户设备页可见且活动时探测可见设备在线状态，每 30 秒核对本机服务的设备列表版本。系统服务无法读取桌面用户会话时，版本可能为空，此时使用登录凭据低频刷新列表。编辑别名、标签或免密开关使用 `PATCH /api/devices/:id`，仅归属账户有权操作。共享管理使用 `/api/devices/:id/grants`，部署管理使用 `/api/enroll-tokens`。创建后仅在当前弹窗展示凭证明文。

## 连接

自动登录连接在收到挑战后申请 60 秒票据。显式密码、请求人工同意、切换控制方向和跨服务器连接沿用原有路径。无法取得有效票据时回到原登录流程。被控端拒绝无效或已使用的票据。白名单、本机功能开关和独立的二次验证仍然有效。

权限位为查看 1、控制 2、文件传输 4、终端 8、端口转发 16。桌面连接需要查看权限，键鼠操作还需要控制权限。文件传输、终端、端口转发会话分别核验对应权限。自建 API 在不可信网络上应通过 HTTPS 访问。
