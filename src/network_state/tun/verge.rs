//! Clash Verge's generated configuration is a hint. Only a matching live tunnel counts.
use hbb_common::directories_next::BaseDirs;
use serde_derive::Deserialize;
use std::{fs, io::Read, path::Path};

#[derive(Deserialize)]
struct Config {
    tun: Option<Tun>,
}

#[derive(Deserialize)]
struct Tun {
    enable: Option<bool>,
    device: Option<String>,
}

#[derive(Deserialize)]
struct Verge {
    enable_tun_mode: Option<bool>,
}

fn read_yaml<T: serde::de::DeserializeOwned>(path: &Path) -> Option<T> {
    const LIMIT: u64 = 4 * 1024 * 1024;
    let metadata = fs::metadata(path).ok()?;
    if !metadata.is_file() || metadata.len() > LIMIT {
        return None;
    }
    let mut bytes = Vec::new();
    fs::File::open(path)
        .ok()?
        .take(LIMIT)
        .read_to_end(&mut bytes)
        .ok()?;
    // Never log the YAML or parse errors containing subscription data.
    serde_yaml::from_slice(&bytes).ok()
}

fn normalize_device(device: Option<String>) -> Option<String> {
    let trimmed = device.as_deref().map(str::trim).unwrap_or("");
    if !trimmed.is_empty() {
        return Some(trimmed.to_owned());
    }
    #[cfg(any(target_os = "linux", windows))]
    {
        return Some("Meta".to_owned());
    }
    #[cfg(not(any(target_os = "linux", windows)))]
    {
        None
    }
}

fn read_dir_device(dir: &Path) -> Option<String> {
    for runtime_file in ["clash-verge.yaml", "clash-config.yaml", "config.yaml"] {
        if let Some(Config { tun: Some(tun) }) = read_yaml(&dir.join(runtime_file)) {
            if tun.enable == Some(true) {
                if let Some(dev) = normalize_device(tun.device) {
                    return Some(dev);
                }
            }
        }
    }
    if let Some(Verge {
        enable_tun_mode: Some(true),
    }) = read_yaml(&dir.join("verge.yaml"))
    {
        let configured = read_yaml::<Config>(&dir.join("config.yaml"))
            .and_then(|c| c.tun)
            .and_then(|t| t.device);
        return normalize_device(configured);
    }
    None
}

pub(super) fn device() -> Option<String> {
    let dirs = BaseDirs::new()?;
    let roots = [
        dirs.data_dir(),
        #[cfg(windows)]
        dirs.data_local_dir(),
        #[cfg(any(target_os = "linux", target_os = "macos"))]
        dirs.config_dir(),
    ];
    for root in roots {
        for name in [
            "io.github.clash-verge-rev.clash-verge-rev",
            "io.github.clash-verge-rev.clash-verge",
            "clash-verge",
            "clash-nyanpasu",
            "mihomo-party",
            "clash-party",
            "FlClash",
        ] {
            if let Some(device) = read_dir_device(&root.join(name)) {
                return Some(device);
            }
        }
    }
    None
}
