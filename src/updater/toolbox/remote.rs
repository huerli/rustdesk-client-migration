use super::{latest, updater, DownloadRoot, CONFIG};
use crate::server::Subscriber;
use base::message_proto::{Message, Misc};
use hbb_common::log;
use serde_json::{json, Value};
use std::{
    path::Path,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    thread,
    time::Duration,
};

const CANCELLED_MARKER: &str = "__remote_update_cancelled__";
static INSTALL_ACTIVE: AtomicBool = AtomicBool::new(false);

pub(crate) struct RemoteUpdateHandle {
    cancel: Arc<AtomicBool>,
    cancel_on_drop: Arc<AtomicBool>,
}

impl RemoteUpdateHandle {
    fn new() -> Self {
        Self {
            cancel: Arc::new(AtomicBool::new(false)),
            cancel_on_drop: Arc::new(AtomicBool::new(true)),
        }
    }

    pub(crate) fn cancel(&self) {
        self.cancel.store(true, Ordering::Release);
    }
}

impl Drop for RemoteUpdateHandle {
    fn drop(&mut self) {
        if self.cancel_on_drop.load(Ordering::Acquire) {
            self.cancel.store(true, Ordering::Release);
        }
    }
}

struct ActiveInstallGuard;

impl Drop for ActiveInstallGuard {
    fn drop(&mut self) {
        INSTALL_ACTIVE.store(false, Ordering::Release);
    }
}

pub(crate) fn capability() -> (bool, &'static str) {
    if crate::is_custom_client() {
        return (false, "自定义客户端暂不支持远程静默升级");
    }
    #[cfg(windows)]
    {
        if !crate::platform::is_msi_installed().unwrap_or(false) {
            return (false, "远端未以 MSI 安装包安装，暂不支持远程静默升级");
        }
        if !crate::platform::is_root() {
            return (false, "远端未以系统服务权限运行，暂不支持远程静默升级");
        }
        (true, "")
    }
    #[cfg(target_os = "linux")]
    {
        if !crate::platform::is_installed() {
            return (false, "远端未以系统安装包（DEB）安装，暂不支持远程静默升级");
        }
        if !Path::new("/usr/bin/apt-get").is_file() {
            return (false, "远端未检测到 APT 包管理器，暂不支持远程静默升级");
        }
        if !Path::new("/usr/bin/systemd-run").is_file() {
            return (false, "远端未检测到 systemd-run，暂不支持远程静默升级");
        }
        (true, "")
    }
}

pub(crate) fn send_status(inner: &mut crate::server::ConnInner, payload: Value) {
    let mut misc = Misc::new();
    misc.set_remote_update(payload.to_string());
    let mut msg = Message::new();
    msg.set_misc(misc);
    inner.send(msg.into());
}

pub(crate) fn handle_request(
    payload: &str,
    inner: crate::server::ConnInner,
    slot: &mut Option<RemoteUpdateHandle>,
) {
    let parsed: Value = match serde_json::from_str(payload) {
        Ok(v) => v,
        Err(_) => {
            let mut out = inner;
            send_status(&mut out, json!({"phase": "error", "message": "无效的远程升级请求"}));
            return;
        }
    };
    let action = parsed["action"].as_str().unwrap_or("");
    match action {
        "cancel" => {
            if let Some(handle) = slot.as_ref() {
                handle.cancel();
            }
        }
        "check" => {
            let (supported, reason) = capability();
            if !supported {
                let mut out = inner;
                send_status(&mut out, json!({"phase": "error", "message": reason}));
                return;
            }
            if INSTALL_ACTIVE.load(Ordering::Acquire) {
                let mut out = inner;
                send_status(
                    &mut out,
                    json!({"phase": "error", "message": "远端已有升级任务正在执行，请稍候"}),
                );
                return;
            }
            let handle = RemoteUpdateHandle::new();
            let cancel = handle.cancel.clone();
            *slot = Some(handle);
            let mut out = inner;
            send_status(&mut out, json!({"phase": "checking"}));
            if let Err(err) = thread::Builder::new()
                .name("remote-update-check".into())
                .spawn(move || {
                    let check_cancel = || {
                        if cancel.load(Ordering::Acquire) {
                            Err(CANCELLED_MARKER.to_owned())
                        } else {
                            Ok(())
                        }
                    };
                    match latest(&check_cancel) {
                        Ok((info, url)) => {
                            let status = info["status"].as_str().unwrap_or("");
                            let current = info["current_version"].as_str().unwrap_or(crate::VERSION);
                            let latest_ver = info["latest_version"].as_str().unwrap_or(current);
                            if !url.is_empty()
                                && status == "available"
                                && info["supported"] == true
                            {
                                send_status(
                                    &mut out,
                                    json!({
                                        "phase": "available",
                                        "current_version": current,
                                        "latest_version": latest_ver,
                                        "notes": info["notes"].as_str().unwrap_or(""),
                                        "asset": info["asset"].as_str().unwrap_or(""),
                                    }),
                                );
                            } else {
                                send_status(
                                    &mut out,
                                    json!({
                                        "phase": "up_to_date",
                                        "current_version": current,
                                        "latest_version": latest_ver,
                                    }),
                                );
                            }
                        }
                        Err(err) if err == CANCELLED_MARKER => {
                            send_status(
                                &mut out,
                                json!({"phase": "cancelled", "message": "已取消检查更新"}),
                            );
                        }
                        Err(err) => {
                            send_status(&mut out, json!({"phase": "error", "message": err}));
                        }
                    }
                })
            {
                log::error!("Failed to spawn remote-update-check thread: {err}");
            }
        }
        "install" => {
            let (supported, reason) = capability();
            if !supported {
                let mut out = inner;
                send_status(&mut out, json!({"phase": "error", "message": reason}));
                return;
            }
            if INSTALL_ACTIVE
                .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
                .is_err()
            {
                let mut out = inner;
                send_status(
                    &mut out,
                    json!({"phase": "error", "message": "远端已有升级任务正在执行，请稍候"}),
                );
                return;
            }
            let handle = RemoteUpdateHandle::new();
            let cancel = handle.cancel.clone();
            let cancel_on_drop = handle.cancel_on_drop.clone();
            *slot = Some(handle);
            #[cfg(target_os = "linux")]
            let rt_handle = hbb_common::tokio::runtime::Handle::current();

            if let Err(err) = thread::Builder::new()
                .name("remote-update-install".into())
                .spawn(move || {
                    let _guard = ActiveInstallGuard;
                    let mut out = inner;
                    let res = run_install(
                        &mut out,
                        &cancel,
                        &cancel_on_drop,
                        #[cfg(target_os = "linux")]
                        rt_handle,
                    );
                    match res {
                        Ok(()) => {}
                        Err(err) if err == CANCELLED_MARKER => {
                            send_status(
                                &mut out,
                                json!({"phase": "cancelled", "message": "已取消远程升级"}),
                            );
                        }
                        Err(err) => {
                            log::error!("Remote update failed: {err}");
                            send_status(&mut out, json!({"phase": "error", "message": err}));
                        }
                    }
                })
            {
                INSTALL_ACTIVE.store(false, Ordering::Release);
                log::error!("Failed to spawn remote-update-install thread: {err}");
            }
        }
        _ => {
            let mut out = inner;
            send_status(
                &mut out,
                json!({"phase": "error", "message": "不支持的远程升级指令"}),
            );
        }
    }
}

fn run_install(
    out: &mut crate::server::ConnInner,
    cancel: &Arc<AtomicBool>,
    cancel_on_drop: &Arc<AtomicBool>,
    #[cfg(target_os = "linux")] rt_handle: hbb_common::tokio::runtime::Handle,
) -> Result<(), String> {
    let cancelled = || {
        if cancel.load(Ordering::Acquire) {
            Err(CANCELLED_MARKER.to_owned())
        } else {
            Ok(())
        }
    };
    send_status(out, json!({"phase": "checking"}));
    let (info, url) = latest(&cancelled)?;
    cancelled()?;
    let current = info["current_version"]
        .as_str()
        .unwrap_or(crate::VERSION)
        .to_owned();
    if url.is_empty() || info["status"] != "available" || info["supported"] != true {
        let latest_ver = info["latest_version"]
            .as_str()
            .unwrap_or(&current)
            .to_owned();
        send_status(
            out,
            json!({
                "phase": "up_to_date",
                "current_version": current,
                "latest_version": latest_ver,
            }),
        );
        return Ok(());
    }
    let version = info["latest_version"]
        .as_str()
        .ok_or_else(|| "更新服务器返回的版本号无效".to_owned())?
        .to_owned();
    let parsed_latest = updater::parse_version(&version)?;
    let parsed_current = updater::parse_version(crate::VERSION)?;
    if !parsed_latest.pre.is_empty() || !parsed_latest.cmp_precedence(&parsed_current).is_gt() {
        send_status(
            out,
            json!({
                "phase": "up_to_date",
                "current_version": current,
                "latest_version": version,
            }),
        );
        return Ok(());
    }

    let root = DownloadRoot::new().map_err(|e| format!("无法创建下载目录：{e}"))?;
    send_status(
        out,
        json!({
            "phase": "downloading",
            "version": version,
            "current": 0,
            "total": 0,
            "percent": 0,
            "speed_bps": 0,
        }),
    );

    let progress_out = out.clone();
    let version_for_cb = version.clone();
    let package = updater::download_update(
        &CONFIG,
        root.path(),
        &version,
        &cancelled,
        &move |p| {
            let phase = p["phase"].as_str().unwrap_or("");
            if phase == "download" {
                let mut sender = progress_out.clone();
                send_status(
                    &mut sender,
                    json!({
                        "phase": "downloading",
                        "version": version_for_cb,
                        "current": p["current"].as_u64().unwrap_or(0),
                        "total": p["total"].as_u64().unwrap_or(0),
                        "percent": p["percent"].as_u64().unwrap_or(0),
                        "speed_bps": p["speed_bps"].as_u64().unwrap_or(0),
                    }),
                );
            }
        },
    )?;
    cancelled()?;

    let installer_path = package["installer_path"]
        .as_str()
        .ok_or_else(|| "缺少下载的安装包路径".to_owned())?;
    send_status(out, json!({"phase": "verifying", "version": version}));
    let verified = updater::verify_downloaded(
        &CONFIG,
        root.path(),
        &version,
        Path::new(installer_path),
        &cancelled,
    )?;
    cancelled()?;

    #[cfg(windows)]
    {
        let hash = verified["sha256"]
            .as_str()
            .ok_or_else(|| "缺少安装包 SHA-256 校验值".to_owned())?
            .to_owned();
        let verified_path = verified["installer_path"]
            .as_str()
            .unwrap_or(installer_path)
            .to_owned();
        cancel_on_drop.store(false, Ordering::Release);
        send_status(
            out,
            json!({
                "phase": "installing",
                "version": version,
                "message": "安装包校验通过，正在静默安装并重启远端服务…",
            }),
        );
        thread::sleep(Duration::from_millis(500));
        let install_res = crate::platform::update_me_msi(&verified_path, &hash, true);
        drop(root);
        install_res.map_err(|e| format!("静默安装 MSI 失败：{e}"))?;
        Ok(())
    }

    #[cfg(target_os = "linux")]
    {
        let verified_path = verified["installer_path"]
            .as_str()
            .unwrap_or(installer_path)
            .to_owned();
        let root_str = root.path().to_string_lossy().into_owned();
        let version_ipc = version.clone();
        let ipc_res = rt_handle.block_on(async move {
            let mut conn = crate::ipc::connect_service(10_000)
                .await
                .map_err(|e| format!("无法连接远端系统服务：{e}"))?;
            conn.send(&crate::ipc::Data::RemoteUpdate {
                version: version_ipc,
                root: root_str,
                path: verified_path,
            })
            .await
            .map_err(|e| format!("向远端系统服务发送升级请求失败：{e}"))?;
            match conn.next_timeout(60_000).await {
                Ok(Some(crate::ipc::Data::RemoteUpdateResult(res))) => res,
                Ok(Some(_)) => Err("远端系统服务返回了非预期响应".into()),
                Ok(None) => Err("远端系统服务连接已关闭".into()),
                Err(e) => Err(format!("等待远端系统服务响应超时：{e}")),
            }
        });
        drop(root);
        ipc_res?;
        cancel_on_drop.store(false, Ordering::Release);
        send_status(
            out,
            json!({
                "phase": "installing",
                "version": version,
                "message": "安装包校验通过，正在静默安装并重启远端服务…",
            }),
        );
        thread::sleep(Duration::from_millis(500));
        Ok(())
    }
}

#[cfg(target_os = "linux")]
pub(crate) fn install_as_root(
    version: &str,
    download_root: &Path,
    installer_path: &Path,
) -> Result<String, String> {
    use std::{
        fs,
        os::unix::fs::PermissionsExt,
        process::{Command, Stdio},
    };

    if !crate::platform::is_root() {
        return Err("远端服务未以 root 权限运行，无法静默升级".into());
    }
    if crate::is_custom_client() || !crate::platform::is_installed() {
        return Err("远端未以系统安装包（DEB）安装，无法静默升级".into());
    }
    if !Path::new("/usr/bin/apt-get").is_file() || !Path::new("/usr/bin/systemd-run").is_file() {
        return Err("远端缺少 apt-get 或 systemd-run，无法静默升级".into());
    }

    let parsed_target = updater::parse_version(version)?;
    let parsed_current = updater::parse_version(crate::VERSION)?;
    if !parsed_target.pre.is_empty() || !parsed_target.cmp_precedence(&parsed_current).is_gt() {
        return Err("目标版本不高于当前已安装版本".into());
    }

    let verified = updater::verify_downloaded(
        &CONFIG,
        download_root,
        version,
        installer_path,
        &|| Ok(()),
    )?;
    let expected_size = verified["size"]
        .as_u64()
        .ok_or_else(|| "更新元数据缺少文件大小".to_owned())?;
    let expected_hash = verified["sha256"]
        .as_str()
        .ok_or_else(|| "更新元数据缺少 SHA-256 校验值".to_owned())?
        .to_ascii_lowercase();
    let canonical_src = Path::new(
        verified["installer_path"]
            .as_str()
            .ok_or_else(|| "更新安装包路径无效".to_owned())?,
    );
    let file_name = canonical_src
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| "更新安装包文件名无效".to_owned())?;

    let unit_suffix = uuid::Uuid::new_v4().simple().to_string();
    let staging_dir = std::path::PathBuf::from(format!(
        "/tmp/rustdesk-remote-update-{}",
        &unit_suffix[..12]
    ));
    fs::create_dir(&staging_dir).map_err(|e| format!("无法创建 root 暂存目录：{e}"))?;
    let _ = fs::set_permissions(&staging_dir, fs::Permissions::from_mode(0o755));
    let staged_deb = staging_dir.join(file_name);

    let copy_and_check = (|| -> Result<(), String> {
        fs::copy(canonical_src, &staged_deb)
            .map_err(|e| format!("复制安装包到 root 暂存目录失败：{e}"))?;
        fs::set_permissions(&staged_deb, fs::Permissions::from_mode(0o644))
            .map_err(|e| format!("设置安装包权限失败：{e}"))?;
        let actual_size = fs::metadata(&staged_deb)
            .map_err(|e| format!("读取暂存安装包信息失败：{e}"))?
            .len();
        let actual_hash = updater::sha256_file(&staged_deb)?;
        if actual_size != expected_size || actual_hash != expected_hash {
            return Err("暂存安装包二次 SHA-256 校验失败，已中止安装".into());
        }
        Ok(())
    })();
    if let Err(err) = copy_and_check {
        let _ = fs::remove_dir_all(&staging_dir);
        return Err(err);
    }

    let unit_name = format!("rustdesk-remote-update-{}", &unit_suffix[..12]);
    let output = Command::new("/usr/bin/systemd-run")
        .arg(format!("--unit={unit_name}"))
        .arg("--collect")
        .arg("--no-block")
        .arg("--property=Type=oneshot")
        .arg("--")
        .arg("/bin/sh")
        .arg("-c")
        .arg("sleep 2; DEBIAN_FRONTEND=noninteractive /usr/bin/apt-get install --yes -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold -- \"$1\"; rc=$?; rm -rf -- \"$2\"; exit $rc")
        .arg("_")
        .arg(&staged_deb)
        .arg(&staging_dir)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .output();

    match output {
        Ok(out) if out.status.success() => {
            log::info!(
                "Scheduled detached Linux remote update unit {} for version {}",
                unit_name,
                version
            );
            Ok(unit_name)
        }
        Ok(out) => {
            let _ = fs::remove_dir_all(&staging_dir);
            let detail = String::from_utf8_lossy(&out.stderr).trim().to_owned();
            Err(if detail.is_empty() {
                "启动独立升级任务失败".into()
            } else {
                format!("启动独立升级任务失败：{detail}")
            })
        }
        Err(err) => {
            let _ = fs::remove_dir_all(&staging_dir);
            Err(format!("调用 systemd-run 失败：{err}"))
        }
    }
}
