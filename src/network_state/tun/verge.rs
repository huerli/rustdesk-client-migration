//! Clash Verge's generated configuration is a hint. Only a matching live tunnel counts.
use hbb_common::directories_next::BaseDirs;
use serde_derive::Deserialize;
use std::{fs, io::Read, path::Path};

#[derive(Deserialize)]
struct Config {
    tun: Tun,
}

#[derive(Deserialize)]
struct Tun {
    enable: bool,
    device: String,
}

fn read_device(path: &Path) -> Option<String> {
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
    let Config { tun } = serde_yaml::from_slice(&bytes).ok()?;
    (tun.enable && !tun.device.is_empty()).then_some(tun.device)
}

pub(super) fn device() -> Option<String> {
    let dirs = BaseDirs::new()?;
    let roots = [
        dirs.data_dir(),
        #[cfg(windows)]
        dirs.data_local_dir(),
        #[cfg(target_os = "linux")]
        dirs.config_dir(),
    ];
    for root in roots {
        for name in [
            "io.github.clash-verge-rev.clash-verge-rev",
            "io.github.clash-verge-rev.clash-verge",
            "clash-verge",
        ] {
            if let Some(device) = read_device(&root.join(name).join("clash-verge.yaml")) {
                return Some(device);
            }
        }
    }
    None
}
