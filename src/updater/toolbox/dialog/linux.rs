use super::{view, Action, Event, OpenGuard, Result, Session, CONFIRM};
use gtk::{glib, prelude::*};
use hbb_common::tokio::sync::mpsc::unbounded_channel;
use std::cell::RefCell;
use wry::{WebViewBuilder, WebViewBuilderExtUnix};

thread_local! {
    static ACTIVE_WINDOW: RefCell<Option<glib::WeakRef<gtk::Window>>> = const { RefCell::new(None) };
}

pub(super) fn focus_existing() {
    ACTIVE_WINDOW.with(|slot| {
        if let Some(window) = slot.borrow().as_ref().and_then(|w| w.upgrade()) {
            window.deiconify();
            window.present();
        }
    });
}

pub(super) fn show(dark: bool, guard: OpenGuard) -> Result<()> {
    // Flutter already runs GTK on the default main context. Never create a
    // second event loop or touch a GTK object from a Flutter bridge worker.
    gtk::init().map_err(|e| e.to_string())?;
    let parent = gtk::Window::list_toplevels()
        .into_iter()
        .filter_map(|w| w.downcast::<gtk::Window>().ok())
        .filter(|w| w.is_visible())
        .max_by_key(|w| w.is_active());
    let (tx, mut rx) = unbounded_channel();
    let events = tx.clone();
    let mut session = Session::new(move |e| {
        let _ = events.send(e);
    })?;
    let window = gtk::Window::builder()
        .title("RustDesk")
        .modal(false)
        .destroy_with_parent(true)
        .window_position(gtk::WindowPosition::Center)
        .build();
    ACTIVE_WINDOW.with(|slot| {
        let weak = glib::WeakRef::new();
        weak.set(Some(&window));
        *slot.borrow_mut() = Some(weak);
    });
    let monitor = parent
        .as_ref()
        .and_then(|w| w.window())
        .and_then(|w| w.display().monitor_at_window(&w));
    let (width, height) = monitor
        .map(|m| {
            let area = m.workarea();
            (
                (area.width() * 86 / 100).min(580),
                (area.height() * 86 / 100).min(500),
            )
        })
        .unwrap_or((580, 500));
    window.set_default_size(width, height);
    window.set_size_request(width.min(460), height.min(380));

    let events = tx.clone();
    let webview = view(WebViewBuilder::new(), dark, move |e| {
        let _ = events.send(e);
    })
    .build_gtk(&window)
    .map_err(|e| {
        window.close();
        e.to_string()
    })?;
    let events = tx.clone();
    let close = window.connect_delete_event(move |_, _| {
        let _ = events.send(Event::Close);
        glib::Propagation::Stop
    });
    window.connect_destroy(move |_| {
        ACTIVE_WINDOW.with(|slot| {
            *slot.borrow_mut() = None;
        });
        let _ = tx.send(Event::Closed);
    });
    window.show_all();
    window.present();
    glib::MainContext::default().spawn_local(async move {
        while let Some(e) = rx.recv().await {
            if matches!(e, Event::Closed) {
                break;
            }
            // Only a successful, user-confirmed DEB install may restart the client.
            // A missing entry point leaves the shared manual restart prompt visible.
            if session.active == Some(Action::Install)
                && matches!(&e, Event::Done(Ok(result)) if result["restart"] == true)
                && std::path::Path::new("/usr/bin/rustdesk").is_file()
            {
                window.disconnect(close);
                drop(webview);
                window.close();
                drop(session);
                restart(guard);
                return;
            }
            if session.handle(e, &webview, || confirm(&window)) {
                window.disconnect(close);
                window.close();
                break;
            }
        }
    });
    Ok(())
}

// WebKit's child watches live on the old GTK main context. exec would
// discard those watches and leave the new process with unreaped children.
// Let GLib reap only its own helpers, without waiting on RustDesk sessions.
fn restart(guard: OpenGuard) {
    use std::time::{Duration, Instant};
    // Start only after GTK has released the view, even if the event loop was
    // busy. exec must run on a dedicated thread to isolate its descriptor table.
    let task = std::thread::Builder::new()
        .name("update-restart".into())
        .spawn(move || {
            let _guard = guard;
            let until = Instant::now() + Duration::from_secs(5);
            while webkit_running() {
                if Instant::now() >= until {
                    hbb_common::log::warn!("Timed out waiting for WebKit to stop");
                    glib::idle_add_once(manual_restart);
                    return;
                }
                std::thread::sleep(Duration::from_millis(40));
            }
            if let Err(err) = super::super::restart_linux_client() {
                hbb_common::log::error!("Update installed but restart failed: {err}");
                glib::idle_add_once(manual_restart);
            }
        });
    if let Err(err) = task {
        hbb_common::log::error!("Cannot start restart worker: {err}");
        manual_restart();
    }
}

fn manual_restart() {
    let notice = gtk::MessageDialog::new(
        None::<&gtk::Window>,
        gtk::DialogFlags::MODAL,
        gtk::MessageType::Info,
        gtk::ButtonsType::Close,
        "更新已安装，请手动重新启动 RustDesk。",
    );
    notice.run();
    notice.close();
}

fn webkit_running() -> bool {
    use std::fs;
    fs::read_dir("/proc/self/task")
        .into_iter()
        .flatten()
        .flatten()
        .any(|task| {
            fs::read_to_string(task.path().join("children"))
                .unwrap_or_default()
                .split_whitespace()
                .any(|pid| {
                    fs::read_to_string(format!("/proc/{pid}/comm"))
                        .is_ok_and(|name| name.starts_with("WebKit"))
                })
        })
}

fn confirm(parent: &gtk::Window) -> bool {
    let dialog = gtk::MessageDialog::new(
        Some(parent),
        gtk::DialogFlags::MODAL | gtk::DialogFlags::DESTROY_WITH_PARENT,
        gtk::MessageType::Warning,
        gtk::ButtonsType::None,
        CONFIRM,
    );
    dialog.add_button("取消", gtk::ResponseType::Cancel);
    dialog.add_button("安装", gtk::ResponseType::Ok);
    dialog.set_default_response(gtk::ResponseType::Cancel);
    let response = dialog.run();
    dialog.close();
    response == gtk::ResponseType::Ok
}

pub(super) fn reveal(dir: &std::path::Path) -> Result<()> {
    use gtk::gio;
    let uri = gio::File::for_path(dir).uri();
    gio::AppInfo::launch_default_for_uri(&uri, None::<&gio::AppLaunchContext>)
        .map_err(|e| format!("无法打开下载目录：{e}"))
}
