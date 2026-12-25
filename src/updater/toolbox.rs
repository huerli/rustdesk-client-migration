use crate::common::SOFTWARE_UPDATE_URL;
use serde_json::{json, Value};
use std::path::Path;
use toolbox_updater as updater;

mod dialog;
#[cfg(windows)]
mod downloads;
#[cfg(all(target_arch = "x86_64", any(windows, target_os = "linux")))]
pub(crate) mod remote;
#[cfg(windows)]
pub(crate) use downloads::clean_abandoned;
#[cfg(windows)]
use downloads::DownloadRoot;
#[cfg(any(target_os = "linux", target_os = "macos"))]
use tempfile::TempDir as DownloadRoot;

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

// Startup and dialog checks can overlap in one process. Once the last
// caller leaves, the next check gets fresh data.
fn shared_check(cancel: &dyn Fn() -> Result<()>) -> Result<Value> {
    use std::sync::{Arc, Mutex, TryLockError, Weak};
    type Check = Mutex<Option<Result<Value>>>;
    static ACTIVE: Mutex<Weak<Check>> = Mutex::new(Weak::new());

    let check = {
        let mut slot = ACTIVE.lock().map_err(|e| e.to_string())?;
        slot.upgrade().unwrap_or_else(|| {
            let check = Arc::new(Check::new(None));
            *slot = Arc::downgrade(&check);
            check
        })
    };
    loop {
        cancel()?;
        match check.try_lock() {
            Ok(mut result) => {
                if let Some(info) = result.as_ref() {
                    return info.clone();
                }
                let info = updater::check_update(&CONFIG, crate::VERSION, &|| {
                    // Closing the first dialog must not cancel another caller.
                    if Arc::strong_count(&check) > 1 {
                        Ok(())
                    } else {
                        cancel()
                    }
                });
                // A caller arriving during cancellation can start a fresh check.
                if info.is_ok() || cancel().is_ok() {
                    *result = Some(info.clone());
                }
                return info;
            }
            Err(TryLockError::WouldBlock) => {
                std::thread::sleep(std::time::Duration::from_millis(100));
            }
            Err(TryLockError::Poisoned(e)) => return Err(e.to_string()),
        }
    }
}

fn latest(cancel: &dyn Fn() -> Result<()>) -> Result<(Value, String)> {
    let info = shared_check(cancel)?;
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
    check_now(&|| Ok(())).map(|_| ())
}

fn check_now(cancel: &dyn Fn() -> Result<()>) -> Result<Value> {
    let (mut info, url) = latest(cancel)?;
    cancel()?;
    *SOFTWARE_UPDATE_URL.lock().map_err(|e| e.to_string())? = url.clone();
    emit(json!({"name":"check_software_update_finish", "url": url}));
    info["url"] = Value::String(url);
    Ok(info)
}

fn emit(event: Value) {
    let _ = crate::flutter::push_global_event(crate::flutter::APP_TYPE_MAIN, event.to_string());
}

fn clear_installed(url: &str) {
    let Ok(mut current) = SOFTWARE_UPDATE_URL.lock() else {
        return;
    };
    if *current == url {
        current.clear();
        drop(current);
        emit(json!({"name":"check_software_update_finish", "url":""}));
    }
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

fn install(
    root: &Path,
    version: &str,
    package: &Value,
    automatic: bool,
) -> Result<updater::InstallOutcome> {
    let path = package["installer_path"]
        .as_str()
        .ok_or("Missing installer")?;
    let verified = updater::verify_downloaded(&CONFIG, root, version, Path::new(path), &|| Ok(()))?;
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
        result
            .map(|_| updater::InstallOutcome::ExitApp)
            .map_err(|e| e.to_string())
    }
    #[cfg(target_os = "linux")]
    {
        let _ = verified;
        updater::launch_installer(&CONFIG, Path::new(path))
    }
    #[cfg(target_os = "macos")]
    {
        let _ = automatic;
        let hash = verified["sha256"].as_str().ok_or("Missing SHA-256")?;
        let size = verified["size"].as_u64().ok_or("Missing installer size")?;
        crate::platform::install_verified_dmg(path, hash, Some(size))
            .map(|_| updater::InstallOutcome::ExitApp)
            .map_err(|e| {
                let msg = e.to_string();
                if msg.contains("User canceled") || msg.contains("(-128)") {
                    "已取消系统安装授权".to_owned()
                } else {
                    msg
                }
            })
    }
}

#[cfg(target_os = "macos")]
pub fn automatic_as_root() -> Result<bool> {
    let (info, url) = latest(&|| Ok(()))?;
    if url.is_empty() {
        return Ok(false);
    }
    let version = info["latest_version"]
        .as_str()
        .ok_or("Invalid release version")?;
    let root = DownloadRoot::new().map_err(|e| e.to_string())?;
    let cancel = || {
        if hbb_common::config::Config::get_bool_option(
            base::config::keys::OPTION_ALLOW_AUTO_UPDATE,
        ) && super::has_no_active_conns_ipc()
        {
            Ok(())
        } else {
            Err("Automatic update deferred".into())
        }
    };
    let package = updater::download_update(&CONFIG, root.path(), version, &cancel, &|_| {})?;
    cancel()?;
    let path = package["installer_path"]
        .as_str()
        .ok_or("Missing installer")?;
    let verified =
        updater::verify_downloaded(&CONFIG, root.path(), version, Path::new(path), &cancel)?;
    cancel()?;
    let verified_path = verified["installer_path"].as_str().unwrap_or(path);
    crate::platform::update_from_dmg_as_root(verified_path, version)
        .map(|_| true)
        .map_err(|e| e.to_string())
}

#[cfg(windows)]
pub fn automatic(enabled: impl Fn() -> bool) -> Result<()> {
    let (info, url) = latest(&|| Ok(()))?;
    if url.is_empty() {
        return Ok(());
    }
    let version = info["latest_version"]
        .as_str()
        .ok_or("Invalid release version")?;
    let root = DownloadRoot::new().map_err(|e| e.to_string())?;
    let cancel = || {
        if enabled() && super::has_no_active_conns() {
            Ok(())
        } else {
            Err("Automatic update deferred".into())
        }
    };
    let package = updater::download_update(&CONFIG, root.path(), version, &cancel, &|_| {})?;
    cancel()?;
    install(root.path(), version, &package, true).map(|_| ())
}

pub fn get(key: &str) -> Option<String> {
    let result = match key {
        "toolbox-updater" => return Some("true".into()),
        "toolbox-update-dialog-dark" => dialog::open(true),
        "toolbox-update-dialog-light" => dialog::open(false),
        _ => return None,
    };
    Some(result.map_or_else(|e| format!("error:{e}"), |_| String::new()))
}
