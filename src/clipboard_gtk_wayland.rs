use arboard::{ClipboardData, ClipboardFormat, ImageData, ImageRgba};
use hbb_common::{bail, log, ResultType};
use std::{
    collections::HashSet,
    ffi::{CStr, CString},
    os::raw::c_char,
    sync::{
        atomic::{AtomicBool, Ordering},
        Mutex,
    },
};
use xxhash_rust::xxh3::xxh3_64;

use crate::clipboard::ClipboardSide;

const OWNER_MIME: &str = "dyn.com.rustdesk.owner";

const FILE_MIMES: &[&str] = &[
    "x-special/gnome-copied-files",
    "x-special/nautilus-clipboard",
    "text/uri-list",
];

const TEXT_MIMES: &[&str] = &[
    "text/plain;charset=utf-8",
    "UTF8_STRING",
    "text/plain;charset=UTF-8",
    "text/plain",
    "STRING",
];

const IMAGE_RASTER_MIMES: &[&str] = &[
    "image/png",
    "image/bmp",
    "image/x-bmp",
    "image/jpeg",
    "image/tiff",
    "image/webp",
];

#[repr(C)]
pub struct GtkClipboardItem {
    pub mime: *const c_char,
    pub data: *const u8,
    pub len: usize,
}

pub type GtkClipboardSetFn = unsafe extern "C" fn(*const GtkClipboardItem, usize);
pub type GtkClipboardClearFn = unsafe extern "C" fn();

struct Callbacks {
    set_fn: GtkClipboardSetFn,
    clear_fn: GtkClipboardClearFn,
}

#[derive(Default)]
struct BridgeState {
    callbacks: Option<Callbacks>,
    snapshot: Vec<(String, Vec<u8>)>,
    last_local_hash: Option<u64>,
    holding_fuse_files: bool,
}

static ACTIVE: AtomicBool = AtomicBool::new(false);

lazy_static::lazy_static! {
    static ref BRIDGE: Mutex<BridgeState> = Mutex::new(BridgeState::default());
}

#[inline]
pub fn is_active() -> bool {
    ACTIVE.load(Ordering::Acquire)
}

pub fn register(set_fn: GtkClipboardSetFn, clear_fn: GtkClipboardClearFn) {
    let mut state = BRIDGE.lock().unwrap();
    state.callbacks = Some(Callbacks { set_fn, clear_fn });
    state.snapshot.clear();
    state.last_local_hash = None;
    state.holding_fuse_files = false;
    ACTIVE.store(true, Ordering::Release);
    log::info!("Registered native GTK Wayland clipboard backend");
}

pub fn unregister() {
    ACTIVE.store(false, Ordering::Release);
    let mut state = BRIDGE.lock().unwrap();
    state.callbacks = None;
    state.snapshot.clear();
    state.last_local_hash = None;
    state.holding_fuse_files = false;
    log::info!("Unregistered native GTK Wayland clipboard backend");
}

fn compute_snapshot_hash(items: &[(String, Vec<u8>)]) -> u64 {
    let mut sorted: Vec<(&str, &[u8])> = items
        .iter()
        .map(|(mime, data)| (mime.as_str(), data.as_slice()))
        .collect();
    sorted.sort_unstable_by(|a, b| a.0.cmp(b.0));

    let mut buf = Vec::new();
    for (mime, data) in sorted {
        buf.extend_from_slice(&(mime.len() as u64).to_le_bytes());
        buf.extend_from_slice(mime.as_bytes());
        buf.extend_from_slice(&(data.len() as u64).to_le_bytes());
        buf.extend_from_slice(data);
    }
    xxh3_64(&buf)
}

/// Called from the GTK main thread when an asynchronous Wayland clipboard read finishes.
///
/// Returns `true` if local clipboard did not introduce new user content (safe to flush a
/// deferred remote clipboard payload queued while unfocused), or `false` if new local user
/// content was captured (any deferred remote payload should be discarded).
pub fn on_local_data(items: *const GtkClipboardItem, count: usize) -> bool {
    if !is_active() {
        return false;
    }

    let mut parsed = Vec::with_capacity(count);
    if count > 0 && !items.is_null() {
        let slice = unsafe { std::slice::from_raw_parts(items, count) };
        for item in slice {
            if item.mime.is_null() {
                continue;
            }
            let Ok(mime) = unsafe { CStr::from_ptr(item.mime) }.to_str() else {
                continue;
            };
            if mime == OWNER_MIME {
                // Owned by RustDesk itself; never echo back to remote.
                return true;
            }
            let data = if item.len > 0 && !item.data.is_null() {
                unsafe { std::slice::from_raw_parts(item.data, item.len) }.to_vec()
            } else {
                Vec::new()
            };
            parsed.push((mime.to_owned(), data));
        }
    }

    let (notify, allow_flush_pending_remote) = {
        let mut state = BRIDGE.lock().unwrap();
        if parsed.is_empty() {
            if state.last_local_hash.is_none() {
                (false, true)
            } else {
                state.snapshot.clear();
                state.last_local_hash = None;
                state.holding_fuse_files = false;
                (true, true)
            }
        } else {
            let hash = compute_snapshot_hash(&parsed);
            if state.last_local_hash == Some(hash) {
                (false, true)
            } else {
                state.snapshot = parsed;
                state.last_local_hash = Some(hash);
                state.holding_fuse_files = false;
                (true, false)
            }
        }
    };

    if notify {
        crate::clipboard::clipboard_listener::notify_external_change();
    }
    allow_flush_pending_remote
}

/// Called from the GTK main thread once a remote clipboard payload is actually applied to
/// `GtkClipboard`, so copying the same previous local content again later is detected as new.
pub fn on_remote_applied() {
    let mut state = BRIDGE.lock().unwrap();
    state.snapshot.clear();
    state.last_local_hash = None;
}

#[cfg(feature = "unix-file-copy-paste")]
fn parse_file_urls_from_snapshot(snapshot: &[(String, Vec<u8>)]) -> Option<Vec<String>> {
    for target in FILE_MIMES {
        if let Some((_, bytes)) = snapshot.iter().find(|(m, _)| m == target) {
            let Ok(text) = std::str::from_utf8(bytes) else {
                continue;
            };
            let mut urls = Vec::new();
            for line in text.lines() {
                let line = line.trim_end_matches('\r');
                let Some(encoded_path) = line
                    .strip_prefix("file://localhost")
                    .or_else(|| line.strip_prefix("file://"))
                else {
                    continue;
                };
                if let Ok(decoded) = percent_encoding::percent_decode_str(encoded_path).decode_utf8()
                {
                    let path = decoded.into_owned();
                    if !path.is_empty() {
                        urls.push(path);
                    }
                }
            }
            if !urls.is_empty() {
                let exclude_path = clipboard::platform::unix::fuse::get_exclude_paths(true);
                urls.retain(|u| !u.starts_with(&*exclude_path));
                if !urls.is_empty() {
                    return Some(urls);
                }
            }
        }
    }
    None
}

#[cfg(feature = "unix-file-copy-paste")]
pub fn has_local_files() -> bool {
    let snapshot = BRIDGE.lock().unwrap().snapshot.clone();
    parse_file_urls_from_snapshot(&snapshot).is_some()
}

fn find_mime<'a>(snapshot: &'a [(String, Vec<u8>)], candidates: &[&str]) -> Option<(&'a str, &'a [u8])> {
    for candidate in candidates {
        if let Some((mime, bytes)) = snapshot.iter().find(|(m, _)| m == candidate) {
            return Some((mime.as_str(), bytes.as_slice()));
        }
    }
    None
}

fn decode_text(mime: &str, bytes: &[u8]) -> Option<String> {
    if let Ok(s) = std::str::from_utf8(bytes) {
        return Some(s.to_owned());
    }
    if mime == "STRING" {
        // X11/GTK STRING target uses ISO-8859-1.
        return Some(bytes.iter().map(|&b| b as char).collect());
    }
    None
}

fn encode_rgba_as_png(image: &ImageRgba) -> ResultType<Vec<u8>> {
    use image::ImageEncoder as _;

    if image.bytes.is_empty() || image.width == 0 || image.height == 0 {
        bail!("Invalid RGBA image dimensions");
    }
    let mut png_bytes = Vec::new();
    let encoder = image::codecs::png::PngEncoder::new(&mut png_bytes);
    encoder.write_image(
        image.bytes.as_ref(),
        image.width as u32,
        image.height as u32,
        image::ColorType::Rgba8,
    )?;
    Ok(png_bytes)
}

fn decode_image_to_rgba(bytes: &[u8]) -> Option<ImageRgba<'static>> {
    let img = image::load_from_memory(bytes).ok()?;
    let rgba = img.to_rgba8();
    let (width, height) = rgba.dimensions();
    Some(ImageRgba {
        bytes: rgba.into_raw().into(),
        width: width as usize,
        height: height as usize,
    })
}

pub fn get_formats(formats: &[ClipboardFormat]) -> ResultType<Vec<ClipboardData>> {
    let snapshot = BRIDGE.lock().unwrap().snapshot.clone();
    if snapshot.is_empty() {
        return Ok(Vec::new());
    }

    #[cfg(feature = "unix-file-copy-paste")]
    let wants_files = formats
        .iter()
        .any(|f| matches!(f, ClipboardFormat::FileUrl));
    #[cfg(feature = "unix-file-copy-paste")]
    if wants_files {
        if let Some(urls) = parse_file_urls_from_snapshot(&snapshot) {
            return Ok(vec![ClipboardData::FileUrl(urls)]);
        }
    }

    let mut results = Vec::new();
    let mut decoded_rgba: Option<ImageRgba<'static>> = None;
    let mut raster_source: Option<(&str, &[u8])> = None;

    let wants_any_raster = formats
        .iter()
        .any(|f| matches!(f, ClipboardFormat::ImageRgba | ClipboardFormat::ImagePng));
    if wants_any_raster {
        raster_source = find_mime(&snapshot, IMAGE_RASTER_MIMES);
    }

    for format in formats {
        match format {
            ClipboardFormat::Text => {
                if let Some((mime, bytes)) = find_mime(&snapshot, TEXT_MIMES) {
                    if let Some(text) = decode_text(mime, bytes) {
                        results.push(ClipboardData::Text(text));
                    }
                }
            }
            ClipboardFormat::Html => {
                if let Some((_, bytes)) = find_mime(&snapshot, &["text/html"]) {
                    if let Ok(html) = std::str::from_utf8(bytes) {
                        results.push(ClipboardData::Html(html.to_owned()));
                    }
                }
            }
            ClipboardFormat::Rtf => {
                if let Some((_, bytes)) = find_mime(&snapshot, &["text/rtf"]) {
                    if let Ok(rtf) = std::str::from_utf8(bytes) {
                        results.push(ClipboardData::Rtf(rtf.to_owned()));
                    }
                }
            }
            ClipboardFormat::ImageRgba => {
                if let Some((_, bytes)) = raster_source {
                    if decoded_rgba.is_none() {
                        decoded_rgba = decode_image_to_rgba(bytes);
                    }
                    if let Some(rgba) = decoded_rgba.as_ref() {
                        results.push(ClipboardData::Image(ImageData::Rgba(rgba.clone())));
                    }
                }
            }
            ClipboardFormat::ImagePng => {
                if let Some((mime, bytes)) = raster_source {
                    if mime == "image/png" {
                        results.push(ClipboardData::Image(ImageData::png(bytes.to_vec().into())));
                    } else {
                        if decoded_rgba.is_none() {
                            decoded_rgba = decode_image_to_rgba(bytes);
                        }
                        if let Some(rgba) = decoded_rgba.as_ref() {
                            if let Ok(png) = encode_rgba_as_png(rgba) {
                                results.push(ClipboardData::Image(ImageData::png(png.into())));
                            }
                        }
                    }
                }
            }
            ClipboardFormat::ImageSvg => {
                if let Some((_, bytes)) = find_mime(&snapshot, &["image/svg+xml"]) {
                    if let Ok(svg) = std::str::from_utf8(bytes) {
                        results.push(ClipboardData::Image(ImageData::svg(svg)));
                    }
                }
            }
            #[cfg(feature = "unix-file-copy-paste")]
            ClipboardFormat::FileUrl => {}
            ClipboardFormat::Special(name) => {
                if let Some((_, bytes)) = snapshot.iter().find(|(m, _)| m == name) {
                    results.push(ClipboardData::Special(((*name).to_owned(), bytes.clone())));
                }
            }
            #[allow(unreachable_patterns)]
            _ => {}
        }
    }

    Ok(results)
}

#[cfg(feature = "unix-file-copy-paste")]
fn encode_path_to_uri(path: &str) -> String {
    const ENCODE_SET: percent_encoding::AsciiSet = percent_encoding::CONTROLS
        .add(b' ')
        .add(b'"')
        .add(b'#')
        .add(b'%')
        .add(b'<')
        .add(b'>')
        .add(b'?')
        .add(b'[')
        .add(b'\\')
        .add(b']')
        .remove(b'/');
    let encoded = percent_encoding::percent_encode(path.as_bytes(), &ENCODE_SET).to_string();
    format!("file://{}", encoded)
}

fn push_unique_mime(
    items: &mut Vec<(String, Vec<u8>)>,
    seen: &mut HashSet<String>,
    mime: &str,
    data: Vec<u8>,
) {
    if seen.insert(mime.to_owned()) {
        items.push((mime.to_owned(), data));
    }
}

pub fn set_formats(data: &[ClipboardData]) -> ResultType<()> {
    let mut mime_items: Vec<(String, Vec<u8>)> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    let mut holds_fuse_files = false;

    for item in data {
        match item {
            ClipboardData::Text(text) => {
                let bytes = text.as_bytes().to_vec();
                for target in TEXT_MIMES {
                    push_unique_mime(&mut mime_items, &mut seen, target, bytes.clone());
                }
            }
            ClipboardData::Html(html) => {
                push_unique_mime(&mut mime_items, &mut seen, "text/html", html.as_bytes().to_vec());
            }
            ClipboardData::Rtf(rtf) => {
                push_unique_mime(&mut mime_items, &mut seen, "text/rtf", rtf.as_bytes().to_vec());
            }
            ClipboardData::Image(image) => match image {
                ImageData::Rgba(rgba) => match encode_rgba_as_png(rgba) {
                    Ok(png) => push_unique_mime(&mut mime_items, &mut seen, "image/png", png),
                    Err(e) => {
                        log::warn!("Failed to encode RGBA clipboard image to PNG: {}", e);
                    }
                },
                ImageData::Png(png) => {
                    push_unique_mime(&mut mime_items, &mut seen, "image/png", png.to_vec());
                }
                ImageData::Svg(svg) => {
                    push_unique_mime(
                        &mut mime_items,
                        &mut seen,
                        "image/svg+xml",
                        svg.as_bytes().to_vec(),
                    );
                }
            },
            #[cfg(feature = "unix-file-copy-paste")]
            ClipboardData::FileUrl(urls) => {
                if !urls.is_empty() {
                    let exclude_path = clipboard::platform::unix::fuse::get_exclude_paths(true);
                    if urls.iter().any(|u| u.starts_with(&*exclude_path)) {
                        holds_fuse_files = true;
                    }
                    let encoded: Vec<String> =
                        urls.iter().map(|p| encode_path_to_uri(p)).collect();
                    let joined = encoded.join("\n");
                    let uri_list = joined.as_bytes().to_vec();
                    let mut gnome_files = b"copy\n".to_vec();
                    gnome_files.extend_from_slice(joined.as_bytes());
                    push_unique_mime(&mut mime_items, &mut seen, "text/uri-list", uri_list);
                    push_unique_mime(
                        &mut mime_items,
                        &mut seen,
                        "x-special/gnome-copied-files",
                        gnome_files.clone(),
                    );
                    push_unique_mime(
                        &mut mime_items,
                        &mut seen,
                        "x-special/nautilus-clipboard",
                        gnome_files,
                    );
                }
            }
            ClipboardData::Special((name, bytes)) => {
                push_unique_mime(&mut mime_items, &mut seen, name, bytes.clone());
            }
            _ => {}
        }
    }

    if mime_items.is_empty() {
        return Ok(());
    }

    let set_fn = {
        let mut state = BRIDGE.lock().unwrap();
        let Some(set_fn) = state.callbacks.as_ref().map(|cb| cb.set_fn) else {
            bail!("Native GTK Wayland clipboard backend is not registered");
        };
        state.holding_fuse_files = holds_fuse_files;
        set_fn
    };

    let c_mimes: Vec<CString> = mime_items
        .iter()
        .filter_map(|(mime, _)| CString::new(mime.as_str()).ok())
        .collect();
    if c_mimes.len() != mime_items.len() {
        let filtered: Vec<(CString, &[u8])> = mime_items
            .iter()
            .filter_map(|(mime, bytes)| {
                CString::new(mime.as_str())
                    .ok()
                    .map(|c| (c, bytes.as_slice()))
            })
            .collect();
        let c_items: Vec<GtkClipboardItem> = filtered
            .iter()
            .map(|(c_mime, bytes)| GtkClipboardItem {
                mime: c_mime.as_ptr(),
                data: bytes.as_ptr(),
                len: bytes.len(),
            })
            .collect();
        unsafe { set_fn(c_items.as_ptr(), c_items.len()) };
    } else {
        let c_items: Vec<GtkClipboardItem> = c_mimes
            .iter()
            .zip(mime_items.iter())
            .map(|(c_mime, (_, bytes))| GtkClipboardItem {
                mime: c_mime.as_ptr(),
                data: bytes.as_ptr(),
                len: bytes.len(),
            })
            .collect();
        unsafe { set_fn(c_items.as_ptr(), c_items.len()) };
    }

    Ok(())
}

#[cfg(feature = "unix-file-copy-paste")]
pub fn try_empty_clipboard_files(side: ClipboardSide) {
    if side != ClipboardSide::Client {
        return;
    }
    let clear_fn = {
        let mut state = BRIDGE.lock().unwrap();
        if !state.holding_fuse_files {
            return;
        }
        state.holding_fuse_files = false;
        state.callbacks.as_ref().map(|cb| cb.clear_fn)
    };
    if let Some(clear_fn) = clear_fn {
        unsafe { clear_fn() };
    }
}
