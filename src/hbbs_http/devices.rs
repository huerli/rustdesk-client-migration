use super::device_ticket::{self as scope, AccountConnTicket};
use base::message_proto::{login_request, LoginRequest};
use hbb_common::{
    anyhow::{anyhow, bail},
    config::{Config, LocalConfig, Status},
    sha2::{Digest, Sha256},
    sodiumoxide::crypto::sign,
    tokio::{self, time::timeout},
    ResultType,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    sync::Mutex,
    time::{Duration, Instant},
};

const STATE: &str = "account-binding-v1";
const NO_KEY_ERROR: &str = "Device public key not registered on hbbs yet";
static STATE_LOCK: Mutex<()> = Mutex::new(());
static ACTION: Mutex<String> = Mutex::new(String::new());

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct ProvisionedServerConfig {
    pub id_server: String,
    pub relay_server: String,
    pub key: String,
}

#[derive(Default, Serialize, Deserialize)]
struct Binding {
    identity: String,
    bound_owner_id: String,
    bound_owner_name: String,
    bind_epoch: u64,
    allow_account_conn: bool,
}

pub fn api() -> String {
    crate::common::get_api_server(
        Config::get_option("api-server"),
        Config::get_option("custom-rendezvous-server"),
    )
}

fn now() -> i64 {
    hbb_common::get_time() / 1000
}

fn server_key() -> Option<sign::PublicKey> {
    #[cfg(windows)]
    if let Ok(lic) = crate::platform::windows::get_license_from_exe_name() {
        if !lic.key.is_empty() {
            return crate::common::get_rs_pk(&lic.key);
        }
    }
    crate::common::get_rs_pk(&Config::get_option("key"))
}

pub fn identity() -> String {
    format!(
        "{}\0{}\0{}\0{}",
        api(),
        Config::get_id(),
        crate::encode64(Config::get_key_pair().1),
        server_key()
            .map(|k| crate::encode64(k.0))
            .unwrap_or_default()
    )
}

fn binding(identity: String) -> Binding {
    serde_json::from_str::<Binding>(&Status::get(STATE))
        .ok()
        .filter(|b| b.identity == identity)
        .unwrap_or_else(|| Binding {
            identity,
            ..Default::default()
        })
}

fn save(b: &Binding) {
    if let Ok(s) = serde_json::to_string(b) {
        Status::set(STATE, s);
    }
}

pub fn apply_binding(source: String, v: &Value) {
    let _guard = STATE_LOCK.lock().unwrap();
    if identity() != source {
        return;
    }
    let mut b = binding(source);
    if v["bound"] == false {
        b.bound_owner_id.clear();
        b.bound_owner_name.clear();
        b.allow_account_conn = false;
    } else if v["bound"] == true || v["accepted"] == true {
        let (Some(owner), Some(name), Some(epoch), Some(allow)) = (
            v["owner_id"].as_str(),
            v["owner_name"].as_str(),
            v["bind_epoch"].as_u64(),
            v["allow_account_conn"].as_bool(),
        ) else {
            return;
        };
        if owner.is_empty() || epoch == 0 || epoch < b.bind_epoch {
            return;
        }
        b.bound_owner_id = owner.into();
        b.bound_owner_name = name.into();
        b.bind_epoch = epoch;
        b.allow_account_conn = allow;
    } else {
        return;
    }
    save(&b);
}

fn session_id(token: &str) -> String {
    hex::encode(Sha256::digest(format!("{}\0{token}", api())))
}

pub fn sync_revision(token: &str, rev: u64) {
    if !token.is_empty() {
        Status::set("account-revision", format!("{}:{rev}", session_id(token)));
    }
}

pub fn state() -> String {
    let b = binding(identity());
    let token = LocalConfig::get_option_from_file("access_token");
    let rev = Status::get("account-revision");
    let rev = rev
        .strip_prefix(&format!("{}:", session_id(&token)))
        .and_then(|v| v.parse::<u64>().ok());
    json!({"bound_owner_id":b.bound_owner_id,"bound_owner_name":b.bound_owner_name,
        "bind_epoch":b.bind_epoch,"allow_account_conn":b.allow_account_conn,
        "device_list_rev":rev})
    .to_string()
}

pub fn required(lr: &LoginRequest) -> u8 {
    match lr.union.as_ref() {
        Some(login_request::Union::FileTransfer(_)) => scope::FILE,
        Some(login_request::Union::Terminal(_)) => scope::TERMINAL,
        Some(login_request::Union::PortForward(_)) => scope::TUNNEL,
        _ => scope::VIEW,
    }
}

pub fn verify(lr: &LoginRequest, challenge: &str) -> Option<u8> {
    if lr.account_conn_sig.len() != 64 || lr.username != Config::get_id() {
        return None;
    }
    let server = server_key()?;
    let t = AccountConnTicket::parse(
        &lr.account_conn_ticket,
        &server,
        &lr.username,
        &lr.my_id,
        now(),
    )?;
    let _guard = STATE_LOCK.lock().ok()?;
    let mut b = binding(identity());
    if !b.allow_account_conn || b.bound_owner_id.is_empty() || server_key()? != server {
        return None;
    }
    let scopes = t.authorize(
        challenge,
        &lr.account_conn_sig,
        &Config::get_key_pair().1,
        &b.bound_owner_id,
        b.bind_epoch,
        required(lr),
    )?;
    if t.epoch > b.bind_epoch {
        b.bind_epoch = t.epoch;
        save(&b);
    }
    Some(scopes)
}

pub async fn attach(lr: &mut LoginRequest, challenge: &str) -> Option<()> {
    let token = LocalConfig::get_option("access_token");
    let api = api();
    if token.is_empty()
        || api.is_empty()
        || crate::is_public(&api)
        || !lr
            .username
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || c == b'_' || c == b'-')
        || lr.username.is_empty()
        || lr.my_id != Config::get_id()
    {
        return None;
    }
    let server = server_key()?;
    let (sk, pk) = Config::get_key_pair();
    let sk = sign::SecretKey::from_slice(&sk)?;
    let url = format!("{api}/api/devices/{}/connect-ticket", lr.username);
    let body = json!({"caller_id":lr.my_id,"caller_pk":crate::encode64(pk)});
    let (status, text) = timeout(
        Duration::from_secs(4),
        crate::common::post_request_with_status(
            url,
            body.to_string(),
            &format!("Authorization: Bearer {token}"),
        ),
    )
    .await
    .ok()?
    .ok()?;
    if status != 200 || LocalConfig::get_option("access_token") != token {
        return None;
    }
    let response: Value = serde_json::from_str(&text).ok()?;
    let raw = response["ticket"].as_str()?;
    let t = AccountConnTicket::parse(raw, &server, &lr.username, &lr.my_id, now())?;
    if t.scopes & required(lr) == 0 {
        return None;
    }
    lr.account_conn_sig = t.sign(challenge, &sk)?.to_vec().into();
    lr.account_conn_ticket = raw.to_owned();
    Some(())
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn normalize_api_server(raw: &str) -> ResultType<String> {
    let trimmed = raw.trim().trim_end_matches('/');
    if trimmed.is_empty() {
        bail!("Configure a self-hosted API server first");
    }
    if !(trimmed.starts_with("http://") || trimmed.starts_with("https://")) {
        bail!("API server must start with http:// or https://");
    }
    let parsed = url::Url::parse(trimmed).map_err(|_| anyhow!("Invalid API server URL"))?;
    if parsed.host_str().is_none() {
        bail!("Invalid API server URL");
    }
    if crate::is_public(trimmed) {
        bail!("Configure a self-hosted API server first");
    }
    Ok(trimmed.to_owned())
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn normalize_enroll_credential(raw: &str) -> String {
    let mut credential = raw.trim().to_owned();
    if credential
        .get(..3)
        .is_some_and(|s| s.eq_ignore_ascii_case("RD-"))
    {
        credential.make_ascii_uppercase();
    }
    credential
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
fn normalize_host_endpoint(raw: &str) -> ResultType<String> {
    let trimmed = raw.trim().trim_end_matches('/');
    if trimmed
        .bytes()
        .any(|b| b.is_ascii_control() || b.is_ascii_whitespace())
    {
        bail!("Invalid server address");
    }
    Ok(trimmed.to_owned())
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
#[tokio::main(flavor = "current_thread")]
pub async fn fetch_client_config(
    api: &str,
    credential: &str,
) -> ResultType<ProvisionedServerConfig> {
    let api = normalize_api_server(api)?;
    let cred = credential.trim();
    if cred.is_empty() {
        bail!("Missing credential");
    }
    let (code, text) = timeout(
        Duration::from_secs(10),
        crate::common::post_request_with_status(
            format!("{api}/api/client-config"),
            "{}".to_owned(),
            &format!("Authorization: Bearer {cred}"),
        ),
    )
    .await??;
    let v: Value = serde_json::from_str(&text)
        .map_err(|_| anyhow!("Invalid response from API server (HTTP {code})"))?;
    if code != 200 {
        if let Some(err) = v["error"].as_str().filter(|s| !s.is_empty()) {
            bail!("{err}");
        }
        bail!("Failed to fetch server config (HTTP {code})");
    }
    let id_server = normalize_host_endpoint(v["id_server"].as_str().unwrap_or_default())?;
    let relay_server = normalize_host_endpoint(v["relay_server"].as_str().unwrap_or_default())?;
    let key = v["key"].as_str().unwrap_or_default().trim().to_owned();
    if id_server.is_empty() {
        bail!("API server did not return id_server");
    }
    if crate::common::get_rs_pk(&key).is_none() {
        bail!("API server returned an invalid server key");
    }
    Ok(ProvisionedServerConfig {
        id_server,
        relay_server,
        key,
    })
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn apply_server_config(api: &str, cfg: &ProvisionedServerConfig) -> ResultType<bool> {
    let api = normalize_api_server(api)?;
    let id_server = normalize_host_endpoint(&cfg.id_server)?;
    let relay_server = normalize_host_endpoint(&cfg.relay_server)?;
    let key = cfg.key.trim().to_owned();
    if !key.is_empty() && crate::common::get_rs_pk(&key).is_none() {
        bail!("Invalid server key");
    }
    let mut options = crate::ipc::get_options();
    let cur_id = options
        .get("custom-rendezvous-server")
        .cloned()
        .unwrap_or_default();
    let cur_relay = options.get("relay-server").cloned().unwrap_or_default();
    let cur_api = options.get("api-server").cloned().unwrap_or_default();
    let cur_key = options.get("key").cloned().unwrap_or_default();

    let next_id = if id_server.is_empty() {
        cur_id.clone()
    } else {
        id_server
    };
    let next_key = if key.is_empty() && next_id == cur_id {
        cur_key.clone()
    } else {
        key
    };
    let next_relay = if !relay_server.is_empty() {
        relay_server
    } else if next_id != cur_id {
        String::new()
    } else {
        cur_relay.clone()
    };

    if next_id == cur_id && next_relay == cur_relay && api == cur_api && next_key == cur_key {
        return Ok(false);
    }

    let set_or_remove = |map: &mut std::collections::HashMap<String, String>, k: &str, v: String| {
        if v.is_empty() {
            map.remove(k);
        } else {
            map.insert(k.to_owned(), v);
        }
    };
    set_or_remove(&mut options, "custom-rendezvous-server", next_id);
    set_or_remove(&mut options, "relay-server", next_relay);
    set_or_remove(&mut options, "api-server", api);
    set_or_remove(&mut options, "key", next_key);
    crate::ui_interface::try_set_options(options)?;
    Ok(true)
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
async fn host_key() -> ResultType<sign::SecretKey> {
    use crate::ipc::{self, Data};
    // Installed services can run under a different profile than the invoking user.
    let pair = if let Ok(mut conn) = ipc::connect(1000, "").await {
        conn.send(&Data::ConfirmedKey(None)).await?;
        match conn.next_timeout(1000).await? {
            Some(Data::ConfirmedKey(Some(pair))) => pair,
            _ => bail!("{NO_KEY_ERROR}"),
        }
    } else {
        Config::get_key_pair()
    };
    sign::SecretKey::from_slice(&pair.0).ok_or_else(|| anyhow!("Invalid device key"))
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
async fn host_key_wait(deadline: Option<Instant>) -> ResultType<sign::SecretKey> {
    loop {
        match host_key().await {
            Ok(sk) => return Ok(sk),
            Err(err) => {
                let Some(end) = deadline else {
                    return Err(err);
                };
                if Instant::now() >= end {
                    return Err(err);
                }
                tokio::time::sleep(Duration::from_millis(250)).await;
            }
        }
    }
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn bind(api: String, body: Value, route: &str, credential: String) -> ResultType<Value> {
    bind_with_wait(api, body, route, credential, false)
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
#[tokio::main(flavor = "current_thread")]
pub async fn bind_with_wait(
    api: String,
    mut body: Value,
    route: &str,
    mut credential: String,
    wait_for_registration: bool,
) -> ResultType<Value> {
    let api = normalize_api_server(&api)?;
    if route == "cli" {
        credential = normalize_enroll_credential(&credential);
    }
    let header = if route == "unbind-self" {
        credential = "unbind".into();
        String::new()
    } else {
        if credential.is_empty() {
            bail!("Missing credential");
        }
        format!("Authorization: Bearer {credential}")
    };
    let deadline = wait_for_registration.then(|| Instant::now() + Duration::from_secs(12));
    let source = identity();
    let sk = host_key_wait(deadline).await?;
    let id = body["id"]
        .as_str()
        .ok_or_else(|| anyhow!("Missing device ID"))?
        .to_owned();
    let uuid = crate::encode64(hbb_common::get_uuid());
    body["uuid"] = json!(uuid);
    let mut ts = now();
    let mut clock_retried = false;
    loop {
        body["timestamp"] = json!(ts);
        body["signature"] = json!(scope::binding_signature(&id, &uuid, &credential, ts, &sk));
        let (code, text) = timeout(
            Duration::from_secs(12),
            crate::common::post_request_with_status(
                format!("{api}/api/devices/{route}"),
                body.to_string(),
                &header,
            ),
        )
        .await??;
        let v: Value = serde_json::from_str(&text)?;
        if code == 409 && !clock_retried && v["error"] == "clock_skew" {
            ts = v["server_time"]
                .as_i64()
                .ok_or_else(|| anyhow!("Missing server time"))?;
            clock_retried = true;
            continue;
        }
        if code == 403 && v["error"] == NO_KEY_ERROR {
            if let Some(end) = deadline {
                if Instant::now() < end {
                    tokio::time::sleep(Duration::from_millis(400)).await;
                    ts = now();
                    continue;
                }
            }
        }
        if code == 200 && v["accepted"] == true && v["peer_id"] == id {
            if api == self::api()
                && id == Config::get_id()
                && sk.public_key().0.as_slice() == Config::get_key_pair().1
            {
                apply_binding(source, &v);
            }
            // Wake the authoritative service even when the GUI/CLI has its own profile.
            let _ = crate::ipc::get_config_async("account-refresh", 1000).await;
        } else if v["error"].is_null() {
            bail!("Binding failed (HTTP {code})");
        }
        return Ok(v);
    }
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn provision_and_enroll(api: String, mut body: Value, token: String) -> ResultType<Value> {
    let api = normalize_api_server(&api)?;
    let cred = normalize_enroll_credential(&token);
    if cred.is_empty() {
        bail!("Missing credential");
    }
    let cfg = fetch_client_config(&api, &cred)?;
    apply_server_config(&api, &cfg)?;
    if body["id"].as_str().unwrap_or_default().is_empty() {
        body["id"] = json!(crate::ipc::get_id());
    }
    if body["version"].as_str().unwrap_or_default().is_empty() {
        body["version"] = json!(crate::VERSION);
    }
    let mut res = bind_with_wait(api.clone(), body, "cli", cred, true)?;
    res["server_config"] = json!({
        "api_server": api,
        "id_server": cfg.id_server,
        "relay_server": cfg.relay_server,
        "key": cfg.key,
    });
    Ok(res)
}

#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn run_action(input: &str) {
    let mut result = ACTION.lock().unwrap();
    let run = || -> ResultType<Value> {
        let request: Value = serde_json::from_str(input)?;
        let route = request["action"].as_str().unwrap_or_default();
        if route == "apply-server-config" {
            let api = request["api_server"].as_str().unwrap_or_default();
            let cfg = ProvisionedServerConfig {
                id_server: request["id_server"].as_str().unwrap_or_default().to_owned(),
                relay_server: request["relay_server"]
                    .as_str()
                    .unwrap_or_default()
                    .to_owned(),
                key: request["key"].as_str().unwrap_or_default().to_owned(),
            };
            let changed = apply_server_config(api, &cfg)?;
            return Ok(json!({
                "accepted": true,
                "changed": changed,
                "server_config": {
                    "api_server": normalize_api_server(api)?,
                    "id_server": cfg.id_server,
                    "relay_server": cfg.relay_server,
                    "key": cfg.key,
                }
            }));
        }
        if route == "enroll-token" {
            let api = request["api_server"].as_str().unwrap_or_default().to_owned();
            let token = request["token"].as_str().unwrap_or_default().to_owned();
            let mut body = json!({"id": crate::ipc::get_id(), "version": crate::VERSION});
            for key in ["alias", "tags"] {
                if let Some(value) = request.get(key) {
                    body[key] = value.clone();
                }
            }
            return provision_and_enroll(api, body, token);
        }
        if !matches!(route, "bind-self" | "unbind-self") {
            bail!("Invalid account action");
        }
        let mut body = json!({"id":crate::ipc::get_id(), "version":crate::VERSION});
        for key in ["alias", "tags", "force_transfer", "allow_account_conn"] {
            if let Some(value) = request.get(key) {
                body[key] = value.clone();
            }
        }
        let wait = request["wait_for_registration"].as_bool().unwrap_or(false);
        let api = crate::ui_interface::get_api_server();
        bind_with_wait(api, body, route, LocalConfig::get_option("access_token"), wait)
    };
    *result = run()
        .unwrap_or_else(|e| json!({"error":e.to_string()}))
        .to_string();
}

pub fn action_result() -> String {
    ACTION
        .try_lock()
        .map(|s| s.clone())
        .unwrap_or_else(|_| json!({"pending":true}).to_string())
}
