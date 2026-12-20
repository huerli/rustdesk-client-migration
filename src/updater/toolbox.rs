use crate::common::SOFTWARE_UPDATE_URL;
use serde_json::{json, Value};
use std::{
    path::Path,
    sync::{mpsc, Mutex},
    time::Duration,
};
use toolbox_updater as updater;

const CONFIG: updater::UpdaterConfig = updater::UpdaterConfig {
    slug: "rustdesk-client-migration",
    asset_prefix: "rustdesk-client-migration",
    release_api: "https://64.81.112.231:9443/rustdesk-client-migration/latest.json",
    release_root: "https://64.81.112.231:9443/rustdesk-client-migration/releases",
    repo_releases_url: "https://github.com/huerli/rustdesk-client-migration/releases",
    windows_ext: "msi",
    linux_ext: "deb",
    macos_ext: "dmg",
};

type Result<T> = std::result::Result<T, String>;

fn latest() -> Result<(Value, String)> {
    let info = updater::check_update(&CONFIG, crate::VERSION, &|| Ok(()))?;
    if info["status"] != "available" || info["supported"] != true {
        return Ok((info, String::new()));
    }
    let tag = info["release_url"]
        .as_str()
        .and_then(|s| s.rsplit('/').next())
        .ok_or("Missing release tag")?;
    let asset = info["asset"].as_str().ok_or("Missing installer")?;
    let url = updater::release_asset_url(&CONFIG, tag, asset)?;
    Ok((info, url))
}

pub fn check() -> Result<()> {
    check_now().map(|_| ())
}

fn check_now() -> Result<Value> {
    let (mut info, url) = latest()?;
    *SOFTWARE_UPDATE_URL.lock().map_err(|e| e.to_string())? = url.clone();
    emit(json!({"name":"check_software_update_finish", "url": url}));
    info["url"] = Value::String(url);
    Ok(info)
}

fn emit(event: Value) {
    let _ = crate::flutter::push_global_event(crate::flutter::APP_TYPE_MAIN, event.to_string());
}

fn offered_version(url: &str) -> Result<String> {
    if url.is_empty() || *SOFTWARE_UPDATE_URL.lock().map_err(|e| e.to_string())? != url {
        return Err("Update changed, please check again".into());
    }
    let tag = url.rsplit('/').nth(1).ok_or("Missing release tag")?;
    let version = updater::parse_version(tag)?;
    if !version.pre.is_empty()
        || !version
            .cmp_precedence(&updater::parse_version(crate::VERSION)?)
            .is_gt()
    {
        return Err("No newer stable version".into());
    }
    Ok(version.to_string())
}

// A background updater outside the server process must also check incoming sessions.
fn server_is_idle() -> Result<bool> {
    match crate::ipc::get_config("update-session-idle") {
        Ok(Some(value)) if value == "true" => return Ok(true),
        Ok(Some(value)) if value == "false" => return Ok(false),
        Ok(_) => hbb_common::log::warn!("No update session state from the RustDesk service"),
        Err(err) => {
            // A portable client can run without a local server.
            if !crate::platform::is_installed()
                && err.downcast_ref::<std::io::Error>().is_some_and(|e| {
                    matches!(
                        e.kind(),
                        std::io::ErrorKind::NotFound | std::io::ErrorKind::ConnectionRefused
                    )
                })
            {
                return Ok(true);
            }
            hbb_common::log::warn!("Cannot check server sessions before update: {err}");
        }
    }
    Err("Cannot check remote sessions. Restart the RustDesk service and retry.".into())
}

#[cfg(target_os = "linux")]
fn restart_linux_client() -> std::io::Result<()> {
    use hbb_common::libc;
    use std::{io, os::unix::process::CommandExt, process::Command};

    // Flutter leaves its event loops and asset directory open across exec.
    // Mark descriptors on the worker's private table, keeping stdio and leaving
    // the running desktop intact if the new binary cannot be started.
    let flags = libc::CLOSE_RANGE_UNSHARE | libc::CLOSE_RANGE_CLOEXEC;
    // SAFETY: close_range takes only integers. No descriptor is closed before exec.
    if unsafe { libc::syscall(libc::SYS_close_range, 3u32, u32::MAX, flags) } < 0 {
        // Older kernels lack CLOSE_RANGE_CLOEXEC. A descriptor can disappear
        // while enumerating /proc if another thread finishes its work.
        for entry in std::fs::read_dir("/proc/self/fd")? {
            let Ok(fd) = entry?.file_name().to_string_lossy().parse::<i32>() else {
                continue;
            };
            if fd <= libc::STDERR_FILENO {
                continue;
            }
            // SAFETY: F_SETFD expects an integer flag and reports invalid fds via errno.
            if unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
                let err = io::Error::last_os_error();
                if err.raw_os_error() != Some(libc::EBADF) {
                    return Err(err);
                }
            }
        }
    }
    // Use the DEB entry point, not the deleted executable or its session arguments.
    Err(Command::new("/usr/bin/rustdesk").exec())
}

fn install(root: tempfile::TempDir, version: &str, package: &Value, automatic: bool) -> Result<()> {
    let path = package["installer_path"]
        .as_str()
        .ok_or("Missing installer")?;
    let verified =
        updater::verify_downloaded(&CONFIG, root.path(), version, Path::new(path), &|| Ok(()))?;
    // Only a foreground download has explicit consent to interrupt a session.
    if automatic
        && (!super::has_no_active_conns()
            || !crate::flutter::sessions::get_sessions().is_empty()
            || (!crate::common::is_server_running() && !server_is_idle()?))
    {
        return Err("Automatic update deferred".into());
    }
    #[cfg(windows)]
    {
        let hash = verified["sha256"].as_str().ok_or("Missing SHA-256")?;
        let size = verified["size"].as_u64().ok_or("Missing installer size")?;
        let result = if automatic {
            crate::platform::update_me_msi(path, hash, true)
        } else {
            crate::platform::update_to_verified(path, hash, size)
        };
        result.map_err(|e| e.to_string())
    }
    #[cfg(target_os = "linux")]
    {
        let _ = verified;
        if updater::launch_installer(&CONFIG, Path::new(path))?
            == updater::InstallOutcome::RestartApp
        {
            // exec skips destructors, so release the downloaded files first.
            drop(root);
            if let Err(err) = restart_linux_client() {
                hbb_common::log::error!("Update installed, failed to restart RustDesk: {err}");
            }
        }
        // The existing installed event prompts for a manual restart if exec failed.
        Ok(())
    }
}

#[cfg(windows)]
pub fn automatic(enabled: impl Fn() -> bool) -> Result<()> {
    let (info, url) = latest()?;
    if url.is_empty() {
        return Ok(());
    }
    let version = info["latest_version"]
        .as_str()
        .ok_or("Invalid release version")?;
    let root = tempfile::tempdir().map_err(|e| e.to_string())?;
    let cancel = || {
        if enabled() && super::has_no_active_conns() {
            Ok(())
        } else {
            Err("Automatic update deferred".into())
        }
    };
    let package = updater::download_update(&CONFIG, root.path(), version, &cancel, &|_| {})?;
    cancel()?;
    install(root, version, &package, true)
}

// One bounded transfer per GUI process. The worker owns the temporary directory,
// including while Flutter displays the existing install confirmation.
struct Job {
    id: String,
    progress: Value,
    confirm: Option<mpsc::SyncSender<()>>,
}
static JOB: Mutex<Option<Job>> = Mutex::new(None);

fn with_job<T>(id: &str, f: impl FnOnce(&mut Job) -> T) -> Result<T> {
    let mut guard = JOB.lock().map_err(|e| e.to_string())?;
    guard
        .as_mut()
        .filter(|job| job.id == id)
        .map(f)
        .ok_or_else(|| "Downloader not found".into())
}

fn remove(id: &str) {
    if let Ok(mut guard) = JOB.lock() {
        if guard.as_ref().is_some_and(|job| job.id == id) {
            *guard = None;
        }
    }
}

fn download(id: &str, version: &str, confirm: mpsc::Receiver<()>) -> Result<()> {
    let root = tempfile::tempdir().map_err(|e| e.to_string())?;
    let package = updater::download_update(
        &CONFIG,
        root.path(),
        version,
        &|| with_job(id, |_| ()),
        &|progress| {
            if let (Some(current), Some(total)) =
                (progress["current"].as_u64(), progress["total"].as_u64())
            {
                let _ = with_job(id, |job| {
                    job.progress =
                        json!({"downloaded_size":current,"total_size":total,"finished":false})
                });
            }
        },
    )?;
    let size = package["size"].as_u64().ok_or("Invalid download size")?;
    with_job(id, |job| {
        job.progress = json!({"downloaded_size":size,"total_size":size,"finished":true})
    })?;
    if confirm.recv_timeout(Duration::from_secs(120)).is_ok() {
        with_job(id, |_| ())?;
        match install(root, version, &package, false) {
            Ok(()) => emit(json!({"name":"update-me","installed":cfg!(target_os = "linux")})),
            Err(error) => emit(json!({"name":"update-me","error":error})),
        }
    }
    Ok(())
}

fn start(url: &str) -> Result<String> {
    let version = offered_version(url)?;
    let id = format!("toolbox-{}", uuid::Uuid::new_v4());
    let (tx, rx) = mpsc::sync_channel(1);
    let mut guard = JOB.lock().map_err(|e| e.to_string())?;
    if guard
        .as_ref()
        .is_some_and(|job| job.progress["error"].is_null())
    {
        return Err("Update already in progress".into());
    }
    let worker_id = id.clone();
    std::thread::Builder::new()
        .name("toolbox-update".into())
        .spawn(move || match download(&worker_id, &version, rx) {
            Ok(()) => remove(&worker_id),
            Err(error) => {
                let _ = with_job(&worker_id, |job| job.progress = json!({"error":error}));
            }
        })
        .map_err(|e| e.to_string())?;
    *guard = Some(Job {
        id: id.clone(),
        progress: json!({"downloaded_size":0,"finished":false}),
        confirm: Some(tx),
    });
    Ok(id)
}

pub fn get(key: &str) -> Option<String> {
    let result = if key == "toolbox-updater" {
        Ok("true".to_owned())
    } else if key == "toolbox-check-update" {
        check_now().map(|info| info.to_string())
    } else if let Some(url) = key.strip_prefix("toolbox-download-") {
        start(url)
    } else if let Some(url) = key.strip_prefix("verified-download-url-") {
        offered_version(url).map(|_| url.to_owned())
    } else {
        let id = key.strip_prefix("download-data-")?;
        if !id.starts_with("toolbox-") {
            return None;
        }
        with_job(id, |job| job.progress.to_string())
    };
    Some(result.unwrap_or_else(|e| format!("error:{e}")))
}

pub fn set(key: &str, value: &str) -> bool {
    match key {
        "cancel-downloader" if value.starts_with("toolbox-") => remove(value),
        "update-me" if value.starts_with("toolbox-") => {
            // Confirmation belongs to one transfer, even when the same URL is retried.
            let sent = with_job(value, |job| {
                job.progress["finished"] == true
                    && job.confirm.take().is_some_and(|tx| tx.try_send(()).is_ok())
            });
            if !matches!(sent, Ok(true)) {
                emit(json!({"name":key,"error":"Update expired. Check for updates again."}));
            }
        }
        _ => return false,
    }
    true
}
