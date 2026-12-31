//! Android uses the same release channel as the desktop. Only the
//! Activity supplies the private cache directory and talks to PackageInstaller.
use crate::{flutter, update_source::CONFIG};
use hbb_common::log;
use jni::{
    objects::{JObject, JString},
    sys::{jboolean, jlong, jstring},
    JNIEnv,
};
use serde_json::{json, Value};
use std::{
    cell::Cell,
    path::Path,
    sync::{
        atomic::{AtomicI64, Ordering},
        Mutex,
    },
    time::{Duration, Instant},
};
use toolbox_updater as updater;

// One cache owner, including while an Activity is being recreated. The token
// also handles a cancellation arriving before its worker has actually started.
static JOB: Mutex<()> = Mutex::new(());
static CANCELLED_THROUGH: AtomicI64 = AtomicI64::new(0);

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_cancelUpdate(_: JNIEnv, _: JObject, request: jlong) {
    CANCELLED_THROUGH.fetch_max(request, Ordering::Relaxed);
}

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_hasUpdateConflict(_: JNIEnv, _: JObject) -> jboolean {
    (crate::ui_cm_interface::has_active_clients() || !flutter::sessions::get_sessions().is_empty())
        as jboolean
}

#[no_mangle]
pub extern "system" fn Java_ffi_FFI_updateApp(
    mut env: JNIEnv,
    _: JObject,
    action: JString,
    cache: JString,
    version: JString,
    request: jlong,
) -> jstring {
    let args = (|| -> jni::errors::Result<(String, String, String)> {
        Ok((
            env.get_string(&action)?.into(),
            env.get_string(&cache)?.into(),
            env.get_string(&version)?.into(),
        ))
    })();
    let reply = match args {
        Ok((action, cache, version)) => run(&action, Path::new(&cache), &version, request),
        Err(err) => Err(err.to_string()),
    };
    let result = reply.unwrap_or_else(|err| {
        let status = if cancelled(request) {
            "cancelled"
        } else if err.contains("SHA-256") || err.contains("校验") || err.contains("元数据") {
            "invalid"
        } else if err.contains("重新检查") || err.contains("版本已变化") {
            "changed"
        } else {
            "error"
        };
        if status != "cancelled" {
            log::warn!("Android app update: {err}");
            let detail: String = err.chars().take(160).collect();
            json!({ "status": status, "detail": detail })
        } else {
            json!({ "status": status })
        }
    });
    match env.new_string(result.to_string()) {
        Ok(reply) => reply.into_raw(),
        Err(err) => {
            log::error!("Android update result conversion failed: {err}");
            std::ptr::null_mut()
        }
    }
}

fn cancelled(request: i64) -> bool {
    request <= CANCELLED_THROUGH.load(Ordering::Relaxed)
}

fn run(action: &str, root: &Path, version: &str, request: i64) -> Result<Value, String> {
    let _job = JOB.try_lock().map_err(|_| "已有更新任务正在运行")?;
    let cancel = || {
        if cancelled(request) {
            Err("cancelled".to_owned())
        } else {
            Ok(())
        }
    };
    cancel()?;
    if crate::common::is_custom_client() {
        return Err("自定义客户端不使用此发布渠道".into());
    }
    if action == "check" {
        let mut info = updater::check_update(&CONFIG, crate::VERSION, &cancel)?;
        if let Some(obj) = info.as_object_mut() {
            obj.remove("notes_html");
        }
        return Ok(info);
    }
    let parsed = updater::parse_version(version)?;
    if !parsed
        .cmp_precedence(&updater::parse_version(crate::VERSION)?)
        .is_gt()
        || parsed.to_string() != version
        || !parsed.pre.is_empty()
        || !parsed.build.is_empty()
        || !root.is_absolute()
    {
        return Err("版本已变化，请重新检查更新".into());
    }
    let variant = updater::current_variant(&CONFIG, version)?;
    let mut result = match action {
        "download" => {
            let last = Cell::new(None::<Instant>);
            updater::download_update(&CONFIG, root, version, &cancel, &|progress| {
                if cancelled(request) {
                    return;
                }
                let finished = progress["phase"] == "verified";
                if !finished
                    && last
                        .get()
                        .is_some_and(|t| t.elapsed() < Duration::from_millis(150))
                {
                    return;
                }
                last.set(Some(Instant::now()));
                let _ = flutter::push_global_event(
                    flutter::APP_TYPE_MAIN,
                    json!({
                        "name": "android_app_download",
                        "version": version,
                        "current": progress["current"],
                        "total": progress["total"],
                        "verified": finished,
                    })
                    .to_string(),
                );
            })?
        }
        "verify" => {
            let path = root
                .join(version)
                .join(format!("{}-{}", variant.target, variant.arch))
                .join(updater::asset_names(&variant).0);
            // Android can reclaim cache files while the user is in Settings.
            if !path.is_file() {
                return Ok(json!({ "status": "changed" }));
            }
            updater::verify_downloaded(&CONFIG, root, version, &path, &cancel)?
        }
        _ => return Err("更新操作无效".into()),
    };
    cancel()?;
    result["status"] = json!("ready");
    result["arch"] = json!(variant.arch);
    Ok(result)
}
