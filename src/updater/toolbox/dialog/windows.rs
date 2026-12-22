use super::{view, Event, Result, Session, CONFIRM};
use std::{
    num::NonZeroIsize,
    path::PathBuf,
    ptr,
    sync::{
        atomic::{AtomicIsize, Ordering},
        mpsc::{self, SyncSender},
    },
};
use winapi::{
    shared::{
        minwindef::{LPARAM, LRESULT, UINT, WPARAM},
        windef::{HWND, RECT},
    },
    um::{
        libloaderapi::{GetModuleHandleW, GetProcAddress},
        winuser::*,
    },
};
use wry::{
    raw_window_handle::{RawWindowHandle, Win32WindowHandle, WindowHandle},
    WebContext, WebViewBuilder,
};

static ACTIVE_HWND: AtomicIsize = AtomicIsize::new(0);

// Use the active main window of this process only as a placement reference so
// the update window stays modeless and never blocks dragging or interacting
// with the main RustDesk window behind it.
fn reference_process_window() -> HWND {
    let mut pid = 0;
    // SAFETY: Win32 owns the HWND. Only read its process id and bounds.
    unsafe {
        let hwnd = GetForegroundWindow();
        if hwnd.is_null() {
            return ptr::null_mut();
        }
        GetWindowThreadProcessId(hwnd, &mut pid);
        if pid == std::process::id() {
            hwnd
        } else {
            ptr::null_mut()
        }
    }
}

pub(super) fn focus_existing() {
    let raw = ACTIVE_HWND.load(Ordering::Acquire);
    if raw != 0 {
        // SAFETY: PostMessageW safely ignores stale handles and wakes the
        // owning thread to restore and focus its window.
        unsafe {
            PostMessageW(raw as HWND, FOCUS_WINDOW, 0, 0);
        }
    }
}

// Use a local message pump. Creating a second application event loop for each
// update window would register new raw input hooks and leave a waiting thread.
const REQUEST_CLOSE: UINT = WM_APP + 1;
const WAKE: UINT = WM_APP + 2;
const FOCUS_WINDOW: UINT = WM_APP + 3;
const STYLE: u32 = WS_OVERLAPPEDWINDOW;
const IDI_APP_ICON: usize = 101;

// GetDpiForWindow is unavailable before Windows 10 version 1607.
unsafe fn window_dpi(hwnd: HWND) -> i32 {
    let dll = GetModuleHandleW("user32.dll\0".encode_utf16().collect::<Vec<_>>().as_ptr());
    let proc = GetProcAddress(dll, b"GetDpiForWindow\0".as_ptr().cast());
    if proc.is_null() {
        return 96;
    }
    let get: unsafe extern "system" fn(HWND) -> u32 = std::mem::transmute(proc);
    (get(hwnd) as i32).max(96)
}

unsafe extern "system" fn window_proc(hwnd: HWND, msg: UINT, w: WPARAM, l: LPARAM) -> LRESULT {
    match msg {
        WM_CLOSE => {
            PostMessageW(hwnd, REQUEST_CLOSE, 0, 0);
            0
        }
        WM_DESTROY => {
            ACTIVE_HWND
                .compare_exchange(hwnd as isize, 0, Ordering::AcqRel, Ordering::Acquire)
                .ok();
            PostQuitMessage(0);
            0
        }
        FOCUS_WINDOW => {
            if IsIconic(hwnd) != 0 {
                ShowWindow(hwnd, SW_RESTORE);
            } else {
                ShowWindow(hwnd, SW_SHOW);
            }
            SetForegroundWindow(hwnd);
            0
        }
        WM_GETMINMAXINFO => {
            let limits = &mut *(l as *mut MINMAXINFO);
            let dpi = window_dpi(hwnd);
            let mut size = RECT {
                left: 0,
                top: 0,
                right: 460 * dpi / 96,
                bottom: 380 * dpi / 96,
            };
            AdjustWindowRectEx(&mut size, STYLE, 0, 0);
            limits.ptMinTrackSize.x = size.right - size.left;
            limits.ptMinTrackSize.y = size.bottom - size.top;
            0
        }
        WM_DPICHANGED => {
            let r = &*(l as *const RECT);
            SetWindowPos(
                hwnd,
                ptr::null_mut(),
                r.left,
                r.top,
                r.right - r.left,
                r.bottom - r.top,
                SWP_NOZORDER | SWP_NOACTIVATE,
            );
            0
        }
        _ => DefWindowProcW(hwnd, msg, w, l),
    }
}

struct Window(HWND, u16);
impl Window {
    fn create(reference_window: HWND) -> Result<Self> {
        let title: Vec<_> = "RustDesk".encode_utf16().chain([0]).collect();
        let name: Vec<_> = "RustDeskToolboxUpdate".encode_utf16().chain([0]).collect();
        // SAFETY: this thread registers and owns one class and its only window.
        // All strings are nul terminated. Windows copies them during these calls.
        unsafe {
            let instance = GetModuleHandleW(ptr::null());
            let app_icon = LoadIconW(instance, IDI_APP_ICON as *const u16);
            let atom = RegisterClassW(&WNDCLASSW {
                lpfnWndProc: Some(window_proc),
                hInstance: instance,
                hIcon: app_icon,
                hCursor: LoadCursorW(ptr::null_mut(), IDC_ARROW),
                lpszClassName: name.as_ptr(),
                ..std::mem::zeroed()
            });
            if atom == 0 {
                return Err(std::io::Error::last_os_error().to_string());
            }
            // Create an unowned top-level window (hWndParent = NULL) so it stays
            // modeless, avoids cross-thread input-queue coupling, and allows the
            // user to freely drag or use the main RustDesk window behind/beside it.
            let hwnd = CreateWindowExW(
                0,
                name.as_ptr(),
                title.as_ptr(),
                STYLE,
                CW_USEDEFAULT,
                CW_USEDEFAULT,
                580,
                500,
                ptr::null_mut(),
                ptr::null_mut(),
                instance,
                ptr::null_mut(),
            );
            if hwnd.is_null() {
                let err = std::io::Error::last_os_error();
                UnregisterClassW(name.as_ptr(), instance);
                return Err(err.to_string());
            }
            ACTIVE_HWND.store(hwnd as isize, Ordering::Release);
            let reference = if reference_window.is_null() {
                hwnd
            } else {
                reference_window
            };
            let mut rect: RECT = std::mem::zeroed();
            let mut info: MONITORINFO = std::mem::zeroed();
            info.cbSize = std::mem::size_of::<MONITORINFO>() as u32;
            let monitor = MonitorFromWindow(reference, MONITOR_DEFAULTTONEAREST);
            if GetWindowRect(reference, &mut rect) != 0 && GetMonitorInfoW(monitor, &mut info) != 0
            {
                let work = info.rcWork;
                let dpi = window_dpi(reference);
                let mut size = RECT {
                    left: 0,
                    top: 0,
                    right: (580 * dpi / 96).min((work.right - work.left) * 86 / 100),
                    bottom: (500 * dpi / 96).min((work.bottom - work.top) * 86 / 100),
                };
                AdjustWindowRectEx(&mut size, STYLE, 0, 0);
                let (w, h) = (size.right - size.left, size.bottom - size.top);
                let x = ((rect.left + rect.right - w) / 2)
                    .min(work.right - w)
                    .max(work.left);
                let y = ((rect.top + rect.bottom - h) / 2)
                    .min(work.bottom - h)
                    .max(work.top);
                SetWindowPos(
                    hwnd,
                    ptr::null_mut(),
                    x,
                    y,
                    w,
                    h,
                    SWP_NOZORDER | SWP_NOACTIVATE,
                );
            }
            Ok(Self(hwnd, atom))
        }
    }

    fn handle(&self) -> WindowHandle<'_> {
        let raw = Win32WindowHandle::new(NonZeroIsize::new(self.0 as isize).unwrap());
        // SAFETY: only the window's owning thread uses this borrowed handle.
        unsafe { WindowHandle::borrow_raw(RawWindowHandle::Win32(raw)) }
    }
}

impl Drop for Window {
    fn drop(&mut self) {
        // SAFETY: WebView is dropped first. The class atom belongs to this window.
        ACTIVE_HWND
            .compare_exchange(self.0 as isize, 0, Ordering::AcqRel, Ordering::Acquire)
            .ok();
        unsafe {
            DestroyWindow(self.0);
            UnregisterClassW(self.1 as usize as *const u16, GetModuleHandleW(ptr::null()));
        }
    }
}

pub(super) fn run(dark: bool, ready: &SyncSender<Result<()>>) -> Result<()> {
    let reference_window = reference_process_window();
    let window = Window::create(reference_window)?;
    let (tx, rx) = mpsc::channel();
    let hwnd = window.0 as isize;
    let post = move |event| {
        if tx.send(event).is_ok() {
            // Only a wake-up travels via the HWND. All data stays in the channel.
            unsafe {
                PostMessageW(hwnd as HWND, WAKE, 0, 0);
            }
        }
    };
    let mut session = Session::new(post.clone())?;
    // The MSI installs under Program Files, where a normal user cannot write.
    let data = std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .ok_or("缺少本地应用数据目录")?
        .join("RustDesk")
        .join("UpdateWebView");
    let mut context = WebContext::new(Some(data));
    let handle = window.handle();
    let webview = view(
        WebViewBuilder::new_with_web_context(&mut context),
        dark,
        post,
    )
    .build(&handle)
    .map_err(|e| e.to_string())?;
    if ready.send(Ok(())).is_err() {
        return Ok(());
    }
    // SAFETY: this thread owns the window and pumps only its own messages.
    unsafe {
        ShowWindow(window.0, SW_SHOW);
        SetForegroundWindow(window.0);
    }
    let _ = webview.focus();
    loop {
        for event in rx.try_iter() {
            if session.handle(event, &webview, || confirm(window.0)) {
                return Ok(());
            }
        }
        let mut msg: MSG = unsafe { std::mem::zeroed() };
        if unsafe { GetMessageW(&mut msg, ptr::null_mut(), 0, 0) } <= 0 {
            return Ok(());
        }
        if msg.hwnd == window.0 && msg.message == REQUEST_CLOSE {
            if session.handle(Event::Close, &webview, || false) {
                return Ok(());
            }
        } else {
            unsafe {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
    }
}

fn confirm(hwnd: HWND) -> bool {
    let text: Vec<_> = CONFIRM.encode_utf16().chain([0]).collect();
    let title: Vec<_> = "RustDesk".encode_utf16().chain([0]).collect();
    // SAFETY: the dialog owns the HWND, and the terminated buffers outlive the call.
    unsafe {
        MessageBoxW(
            hwnd,
            text.as_ptr(),
            title.as_ptr(),
            MB_OKCANCEL | MB_ICONWARNING | MB_DEFBUTTON2,
        ) == IDOK
    }
}

pub(super) fn reveal(dir: &std::path::Path) -> Result<()> {
    use std::{os::windows::ffi::OsStrExt, ptr};
    let path: Vec<_> = dir.as_os_str().encode_wide().chain([0]).collect();
    // SAFETY: the directory comes from the worker's TempDir, never from the page.
    // ShellExecuteW returns a status code and no process handle to retain.
    let code = unsafe {
        winapi::um::shellapi::ShellExecuteW(
            ptr::null_mut(),
            ptr::null(),
            path.as_ptr(),
            ptr::null(),
            ptr::null(),
            SW_SHOWNORMAL,
        ) as isize
    };
    if code <= 32 {
        return Err(format!("无法打开下载目录（{code}）"));
    }
    Ok(())
}
