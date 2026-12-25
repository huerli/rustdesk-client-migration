//! Native hosts for the shared workbench dialog. The webview never navigates
//! to the release server and cannot supply a URL, version or installer path.
use super::{check_now, install, offered_version, updater, Result, CONFIG};
use serde_json::{json, Value};
use std::{
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc,
    },
    thread,
    time::Duration,
};
use wry::{WebView, WebViewBuilder};

#[cfg(target_os = "linux")]
mod linux;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(windows)]
mod windows;

const CONFIRM: &str =
    "安装更新将断开当前远程会话。请先保存工作，安装完成后重新连接。\n\n现在安装吗？";
static OPEN: AtomicBool = AtomicBool::new(false);

struct OpenGuard;
impl Drop for OpenGuard {
    fn drop(&mut self) {
        OPEN.store(false, Ordering::Release);
    }
}

pub(super) fn open(dark: bool) -> Result<()> {
    if OPEN.swap(true, Ordering::AcqRel) {
        #[cfg(windows)]
        windows::focus_existing();
        #[cfg(target_os = "linux")]
        gtk::glib::idle_add_once(linux::focus_existing);
        #[cfg(target_os = "macos")]
        dispatch::Queue::main().exec_async(macos::focus_existing);
        return Ok(());
    }
    let guard = OpenGuard;
    let (ready, started) = mpsc::sync_channel(1);
    #[cfg(windows)]
    thread::Builder::new()
        .name("update-window".into())
        .spawn(move || {
            if let Err(err) = windows::run(dark, &ready) {
                let _ = ready.try_send(Err(format!(
                    "无法打开升级窗口，请检查 WebView2 运行时。{err}"
                )));
            }
            drop(guard);
        })
        .map_err(|e| e.to_string())?;
    #[cfg(target_os = "linux")]
    gtk::glib::idle_add_once(move || {
        let result = linux::show(dark, guard);
        let _ = ready.send(result);
    });
    #[cfg(target_os = "macos")]
    dispatch::Queue::main().exec_async(move || {
        let result = macos::show(dark, guard);
        let _ = ready.send(result);
    });
    started
        .recv_timeout(Duration::from_secs(20))
        .map_err(|_| "无法启动升级窗口，请重试。")?
}

#[derive(Clone, Copy, PartialEq)]
enum Action {
    Check,
    Download,
    Reveal,
    Install,
}

enum Event {
    Run(Action),
    Cancel,
    Close,
    #[cfg(any(target_os = "linux", target_os = "macos"))]
    Closed,
    Progress(Value),
    Done(Result<Value>),
}

fn view<'a>(
    builder: WebViewBuilder<'a>,
    dark: bool,
    post: impl Fn(Event) + 'static,
) -> WebViewBuilder<'a> {
    let html = include_str!("dialog.html")
        .replace("$theme", if dark { "dark" } else { "light" })
        .replace("$nonce", &uuid::Uuid::new_v4().simple().to_string())
        .replace("$version", &json!(crate::VERSION).to_string())
        .replace(
            "$hint",
            if cfg!(windows) {
                "安装会断开远程会话，Windows 可能会请求管理员授权。"
            } else if cfg!(target_os = "macos") {
                "安装会断开远程会话。macOS 可能会请求管理员授权，安装完成后会自动重启 RustDesk。"
            } else {
                "安装会断开远程会话。请按系统提示授权，安装完成后会自动重启 RustDesk。"
            },
        )
        .replace("$styles", updater::UPDATER_DIALOG_CSS)
        .replace("$script", updater::UPDATER_DIALOG_JS);
    // WebKitGTK and WKWebView load inline HTML as about:blank. WebView2 reports
    // the entire NavigateToString document as a data URI on navigation start.
    #[cfg(windows)]
    let builder = {
        use hbb_common::base64::{engine::general_purpose::STANDARD, Engine as _};
        let inline = format!(
            "data:text/html;charset=utf-8;base64,{}",
            STANDARD.encode(&html)
        );
        builder.with_navigation_handler(move |url| url == inline || url == "about:blank")
    };
    #[cfg(any(target_os = "linux", target_os = "macos"))]
    let builder = builder.with_navigation_handler(|url| url == "about:blank");
    builder
        .with_html(html)
        .with_incognito(true)
        .with_devtools(false)
        .with_download_started_handler(|_, _| false)
        .with_new_window_req_handler(|_, _| wry::NewWindowResponse::Deny)
        .with_ipc_handler(move |request| {
            post(match request.body().as_str() {
                "check" => Event::Run(Action::Check),
                "download" => Event::Run(Action::Download),
                "reveal" => Event::Run(Action::Reveal),
                "install" => Event::Run(Action::Install),
                "cancel" => Event::Cancel,
                "close" => Event::Close,
                _ => return,
            })
        })
}

// One worker per dialog. Closing the window closes the command channel,
// cancels any pending check and releases the private download directory.
struct Session {
    commands: mpsc::SyncSender<Action>,
    cancel: Arc<AtomicBool>,
    active: Option<Action>,
}

impl Drop for Session {
    fn drop(&mut self) {
        self.cancel.store(true, Ordering::Release);
    }
}

impl Session {
    fn new(post: impl Fn(Event) + Send + 'static) -> Result<Self> {
        let (commands, rx) = mpsc::sync_channel(1);
        let cancel = Arc::new(AtomicBool::new(false));
        let flag = cancel.clone();
        thread::Builder::new()
            .name("toolbox-update".into())
            .spawn(move || {
                let mut transfer = Transfer::default();
                let cancelled = || {
                    if flag.load(Ordering::Acquire) {
                        Err("操作已取消".to_owned())
                    } else {
                        Ok(())
                    }
                };
                while let Ok(action) = rx.recv() {
                    let result = transfer.run(action, &cancelled, &|p| post(Event::Progress(p)));
                    post(Event::Done(result));
                }
            })
            .map_err(|e| e.to_string())?;
        Ok(Self {
            commands,
            cancel,
            active: None,
        })
    }

    // Return true to close. Native title-bar close respects the same busy
    // states as Escape and the shared dialog's buttons.
    fn handle(&mut self, event: Event, webview: &WebView, confirm: impl FnOnce() -> bool) -> bool {
        let message = match event {
            #[cfg(any(target_os = "linux", target_os = "macos"))]
            Event::Closed => return true,
            Event::Close => {
                return !matches!(self.active, Some(Action::Download | Action::Install))
            }
            Event::Cancel => {
                if self.active == Some(Action::Download) {
                    self.cancel.store(true, Ordering::Release);
                }
                return false;
            }
            Event::Run(action) => {
                if self.active.is_some() {
                    return false;
                }
                if action == Action::Install && !confirm() {
                    json!({"result":{"cancelled":true}})
                } else {
                    self.cancel.store(false, Ordering::Release);
                    if self.commands.try_send(action).is_ok() {
                        self.active = Some(action);
                        return false;
                    }
                    json!({"error":"更新任务已结束，请重新打开窗口。"})
                }
            }
            Event::Progress(p) => json!({"progress":p}),
            Event::Done(result) => {
                self.active = None;
                match result {
                    Ok(data) => json!({"result":data}),
                    Err(error) => json!({"error":error}),
                }
            }
        };
        if let Err(err) = webview.evaluate_script(&format!("window.receiveUpdate({message})")) {
            hbb_common::log::error!("Cannot render update state: {err}");
            return true;
        }
        false
    }
}

#[derive(Default)]
struct Transfer {
    url: String,
    root: Option<super::DownloadRoot>,
    package: Option<Value>,
}

impl Transfer {
    fn run(
        &mut self,
        action: Action,
        cancel: &dyn Fn() -> Result<()>,
        progress: &dyn Fn(Value),
    ) -> Result<Value> {
        cancel()?;
        match action {
            Action::Check => {
                self.package = None;
                self.url.clear();
                let info = check_now(cancel)?;
                self.url = info["url"].as_str().unwrap_or_default().to_owned();
                Ok(info)
            }
            Action::Download => {
                let version = offered_version(&self.url)?;
                self.package = None;
                if self.root.is_none() {
                    self.root = Some(super::DownloadRoot::new().map_err(|e| e.to_string())?);
                }
                let root = self.root.as_ref().ok_or("无法创建下载目录")?;
                let package =
                    updater::download_update(&CONFIG, root.path(), &version, cancel, progress)?;
                cancel()?;
                self.package = Some(package.clone());
                Ok(package)
            }
            Action::Reveal => {
                let file = self
                    .package
                    .as_ref()
                    .and_then(|p| p["installer_path"].as_str())
                    .map(std::path::Path::new)
                    .filter(|p| p.is_file())
                    .ok_or("安装包已移动或删除，请重新下载。")?;
                let dir = file.parent().ok_or("找不到下载目录")?;
                #[cfg(windows)]
                windows::reveal(dir)?;
                #[cfg(target_os = "linux")]
                linux::reveal(dir)?;
                #[cfg(target_os = "macos")]
                macos::reveal(dir)?;
                Ok(Value::Null)
            }
            Action::Install => {
                let version = offered_version(&self.url)?;
                let root = self.root.as_ref().ok_or("请先下载安装包")?;
                let package = self.package.as_ref().ok_or("请先下载安装包")?;
                let outcome = install(root.path(), &version, package, false)?;
                super::clear_installed(&self.url);
                // exec skips destructors. Release the download before restarting.
                *self = Self::default();
                #[cfg(target_os = "linux")]
                if outcome == updater::InstallOutcome::RestartApp {
                    return Ok(
                        json!({"status":"installed","restart":true,"message":"更新已安装，请重新启动 RustDesk。"}),
                    );
                }
                #[cfg(target_os = "macos")]
                if outcome == updater::InstallOutcome::ExitApp {
                    return Ok(
                        json!({"status":"installed","exit":true,"message":"已启动安装程序，RustDesk 将自动重启完成更新。"}),
                    );
                }
                #[cfg(windows)]
                let _ = outcome;
                Ok(json!({"status":"installed","message":"已启动安装程序，请按系统提示完成更新。"}))
            }
        }
    }
}
