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

fn latest() -> Result<Option<(String, String)>> {
    let info = updater::check_update(&CONFIG, crate::VERSION, &|| Ok(()))?;
    if info["status"] != "available" || info["supported"] != true {
        return Ok(None);
    }
    let version = info["latest_version"]
        .as_str()
        .ok_or("Invalid release version")?;
    let tag = info["release_url"]
        .as_str()
        .and_then(|s| s.rsplit('/').next())
        .ok_or("Missing release tag")?;
    let asset = info["asset"].as_str().ok_or("Missing installer")?;
    Ok(Some((
        version.to_owned(),
        updater::release_asset_url(&CONFIG, tag, asset)?,
    )))
}

pub fn check() -> Result<()> {
    let result = latest();
    let url = result
        .as_ref()
        .ok()
        .and_then(Option::as_ref)
        .map(|(_, url)| url.clone())
        .unwrap_or_default();
    *SOFTWARE_UPDATE_URL.lock().map_err(|e| e.to_string())? = url.clone();
    emit(json!({"name":"check_software_update_finish", "url": url}));
    result.map(|_| ())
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

fn install(root: &Path, version: &str, package: &Value, quiet: bool) -> Result<()> {
    let path = package["installer_path"]
        .as_str()
        .ok_or("Missing installer")?;
    let verified = updater::verify_downloaded(&CONFIG, root, version, Path::new(path), &|| Ok(()))?;
    if !super::has_no_active_conns() {
        return Err("Active remote sessions, update deferred".into());
    }
    #[cfg(windows)]
    {
        let hash = verified["sha256"].as_str().ok_or("Missing SHA-256")?;
        let size = verified["size"].as_u64().ok_or("Missing installer size")?;
        let result = if quiet {
            crate::platform::update_me_msi(path, hash, true)
        } else {
            crate::platform::update_to_verified(path, hash, size)
        };
        result.map_err(|e| e.to_string())
    }
    #[cfg(target_os = "linux")]
    {
        let _ = (quiet, verified);
        updater::launch_installer(&CONFIG, Path::new(path)).map(|_| ())
    }
}

#[cfg(windows)]
pub fn automatic(enabled: impl Fn() -> bool) -> Result<()> {
    let Some((version, _)) = latest()? else {
        return Ok(());
    };
    let root = tempfile::tempdir().map_err(|e| e.to_string())?;
    let cancel = || {
        if enabled() && super::has_no_active_conns() {
            Ok(())
        } else {
            Err("Automatic update deferred".into())
        }
    };
    let package = updater::download_update(&CONFIG, root.path(), &version, &cancel, &|_| {})?;
    cancel()?;
    install(root.path(), &version, &package, true)
}

// One bounded transfer per GUI process. The worker owns the temporary directory,
// including while Flutter displays the existing install confirmation.
struct Job {
    id: String,
    url: String,
    progress: Value,
    confirm: mpsc::SyncSender<()>,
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
        if let Err(error) = install(root.path(), version, &package, false) {
            emit(json!({"name":"update-me","error":error}));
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
        url: url.to_owned(),
        progress: json!({"downloaded_size":0,"finished":false}),
        confirm: tx,
    });
    Ok(id)
}

pub fn get(key: &str) -> Option<String> {
    let result = if let Some(url) = key.strip_prefix("verified-download-url-") {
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
        "download-new-version" => match start(value) {
            Ok(id) => emit(json!({"name":key,"id":id})),
            Err(error) => emit(json!({"name":key,"error":error})),
        },
        "cancel-downloader" if value.starts_with("toolbox-") => remove(value),
        "remove-downloader" if value.starts_with("toolbox-") => (),
        "update-me" => {
            let sent = JOB.lock().ok().and_then(|guard| {
                guard
                    .as_ref()
                    .filter(|job| job.url == value && job.progress["finished"] == true)
                    .and_then(|job| job.confirm.try_send(()).ok())
            });
            if sent.is_none() {
                emit(json!({"name":key,"error":"Update expired, please retry"}));
            }
        }
        _ => return false,
    }
    true
}
