//! Coordinated IPv4 traversal for the RustDesk candidate exchange. The mapping
//! classes, bilateral prediction and birthday strategy follow PiuLink's V3
//! design (ATIpiu/PiuLink-Community de13af3a, engines/rust/tunnel). The wire
//! format and handoff here are specific to RustDesk, including the KCP SYN.

use super::{MultiportPunchStats, MultiportPunchWinner};
use hbb_common::{
    bail, base64,
    bytes::BytesMut,
    config::{keys, Config},
    futures::{stream::FuturesUnordered, StreamExt},
    log, rand, socket_client,
    sodiumoxide::{crypto::auth, utils::memcmp},
    tokio::{
        self,
        net::UdpSocket,
        time::{self, Duration, Instant},
    },
    webrtc::WebRTCStream,
    ResultType,
};
use kcp_sys::packet_def::{KcpPacket, KcpPacketHeader};
use std::{
    collections::HashMap,
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::{Arc, Mutex},
};

const FIELD: &str = "rdp1";
const MAX_SOCKETS: usize = 32;
const DEFAULT_BIRTHDAY_SOCKETS: usize = 192;
const MAX_BIRTHDAY_SOCKETS: usize = 256;
const PROBE_MS: u64 = 950;
const BREAKER_MAX_ENTRIES: usize = 64;
const BREAKER_FAILURE_THRESHOLD: u8 = 2;
const BREAKER_COOLDOWN_SECS: u64 = 600;
const STUN_MAGIC_COOKIE: [u8; 4] = [0x21, 0x12, 0xA4, 0x42];
const EXTRA_STUN_SERVERS: [&str; 3] = [
    "stun.miwifi.com:3478",
    "stun.chat.bilibili.com:3478",
    "stun.qq.com:3478",
];

#[derive(Clone, Copy)]
struct BreakerEntry {
    failures: u8,
    cooldown_until: Option<Instant>,
    updated_at: Instant,
}

lazy_static::lazy_static! {
    static ref SYM_BREAKER: Mutex<HashMap<IpAddr, BreakerEntry>> = Mutex::new(HashMap::new());
}

fn breaker_in_cooldown(ip: IpAddr) -> bool {
    let Ok(mut map) = SYM_BREAKER.lock() else {
        return false;
    };
    let now = Instant::now();
    if let Some(entry) = map.get_mut(&ip) {
        if let Some(until) = entry.cooldown_until {
            if now < until {
                return true;
            }
            entry.cooldown_until = None;
            entry.failures = 0;
        }
    }
    false
}

fn breaker_record_success(ip: IpAddr) {
    if let Ok(mut map) = SYM_BREAKER.lock() {
        map.remove(&ip);
    }
}

fn breaker_record_failure(ip: IpAddr) {
    let Ok(mut map) = SYM_BREAKER.lock() else {
        return;
    };
    let now = Instant::now();
    if !map.contains_key(&ip) && map.len() >= BREAKER_MAX_ENTRIES {
        if let Some(oldest) = map
            .iter()
            .min_by_key(|(_, entry)| entry.updated_at)
            .map(|(k, _)| *k)
        {
            map.remove(&oldest);
        }
    }
    let entry = map.entry(ip).or_insert(BreakerEntry {
        failures: 0,
        cooldown_until: None,
        updated_at: now,
    });
    entry.updated_at = now;
    entry.failures = entry.failures.saturating_add(1);
    if entry.failures >= BREAKER_FAILURE_THRESHOLD {
        entry.cooldown_until = Some(now + Duration::from_secs(BREAKER_COOLDOWN_SECS));
        log::info!(
            "IPv4 UDP v1 symmetric birthday breaker tripped for peer after {} consecutive failures ({}s cooldown)",
            entry.failures,
            BREAKER_COOLDOWN_SECS,
        );
    }
}

fn sym_birthday_allowed(local: Mapping, peer: Mapping, peer_ip: IpAddr) -> (bool, &'static str) {
    if !super::get_ipv4_sym_punch_enabled() {
        return (false, "disabled_by_option");
    }
    if local == Mapping::MultiWan || peer == Mapping::MultiWan {
        return (false, "multi_wan");
    }
    if breaker_in_cooldown(peer_ip) {
        return (false, "cooldown");
    }
    (true, "ok")
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Mapping {
    Stable,
    Sequential(i16),
    Irregular,
    MultiWan,
    Unknown,
}

#[derive(Clone, Copy)]
struct Profile {
    mapping: Mapping,
    anchor: u16,
    count: u8,
    nonce: [u8; 16],
}

fn classify(samples: &[SocketAddr]) -> Mapping {
    // Samples come from one local port and distinct STUN IPs, in send order.
    let [first, _, ..] = samples else {
        return Mapping::Unknown;
    };
    if samples.iter().any(|a| a.ip() != first.ip()) {
        return Mapping::MultiWan;
    }
    if samples.iter().all(|a| a.port() == first.port()) {
        return Mapping::Stable;
    }
    let mut step = 0i32;
    for pair in samples.windows(2) {
        let d = i32::from(pair[1].port()) - i32::from(pair[0].port());
        if d == 0 {
            continue;
        }
        if d.abs() > 64 || (step != 0 && d.signum() != step.signum()) {
            return Mapping::Irregular;
        }
        // Other clients on the hotspot may have consumed intermediate ports.
        if step == 0 || d.abs() < step.abs() {
            step = d;
        }
    }
    Mapping::Sequential(step as i16)
}

impl Profile {
    // Never take an IP, a probe budget or a socket allocation from the peer.
    // Keep the extension short since PunchHole can travel in a UDP datagram.
    fn encode(self) -> String {
        let kind: i16 = match self.mapping {
            Mapping::Stable => 0,
            Mapping::Sequential(step) => step,
            Mapping::Unknown => 65,
            Mapping::Irregular => 66,
            Mapping::MultiWan => 67,
        };
        let mut bytes = [0u8; 21];
        bytes[..16].copy_from_slice(&self.nonce);
        bytes[16..18].copy_from_slice(&kind.to_be_bytes());
        bytes[18..20].copy_from_slice(&self.anchor.to_be_bytes());
        bytes[20] = self.count;
        #[allow(deprecated)]
        base64::encode(bytes)
    }

    fn read(endpoint: &str) -> Option<Self> {
        #[allow(deprecated)]
        let json = base64::decode(endpoint.strip_prefix("webrtc://")?).ok()?;
        let envelope: serde_json::Value = serde_json::from_slice(&json).ok()?;
        let field = envelope.get(FIELD)?.as_str().filter(|s| s.len() == 28)?;
        #[allow(deprecated)]
        let bytes: [u8; 21] = base64::decode(field).ok()?.try_into().ok()?;
        let mapping = match i16::from_be_bytes([bytes[16], bytes[17]]) {
            0 => Mapping::Stable,
            65 => Mapping::Unknown,
            66 => Mapping::Irregular,
            67 => Mapping::MultiWan,
            step @ -64..=64 => Mapping::Sequential(step),
            _ => return None,
        };
        let count = bytes[20];
        let anchor = u16::from_be_bytes([bytes[18], bytes[19]]);
        if !(2..=MAX_SOCKETS).contains(&usize::from(count)) || anchor < 1024 {
            return None;
        }
        Some(Self {
            mapping,
            anchor,
            count,
            nonce: bytes[..16].try_into().ok()?,
        })
    }
}

fn enabled() -> bool {
    super::punch_candidates_enabled()
        && super::env_value::<u8>("RUSTDESK_IPV4_PUNCH_V1") != Some(0)
        && super::env_value::<u8>("RUSTDESK_MULTIPORT_PUNCH") != Some(0)
        && !Config::is_proxy()
        && !hbb_common::config::use_ws()
}

pub(crate) fn offered(endpoint: &str) -> bool {
    enabled()
        && Profile::read(endpoint).is_some()
        && !super::endpoint_punch_ports(endpoint).is_empty()
}

fn is_usable_stun_ipv4(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    let is_fake_ip = o[0] == 198 && (o[1] & 0xfe) == 18;
    !is_fake_ip
        && !ip.is_unspecified()
        && !ip.is_loopback()
        && !ip.is_link_local()
        && !ip.is_multicast()
        && !ip.is_broadcast()
}

fn stun_hosts() -> Vec<String> {
    let mut hosts = Vec::new();
    let mut push_unique = |candidate: String| {
        if hosts.len() < 8 && !hosts.iter().any(|h: &String| h.eq_ignore_ascii_case(&candidate)) {
            hosts.push(candidate);
        }
    };
    let configured = Config::get_option(keys::OPTION_ICE_SERVERS);
    for entry in configured.split(',') {
        let Some(host) = entry.trim().strip_prefix("stun:").map(|s| s.trim_start_matches('/')) else {
            continue;
        };
        let Some(host) = host.split('?').next() else {
            continue;
        };
        if host.is_empty() || host.contains('@') || host.starts_with('[') {
            continue;
        }
        push_unique(if host.contains(':') {
            host.to_owned()
        } else {
            format!("{host}:3478")
        });
    }
    for host in EXTRA_STUN_SERVERS {
        push_unique(host.to_owned());
    }
    for host in WebRTCStream::default_stun_servers() {
        push_unique(host);
    }
    hosts
}

async fn resolve_stun() -> Vec<SocketAddr> {
    let mut pending = FuturesUnordered::new();
    for (idx, host) in stun_hosts().into_iter().enumerate() {
        pending.push(async move {
            let addr = socket_client::lookup_host_direct(&host)
                .await
                .ok()?
                .into_iter()
                .find(|a| matches!(a.ip(), IpAddr::V4(ip) if is_usable_stun_ipv4(ip)))?;
            Some((idx, addr))
        });
    }
    let mut deadline = Instant::now() + Duration::from_millis(260);
    let mut resolved = Vec::<(usize, SocketAddr)>::new();
    while let Ok(Some(result)) = time::timeout_at(deadline, pending.next()).await {
        if let Some((idx, addr)) = result {
            if !resolved.iter().any(|(_, a)| a.ip() == addr.ip()) {
                resolved.push((idx, addr));
                if resolved.len() >= 6 {
                    break;
                }
                if resolved.len() == 4 {
                    deadline = deadline.min(Instant::now() + Duration::from_millis(35));
                }
            }
        }
    }
    resolved.sort_unstable_by_key(|(idx, _)| *idx);
    resolved.into_iter().map(|(_, addr)| addr).collect()
}

fn build_stun_binding_request(txid: [u8; 12]) -> [u8; 20] {
    let mut pkt = [0u8; 20];
    pkt[0..2].copy_from_slice(&0x0001u16.to_be_bytes());
    pkt[4..8].copy_from_slice(&STUN_MAGIC_COOKIE);
    pkt[8..20].copy_from_slice(&txid);
    pkt
}

fn parse_stun_binding_response(buf: &[u8]) -> Option<([u8; 12], SocketAddr)> {
    if buf.len() < 20 || buf[0..2] != [0x01, 0x01] || buf[4..8] != STUN_MAGIC_COOKIE {
        return None;
    }
    let msg_len = u16::from_be_bytes([buf[2], buf[3]]) as usize;
    let end = 20usize.checked_add(msg_len)?;
    if end > buf.len() {
        return None;
    }
    let txid: [u8; 12] = buf[8..20].try_into().ok()?;
    let mut pos = 20usize;
    let mut fallback = None;
    while pos + 4 <= end {
        let attr_type = u16::from_be_bytes([buf[pos], buf[pos + 1]]);
        let attr_len = u16::from_be_bytes([buf[pos + 2], buf[pos + 3]]) as usize;
        let val_start = pos + 4;
        let val_end = val_start.checked_add(attr_len)?;
        if val_end > end {
            break;
        }
        let val = &buf[val_start..val_end];
        if attr_type == 0x0020 && val.len() >= 8 && val[1] == 0x01 {
            let port = u16::from_be_bytes([val[2], val[3]]) ^ 0x2112;
            let ip = Ipv4Addr::new(
                val[4] ^ STUN_MAGIC_COOKIE[0],
                val[5] ^ STUN_MAGIC_COOKIE[1],
                val[6] ^ STUN_MAGIC_COOKIE[2],
                val[7] ^ STUN_MAGIC_COOKIE[3],
            );
            return Some((txid, SocketAddr::new(IpAddr::V4(ip), port)));
        } else if attr_type == 0x0001 && val.len() >= 8 && val[1] == 0x01 && fallback.is_none() {
            let port = u16::from_be_bytes([val[2], val[3]]);
            let ip = Ipv4Addr::new(val[4], val[5], val[6], val[7]);
            fallback = Some((txid, SocketAddr::new(IpAddr::V4(ip), port)));
        }
        let padded = (attr_len.checked_add(3)?) & !3;
        pos = val_start.checked_add(padded)?;
    }
    fallback
}

async fn sample(
    socket: &UdpSocket,
    servers: &[SocketAddr],
    deadline: Instant,
) -> Vec<(IpAddr, SocketAddr)> {
    if servers.is_empty() || Instant::now() >= deadline {
        return Vec::new();
    }
    let mut pending: Vec<(usize, [u8; 12], SocketAddr, bool)> = Vec::with_capacity(servers.len());
    let mut results: Vec<(usize, IpAddr, SocketAddr)> = Vec::new();
    let mut next_send = 0usize;
    let mut send_at = Instant::now();
    let mut stop_at = deadline;
    let mut buf = [0u8; 1500];

    loop {
        let now = Instant::now();
        if results.len() >= 3 || now >= stop_at {
            break;
        }
        if next_send < servers.len() && now >= send_at {
            let server = servers[next_send];
            let txid: [u8; 12] = rand::random();
            let req = build_stun_binding_request(txid);
            if socket.send_to(&req, server).await.is_ok() {
                pending.push((next_send, txid, server, false));
            }
            next_send += 1;
            send_at = Instant::now() + Duration::from_millis(15);
            continue;
        }
        let wait_until = if next_send < servers.len() {
            stop_at.min(send_at)
        } else {
            stop_at
        };
        match time::timeout_at(wait_until, socket.recv_from(&mut buf)).await {
            Ok(Ok((n, _src))) => {
                if let Some((txid, mapped)) = parse_stun_binding_response(&buf[..n]) {
                    if mapped.is_ipv4() && mapped.port() >= 1024 {
                        if let Some(entry) = pending
                            .iter_mut()
                            .find(|(_, id, _, done)| !*done && *id == txid)
                        {
                            entry.3 = true;
                            results.push((entry.0, entry.2.ip(), mapped));
                            if results.len() == 2 {
                                stop_at = stop_at.min(Instant::now() + Duration::from_millis(90));
                            }
                        }
                    }
                }
            }
            Ok(Err(_)) => time::sleep(Duration::from_millis(5)).await,
            Err(_) => continue,
        }
    }
    results.sort_unstable_by_key(|(seq, _, _)| *seq);
    results
        .into_iter()
        .map(|(_, server_ip, mapped)| (server_ip, mapped))
        .collect()
}

pub(crate) struct Candidates {
    sockets: Vec<Arc<UdpSocket>>,
    local: Option<Profile>,
    peer: Option<Profile>,
    port_mapping: Option<super::port_mapper::PortMappingGuard>,
}

impl Candidates {
    pub(crate) async fn gather(
        sockets: Vec<Arc<UdpSocket>>,
        server: SocketAddr,
        offer: Option<&str>,
    ) -> (Self, Vec<u16>) {
        let peer = offer.and_then(Profile::read);
        let active = enabled() && (offer.is_none() || peer.is_some());
        let deadline = Instant::now() + Duration::from_millis(PROBE_MS);
        let anchor_local_port = sockets
            .first()
            .and_then(|s| s.local_addr().ok())
            .map(|a| a.port())
            .unwrap_or(0);
        let (mut ports, servers, port_mapping) = tokio::join!(
            super::gather_udp_punch_ports(&sockets, server, PROBE_MS),
            async {
                if active {
                    resolve_stun().await
                } else {
                    Vec::new()
                }
            },
            async {
                if active && anchor_local_port >= 1024 {
                    super::port_mapper::map_udp_port(anchor_local_port).await
                } else {
                    None
                }
            }
        );
        let mut local = None;
        if active && !ports.is_empty() && (2..=MAX_SOCKETS).contains(&sockets.len()) {
            let (mapping, anchor) = if let Some(ref guard) = port_mapping {
                let ext = guard.external_port();
                ports.retain(|&p| p != ext);
                ports.insert(0, ext);
                log::info!(
                    "IPv4 UDP v1 port mapping active: {:?} local={} -> external={}",
                    guard.protocol(),
                    anchor_local_port,
                    ext,
                );
                (Mapping::Stable, ext)
            } else {
                // Do not race the rendezvous reader on this socket. Keep the last
                // observation fresh for prediction, inside the gather budget.
                let raw_samples = sample(
                    &sockets[0],
                    &servers,
                    deadline.min(Instant::now() + Duration::from_millis(550)),
                )
                .await;
                let samples: Vec<SocketAddr> = raw_samples.iter().map(|(_, addr)| *addr).collect();
                let mut mapping = classify(&samples);
                // If only one STUN server answered from a distinct IP than the rendezvous server,
                // and sockets[0] is confirmed to be ports[0], compare the two mappings on sockets[0].
                if mapping == Mapping::Unknown
                    && raw_samples.len() == 1
                    && raw_samples[0].0 != server.ip()
                    && ports.len() == sockets.len()
                    && ports[0] >= 1024
                {
                    let d = i32::from(raw_samples[0].1.port()) - i32::from(ports[0]);
                    mapping = if d == 0 {
                        Mapping::Stable
                    } else if d.abs() <= 64 {
                        Mapping::Sequential(d as i16)
                    } else {
                        Mapping::Irregular
                    };
                }
                let anchor = samples.last().map(SocketAddr::port).unwrap_or(ports[0]);
                log::info!(
                    "IPv4 UDP v1 STUN probe: {}/{} replies, mapping={mapping:?}, anchor={anchor}",
                    raw_samples.len(),
                    servers.len(),
                );
                (mapping, anchor)
            };
            if anchor >= 1024 {
                local = Some(Profile {
                    mapping,
                    anchor,
                    count: sockets.len() as u8,
                    nonce: rand::random(),
                });
            }
        }
        (
            Self {
                sockets,
                local,
                peer,
                port_mapping,
            },
            ports,
        )
    }

    pub(crate) fn should_relay_first(&self) -> bool {
        if self.port_mapping.is_some() {
            return false;
        }
        matches!(
            (self.local.map(|p| p.mapping), self.peer.map(|p| p.mapping)),
            (Some(Mapping::Irregular), Some(_)) | (Some(_), Some(Mapping::Irregular))
        )
    }

    pub(crate) fn advertise(&self, endpoint: &str, ports: &[u16]) -> Option<String> {
        match self.local {
            Some(profile) => {
                super::endpoint_with_punch_data(endpoint, ports, Some((FIELD, profile.encode())))
            }
            None => super::endpoint_with_punch_ports(endpoint, ports),
        }
    }

    pub(crate) fn answer(&mut self, endpoint: &str) -> Option<String> {
        self.peer = self.local.and_then(|_| Profile::read(endpoint));
        Some(format!(
            "IPv4 UDP v1: {:?} / {:?}",
            self.local?.mapping, self.peer?.mapping
        ))
    }

    pub(crate) fn len(&self) -> usize {
        self.sockets.len()
    }

    pub(crate) async fn connect(
        mut self,
        targets: Vec<SocketAddr>,
        listen: bool,
        max_time: Duration,
    ) -> ResultType<(
        Arc<UdpSocket>,
        SocketAddr,
        Option<BytesMut>,
        MultiportPunchStats,
    )> {
        let (Some(local), Some(peer)) = (self.local, self.peer) else {
            return super::punch_udp_candidates(self.sockets, targets, listen, max_time).await;
        };
        let Some(first) = targets.first() else {
            bail!("missing IPv4 candidate");
        };
        if !first.is_ipv4() || targets.iter().any(|a| a.ip() != first.ip()) {
            bail!("unexpected IPv4 candidate address");
        }
        let peer_ip = first.ip();
        let (allow_full_birthday, sym_reason) = sym_birthday_allowed(local.mapping, peer.mapping, peer_ip);
        if !allow_full_birthday && (local.mapping == Mapping::Irregular || peer.mapping == Mapping::Irregular) {
            log::info!("IPv4 UDP v1 full birthday suppressed: reason={sym_reason}");
        }
        let plan = Plan::new(local, peer, listen, &targets, allow_full_birthday);
        let frames = Frames::new(local, peer, listen);
        let mut stats = MultiportPunchStats::default();
        match run(&self.sockets, &plan, frames, listen, max_time, &mut stats).await {
            Ok((socket, addr, init)) => {
                if let Some(guard) = self.port_mapping.as_mut() {
                    guard.keep_for_active_session();
                }
                breaker_record_success(peer_ip);
                Ok((socket, addr, init, stats))
            }
            Err(err) => {
                if plan.full_birthday && stats.probes_seen == 0 {
                    breaker_record_failure(peer_ip);
                }
                Err(err)
            }
        }
    }
}

// The answer is the common start signal. Both peers compute the same schedule
// from the exchanged profiles. Overlap the stages to absorb transit time and
// let the side creating mappings go first, without synchronized wall clocks.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Strategy {
    Direct,
    Predict,
    DualPredict,
    Birthday,
}

struct Plan {
    local: Profile,
    peer: Profile,
    known: Vec<SocketAddr>,
    predicted: Vec<SocketAddr>,
    spread: Vec<SocketAddr>,
    multi: bool,
    bilateral: bool,
    full_birthday: bool,
    predict_ms: u64,
    birthday_ms: u64,
}

fn predicted_ports(peer: Profile, dual: bool) -> Vec<u16> {
    let Mapping::Sequential(delta) = peer.mapping else {
        return Vec::new();
    };
    let mut ports = Vec::new();
    let mut insert = |offset: i32| {
        let port = i32::from(peer.anchor) + offset;
        if (1024..=65535).contains(&port) && !ports.contains(&(port as u16)) {
            ports.push(port as u16);
        }
    };
    let d = i32::from(delta);
    if dual {
        insert(d * i32::from(peer.count / 2));
    }
    for n in 1..=32 {
        insert(n * d);
    }
    for n in 1..=80 {
        insert(n * d.signum());
    }
    for n in 1..=12 {
        insert(-n * d.signum());
    }
    ports
}

fn difficulty(mapping: Mapping) -> u8 {
    match mapping {
        Mapping::Stable => 0,
        Mapping::Sequential(_) => 1,
        Mapping::Unknown | Mapping::MultiWan => 2,
        Mapping::Irregular => 3,
    }
}

impl Plan {
    fn new(
        local: Profile,
        peer: Profile,
        listen: bool,
        targets: &[SocketAddr],
        allow_full_birthday: bool,
    ) -> Self {
        use rand::seq::SliceRandom;
        let ip = targets[0].ip();
        let addr = |p| SocketAddr::new(ip, p);
        let mut known = targets.to_vec();
        if matches!(peer.mapping, Mapping::Stable | Mapping::Unknown) {
            known.retain(|a| a.port() != peer.anchor);
            known.insert(0, addr(peer.anchor));
        }
        let (a, b) = (difficulty(local.mapping), difficulty(peer.mapping));
        let multi = a > b || (a == b && listen);
        let bilateral = a == 3 && b == 3;
        let full_birthday = allow_full_birthday && (a == 3 || b == 3);
        let dual = a == 1 && b == 1;
        let predicted = predicted_ports(peer, dual).into_iter().map(addr).collect();
        let mut spread = Vec::new();
        let mut rng = rand::thread_rng();
        if full_birthday && peer.mapping == Mapping::Irregular {
            // Irregular CGNATs jump across disjoint ephemeral pools; keep a small cluster
            // around observed ports, then fill with uniform full-range samples without replacement.
            let mut chosen = std::collections::HashSet::with_capacity(1600);
            for base in
                std::iter::once(peer.anchor).chain(targets.iter().map(SocketAddr::port).take(8))
            {
                let first = base.saturating_sub(64).max(1024);
                let last = base.saturating_add(64);
                let mut window: Vec<u16> = (first..=last).collect();
                window.shuffle(&mut rng);
                for p in window.into_iter().take(24) {
                    if chosen.insert(p) {
                        spread.push(addr(p));
                    }
                }
            }
            let mut full_pool: Vec<u16> = (1024..=65535).filter(|p| !chosen.contains(p)).collect();
            full_pool.shuffle(&mut rng);
            let need = 1600usize.saturating_sub(spread.len());
            spread.extend(full_pool.into_iter().take(need).map(addr));
            spread.shuffle(&mut rng);
        } else {
            // Sample without replacement, bounded to the peer's observed port neighborhoods.
            for base in
                std::iter::once(peer.anchor).chain(targets.iter().map(SocketAddr::port).take(8))
            {
                let first = base.saturating_sub(256).max(1024);
                let last = base.saturating_add(256);
                let mut window: Vec<_> = (first..=last).collect();
                window.shuffle(&mut rng);
                spread.extend(window.into_iter().take(128).map(addr));
            }
            spread.sort_unstable();
            spread.dedup();
            spread.shuffle(&mut rng);
        }
        let predict_ms = if a == 1 || b == 1 { 120 } else { 0 };
        let base = if dual {
            1250
        } else if predict_ms > 0 {
            850
        } else if a == 0 && b == 0 {
            1600
        } else if a == 3 || b == 3 {
            180
        } else {
            500
        };
        let birthday_ms = base + if multi || bilateral { 0 } else { 130 };
        Self {
            local,
            peer,
            known,
            predicted,
            spread,
            multi,
            bilateral,
            full_birthday,
            predict_ms,
            birthday_ms,
        }
    }

    fn stage(&self, ms: u64) -> Strategy {
        if ms >= self.birthday_ms {
            Strategy::Birthday
        } else if self.predict_ms > 0 && ms >= self.predict_ms {
            if matches!(self.local.mapping, Mapping::Sequential(_))
                && matches!(self.peer.mapping, Mapping::Sequential(_))
            {
                Strategy::DualPredict
            } else {
                Strategy::Predict
            }
        } else {
            Strategy::Direct
        }
    }

    fn target(&self, stage: Strategy, seq: usize, active_sockets: usize) -> (usize, SocketAddr) {
        let count = active_sockets.max(1);
        let index = seq % count;
        let round = seq / count;
        let known = self.known[(index + round) % self.known.len()];
        match stage {
            Strategy::Direct => (index, known),
            Strategy::DualPredict => {
                let target = self.predicted.first().copied().unwrap_or(known);
                (index, target)
            }
            Strategy::Predict if !self.predicted.is_empty() => {
                (0, self.predicted[seq % self.predicted.len()])
            }
            Strategy::Predict => (index, self.known[0]),
            Strategy::Birthday if self.bilateral => (index, self.spread[seq % self.spread.len()]),
            Strategy::Birthday if self.multi => {
                let target = if !self.predicted.is_empty() {
                    self.predicted[round % self.predicted.len().min(8)]
                } else if !self.full_birthday && round % 4 == 3 {
                    known
                } else {
                    self.known[0]
                };
                (index, target)
            }
            Strategy::Birthday => (0, self.spread[seq % self.spread.len()]),
        }
    }
}

// Keep these frames shorter than a KCP header so delayed probes are
// discarded even after the winning socket has been handed to KCP. Bind
// each direction and message to both fresh nonces. Session authentication
// remains RustDesk's normal secure_connection handshake.
type Frame = [u8; 13];
struct Frames {
    ping: Frame,
    incoming: Frame,
    pong: Frame,
    reply: Frame,
    confirm: Frame,
    ack: Frame,
}

impl Frames {
    fn new(local: Profile, peer: Profile, listen: bool) -> Self {
        let (offer, answer) = if listen { (peer, local) } else { (local, peer) };
        let mut key = auth::Key([0; 32]);
        key.0[..16].copy_from_slice(&offer.nonce);
        key.0[16..].copy_from_slice(&answer.nonce);
        let token = |kind: u8| {
            let mut packet = [0u8; 13];
            let tag = auth::authenticate(&[kind], &key);
            packet[0] = kind;
            packet[1..].copy_from_slice(&tag.0[..12]);
            packet
        };
        let side = u8::from(listen);
        Self {
            ping: token(1 + side),
            incoming: token(2 - side),
            pong: token(3 + side),
            reply: token(4 - side),
            confirm: token(5),
            ack: token(6),
        }
    }
}

async fn receive(
    index: usize,
    socket: Arc<UdpSocket>,
) -> (usize, std::io::Result<(usize, SocketAddr)>, [u8; 1500]) {
    let mut buf = [0; 1500];
    let result = socket.recv_from(&mut buf).await;
    if result.is_err() {
        time::sleep(Duration::from_millis(10)).await;
    }
    (index, result, buf)
}

async fn expand_birthday_sockets(sockets: &mut Vec<Arc<UdpSocket>>, target: usize) -> usize {
    let current = sockets.len();
    if current >= target {
        return 0;
    }
    let Some(bind_ip) = sockets.first().and_then(|s| s.local_addr().ok()).map(|a| a.ip()) else {
        return 0;
    };
    let bind_addr = SocketAddr::new(bind_ip, 0);
    let mut added = 0usize;
    for _ in current..target {
        let Ok(socket) = UdpSocket::bind(bind_addr).await else {
            break;
        };
        socket_client::configure_udp(&socket);
        sockets.push(Arc::new(socket));
        added += 1;
    }
    added
}

async fn send(socket: &UdpSocket, addr: SocketAddr, data: &Frame, sent: &mut u32, cap: u32) {
    if *sent < cap {
        *sent += 1;
        if let Err(err) = socket.send_to(data, addr).await {
            log::trace!("IPv4 candidate send: {err}");
        }
    }
}

async fn run(
    initial_sockets: &[Arc<UdpSocket>],
    plan: &Plan,
    frames: Frames,
    listen: bool,
    max_time: Duration,
    stats: &mut MultiportPunchStats,
) -> ResultType<MultiportPunchWinner> {
    let start = Instant::now();
    let deadline = start + max_time;
    let quiet_default = if listen {
        5000
    } else if plan.full_birthday {
        4200
    } else {
        3500
    };
    let quiet_until = start + super::punch_early_abort_duration(quiet_default, max_time);
    let default_cap = if plan.full_birthday { 1800 } else { 1200 };
    let cap = super::multiport_punch_max_probes(default_cap).min(2000);
    let probe_cap = cap.saturating_sub(if plan.full_birthday { 120 } else { (cap / 8).min(60) });
    let mut sockets: Vec<Arc<UdpSocket>> = initial_sockets.to_vec();
    let initial_len = sockets.len();
    let mut reads = FuturesUnordered::new();
    for (i, socket) in sockets.iter().enumerate() {
        reads.push(receive(i, socket.clone()));
    }
    let mut tick = time::interval(Duration::from_millis(12));
    tick.set_missed_tick_behavior(time::MissedTickBehavior::Skip);
    let mut stage = Strategy::Direct;
    let mut seq = 0;
    let mut confirmed = vec![None; sockets.len()];
    let mut nomination: Option<(usize, SocketAddr, Instant)> = None;
    let mut next_confirm = start;
    let mut last_reverse = vec![None; sockets.len()];
    let mut birthday_expanded = false;
    log::info!(
        "IPv4 UDP v1 plan: local={:?}(anchor={}), peer={:?}(anchor={}), listener={listen}, multi={}, bilateral={}, full_birthday={}, predict_ms={}, birthday_ms={}",
        plan.local.mapping,
        plan.local.anchor,
        plan.peer.mapping,
        plan.peer.anchor,
        plan.multi,
        plan.bilateral,
        plan.full_birthday,
        plan.predict_ms,
        plan.birthday_ms,
    );
    let mut coverage = 0;
    loop {
        tokio::select! {
            biased;
            _ = time::sleep_until(deadline) => break,
            _ = tick.tick() => {
                let now = Instant::now();
                if now >= quiet_until && stats.probes_seen == 0 {
                    break;
                }
                if let Some((i, addr, since)) = nomination {
                    if now.duration_since(since) < Duration::from_millis(650) {
                        if now >= next_confirm {
                            send(&sockets[i], addr, &frames.confirm, &mut stats.probes_sent, cap).await;
                            next_confirm = now + Duration::from_millis(80);
                        }
                        continue;
                    }
                    nomination = None;
                }
                let next = plan.stage(now.duration_since(start).as_millis() as u64);
                if stage != next {
                    log::debug!(
                        "IPv4 punch {next:?} after {}ms (listener={listen}, {} sent, {} replies)",
                        start.elapsed().as_millis(),
                        stats.probes_sent,
                        stats.probes_seen,
                    );
                    seq = 0;
                    stage = next;
                    if stage == Strategy::Birthday
                        && !birthday_expanded
                        && plan.full_birthday
                        && (plan.multi || plan.bilateral)
                        && plan.local.mapping == Mapping::Irregular
                    {
                        birthday_expanded = true;
                        let target = super::env_value::<usize>("RUSTDESK_BIRTHDAY_SOCKETS")
                            .unwrap_or(DEFAULT_BIRTHDAY_SOCKETS)
                            .clamp(sockets.len(), MAX_BIRTHDAY_SOCKETS);
                        let before = sockets.len();
                        let added = expand_birthday_sockets(&mut sockets, target).await;
                        if added > 0 {
                            confirmed.resize(sockets.len(), None);
                            last_reverse.resize(sockets.len(), None);
                            for (i, socket) in sockets.iter().enumerate().skip(before) {
                                reads.push(receive(i, socket.clone()));
                            }
                            log::info!(
                                "IPv4 UDP v1 birthday sockets expanded: {} -> {} (target={})",
                                before,
                                sockets.len(),
                                target,
                            );
                        }
                    }
                }
                let count = if stage == Strategy::Direct && plan.predict_ms > 0 {
                    1
                } else if stage == Strategy::Birthday && plan.full_birthday {
                    8
                } else {
                    4
                };
                for n in 0..count {
                    // Finish the original candidate matrix even if an unknown
                    // mapping escalated before all pairs could be visited.
                    let (i, addr) = if stage == Strategy::Direct && plan.predict_ms > 0 {
                        // Reserve the other sockets for the predicted sequence.
                        (0, plan.known[0])
                    } else if stage == Strategy::Direct
                        || (stage == Strategy::Birthday
                            && !plan.full_birthday
                            && n == 0
                            && coverage < initial_len * plan.known.len())
                    {
                        coverage += 1;
                        plan.target(Strategy::Direct, coverage - 1, initial_len)
                    } else {
                        seq += 1;
                        plan.target(stage, seq - 1, sockets.len())
                    };
                    send(&sockets[i], addr, &frames.ping, &mut stats.probes_sent, probe_cap).await;
                }
            }
            Some((i, result, buf)) = reads.next() => {
                let socket = &sockets[i];
                reads.push(receive(i, socket.clone()));
                let Ok((n, src)) = result else {
                    stats.recv_errors += 1;
                    continue;
                };
                if src.ip() != plan.known[0].ip() { continue; }
                if listen && confirmed[i] == Some(src) && n >= std::mem::size_of::<KcpPacketHeader>() {
                    let packet = KcpPacket::from(BytesMut::from(&buf[..n]));
                    if packet.header().is_syn() && !packet.header().is_ack() {
                        return Ok((socket.clone(), src, Some(packet.inner())));
                    }
                    continue;
                }
                if n != frames.ping.len() { continue; }
                let data = &buf[..n];
                if memcmp(data, &frames.incoming) {
                    send(socket, src, &frames.pong, &mut stats.probes_sent, cap).await;
                    // Reinforce a new mapping even if it was absent from the offer.
                    if !listen && last_reverse[i] != Some(src) {
                        last_reverse[i] = Some(src);
                        send(socket, src, &frames.ping, &mut stats.probes_sent, cap).await;
                    }
                } else if !listen && memcmp(data, &frames.reply) {
                    if nomination.is_none() {
                        nomination = Some((i, src, Instant::now()));
                        send(socket, src, &frames.confirm, &mut stats.probes_sent, cap).await;
                        next_confirm = Instant::now() + Duration::from_millis(80);
                    }
                } else if listen && memcmp(data, &frames.confirm) {
                    confirmed[i] = Some(src);
                    send(socket, src, &frames.ack, &mut stats.probes_sent, cap).await;
                } else if !listen && memcmp(data, &frames.ack)
                    && nomination.is_some_and(|(index, addr, _)| index == i && addr == src) {
                    return Ok((socket.clone(), src, None));
                } else {
                    continue;
                }
                stats.probes_seen += 1;
            }
        }
    }
    bail!(
        "IPv4 punch timed out at {stage:?}, {} sent, {} valid replies",
        stats.probes_sent,
        stats.probes_seen
    )
}
