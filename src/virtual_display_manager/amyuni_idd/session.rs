use super::{
    check_install_driver, windows, INTERFACE_GUID, PLUG_MONITOR_IO_CONTROL_CDOE,
    VIRTUAL_DISPLAY_COUNT,
};
use crate::{
    platform::{self, win_device},
    privacy_mode, virtual_display_manager as manager,
};
use hbb_common::{anyhow::anyhow, bail, ResultType};
use std::{
    ptr::{null, null_mut},
    sync::{atomic::Ordering, RwLock, RwLockReadGuard},
    thread,
    time::{Duration, Instant},
};
use winapi::um::{
    wingdi::{
        DEVMODEW, DISPLAY_DEVICEW, DISPLAY_DEVICE_ACTIVE, DM_PELSHEIGHT, DM_PELSWIDTH, DM_POSITION,
    },
    winuser::{
        ChangeDisplaySettingsExW, EnumDisplayDevicesW, DISP_CHANGE_SUCCESSFUL,
        EDD_GET_DEVICE_INTERFACE_NAME,
    },
};

const TIMEOUT: Duration = Duration::from_secs(6);
const POLL: Duration = Duration::from_millis(100);
const BUSY: &str = "The virtual display is in use by another session";

// Amyuni accepts only "remove one", with no monitor selector. A session display must
// be the only Amyuni output and must never enter the count used by reset_all.
static SESSION: RwLock<Option<(i32, Monitor)>> = RwLock::new(None);

#[derive(PartialEq)]
pub(super) struct Monitor {
    adapter: [u16; 32],
    interface: [u16; 128],
}

pub(super) fn guard_legacy() -> ResultType<RwLockReadGuard<'static, Option<(i32, Monitor)>>> {
    let guard = SESSION.try_read().map_err(|_| anyhow!(BUSY))?;
    if guard.is_some() {
        bail!(BUSY);
    }
    Ok(guard)
}

pub fn session_display_supported() -> bool {
    manager::is_amyuni_idd()
        && manager::is_virtual_display_supported()
        && platform::is_installed()
        && platform::windows::is_self_service_running()
}

pub fn session_display_owned_by(conn_id: i32) -> bool {
    SESSION
        .try_read()
        .is_ok_and(|session| session.as_ref().is_some_and(|(owner, _)| *owner == conn_id))
}

pub fn toggle_session_display(conn_id: i32, on: bool) -> ResultType<()> {
    if on && (!session_display_supported() || privacy_mode::is_in_privacy_mode()) {
        bail!("A session display needs the installed Windows service and privacy mode off.");
    }
    let mut session = SESSION.try_write().map_err(|_| anyhow!(BUSY))?;
    if let Some((owner, monitor)) = session.as_ref() {
        if *owner != conn_id {
            bail!(BUSY);
        }
        if !on {
            monitor.remove()?;
            *session = None;
        }
    } else if on {
        *session = Some((conn_id, Monitor::create()?));
    }
    Ok(())
}

pub fn release_session_display(conn_id: i32) {
    if SESSION.try_read().is_ok_and(|session| session.is_none()) {
        return;
    }
    let mut session = SESSION.write().unwrap();
    if let Some((owner, monitor)) = session.as_ref() {
        if *owner != conn_id {
            return;
        }
        let result = monitor.remove();
        *session = None;
        if let Err(error) = result {
            hbb_common::throttled_log!(
                Duration::from_secs(1),
                warn,
                "Session display cleanup failed: {}",
                error
            );
        }
    }
}

fn devices(adapter: Option<&[u16; 32]>) -> impl Iterator<Item = DISPLAY_DEVICEW> + '_ {
    (0..).map_while(move |index| {
        let mut device: DISPLAY_DEVICEW = unsafe { std::mem::zeroed() };
        device.cb = std::mem::size_of::<DISPLAY_DEVICEW>() as _;
        let (parent, flags) = match adapter {
            None => (null(), 0),
            Some(name) => (name.as_ptr(), EDD_GET_DEVICE_INTERFACE_NAME),
        };
        let ok = unsafe { EnumDisplayDevicesW(parent, index, &mut device, flags) };
        (ok != 0).then_some(device)
    })
}

fn request_monitor(add: bool) -> Result<(), win_device::DeviceError> {
    let cmd = [if add { 0x10 } else { 0x00 }, 0x00, 0x00, 0x00];
    unsafe {
        win_device::device_io_control(&INTERFACE_GUID, PLUG_MONITOR_IO_CONTROL_CDOE, &cmd, 0)?;
    }
    Ok(())
}

impl Monitor {
    // Include detached monitors. A GDI name (DISPLAY2 etc.) alone can be reassigned.
    fn sole() -> ResultType<Option<Self>> {
        let driver: Vec<_> = manager::AMYUNI_IDD_DEVICE_STRING.encode_utf16().collect();
        let mut result = None;
        for adapter in devices(None).filter(|a| a.DeviceString.starts_with(&driver)) {
            let mut found = false;
            for monitor in devices(Some(&adapter.DeviceName)) {
                if result.is_some() || monitor.DeviceID[0] == 0 {
                    bail!("Cannot uniquely identify the Amyuni virtual display.");
                }
                found = true;
                result = Some(Self {
                    adapter: adapter.DeviceName,
                    interface: monitor.DeviceID,
                });
            }
            if !found && adapter.StateFlags & DISPLAY_DEVICE_ACTIVE != 0 {
                bail!("Cannot identify the active Amyuni monitor.");
            }
        }
        Ok(result)
    }

    fn create() -> ResultType<Self> {
        if VIRTUAL_DISPLAY_COUNT.load(Ordering::SeqCst) != 0 || Self::sole()?.is_some() {
            bail!("An existing Amyuni display prevents safe removal of a session display.");
        }
        let original = scrap::Display::all()?;
        let Some(rightmost) = original
            .iter()
            .max_by_key(|d| d.origin().0 + d.width() as i32)
        else {
            bail!("An active desktop is required to extend the display.");
        };
        let right = rightmost.origin().0 + rightmost.width() as i32;
        let top = rightmost.origin().1;
        let mut asynchronous = false;
        check_install_driver(&mut asynchronous)?;
        let start = Instant::now();
        loop {
            if Self::sole()?.is_some() {
                bail!("An Amyuni display appeared during driver installation.");
            }
            match request_monitor(true) {
                Ok(()) => break,
                Err(win_device::DeviceError::WinApiLastErr(_, ref error))
                    if asynchronous
                        && error.raw_os_error() == Some(super::ERROR_NO_MORE_ITEMS as _)
                        && start.elapsed() < Duration::from_secs(3) =>
                {
                    thread::sleep(POLL)
                }
                Err(error) => return Err(error.into()),
            }
        }
        let start = Instant::now();
        let monitor = loop {
            match Self::sole() {
                Ok(Some(monitor)) => break monitor,
                _ if start.elapsed() < TIMEOUT => thread::sleep(POLL),
                Err(error) => return Err(error),
                Ok(None) => bail!("No identifiable Amyuni display appeared."),
            }
        };
        if let Err(error) = monitor.extend(&original, right, top) {
            if let Err(cleanup) = monitor.remove() {
                bail!("{error}. Session display cleanup failed: {cleanup}");
            }
            return Err(error);
        }
        Ok(monitor)
    }

    fn extend(&self, original: &[scrap::Display], right: i32, top: i32) -> ResultType<()> {
        let name = String::from_utf16(&self.adapter)?;
        let name = name.trim_end_matches('\0');
        let start = Instant::now();
        let mut placed = false;
        while start.elapsed() < TIMEOUT {
            let current = scrap::Display::all()?;
            let preserved = original.iter().all(|old| {
                current.iter().any(|new| {
                    old.name() == new.name()
                        && old.origin() == new.origin()
                        && old.width() == new.width()
                        && old.height() == new.height()
                })
            });
            if preserved
                && current.len() == original.len() + 1
                && current.iter().any(|d| {
                    d.name() == name
                        && d.origin() == (right, top)
                        && d.width() > 0
                        && d.height() > 0
                })
                && Self::sole()?.as_ref() == Some(self)
            {
                return Ok(());
            }
            if !placed && start.elapsed() >= Duration::from_millis(500) {
                if Self::sole()?.as_ref() != Some(self) {
                    bail!("The Amyuni display changed during setup.");
                }
                // Apply a temporary mode to this new adapter only. Never reset the
                // global topology or persist changes to the user's other displays.
                let mut mode: DEVMODEW = unsafe { std::mem::zeroed() };
                mode.dmSize = std::mem::size_of::<DEVMODEW>() as _;
                mode.dmFields = DM_POSITION | DM_PELSWIDTH | DM_PELSHEIGHT;
                mode.dmPelsWidth = 1920;
                mode.dmPelsHeight = 1080;
                let result = unsafe {
                    mode.u1.s2_mut().dmPosition.x = right;
                    mode.u1.s2_mut().dmPosition.y = top;
                    ChangeDisplaySettingsExW(
                        self.adapter.as_ptr(),
                        &mut mode,
                        null_mut(),
                        0,
                        null_mut(),
                    )
                };
                if result != DISP_CHANGE_SUCCESSFUL {
                    bail!("Windows could not extend the desktop ({result}).");
                }
                placed = true;
            }
            thread::sleep(POLL);
        }
        bail!("The new display could not extend the original desktop.");
    }

    fn remove(&self) -> ResultType<()> {
        let Some(current) = Self::sole()? else {
            return Ok(());
        };
        if current != *self {
            bail!("The Amyuni display was replaced. Leaving it connected.");
        }
        let name = String::from_utf16(&self.adapter)?;
        if !windows::get_device_names(None)
            .iter()
            .any(|device| *device != name)
        {
            bail!("Cannot remove the only active display.");
        }
        request_monitor(false)?;
        let start = Instant::now();
        while start.elapsed() < TIMEOUT {
            if Self::sole()?.is_none() {
                return Ok(());
            }
            thread::sleep(POLL);
        }
        bail!("Windows has not removed the session display.");
    }
}
