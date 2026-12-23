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
    send_global_broadcast: bool,
}

impl Link {
    fn open(iface_index: u32, net: Ipv4Net, send_global_broadcast: bool) -> std::io::Result<Self> {
        let socket = UdpSocket::bind((net.addr, 0))?;
        #[cfg(windows)]
        if iface_index > 0 {
            use std::os::windows::io::AsRawSocket;
            use windows::Win32::Networking::WinSock::{
                setsockopt, IPPROTO_IP, IP_MULTICAST_IF, IP_UNICAST_IF, SOCKET,
            };
            let value = iface_index.to_be_bytes();
            unsafe {
                let raw = SOCKET(socket.as_raw_socket() as usize);
                let _ = setsockopt(raw, IPPROTO_IP.0, IP_UNICAST_IF, Some(&value));
                let _ = setsockopt(raw, IPPROTO_IP.0, IP_MULTICAST_IF, Some(&value));
            }
        }
        #[cfg(not(windows))]
        let _ = iface_index;
        socket.set_broadcast(true)?;
        socket.set_ttl(1)?;
        socket.set_nonblocking(true)?;
        Ok(Self {
            net,
            socket,
            send_global_broadcast,
        })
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
    let interfaces = super::get_interfaces();
    let own_ips: HashSet<_> = interfaces
        .iter()
        .flat_map(|iface| iface.ipv4.iter().map(|net| net.addr))
        .collect();
    let own_macs: HashSet<_> = interfaces
        .iter()
        .filter_map(|iface| {
            iface
                .mac_addr
                .as_ref()
                .map(|mac| mac.address().to_ascii_lowercase())
        })
        .filter(|mac| mac != "00:00:00:00:00:00")
        .collect();
    let own_id = Config::get_id_or(String::new());
    let mut links = Vec::new();
    let mut bound = HashSet::new();
    let mut bound_subnets = HashSet::new();
    let mut global_broadcast_ifaces = HashSet::new();
    for iface in &interfaces {
        if !iface.is_up()
            || !iface.is_broadcast()
            || iface.is_loopback()
            || iface.is_point_to_point()
        {
            continue;
        }
        for net in super::ordered_interface_ipv4_nets(iface) {
            if !(1..=30).contains(&net.prefix_len)
                || !bound_subnets.insert((iface.index, net.network(), net.prefix_len))
                || !bound.insert(net.addr)
            {
                continue;
            }
            let send_global_broadcast =
                iface.index == 0 || !global_broadcast_ifaces.contains(&iface.index);
            match Link::open(iface.index, net, send_global_broadcast) {
                Ok(link) => {
                    if send_global_broadcast && iface.index > 0 {
                        global_broadcast_ifaces.insert(iface.index);
                    }
                    links.push(link);
                }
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
    let mut direct = VecDeque::<(usize, Ipv4Addr)>::new();
    let mut queued = HashSet::new();
    let mut total_enqueued = 0usize;
    let known = LanPeers::load();
    for (link_idx, link) in links.iter().enumerate() {
        if link.send_global_broadcast {
            link.send(&packet, Ipv4Addr::BROADCAST);
        }
        link.send(&packet, link.net.broadcast());
        if !link.net.addr.is_private() {
            continue;
        }
        let mut enqueue = |ip: Ipv4Addr| {
            if total_enqueued < MAX_DIRECT
                && ip.is_private()
                && link.contains(ip)
                && !own_ips.contains(&ip)
                && queued.insert(ip)
            {
                direct.push_back((link_idx, ip));
                total_enqueued += 1;
            }
        };
        for peer in &known.peers {
            for ip in peer.ip_mac.keys().filter_map(|ip| ip.parse().ok()) {
                enqueue(ip);
            }
        }
        if manual && link.net.prefix_len >= 24 {
            for ip in u32::from(link.net.network()) + 1..u32::from(link.net.broadcast()) {
                enqueue(ip.into());
            }
        }
    }

    let mut found = BTreeMap::<String, DiscoveryPeer>::new();
    let mut preferred_hints = BTreeMap::<String, Ipv4Addr>::new();
    let mut answered = HashSet::new();
    let mut rebroadcasted = false;
    let mut auto_swept = manual;
    let mut buf = [0; 2048];
    let start = Instant::now();
    let mut window = Duration::from_millis(1600 + total_enqueued as u64);
    while !links.is_empty() && start.elapsed() < window {
        let elapsed = start.elapsed();
        if !rebroadcasted && elapsed >= Duration::from_millis(350) {
            rebroadcasted = true;
            for link in &links {
                if link.send_global_broadcast {
                    link.send(&packet, Ipv4Addr::BROADCAST);
                }
                link.send(&packet, link.net.broadcast());
            }
        }
        if !auto_swept && elapsed >= Duration::from_millis(450) {
            auto_swept = true;
            let missing_known = known
                .peers
                .iter()
                .any(|p| p.id != own_id && !found.contains_key(&p.id));
            if missing_known {
                for (link_idx, link) in links.iter().enumerate() {
                    if link.net.addr.is_private() && link.net.prefix_len >= 24 {
                        for raw in
                            u32::from(link.net.network()) + 1..u32::from(link.net.broadcast())
                        {
                            let ip: Ipv4Addr = raw.into();
                            if total_enqueued < MAX_DIRECT
                                && ip.is_private()
                                && link.contains(ip)
                                && !own_ips.contains(&ip)
                                && !answered.contains(&ip)
                                && queued.insert(ip)
                            {
                                direct.push_back((link_idx, ip));
                                total_enqueued += 1;
                            }
                        }
                    }
                }
                window = Duration::from_millis(1600 + total_enqueued as u64);
            }
        }
        // Send in small batches and drain replies fairly even on busy interfaces.
        for _ in 0..16 {
            let Some((link_idx, ip)) = direct.pop_front() else {
                break;
            };
            if !answered.contains(&ip) {
                links[link_idx].send(&packet, ip);
            }
        }
        for (link_idx, link) in links.iter().enumerate() {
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
                if let Ok(hint_ip) = peer.misc.trim().parse::<Ipv4Addr>() {
                    if super::is_usable_lan_ipv4(hint_ip) && link.contains(hint_ip) {
                        preferred_hints.insert(peer.id.clone(), hint_ip);
                        if hint_ip != ip
                            && total_enqueued < MAX_DIRECT
                            && !own_ips.contains(&hint_ip)
                            && !answered.contains(&hint_ip)
                            && queued.insert(hint_ip)
                        {
                            direct.push_front((link_idx, hint_ip));
                            total_enqueued += 1;
                        }
                    }
                }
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

    for (id, device) in &mut found {
        if device.ip_mac.len() <= 1 {
            continue;
        }
        let Some(&pref_ip) = preferred_hints.get(id) else {
            continue;
        };
        let pref_str = pref_ip.to_string();
        let Some(pref_mac) = device.ip_mac.get(&pref_str).cloned() else {
            continue;
        };
        device.ip_mac.retain(|ip_str, mac| {
            if ip_str == &pref_str {
                return true;
            }
            let Ok(other_ip) = ip_str.parse::<Ipv4Addr>() else {
                return true;
            };
            let same_mac = !pref_mac.is_empty() && mac.eq_ignore_ascii_case(&pref_mac);
            let same_link = links
                .iter()
                .any(|l| l.contains(pref_ip) && l.contains(other_ip));
            !(same_mac && same_link)
        });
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
