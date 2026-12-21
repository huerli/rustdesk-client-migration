//! Optional downlink for direct IP desktop sessions. The TCP loop never
//! waits for a UDP handshake, a free datagram slot or a missing video shard.
//! START and STOP on TCP form ordered boundaries for the media switch.
mod transport;
mod wire;

use base::message_proto::{lan_media::Action, message, LanMedia, Message};
use hbb_common::{
    anyhow::{anyhow, bail, ensure, Result},
    config::Config,
    log,
    protobuf::Message as _,
    tokio::{
        self,
        sync::mpsc,
        task::JoinHandle,
        time::{self, Instant},
    },
};
use std::{future::pending, net::SocketAddr, sync::Arc, time::Duration};
use transport::{Local, Path};

const VERSION: u32 = 1;
const SETUP: Duration = Duration::from_secs(2);
const QUEUE: usize = 8;

pub(crate) fn allowed() -> bool {
    !crate::common::is_udp_disabled() && !Config::is_proxy() && Config::get_socks().is_none()
}

fn control(mut fields: LanMedia) -> Message {
    fields.version = VERSION;
    let mut msg = Message::new();
    msg.set_lan_media(fields);
    msg
}

fn marker(action: Action) -> Message {
    control(LanMedia {
        action: action.into(),
        ..Default::default()
    })
}

// The TCP session owns all media tasks. Dropping a JoinHandle alone would
// detach a worker and could leave a UDP endpoint alive across reconnects.
struct Worker<T> {
    events: mpsc::Receiver<T>,
    task: JoinHandle<()>,
}

impl<T: Send + 'static> Worker<T> {
    fn spawn<F>(run: impl FnOnce(mpsc::Sender<T>) -> F) -> Self
    where
        F: std::future::Future<Output = Result<()>> + Send + 'static,
    {
        let (tx, events) = mpsc::channel(QUEUE);
        let work = run(tx);
        let task = tokio::spawn(async move {
            if let Err(e) = work.await {
                log::info!("LAN media stopped: {e}");
            }
        });
        Self { events, task }
    }
}

impl<T> Drop for Worker<T> {
    fn drop(&mut self) {
        self.task.abort();
    }
}

type Outgoing = (Instant, Arc<Message>);

struct Sender {
    worker: Worker<()>,
    tx: mpsc::Sender<Outgoing>,
    active: bool,
}

pub(crate) struct Host {
    path: Option<Path>,
    sender: Option<Sender>,
}

pub(crate) enum Route {
    Tcp,
    Queued,
    Fallback,
}

impl Host {
    pub fn new(direct_ip: bool, local: SocketAddr, peer: SocketAddr) -> Self {
        Self {
            path: Path::new(local, peer).filter(|_| direct_ip),
            sender: None,
        }
    }

    pub fn version(&self) -> u32 {
        if self.path.is_some() && allowed() {
            VERSION
        } else {
            0
        }
    }

    pub fn active(&self) -> bool {
        self.sender.as_ref().is_some_and(|s| s.active)
    }

    pub async fn control(&mut self, msg: LanMedia) -> Option<Message> {
        if msg.version != VERSION {
            return None;
        }
        match msg.action.enum_value().ok()? {
            Action::STOP => {
                self.sender = None;
                None
            }
            Action::OFFER => {
                // One attempt per successful login. A failed channel stays
                // on TCP until the user reconnects.
                let path = self.path.take()?;
                if !allowed() {
                    return Some(marker(Action::STOP));
                }
                let (local, answer) = match Local::bind(path, Action::ANSWER).await {
                    Ok(v) => v,
                    Err(e) => {
                        log::info!("LAN media unavailable: {e}");
                        return Some(marker(Action::STOP));
                    }
                };
                let (tx, rx) = mpsc::channel(QUEUE);
                let worker = Worker::spawn(|ready| send(local, msg, ready, rx));
                self.sender = Some(Sender {
                    worker,
                    tx,
                    active: false,
                });
                Some(answer)
            }
            _ => None,
        }
    }

    pub async fn next(&mut self) -> (Message, bool) {
        let Some(sender) = &mut self.sender else {
            return pending().await;
        };
        if sender.worker.events.recv().await.is_some() {
            sender.active = true;
            (marker(Action::START), false)
        } else {
            let refresh = sender.active;
            self.sender = None;
            (marker(Action::STOP), refresh)
        }
    }

    pub fn route(&mut self, msg: &Arc<Message>) -> Route {
        let Some(sender) = self.sender.as_ref().filter(|s| s.active) else {
            return Route::Tcp;
        };
        if !matches!(
            &msg.union,
            Some(message::Union::VideoFrame(_) | message::Union::AudioFrame(_))
        ) {
            return Route::Tcp;
        }
        if sender.tx.try_send((Instant::now(), msg.clone())).is_ok() {
            return Route::Queued;
        }
        // Never silently overwrite an inter-frame dependency.
        self.sender = None;
        Route::Fallback
    }

    pub fn stop_marker() -> Message {
        marker(Action::STOP)
    }
}

async fn send(
    local: Local,
    offer: LanMedia,
    ready: mpsc::Sender<()>,
    mut rx: mpsc::Receiver<Outgoing>,
) -> Result<()> {
    let link = time::timeout(SETUP, local.connect(offer, true)).await??;
    ready.try_send(())?;
    let conn = &link.conn;
    let (mut video, mut audio) = (0, 0);
    let mut beat = time::interval(Duration::from_millis(100));
    beat.set_missed_tick_behavior(time::MissedTickBehavior::Skip);
    loop {
        let (queued, msg) = tokio::select! {
            item = rx.recv() => match item {
                Some(item) => item,
                None => return Ok(()),
            },
            _ = beat.tick() => {
                ensure!(allowed(), "LAN media disabled");
                // Also detect the loss of an entire final frame on a static desktop.
                time::timeout(Duration::from_millis(200), conn.send_datagram_wait(wire::watermark(video))).await??;
                continue;
            },
            error = conn.closed() => return Err(error.into()),
        };
        let deadline = queued + Duration::from_millis(250);
        ensure!(Instant::now() < deadline, "LAN media backlog");
        time::timeout_at(deadline, async {
            match &msg.union {
                Some(message::Union::VideoFrame(v)) => {
                    ensure!(
                        v.compute_size() <= wire::MAX_VIDEO as u64,
                        "large video frame"
                    );
                    let body = v.write_to_bytes()?;
                    video += 1;
                    // Quinn paces on the wire. Wait for send space rather
                    // than evicting earlier shards from the QUIC queue.
                    for (i, p) in wire::video(video, &body).enumerate() {
                        conn.send_datagram_wait(p).await?;
                        if (i + 1) % (wire::GROUP + 1) == 0 {
                            tokio::task::yield_now().await;
                        }
                    }
                }
                Some(message::Union::AudioFrame(a)) => {
                    audio += 1;
                    conn.send_datagram_wait(wire::audio(audio, &a.write_to_bytes()?)?)
                        .await?;
                }
                _ => bail!("unexpected LAN payload"),
            }
            Ok::<_, hbb_common::anyhow::Error>(())
        })
        .await??;
    }
}

#[derive(Default)]
pub(crate) struct Viewer {
    path: Option<Path>,
    local: Option<Local>,
    worker: Option<Worker<Message>>,
    start_by: Option<Instant>,
}

impl Viewer {
    pub fn new(local: SocketAddr, peer: SocketAddr) -> Self {
        Self {
            path: Path::new(local, peer),
            ..Default::default()
        }
    }

    pub fn active(&self) -> bool {
        self.worker.is_some() && self.start_by.is_none()
    }

    pub async fn offer(&mut self, version: u32) -> Option<Message> {
        let path = self.path.take()?;
        if version != VERSION || !allowed() {
            return None;
        }
        match Local::bind(path, Action::OFFER).await {
            Ok((local, offer)) => {
                self.local = Some(local);
                self.start_by = Some(Instant::now() + SETUP + Duration::from_secs(1));
                Some(offer)
            }
            Err(e) => {
                log::info!("LAN media unavailable: {e}");
                None
            }
        }
    }

    pub fn control(&mut self, msg: LanMedia) {
        if msg.version != VERSION {
            return;
        }
        match msg.action.enum_value() {
            Ok(Action::ANSWER) => {
                if let Some(local) = self.local.take() {
                    self.worker = Some(Worker::spawn(|tx| receive(local, msg, tx)));
                }
            }
            Ok(Action::START) if self.worker.is_some() => self.start_by = None,
            Ok(Action::STOP) => *self = Self::default(),
            _ => {}
        }
    }

    // Do not deliver datagrams ahead of the last TCP video frame.
    pub async fn next(&mut self) -> Option<Message> {
        if let Some(deadline) = self.start_by {
            time::sleep_until(deadline).await;
            return None;
        }
        match &mut self.worker {
            Some(worker) => worker.events.recv().await,
            None => pending().await,
        }
    }

    pub fn stop(&mut self) -> Message {
        *self = Self::default();
        marker(Action::STOP)
    }
}

async fn receive(local: Local, answer: LanMedia, tx: mpsc::Sender<Message>) -> Result<()> {
    let link = time::timeout(SETUP, local.connect(answer, false)).await??;
    let mut rx = wire::Receiver::default();
    loop {
        let deadline = rx
            .deadline()
            .unwrap_or_else(|| Instant::now() + Duration::from_secs(1));
        let p = time::timeout_at(deadline, link.conn.read_datagram()).await??;
        // Recheck network policy at the heartbeat rate, off the per-shard path.
        if wire::is_watermark(&p) {
            ensure!(allowed(), "LAN media disabled");
        }
        let now = Instant::now();
        ensure!(now < deadline, "LAN video gap or downlink timeout");
        let mut next = rx.push(p, now)?;
        while let Some(msg) = next {
            tx.try_send(msg)
                .map_err(|_| anyhow!("LAN receive queue full"))?;
            next = rx.pop(now)?;
        }
    }
}
