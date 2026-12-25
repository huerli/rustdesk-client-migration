use super::{view, Action, Event, OpenGuard, Result, Session, CONFIRM};
use cocoa::{
    appkit::{
        NSApp, NSApplication, NSBackingStoreType::NSBackingStoreBuffered, NSWindow,
        NSWindowStyleMask,
    },
    base::{id, nil, BOOL, NO, YES},
    foundation::{NSPoint, NSRect, NSSize, NSString},
};
use objc::{
    class,
    declare::ClassDecl,
    msg_send,
    rc::autoreleasepool,
    runtime::{Class, Object, Sel},
    sel, sel_impl,
};
use std::{
    cell::RefCell,
    ffi::c_void,
    path::Path,
    process::{Command, Stdio},
    ptr::NonNull,
    sync::OnceLock,
};
use wry::{
    raw_window_handle::{AppKitWindowHandle, HandleError, HasWindowHandle, RawWindowHandle, WindowHandle},
    WebView, WebViewBuilder,
};

const NS_ALERT_STYLE_WARNING: usize = 0;
const NS_ALERT_SECOND_BUTTON_RETURN: isize = 1001;

thread_local! {
    static ACTIVE_DIALOG: RefCell<Option<ActiveDialog>> = const { RefCell::new(None) };
}

struct ActiveDialog {
    window: id,
    delegate: id,
    webview: Option<WebView>,
    session: Option<Session>,
    guard: Option<OpenGuard>,
}

impl Drop for ActiveDialog {
    fn drop(&mut self) {
        autoreleasepool(|| unsafe {
            if self.window != nil {
                let _: () = msg_send![self.window, setDelegate: nil];
            }
            // Release WKWebView before closing and releasing its host NSWindow.
            drop(self.webview.take());
            if self.window != nil {
                let _: () = msg_send![self.window, orderOut: nil];
                let _: () = msg_send![self.window, close];
                let _: () = msg_send![self.window, release];
                self.window = nil;
            }
            if self.delegate != nil {
                let _: () = msg_send![self.delegate, release];
                self.delegate = nil;
            }
            drop(self.session.take());
            drop(self.guard.take());
        });
    }
}

struct ContentViewHandle(NonNull<c_void>);

impl HasWindowHandle for ContentViewHandle {
    fn window_handle(&self) -> std::result::Result<WindowHandle<'_>, HandleError> {
        let raw = AppKitWindowHandle::new(self.0);
        // SAFETY: only used synchronously on the main thread while NSWindow is alive.
        Ok(unsafe { WindowHandle::borrow_raw(RawWindowHandle::AppKit(raw)) })
    }
}

fn delegate_class() -> &'static Class {
    static CLASS: OnceLock<&'static Class> = OnceLock::new();
    CLASS.get_or_init(|| {
        const NAME: &str = "RustDeskToolboxUpdateWindowDelegate";
        if let Some(existing) = Class::get(NAME) {
            return existing;
        }
        let Some(mut decl) = ClassDecl::new(NAME, class!(NSObject)) else {
            return Class::get(NAME).expect("NSWindowDelegate class lookup failed");
        };
        extern "C" fn window_should_close(_this: &Object, _cmd: Sel, _sender: id) -> BOOL {
            dispatch::Queue::main().exec_async(|| handle_event(Event::Close));
            NO
        }
        extern "C" fn window_will_close(_this: &Object, _cmd: Sel, _notification: id) {
            dispatch::Queue::main().exec_async(|| handle_event(Event::Closed));
        }
        unsafe {
            decl.add_method(
                sel!(windowShouldClose:),
                window_should_close as extern "C" fn(&Object, Sel, id) -> BOOL,
            );
            decl.add_method(
                sel!(windowWillClose:),
                window_will_close as extern "C" fn(&Object, Sel, id),
            );
        }
        decl.register()
    })
}

fn compute_window_frame() -> NSRect {
    unsafe {
        let app = NSApp();
        let mut reference: id = msg_send![app, keyWindow];
        if reference == nil {
            reference = msg_send![app, mainWindow];
        }
        let mut screen: id = if reference != nil {
            msg_send![reference, screen]
        } else {
            nil
        };
        if screen == nil {
            screen = msg_send![class!(NSScreen), mainScreen];
        }
        if screen == nil {
            return NSRect::new(NSPoint::new(200.0, 200.0), NSSize::new(580.0, 500.0));
        }
        let work: NSRect = msg_send![screen, visibleFrame];
        let width = (work.size.width * 0.86).min(580.0).min(work.size.width).max(460.0_f64.min(work.size.width));
        let height = (work.size.height * 0.86).min(500.0).min(work.size.height).max(380.0_f64.min(work.size.height));
        let (x, y) = if reference != nil {
            let ref_frame: NSRect = msg_send![reference, frame];
            let cx = ref_frame.origin.x + (ref_frame.size.width - width) / 2.0;
            let cy = ref_frame.origin.y + (ref_frame.size.height - height) / 2.0;
            (
                cx.clamp(work.origin.x, work.origin.x + (work.size.width - width).max(0.0)),
                cy.clamp(work.origin.y, work.origin.y + (work.size.height - height).max(0.0)),
            )
        } else {
            (
                work.origin.x + (work.size.width - width) / 2.0,
                work.origin.y + (work.size.height - height) / 2.0,
            )
        };
        NSRect::new(NSPoint::new(x, y), NSSize::new(width, height))
    }
}

pub(super) fn focus_existing() {
    autoreleasepool(|| {
        ACTIVE_DIALOG.with(|slot| {
            if let Some(dialog) = slot.borrow().as_ref() {
                unsafe {
                    if dialog.window != nil {
                        let miniaturized: BOOL = msg_send![dialog.window, isMiniaturized];
                        if miniaturized == YES {
                            let _: () = msg_send![dialog.window, deminiaturize: nil];
                        }
                        dialog.window.makeKeyAndOrderFront_(nil);
                        NSApp().activateIgnoringOtherApps_(YES);
                    }
                }
            }
        });
    });
}

pub(super) fn show(dark: bool, guard: OpenGuard) -> Result<()> {
    autoreleasepool(|| {
        let post = |event: Event| {
            dispatch::Queue::main().exec_async(move || handle_event(event));
        };
        let session = Session::new(post)?;
        let frame = compute_window_frame();
        let style = NSWindowStyleMask::NSTitledWindowMask
            | NSWindowStyleMask::NSClosableWindowMask
            | NSWindowStyleMask::NSMiniaturizableWindowMask
            | NSWindowStyleMask::NSResizableWindowMask;

        let (window, delegate, content_view) = unsafe {
            let window = NSWindow::alloc(nil).initWithContentRect_styleMask_backing_defer_(
                frame,
                style,
                NSBackingStoreBuffered,
                NO,
            );
            if window == nil {
                return Err("无法创建 macOS 升级窗口".to_owned());
            }
            let _: () = msg_send![window, setReleasedWhenClosed: NO];
            let title = NSString::alloc(nil).init_str("RustDesk");
            window.setTitle_(title);
            let _: () = msg_send![title, release];
            let _: () = msg_send![window, setMinSize: NSSize::new(460.0, 380.0)];

            let appearance_name = NSString::alloc(nil).init_str(if dark {
                "NSAppearanceNameDarkAqua"
            } else {
                "NSAppearanceNameAqua"
            });
            let appearance: id =
                msg_send![class!(NSAppearance), appearanceNamed: appearance_name];
            let _: () = msg_send![appearance_name, release];
            if appearance != nil {
                let _: () = msg_send![window, setAppearance: appearance];
            }
            let bg: id = if dark {
                msg_send![
                    class!(NSColor),
                    colorWithSRGBRed: 32.0 / 255.0_f64
                    green: 35.0 / 255.0_f64
                    blue: 42.0 / 255.0_f64
                    alpha: 1.0_f64
                ]
            } else {
                msg_send![class!(NSColor), whiteColor]
            };
            if bg != nil {
                let _: () = msg_send![window, setBackgroundColor: bg];
            }

            let delegate: id = msg_send![delegate_class(), new];
            if delegate == nil {
                let _: () = msg_send![window, close];
                let _: () = msg_send![window, release];
                return Err("无法创建 macOS 升级窗口代理".to_owned());
            }
            let _: () = msg_send![window, setDelegate: delegate];

            let content_view: id = msg_send![window, contentView];
            let Some(view_ptr) = NonNull::new(content_view as *mut c_void) else {
                let _: () = msg_send![window, setDelegate: nil];
                let _: () = msg_send![window, close];
                let _: () = msg_send![window, release];
                let _: () = msg_send![delegate, release];
                return Err("macOS 升级窗口缺少内容视图".to_owned());
            };
            (window, delegate, ContentViewHandle(view_ptr))
        };

        let mut active = ActiveDialog {
            window,
            delegate,
            webview: None,
            session: Some(session),
            guard: Some(guard),
        };

        let webview = view(WebViewBuilder::new(), dark, post)
            .build(&content_view)
            .map_err(|e| format!("无法初始化 macOS 升级 WebView：{e}"))?;
        active.webview = Some(webview);

        unsafe {
            active.window.makeKeyAndOrderFront_(nil);
            NSApp().activateIgnoringOtherApps_(YES);
        }

        ACTIVE_DIALOG.with(|slot| {
            *slot.borrow_mut() = Some(active);
        });
        Ok(())
    })
}

fn confirm(window: id) -> bool {
    autoreleasepool(|| unsafe {
        let alert: id = msg_send![class!(NSAlert), new];
        if alert == nil {
            return false;
        }
        let _: () = msg_send![alert, setAlertStyle: NS_ALERT_STYLE_WARNING];
        let title = NSString::alloc(nil).init_str("安装更新");
        let _: () = msg_send![alert, setMessageText: title];
        let _: () = msg_send![title, release];
        let body = NSString::alloc(nil).init_str(CONFIRM);
        let _: () = msg_send![alert, setInformativeText: body];
        let _: () = msg_send![body, release];

        let cancel_label = NSString::alloc(nil).init_str("取消");
        let _: id = msg_send![alert, addButtonWithTitle: cancel_label];
        let _: () = msg_send![cancel_label, release];
        let install_label = NSString::alloc(nil).init_str("安装");
        let _: id = msg_send![alert, addButtonWithTitle: install_label];
        let _: () = msg_send![install_label, release];

        if window != nil {
            window.makeKeyAndOrderFront_(nil);
        }
        let response: isize = msg_send![alert, runModal];
        let _: () = msg_send![alert, release];
        response == NS_ALERT_SECOND_BUTTON_RETURN
    })
}

fn handle_event(event: Event) {
    autoreleasepool(|| {
        if matches!(event, Event::Closed) {
            ACTIVE_DIALOG.with(|slot| {
                slot.borrow_mut().take();
            });
            return;
        }

        // Run the modal confirmation alert outside the RefCell borrow so any
        // queued main-thread events during runModal() cannot panic on re-entry.
        let install_confirmed = if matches!(event, Event::Run(Action::Install)) {
            let prompt_window = ACTIVE_DIALOG.with(|slot| {
                let borrow = slot.borrow();
                let dialog = borrow.as_ref()?;
                let session = dialog.session.as_ref()?;
                if session.active.is_some() {
                    None
                } else {
                    Some(dialog.window)
                }
            });
            prompt_window.map(confirm)
        } else {
            None
        };

        let mut should_close = false;
        let mut should_quit = false;

        ACTIVE_DIALOG.with(|slot| {
            let mut borrow = slot.borrow_mut();
            let Some(dialog) = borrow.as_mut() else {
                return;
            };
            let (Some(session), Some(webview)) = (dialog.session.as_mut(), dialog.webview.as_ref())
            else {
                return;
            };
            if session.active == Some(Action::Install)
                && matches!(&event, Event::Done(Ok(result)) if result["exit"] == true)
            {
                should_close = true;
                should_quit = true;
                return;
            }
            if session.handle(event, webview, || install_confirmed.unwrap_or(false)) {
                should_close = true;
            }
        });

        if should_close {
            ACTIVE_DIALOG.with(|slot| {
                slot.borrow_mut().take();
            });
        }
        if should_quit {
            dispatch::Queue::main().exec_async(|| {
                crate::platform::quit_gui();
            });
        }
    });
}

pub(super) fn reveal(dir: &Path) -> Result<()> {
    let status = Command::new("/usr/bin/open")
        .arg(dir)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .map_err(|e| format!("无法打开下载目录：{e}"))?;
    if !status.success() {
        return Err(format!("无法打开下载目录（退出码：{status}）"));
    }
    Ok(())
}
