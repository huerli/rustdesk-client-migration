//! An X11 extension needs an actual CRTC. A monitor with no output can be listed
//! and captured while X still confines the pointer to the original displays.
use hbb_common::{anyhow::ensure, bail, log, ResultType};
use std::sync::Mutex;
use x11rb::{
    connection::Connection,
    protocol::{
        randr as rr,
        xproto::{ConnectionExt, ImageFormat, Window},
    },
    rust_connection::RustConnection,
    NONE,
};

const NAME: &[u8] = b"RustDesk-Virtual-1";
const NO_OUTPUT: &str = "An unused X11 virtual output (VIRTUAL or DUMMY) is required";
const BUSY: &str = "The virtual display is in use by another session";
static DISPLAY: Mutex<Option<Display>> = Mutex::new(None);

pub fn supported() -> bool {
    super::is_x11()
}

pub fn owned_by(session_id: i32) -> bool {
    DISPLAY
        .lock()
        .unwrap()
        .as_ref()
        .is_some_and(|display| display.owner == session_id)
}

pub fn toggle(session_id: i32, on: bool) -> ResultType<()> {
    let mut slot = DISPLAY.lock().unwrap();
    if let Some(display) = slot.as_mut() {
        ensure!(display.owner == session_id, BUSY);
        if !on {
            display.restore()?;
            *slot = None;
        }
    } else if on {
        ensure!(supported(), NO_OUTPUT);
        let mut display = Display::plan(session_id)?;
        if let Err(error) = display.extend() {
            if let Err(restore_error) = display.restore() {
                log::error!("Failed to roll back virtual display: {restore_error}");
                *slot = Some(display);
            }
            return Err(error);
        }
        *slot = Some(display);
    }
    Ok(())
}

pub fn release(session_id: i32) {
    let mut slot = DISPLAY.lock().unwrap();
    if let Some(display) = slot.as_mut().filter(|d| d.owner == session_id) {
        if let Err(error) = display.restore() {
            log::error!("Failed to remove virtual display on disconnect: {error}");
        }
        *slot = None;
    }
}

struct Display {
    owner: i32,
    conn: RustConnection,
    root: Window,
    screen: usize,
    output: rr::Output,
    crtc: rr::Crtc,
    mode: rr::Mode,
    monitor: rr::MonitorInfo,
    original: Vec<rr::MonitorInfo>,
    screen_size: (u16, u16),
    attach_mode: bool,
    attached: bool,
    resized: bool,
    enabled: bool,
    named: bool,
}

fn virtual_output(name: &[u8]) -> bool {
    let name = name.to_ascii_uppercase();
    [b"VIRTUAL".as_slice(), b"DUMMY"].iter().any(|prefix| {
        let Some(suffix) = name.strip_prefix(*prefix) else {
            return false;
        };
        let number = suffix.strip_prefix(b"-").unwrap_or(suffix);
        !number.is_empty() && number.iter().all(u8::is_ascii_digit)
    })
}

impl Display {
    fn plan(owner: i32) -> ResultType<Self> {
        let (conn, idx) = x11rb::connect(None)?;
        let screen = &conn.setup().roots[idx];
        let root = screen.root;
        let version = rr::query_version(&conn, 1, 5)?.reply()?;
        ensure!(
            (version.major_version, version.minor_version) >= (1, 5),
            NO_OUTPUT
        );
        let original = rr::get_monitors(&conn, root, true)?.reply()?.monitors;
        let all = rr::get_monitors(&conn, root, false)?.reply()?.monitors;
        let name = conn.intern_atom(false, NAME)?.reply()?.atom;
        ensure!(!all.iter().any(|m| m.name == name), BUSY);
        let width = screen.width_in_pixels;
        let height = screen.height_in_pixels;
        // Attach to the rightmost display, even with a vertically staggered desktop.
        let Some(edge) = original
            .iter()
            .filter(|m| i32::from(m.x) + i32::from(m.width) == i32::from(width))
            .min_by_key(|m| m.y)
        else {
            bail!(NO_OUTPUT)
        };
        let range = rr::get_screen_size_range(&conn, root)?.reply()?;
        let resources = rr::get_screen_resources_current(&conn, root)?.reply()?;
        let ts = resources.config_timestamp;
        for &output in &resources.outputs {
            let info = rr::get_output_info(&conn, output, ts)?.reply()?;
            if info.status != rr::SetConfig::SUCCESS
                || info.crtc != NONE
                || !virtual_output(&info.name)
                || all
                    .iter()
                    .any(|m| !m.automatic && m.outputs.contains(&output))
            {
                continue;
            }
            let Some(mode) = resources
                .modes
                .iter()
                .filter(|m| {
                    (info.modes.is_empty() || info.modes.contains(&m.id))
                        && (800..=1920).contains(&m.width)
                        && (600..=1080).contains(&m.height)
                        && width.saturating_add(m.width) <= range.max_width.min(i16::MAX as _)
                        && m.height <= range.max_height.min(i16::MAX as _)
                })
                .min_by_key(|m| (1920 - m.width, 1080 - m.height))
            else {
                continue;
            };
            for &crtc in &info.crtcs {
                let current = rr::get_crtc_info(&conn, crtc, ts)?.reply()?;
                if current.status != rr::SetConfig::SUCCESS
                    || current.mode != NONE
                    || !current.outputs.is_empty()
                {
                    continue;
                }
                let y = edge.y.max(0).min(height.saturating_sub(mode.height) as i16);
                let monitor = rr::MonitorInfo {
                    name,
                    x: width as i16,
                    y,
                    width: mode.width,
                    height: mode.height,
                    width_in_millimeters: u32::from(mode.width) * 254 / 960,
                    height_in_millimeters: u32::from(mode.height) * 254 / 960,
                    outputs: vec![output],
                    ..Default::default()
                };
                return Ok(Self {
                    owner,
                    conn,
                    root,
                    screen: idx,
                    output,
                    crtc,
                    mode: mode.id,
                    monitor,
                    original,
                    screen_size: (width + mode.width, height.max(mode.height)),
                    attach_mode: !info.modes.contains(&mode.id),
                    attached: false,
                    resized: false,
                    enabled: false,
                    named: false,
                });
            }
        }
        bail!(NO_OUTPUT)
    }

    fn configure(&self, on: bool) -> ResultType<()> {
        let resources = rr::get_screen_resources_current(&self.conn, self.root)?.reply()?;
        let ts = resources.config_timestamp;
        let current = rr::get_crtc_info(&self.conn, self.crtc, ts)?.reply()?;
        ensure!(current.status == rr::SetConfig::SUCCESS, BUSY);
        if on {
            let output = rr::get_output_info(&self.conn, self.output, ts)?.reply()?;
            ensure!(
                output.status == rr::SetConfig::SUCCESS
                    && output.crtc == NONE
                    && current.mode == NONE,
                BUSY
            );
        } else if current.mode == NONE {
            return Ok(());
        } else {
            ensure!(
                current.outputs == [self.output]
                    && current.mode == self.mode
                    && (current.x, current.y) == (self.monitor.x, self.monitor.y),
                BUSY
            );
        }
        let (x, y, mode, outputs) = if on {
            (
                self.monitor.x,
                self.monitor.y,
                self.mode,
                self.monitor.outputs.as_slice(),
            )
        } else {
            (0, 0, NONE, &[][..])
        };
        let reply = rr::set_crtc_config(
            &self.conn,
            self.crtc,
            resources.timestamp,
            ts,
            x,
            y,
            mode,
            rr::Rotation::ROTATE0,
            outputs,
        )?
        .reply()?;
        ensure!(reply.status == rr::SetConfig::SUCCESS, NO_OUTPUT);
        Ok(())
    }

    fn resize(&self, extend: bool) -> ResultType<()> {
        let screen = &self.conn.setup().roots[self.screen];
        let (w, h) = if extend {
            self.screen_size
        } else {
            (screen.width_in_pixels, screen.height_in_pixels)
        };
        let mw = u32::from(screen.width_in_millimeters) * u32::from(w)
            / u32::from(screen.width_in_pixels);
        let mh = u32::from(screen.height_in_millimeters) * u32::from(h)
            / u32::from(screen.height_in_pixels);
        rr::set_screen_size(&self.conn, self.root, w, h, mw, mh)?.check()?;
        Ok(())
    }

    fn monitors(&self) -> ResultType<Vec<rr::MonitorInfo>> {
        Ok(rr::get_monitors(&self.conn, self.root, true)?
            .reply()?
            .monitors)
    }

    fn extend(&mut self) -> ResultType<()> {
        // Reuse a mode already registered with X. Never synthesize display timings.
        if self.attach_mode {
            rr::add_output_mode(&self.conn, self.output, self.mode)?.check()?;
            self.attached = true;
        }
        ensure!(self.monitors()? == self.original, BUSY);
        self.resize(true)?;
        self.resized = true;
        self.configure(true)?;
        self.enabled = true;
        let current = rr::get_crtc_info(&self.conn, self.crtc, 0)?.reply()?;
        ensure!(
            current.status == rr::SetConfig::SUCCESS
                && current.outputs == [self.output]
                && current.mode == self.mode
                && (current.x, current.y) == (self.monitor.x, self.monitor.y),
            NO_OUTPUT
        );
        rr::set_monitor(&self.conn, self.root, self.monitor.clone())?.check()?;
        self.named = true;
        let monitors = self.monitors()?;
        ensure!(
            monitors.contains(&self.monitor)
                && monitors.len() == self.original.len() + 1
                && self.original.iter().all(|m| monitors.contains(m)),
            NO_OUTPUT
        );
        self.conn
            .get_image(
                ImageFormat::Z_PIXMAP,
                self.root,
                self.monitor.x + self.monitor.width as i16 - 1,
                self.monitor.y + self.monitor.height as i16 - 1,
                1,
                1,
                u32::MAX,
            )?
            .reply()?;
        Ok(())
    }

    fn restore(&mut self) -> ResultType<()> {
        if self.named {
            let all = rr::get_monitors(&self.conn, self.root, false)?.reply()?;
            if let Some(m) = all.monitors.iter().find(|m| m.name == self.monitor.name) {
                ensure!(*m == self.monitor, BUSY);
                rr::delete_monitor(&self.conn, self.root, m.name)?.check()?;
            }
            self.named = false;
        }
        if self.enabled {
            self.configure(false)?;
            self.enabled = false;
        }
        if self.resized {
            let geo = self.conn.get_geometry(self.root)?.reply()?;
            // Never shrink a framebuffer that another client has reconfigured.
            let monitors = self.monitors()?;
            if (geo.width, geo.height) == self.screen_size
                && monitors.len() == self.original.len()
                && self.original.iter().all(|m| monitors.contains(m))
            {
                self.resize(false)?;
            }
            self.resized = false;
        }
        if self.attached {
            rr::delete_output_mode(&self.conn, self.output, self.mode)?.check()?;
            self.attached = false;
        }
        Ok(())
    }
}
