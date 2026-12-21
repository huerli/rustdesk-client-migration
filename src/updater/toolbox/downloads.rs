//! MSI can stop RustDesk before TempDir::drop runs. A private cache and an
//! exclusive lease let the next instance reclaim only abandoned transfers.
use std::{
    fs::{self, File, OpenOptions},
    io,
    os::windows::fs::{MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
};
use winapi::um::winnt::FILE_ATTRIBUTE_REPARSE_POINT;

const LEASE: &str = ".rustdesk-transfer";
const PREFIX: &str = "download-";

fn cache() -> PathBuf {
    std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir)
        .join("RustDesk")
        .join("UpdateDownloads")
}

pub(super) struct DownloadRoot {
    lease: Option<File>,
    root: PathBuf,
}

impl DownloadRoot {
    pub fn new() -> io::Result<Self> {
        let parent = cache();
        fs::create_dir_all(&parent)?;
        clean_abandoned();
        let root = tempfile::Builder::new()
            .prefix(PREFIX)
            .rand_bytes(16)
            .tempdir_in(parent)?;
        let lease = OpenOptions::new()
            .write(true)
            .create_new(true)
            .share_mode(0)
            .open(root.path().join(LEASE))?;
        Ok(Self {
            lease: Some(lease),
            root: root.into_path(),
        })
    }

    pub fn path(&self) -> &Path {
        &self.root
    }
}

impl Drop for DownloadRoot {
    fn drop(&mut self) {
        // A viewer can still hold the MSI when the window is dismissed.
        // Use the same retryable cleanup as after an interrupted install.
        drop(self.lease.take());
        reclaim(&self.root);
    }
}

fn reclaim(path: &Path) {
    // Windows denies deletion while the originating process holds the
    // lease. A successful delete also elects one cleanup owner.
    if fs::remove_file(path.join(LEASE)).is_ok() {
        if let Err(err) = fs::remove_dir_all(path) {
            let _ = File::create_new(path.join(LEASE));
            hbb_common::log::warn!("Cannot remove update directory: {err}");
        }
    }
}

pub(crate) fn clean_abandoned() {
    let Ok(entries) = fs::read_dir(cache()) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(id) = name.to_str().and_then(|s| s.strip_prefix(PREFIX)) else {
            continue;
        };
        if id.len() != 16 || !id.bytes().all(|c| c.is_ascii_alphanumeric()) {
            continue;
        }
        let Ok(meta) = entry.metadata() else { continue };
        if !meta.is_dir() || meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            continue;
        }
        reclaim(&entry.path());
    }
}
