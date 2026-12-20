use super::{get_broadcast_port, Message};
use default_net::ip::Ipv4Net;
use hbb_common::{
    config::{Config, DiscoveryPeer, LanPeers},
    log,
    protobuf::Message as _,
    rendezvous_proto::{rendezvous_message::Union, PeerDiscovery},
    ResultType,
};
use std::{
    collections::{BTreeMap, HashSet, VecDeque},
    io::ErrorKind,
    net::{Ipv4Addr, SocketAddr, UdpSocket},
    sync::atomic::{AtomicBool, Ordering},
    time::{Duration, Instant},
};

static DISCOVERING: AtomicBool = AtomicBool::new(false);
const MAX_DIRECT: usize = 1024;
const MAX_DEVICES: usize = 1024;

struct Discovery;

impl Discovery {
    fn begin() -> Option<Self> {
        if DISCOVERING.swap(true, Ordering::AcqRel) {
            return None;
        }
        let guard = Self;
        #[cfg(feature = "flutter")]
        crate::flutter_ffi::main_load_lan_peers();
        Some(guard)
    }
}

impl Drop for Discovery {
    fn drop(&mut self) {
        DISCOVERING.store(false, Ordering::Release);
        #[cfg(feature = "flutter")]
        crate::flutter_ffi::main_load_lan_peers();
    }
}

#[cfg(feature = "flutter")]
pub(crate) fn is_discovering() -> bool {
    DISCOVERING.load(Ordering::Acquire)
}

#[cfg(feature = "flutter")]
pub(crate) fn refresh() {
    if let Some(guard) = Discovery::begin() {
        std::thread::spawn(move || {
            let _guard = guard;
            if let Err(err) = search(true) {
                log::warn!("LAN discovery failed: {err}");
            }
        });
    }
}

// The existing automatic discovery entry point already runs on a worker.
pub(crate) fn discover() -> ResultType<()> {
    if let Some(_guard) = Discovery::begin() {
        search(false)?;
    }
    Ok(())
}

struct Link {
    net: Ipv4Net,
    socket: UdpSocket,
}

impl Link {
    fn open(net: Ipv4Net) -> std::io::Result<Self> {
        let socket = UdpSocket::bind((net.addr, 0))?;
        socket.set_broadcast(true)?;
        socket.set_ttl(1)?;
        socket.set_nonblocking(true)?;
        Ok(Self { net, socket })
    }

    fn send(&self, packet: &[u8], ip: Ipv4Addr) {
        if let Err(err) = self.socket.send_to(packet, (ip, get_broadcast_port())) {
            log::trace!("LAN discovery send failed on {}: {err}", self.net.addr);
        }
    }

    fn contains(&self, ip: Ipv4Addr) -> bool {
        self.net.network() < ip && ip < self.net.broadcast()
    }
}

fn search(manual: bool) -> ResultType<()> {
    let interfaces = default_net::get_interfaces();
    let own_ips: HashSet<_> = interfaces
        .iter()
        .flat_map(|iface| iface.ipv4.iter().map(|net| net.addr))
        .collect();
    let own_macs: HashSet<_> = interfaces
        .iter()
        .filter_map(|iface| iface.mac_addr.as_ref().map(|mac| mac.address()))
        .filter(|mac| mac != "00:00:00:00:00:00")
        .collect();
    let own_id = Config::get_id_or(String::new());
    let mut links = Vec::new();
    let mut bound = HashSet::new();
    for iface in &interfaces {
        if !iface.is_up()
            || !iface.is_broadcast()
            || iface.is_loopback()
            || iface.is_point_to_point()
        {
            continue;
        }
        for &net in &iface.ipv4 {
            if !(1..=30).contains(&net.prefix_len)
                || net.addr.is_loopback()
                || net.addr.is_unspecified()
                || matches!(net.addr.octets(), [198, 18..=19, _, _])
                || !bound.insert(net.addr)
            {
                continue;
            }
            match Link::open(net) {
                Ok(link) => links.push(link),
                Err(err) => log::trace!("Cannot bind LAN discovery to {}: {err}", net.addr),
            }
        }
    }

    let mut msg = Message::new();
    msg.set_peer_discovery(PeerDiscovery {
        cmd: "ping".into(),
        ..Default::default()
    });
    let packet = msg.write_to_bytes()?;
    let mut direct = VecDeque::new();
    let mut queued = HashSet::new();
    let known = LanPeers::load();
    for link in &links {
        link.send(&packet, Ipv4Addr::BROADCAST);
        link.send(&packet, link.net.broadcast());
        if !link.net.addr.is_private() {
            continue;
        }
        let mut enqueue = |ip: Ipv4Addr| {
            if direct.len() < MAX_DIRECT
                && ip.is_private()
                && link.contains(ip)
                && !own_ips.contains(&ip)
                && queued.insert(ip)
            {
                direct.push_back((link, ip));
            }
        };
        for peer in &known.peers {
            for ip in peer.ip_mac.keys().filter_map(|ip| ip.parse().ok()) {
                enqueue(ip);
            }
        }
        // Only an explicit refresh may look for new hosts without broadcast.
        // Use the native RustDesk ping on small, directly attached private LANs.
        if manual && link.net.prefix_len >= 24 {
            for ip in u32::from(link.net.network()) + 1..u32::from(link.net.broadcast()) {
                enqueue(ip.into());
            }
        }
    }

    let mut found = BTreeMap::<String, DiscoveryPeer>::new();
    let mut answered = HashSet::new();
    let mut buf = [0; 2048];
    let start = Instant::now();
    let window = Duration::from_millis(1600 + direct.len() as u64);
    while !links.is_empty() && start.elapsed() < window {
        // Send in small batches and drain replies fairly even on busy interfaces.
        for _ in 0..16 {
            let Some((link, ip)) = direct.pop_front() else {
                break;
            };
            if !answered.contains(&ip) {
                link.send(&packet, ip);
            }
        }
        for link in &links {
            for _ in 0..32 {
                let (len, addr) = match link.socket.recv_from(&mut buf) {
                    Ok(pair) => pair,
                    Err(err) if err.kind() == ErrorKind::WouldBlock => break,
                    Err(err)
                        if matches!(
                            err.kind(),
                            ErrorKind::ConnectionReset | ErrorKind::ConnectionRefused
                        ) =>
                    {
                        continue
                    }
                    Err(err) => {
                        log::trace!("LAN discovery receive failed: {err}");
                        break;
                    }
                };
                let SocketAddr::V4(addr) = addr else { continue };
                let ip = *addr.ip();
                if addr.port() != get_broadcast_port()
                    || !link.contains(ip)
                    || own_ips.contains(&ip)
                    || answered.contains(&ip)
                    || answered.len() >= MAX_DEVICES
                {
                    continue;
                }
                let Ok(msg) = Message::parse_from_bytes(&buf[..len]) else {
                    continue;
                };
                let Some(Union::PeerDiscovery(peer)) = msg.union else {
                    continue;
                };
                if peer.cmd != "pong"
                    || peer.id == own_id
                    || own_macs.contains(&peer.mac.to_ascii_lowercase())
                    || !crate::common::is_valid_untrusted_peer_id(&peer.id)
                {
                    continue;
                }
                answered.insert(ip);
                let device = found
                    .entry(peer.id.clone())
                    .or_insert_with(|| DiscoveryPeer {
                        id: peer.id,
                        username: peer.username,
                        hostname: peer.hostname,
                        platform: peer.platform,
                        online: true,
                        ..Default::default()
                    });
                device.ip_mac.insert(ip.to_string(), peer.mac);
            }
        }
        std::thread::sleep(Duration::from_millis(15));
    }

    // Reload at completion so removing an offline record during discovery sticks.
    let mut peers = LanPeers::load().peers;
    let mut seen = HashSet::new();
    let mut changed = false;
    peers.retain_mut(|old| {
        if old.id == own_id || !seen.insert(old.id.clone()) {
            changed = true;
            return false;
        }
        if let Some(new) = found.remove(&old.id) {
            changed |= !old.online
                || new.username != old.username
                || new.hostname != old.hostname
                || new.platform != old.platform
                || new.ip_mac != old.ip_mac;
            *old = new;
        } else if old.online {
            old.online = false;
            changed = true;
        }
        true
    });
    if changed || !found.is_empty() {
        peers.extend(found.into_values());
        LanPeers::store(&peers);
    }
    Ok(())
}
