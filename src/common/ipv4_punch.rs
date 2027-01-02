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
    collections::{HashMap, HashSet},
    net::{IpAddr, Ipv4Addr, SocketAddr},
    sync::{Arc, Mutex},
};

const FIELD: &str = "rdp1";
const MAX_SOCKETS: usize = 32;
const FIREWALL_MAX_SOCKETS: usize = 4;
const FIREWALL_MAX_PORTS: usize = 8;
const FIREWALL_MAX_PROBES: u32 = 36;
const DEFAULT_BIRTHDAY_SOCKETS: usize = 192;
const SILENT_BIRTHDAY_SOCKETS: usize = 384;
const MAX_BIRTHDAY_SOCKETS: usize = 384;
const MAX_BIRTHDAY_TARGET_PORTS: usize = 480;
const WAVE1_COARSE_LIMIT: usize = 180;
const BIRTHDAY_BREATHE_EVERY: u32 = 60;
const BIRTHDAY_BREATHE_MS: u64 = 120;
const HIT_CONFIRM_INTERVAL_MS: u64 = 70;
const HIT_CONFIRM_RETRIES: u8 = 4; // 1 immediate + 4 retries = 5 total
const PROBE_MS: u64 = 950;
const BREAKER_MAX_ENTRIES: usize = 64;
const BREAKER_FAILURE_THRESHOLD: u8 = 2;
const FW_BREAKER_FAILURE_THRESHOLD: u8 = 2;
const BREAKER_BACKOFF_SECS: [u64; 3] = [20, 60, 240];
const BREAKER_ENTRY_TTL_SECS: u64 = 600;
const STUN_MAGIC_COOKIE: [u8; 4] = [0x21, 0x12, 0xA4, 0x42];
const EXTRA_STUN_SERVERS: [&str; 3] = [
    "stun.miwifi.com:3478",
    "stun.chat.bilibili.com:3478",
    "stun.qq.com:3478",
];

#[derive(Clone, Copy)]
struct BreakerEntry {
    sym_failures: u8,
    sym_backoff_level: u8,
    sym_cooldown_until: Option<Instant>,
    fw_failures: u8,
    fw_backoff_level: u8,
    fw_cooldown_until: Option<Instant>,
    updated_at: Instant,
}

fn breaker_backoff_secs(level: u8) -> u64 {
    let idx = usize::from(level.saturating_sub(1)).min(BREAKER_BACKOFF_SECS.len() - 1);
    BREAKER_BACKOFF_SECS[idx]
}

lazy_static::lazy_static! {
    static ref SYM_BREAKER: Mutex<HashMap<IpAddr, BreakerEntry>> = Mutex::new(HashMap::new());
}

fn sym_breaker_in_cooldown(ip: IpAddr) -> bool {
    let Ok(mut map) = SYM_BREAKER.lock() else {
        return false;
    };
    let now = Instant::now();
    if let Some(entry) = map.get_mut(&ip) {
        if let Some(until) = entry.sym_cooldown_until {
            if now < until {
                return true;
            }
            entry.sym_cooldown_until = None;
            entry.sym_failures = 0;
        }
    }
    false
}

pub(crate) fn is_peer_firewall_cooldown(ip: IpAddr) -> bool {
    let Ok(mut map) = SYM_BREAKER.lock() else {
        return false;
    };
    let now = Instant::now();
    if let Some(entry) = map.get_mut(&ip) {
        if let Some(until) = entry.fw_cooldown_until {
            if now < until {
                return true;
            }
            entry.fw_cooldown_until = None;
            entry.fw_failures = 0;
        }
    }
    false
}

fn breaker_record_success(ip: IpAddr) {
    if let Ok(mut map) = SYM_BREAKER.lock() {
        map.remove(&ip);
    }
}

fn breaker_entry_mut<'a>(
    map: &'a mut HashMap<IpAddr, BreakerEntry>,
    ip: IpAddr,
    now: Instant,
) -> &'a mut BreakerEntry {
    map.retain(|_, entry| {
        let sym_active = entry.sym_cooldown_until.is_some_and(|t| now < t);
        let fw_active = entry.fw_cooldown_until.is_some_and(|t| now < t);
        sym_active
            || fw_active
            || now.saturating_duration_since(entry.updated_at)
                < Duration::from_secs(BREAKER_ENTRY_TTL_SECS)
    });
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
        sym_failures: 0,
        sym_backoff_level: 0,
        sym_cooldown_until: None,
        fw_failures: 0,
        fw_backoff_level: 0,
        fw_cooldown_until: None,
        updated_at: now,
    });
    entry.updated_at = now;
    entry
}

fn breaker_record_failure(ip: IpAddr) {
    let Ok(mut map) = SYM_BREAKER.lock() else {
        return;
    };
    let now = Instant::now();
    let entry = breaker_entry_mut(&mut map, ip, now);
    entry.sym_failures = entry.sym_failures.saturating_add(1);
    let threshold = if entry.sym_backoff_level == 0 {
        BREAKER_FAILURE_THRESHOLD
    } else {
        1
    };
    if entry.sym_failures >= threshold {
        entry.sym_backoff_level = entry
            .sym_backoff_level
            .saturating_add(1)
            .min(BREAKER_BACKOFF_SECS.len() as u8);
        let secs = breaker_backoff_secs(entry.sym_backoff_level);
        entry.sym_cooldown_until = Some(now + Duration::from_secs(secs));
        entry.sym_failures = 0;
        log::info!(
            "IPv4 UDP v1 symmetric birthday breaker tripped for peer (level={}, {}s cooldown)",
            entry.sym_backoff_level,
            secs,
        );
    }
}

pub(crate) fn record_peer_firewall_result(
    ip: IpAddr,
    success: bool,
    hard_reject: bool,
    silent_multiport_fail: bool,
) {
    if success {
        breaker_record_success(ip);
        return;
    }
    if !hard_reject && !silent_multiport_fail {
        return;
    }
    let Ok(mut map) = SYM_BREAKER.lock() else {
        return;
    };
    let now = Instant::now();
    let entry = breaker_entry_mut(&mut map, ip, now);
    if hard_reject {
        entry.fw_backoff_level = entry
            .fw_backoff_level
            .saturating_add(1)
            .min(BREAKER_BACKOFF_SECS.len() as u8);
        let secs = breaker_backoff_secs(entry.fw_backoff_level);
        entry.fw_failures = 0;
        entry.fw_cooldown_until = Some(now + Duration::from_secs(secs));
        log::info!(
            "Firewall-friendly P2P breaker tripped after active rejection (level={}, {}s cooldown)",
            entry.fw_backoff_level,
            secs,
        );
    } else if silent_multiport_fail {
        entry.fw_failures = entry.fw_failures.saturating_add(1);
        let threshold = if entry.fw_backoff_level == 0 {
            FW_BREAKER_FAILURE_THRESHOLD
        } else {
            1
        };
        if entry.fw_failures >= threshold {
            entry.fw_backoff_level = entry
                .fw_backoff_level
                .saturating_add(1)
                .min(BREAKER_BACKOFF_SECS.len() as u8);
            let secs = breaker_backoff_secs(entry.fw_backoff_level);
            entry.fw_failures = 0;
            entry.fw_cooldown_until = Some(now + Duration::from_secs(secs));
            log::info!(
                "Firewall-friendly P2P breaker tripped after silent multiport failures (level={}, {}s cooldown)",
                entry.fw_backoff_level,
                secs,
            );
        }
    }
}

fn is_one_sided_stable_irregular(local: Mapping, peer: Mapping) -> bool {
    matches!(
        (local, peer),
        (Mapping::Irregular, Mapping::Stable) | (Mapping::Stable, Mapping::Irregular)
    )
}

fn silent_birthday_ttl(index: usize) -> Option<u32> {
    const BANDS: [u32; 4] = [3, 4, 5, 6];
    match super::env_value::<u32>("RUSTDESK_PUNCH_PREOPEN_TTL") {
        Some(0) => None,
        Some(v) => Some(v.clamp(2, 8)),
        None => Some(BANDS[index % BANDS.len()]),
    }
}

fn sym_birthday_allowed(
    local: Mapping,
    peer: Mapping,
    peer_ip: IpAddr,
    firewall_friendly: bool,
) -> (bool, &'static str) {
    if !super::get_ipv4_sym_punch_enabled() {
        return (false, "disabled_by_option");
    }
    if local == Mapping::MultiWan || peer == Mapping::MultiWan {
        return (false, "multi_wan");
    }
    let silent_capable = is_one_sided_stable_irregular(local, peer)
        && super::is_public_ipv4(peer_ip)
        && super::punch_preopen_ttl().is_some();
    if firewall_friendly && !silent_capable {
        return (false, "firewall_friendly");
    }
    if sym_breaker_in_cooldown(peer_ip) {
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
    firewall_friendly: bool,
) -> Vec<(IpAddr, SocketAddr)> {
    let servers = if firewall_friendly {
        &servers[..servers.len().min(4)]
    } else {
        servers
    };
    if servers.is_empty() || Instant::now() >= deadline {
        return Vec::new();
    }
    let spacing_ms = if firewall_friendly { 35 } else { 15 };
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
            send_at = Instant::now() + Duration::from_millis(spacing_ms);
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
    local_firewall_friendly: bool,
    peer_firewall_friendly: bool,
}

impl Candidates {
    pub(crate) async fn gather(
        sockets: Vec<Arc<UdpSocket>>,
        server: SocketAddr,
        offer: Option<&str>,
        peer_ip_hint: Option<IpAddr>,
    ) -> (Self, Vec<u16>) {
        let peer = offer.and_then(Profile::read);
        let local_firewall_friendly = super::get_firewall_friendly_punch_enabled()
            || peer_ip_hint.is_some_and(is_peer_firewall_cooldown);
        let peer_firewall_friendly = offer.is_some_and(super::is_firewall_friendly_endpoint);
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
                    local_firewall_friendly || peer_firewall_friendly,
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
                local_firewall_friendly,
                peer_firewall_friendly,
            },
            ports,
        )
    }

    pub(crate) fn should_relay_first(&self) -> bool {
        if self.port_mapping.is_some() {
            return false;
        }
        let firewall_friendly = self.local_firewall_friendly || self.peer_firewall_friendly;
        matches!(
            (self.local.map(|p| p.mapping), self.peer.map(|p| p.mapping)),
            (Some(Mapping::Irregular), Some(_)) | (Some(_), Some(Mapping::Irregular))
        ) || (firewall_friendly
            && matches!(
                (self.local.map(|p| p.mapping), self.peer.map(|p| p.mapping)),
                (Some(Mapping::MultiWan), Some(_)) | (Some(_), Some(Mapping::MultiWan))
            ))
    }

    pub(crate) fn advertise(&self, endpoint: &str, ports: &[u16]) -> Option<String> {
        match self.local {
            Some(profile) => super::endpoint_with_punch_data(
                endpoint,
                ports,
                Some((FIELD, profile.encode())),
                self.local_firewall_friendly,
            ),
            None => super::endpoint_with_punch_data(
                endpoint,
                ports,
                None,
                self.local_firewall_friendly,
            ),
        }
    }

    pub(crate) fn answer(&mut self, endpoint: &str) -> Option<String> {
        self.peer_firewall_friendly = super::is_firewall_friendly_endpoint(endpoint);
        self.peer = self.local.and_then(|_| Profile::read(endpoint));
        let ff_suffix = if self.local_firewall_friendly || self.peer_firewall_friendly {
            " [firewall-friendly]"
        } else {
            ""
        };
        Some(format!(
            "IPv4 UDP v1: {:?} / {:?}{ff_suffix}",
            self.local?.mapping,
            self.peer?.mapping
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
        let firewall_friendly = self.local_firewall_friendly
            || self.peer_firewall_friendly
            || is_peer_firewall_cooldown(peer_ip);
        let (allow_full_birthday, sym_reason) =
            sym_birthday_allowed(local.mapping, peer.mapping, peer_ip, firewall_friendly);
        let sym_cooldown_fallback = !allow_full_birthday
            && sym_reason == "cooldown"
            && (local.mapping == Mapping::Irregular || peer.mapping == Mapping::Irregular);
        if !allow_full_birthday
            && (local.mapping == Mapping::Irregular || peer.mapping == Mapping::Irregular)
        {
            log::info!("IPv4 UDP v1 full birthday suppressed: reason={sym_reason}");
        }
        let plan = Plan::new(
            local,
            peer,
            listen,
            &targets,
            allow_full_birthday,
            sym_cooldown_fallback,
            firewall_friendly,
        );
        let frames = Frames::new(local, peer, listen);
        let mut stats = MultiportPunchStats::default();
        let mut outcome = RunOutcome::default();
        match run(
            &self.sockets,
            &plan,
            frames,
            listen,
            max_time,
            &mut stats,
            &mut outcome,
        )
        .await
        {
            Ok((socket, addr, init)) => {
                if let Some(guard) = self.port_mapping.as_mut() {
                    guard.keep_for_active_session();
                }
                breaker_record_success(peer_ip);
                Ok((socket, addr, init, stats))
            }
            Err(err) => {
                if stats.probes_seen == 0 {
                    if plan.full_birthday {
                        breaker_record_failure(peer_ip);
                    }
                    if super::is_public_ipv4(peer_ip) && !plan.sym_cooldown_fallback {
                        let silent_multiport = !plan.firewall_friendly
                            && stats.probes_sent >= 12
                            && outcome.distinct_ports_probed >= 4;
                        record_peer_firewall_result(
                            peer_ip,
                            false,
                            outcome.aborted_by_firewall,
                            silent_multiport,
                        );
                    }
                }
                Err(err)
            }
        }
    }
}

// The answer is the common start signal. Both peers compute the same schedule
// from the exchanged profiles. Start with a low-rate single-socket Stealth
// phase so Cone/UPnP/linear peers connect with 1-3 packets and zero port-scan
// signature before escalating to wider stages.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Strategy {
    Stealth,
    Direct,
    Predict,
    DualPredict,
    Birthday,
}

#[derive(Default)]
struct RunOutcome {
    aborted_by_firewall: bool,
    distinct_ports_probed: usize,
}

struct Plan {
    local: Profile,
    peer: Profile,
    stealth_targets: Vec<SocketAddr>,
    known: Vec<SocketAddr>,
    predicted: Vec<SocketAddr>,
    spread: Vec<SocketAddr>,
    multi: bool,
    bilateral: bool,
    full_birthday: bool,
    silent_preopen: bool,
    sym_cooldown_fallback: bool,
    firewall_friendly: bool,
    stealth_ms: u64,
    predict_ms: u64,
    birthday_ms: u64,
}

fn build_cooldown_anchor_targets(
    ip: IpAddr,
    peer: Profile,
    targets: &[SocketAddr],
) -> Vec<SocketAddr> {
    let mut ports = Vec::with_capacity(4);
    let mut push_port = |p: u16| {
        if p >= 1024 && ports.len() < 4 && !ports.contains(&p) {
            ports.push(p);
        }
    };
    push_port(peer.anchor);
    if let Some(p) = peer.anchor.checked_add(1) {
        push_port(p);
    }
    push_port(peer.anchor.saturating_sub(1));
    for t in targets {
        push_port(t.port());
    }
    if ports.is_empty() {
        if let Some(first) = targets.first() {
            return vec![*first];
        }
    }
    ports.into_iter().map(|p| SocketAddr::new(ip, p)).collect()
}

fn build_irregular_birthday_ports(
    ip: IpAddr,
    peer: Profile,
    targets: &[SocketAddr],
) -> Vec<SocketAddr> {
    use rand::{seq::SliceRandom, Rng};
    let mut rng = rand::thread_rng();
    let mut chosen = HashSet::with_capacity(MAX_BIRTHDAY_TARGET_PORTS);
    let mut wave1 = Vec::with_capacity(WAVE1_COARSE_LIMIT);
    let mut wave2 = Vec::with_capacity(MAX_BIRTHDAY_TARGET_PORTS);
    let addr = |p| SocketAddr::new(ip, p);

    let mut observed = Vec::with_capacity(17);
    if peer.anchor >= 1024 {
        observed.push(peer.anchor);
    }
    for t in targets.iter().take(16) {
        let p = t.port();
        if p >= 1024 && !observed.contains(&p) {
            observed.push(p);
        }
    }
    let obs_min = observed.iter().copied().min().unwrap_or(peer.anchor).max(1024);
    let obs_max = observed.iter().copied().max().unwrap_or(peer.anchor).max(obs_min);

    // Wave 1a: Anchor Hot Zone — anchor ±16 (stride 2, plus ±1) and ±2/±4 around up to 3 observed ports.
    {
        let mut push_hot = |p: u16| {
            if p >= 1024 && wave1.len() < WAVE1_COARSE_LIMIT && chosen.insert(p) {
                wave1.push(addr(p));
            }
        };
        push_hot(peer.anchor);
        for delta in [
            1i32, -1, 2, -2, 4, -4, 6, -6, 8, -8, 10, -10, 12, -12, 14, -14, 16, -16,
        ] {
            let cand = i32::from(peer.anchor) + delta;
            if (1024..=65535).contains(&cand) {
                push_hot(cand as u16);
            }
        }
        for &base in observed.iter().filter(|&&p| p != peer.anchor).take(3) {
            for delta in [0i32, 2, -2, 4, -4] {
                let cand = i32::from(base) + delta;
                if (1024..=65535).contains(&cand) {
                    push_hot(cand as u16);
                }
            }
        }
    }

    let full_lo: u32 = if observed.len() >= 4 && obs_min >= 32768 {
        32768
    } else {
        1024
    };
    let full_hi: u32 = 65535;
    let pred_half: u32 = 3840;
    let pred_lo = u32::from(peer.anchor).saturating_sub(pred_half).max(full_lo);
    let pred_hi = (u32::from(peer.anchor) + pred_half).min(full_hi);
    let wide_observed = obs_max.saturating_sub(obs_min) > 8192;

    // Wave 1b: Wide coarse grid (stride 48) across predicted span (~160 ports).
    let offset: u32 = rng.gen_range(0..48);
    let first_grid = |lo: u32, phase: u32| -> u32 {
        let rem = lo.saturating_sub(1024) % 48;
        let adj = (48 + phase - rem) % 48;
        lo + adj
    };

    let mut coarse_candidates = Vec::new();
    if wide_observed {
        let local_lo = u32::from(peer.anchor).saturating_sub(1920).max(full_lo);
        let local_hi = (u32::from(peer.anchor) + 1920).min(full_hi);
        let mut p = first_grid(local_lo, offset);
        while p <= local_hi {
            coarse_candidates.push(p as u16);
            p += 48;
        }
        let mut full_lines = Vec::new();
        let mut fp = first_grid(full_lo, offset);
        while fp <= full_hi {
            if fp < local_lo || fp > local_hi {
                full_lines.push(fp as u16);
            }
            fp += 48;
        }
        full_lines.shuffle(&mut rng);
        let need = WAVE1_COARSE_LIMIT.saturating_sub(wave1.len() + coarse_candidates.len());
        coarse_candidates.extend(full_lines.into_iter().take(need));
    } else {
        let mut p = first_grid(pred_lo, offset);
        while p <= pred_hi {
            coarse_candidates.push(p as u16);
            p += 48;
        }
    }
    coarse_candidates.shuffle(&mut rng);
    for p in coarse_candidates {
        if p >= 1024 && wave1.len() < WAVE1_COARSE_LIMIT && chosen.insert(p) {
            wave1.push(addr(p));
        }
    }

    // Wave 2: Interleaved +24 offset grid filling remaining slots up to MAX_BIRTHDAY_TARGET_PORTS (480).
    let fine_offset = (offset + 24) % 48;
    let mut fine_local = Vec::new();
    let mut p = first_grid(pred_lo, fine_offset);
    while p <= pred_hi {
        fine_local.push(p as u16);
        p += 48;
    }
    fine_local.shuffle(&mut rng);

    let mut fine_global = Vec::new();
    let mut fp = first_grid(full_lo, fine_offset);
    while fp <= full_hi {
        if fp < pred_lo || fp > pred_hi {
            fine_global.push(fp as u16);
        }
        fp += 48;
    }
    fine_global.shuffle(&mut rng);

    let mut extra_global = Vec::new();
    let mut gp = first_grid(full_lo, offset);
    while gp <= full_hi {
        if gp < pred_lo || gp > pred_hi {
            extra_global.push(gp as u16);
        }
        gp += 48;
    }
    extra_global.shuffle(&mut rng);

    let max_wave2 = MAX_BIRTHDAY_TARGET_PORTS.saturating_sub(wave1.len());
    let mut push_wave2 = |p: u16| {
        if p >= 1024 && wave2.len() < max_wave2 && chosen.insert(p) {
            wave2.push(addr(p));
        }
    };
    if wide_observed {
        let mut mixed = Vec::with_capacity(fine_local.len() + fine_global.len());
        mixed.extend(fine_local);
        mixed.extend(fine_global);
        mixed.shuffle(&mut rng);
        for p in mixed {
            push_wave2(p);
        }
    } else {
        for p in fine_local {
            push_wave2(p);
        }
        for p in fine_global {
            push_wave2(p);
        }
    }
    for p in extra_global {
        push_wave2(p);
    }

    wave1.extend(wave2);
    wave1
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

fn build_stealth_targets(
    ip: IpAddr,
    peer: Profile,
    known: &[SocketAddr],
    dual: bool,
) -> Vec<SocketAddr> {
    let mut ports = vec![peer.anchor];
    if let Mapping::Sequential(delta) = peer.mapping {
        let d = i32::from(delta);
        let mut push_offset = |offset: i32| {
            if ports.len() >= 3 {
                return;
            }
            let p = i32::from(peer.anchor) + offset;
            if (1024..=65535).contains(&p) {
                let port = p as u16;
                if !ports.contains(&port) {
                    ports.push(port);
                }
            }
        };
        if dual {
            push_offset(d * i32::from(peer.count / 2));
        }
        push_offset(d);
        push_offset(2 * d);
    } else if peer.mapping == Mapping::Unknown {
        if let Some(first_known) = known.first().map(SocketAddr::port) {
            if first_known != peer.anchor {
                ports.push(first_known);
            }
        }
    }
    ports
        .into_iter()
        .map(|p| SocketAddr::new(ip, p))
        .collect()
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
        sym_cooldown_fallback: bool,
        firewall_friendly: bool,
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
        let one_sided_stable_irregular = is_one_sided_stable_irregular(local.mapping, peer.mapping);
        let low_ttl_available = super::is_public_ipv4(ip) && super::punch_preopen_ttl().is_some();
        let full_birthday = allow_full_birthday
            && (a == 3 || b == 3)
            && (!firewall_friendly || (one_sided_stable_irregular && low_ttl_available));
        // When local is Irregular and peer is Stable, peer sweeps outbound from peer.anchor.
        // Local's birthday sockets only need to open pinholes on local's own CGNAT with low TTL
        // so zero unsolicited flood packets ever hit peer's perimeter anti-attack firewall.
        let silent_preopen = full_birthday
            && multi
            && !bilateral
            && local.mapping == Mapping::Irregular
            && peer.mapping == Mapping::Stable
            && low_ttl_available;
        if silent_preopen {
            known = vec![addr(peer.anchor)];
        }
        let dual = a == 1 && b == 1;
        let mut stealth_targets = build_stealth_targets(ip, peer, &known, dual);
        let raw_predicted = predicted_ports(peer, dual);

        let (known, predicted, spread, stealth_ms, predict_ms, birthday_ms) = if sym_cooldown_fallback
        {
            // During symmetric breaker cooldown, probe only <= 4 direct anchor candidates
            // instead of spraying a ±32 mini-birthday that would cascade-trip fw_breaker.
            let anchor_targets = build_cooldown_anchor_targets(ip, peer, targets);
            stealth_targets = anchor_targets.clone();
            (anchor_targets, Vec::new(), Vec::new(), 500, 0, u64::MAX)
        } else if firewall_friendly {
            // Hard anti-scan ceiling: never touch more than FIREWALL_MAX_PORTS (8) distinct
            // destination ports across all stages combined, except for the silent one-sided
            // birthday sweep where Irregular opens local CGNAT holes with low TTL.
            let mut bounded_ports: Vec<u16> = stealth_targets.iter().map(SocketAddr::port).collect();
            let mut push_bounded = |p: u16, cap: usize| {
                if bounded_ports.len() < cap && !bounded_ports.contains(&p) {
                    bounded_ports.push(p);
                }
            };
            for &p in &raw_predicted {
                push_bounded(p, FIREWALL_MAX_PORTS.min(6));
            }
            for target in &known {
                push_bounded(target.port(), FIREWALL_MAX_PORTS);
            }
            for &p in &raw_predicted {
                push_bounded(p, FIREWALL_MAX_PORTS);
            }
            let bounded_known: Vec<SocketAddr> = bounded_ports.iter().copied().map(addr).collect();
            let bounded_predicted: Vec<SocketAddr> = raw_predicted
                .into_iter()
                .filter(|p| bounded_ports.contains(p))
                .map(addr)
                .collect();
            if full_birthday && one_sided_stable_irregular {
                let stealth_ms = 240;
                let (spread, birthday_ms) = if silent_preopen {
                    (Vec::new(), stealth_ms)
                } else {
                    (
                        build_irregular_birthday_ports(ip, peer, targets),
                        stealth_ms + 310,
                    )
                };
                (
                    bounded_known,
                    bounded_predicted,
                    spread,
                    stealth_ms,
                    0,
                    birthday_ms,
                )
            } else {
                let stealth_ms = 600;
                let predict_ms = if a == 1 || b == 1 { stealth_ms } else { 0 };
                (
                    bounded_known,
                    bounded_predicted,
                    Vec::new(),
                    stealth_ms,
                    predict_ms,
                    u64::MAX,
                )
            }
        } else {
            let predicted: Vec<SocketAddr> = raw_predicted.into_iter().map(addr).collect();
            let mut spread = Vec::new();
            let mut rng = rand::thread_rng();
            let stealth_ms = if a == 0 && b == 0 {
                360
            } else if a == 1 || b == 1 {
                280
            } else if a == 3 || b == 3 {
                240
            } else {
                300
            };
            let predict_ms = if a == 1 || b == 1 {
                stealth_ms + 120
            } else {
                0
            };
            let birthday_ms = if full_birthday {
                if silent_preopen {
                    // Skip multi-port Direct probing against a Stable peer and immediately open
                    // low-TTL local CGNAT pinholes after the brief Stealth check.
                    stealth_ms
                } else {
                    if peer.mapping == Mapping::Irregular {
                        spread = build_irregular_birthday_ports(ip, peer, targets);
                    } else {
                        let first = peer.anchor.saturating_sub(64).max(1024);
                        let last = peer.anchor.saturating_add(64);
                        let mut window: Vec<u16> = (first..=last).collect();
                        window.shuffle(&mut rng);
                        spread.extend(window.into_iter().take(96).map(addr));
                    }
                    stealth_ms + 180 + if multi || bilateral { 0 } else { 130 }
                }
            } else if a == 0 && b == 0 {
                // Two Stable NATs never benefit from blind random port spraying.
                u64::MAX
            } else {
                // Keep non-birthday fallback tightly bounded around anchor (±32, max 64 ports)
                // instead of spraying hundreds of ports across ±256.
                let first = peer.anchor.saturating_sub(32).max(1024);
                let last = peer.anchor.saturating_add(32);
                let mut window: Vec<u16> = (first..=last).collect();
                window.shuffle(&mut rng);
                spread.extend(window.into_iter().take(64).map(addr));
                let base = if dual {
                    1250
                } else if predict_ms > 0 {
                    850
                } else {
                    500
                };
                stealth_ms + base + if multi || bilateral { 0 } else { 130 }
            };
            (known, predicted, spread, stealth_ms, predict_ms, birthday_ms)
        };

        Self {
            local,
            peer,
            stealth_targets,
            known,
            predicted,
            spread,
            multi,
            bilateral,
            full_birthday,
            silent_preopen,
            sym_cooldown_fallback,
            firewall_friendly,
            stealth_ms,
            predict_ms,
            birthday_ms,
        }
    }

    fn stage(&self, ms: u64) -> Strategy {
        if ms < self.stealth_ms {
            Strategy::Stealth
        } else if ms >= self.birthday_ms {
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
            Strategy::Stealth => (0, self.stealth_targets[seq % self.stealth_targets.len()]),
            Strategy::Direct => (index, known),
            Strategy::DualPredict => {
                let target = if self.predicted.is_empty() {
                    known
                } else {
                    self.predicted[round % self.predicted.len()]
                };
                (index, target)
            }
            Strategy::Predict if !self.predicted.is_empty() => {
                (0, self.predicted[seq % self.predicted.len()])
            }
            Strategy::Predict => (index, self.known[0]),
            Strategy::Birthday if self.spread.is_empty() => (index, known),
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

    fn pacing(&self, stage: Strategy) -> (usize, Duration) {
        if stage == Strategy::Birthday && self.silent_preopen {
            // Low-TTL pre-open never reaches the peer WAN; open up to 384 local CGNAT
            // pinholes within ~760ms so the Stable peer's coarse-to-fine sweep hits quickly.
            return (10, Duration::from_millis(20));
        }
        if stage == Strategy::Birthday && self.full_birthday {
            // ~77 PPS with a 120ms breathing pause every 60 probes (enforced in run())
            // so home ONT/CGNAT UDP conntrack tables never evict return replies.
            return (2, Duration::from_millis(26));
        }
        if self.sym_cooldown_fallback {
            return (1, Duration::from_millis(120));
        }
        if self.firewall_friendly {
            match stage {
                Strategy::Stealth => (1, Duration::from_millis(150)),
                _ => (1, Duration::from_millis(90)),
            }
        } else {
            match stage {
                Strategy::Stealth => (1, Duration::from_millis(110)),
                Strategy::Direct | Strategy::Predict | Strategy::DualPredict => {
                    (2, Duration::from_millis(25))
                }
                Strategy::Birthday => (2, Duration::from_millis(30)),
            }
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

/// Returns `true` when the send failed with an active firewall/route rejection error.
async fn send(socket: &UdpSocket, addr: SocketAddr, data: &Frame, sent: &mut u32, cap: u32) -> bool {
    if *sent < cap {
        *sent += 1;
        if let Err(err) = socket.send_to(data, addr).await {
            log::trace!("IPv4 candidate send: {err}");
            return super::is_hard_firewall_error(&err);
        }
    }
    false
}

struct HitConfirm {
    socket_idx: usize,
    addr: SocketAddr,
    remaining: u8,
    next_at: Instant,
    send_ping: bool,
}

fn schedule_hit_confirm(
    hit_confirms: &mut Vec<HitConfirm>,
    socket_idx: usize,
    addr: SocketAddr,
    send_ping: bool,
    now: Instant,
) {
    if let Some(existing) = hit_confirms
        .iter_mut()
        .find(|h| h.socket_idx == socket_idx && h.addr == addr)
    {
        if send_ping {
            existing.send_ping = true;
        }
        return;
    }
    if hit_confirms.len() >= 8 {
        return;
    }
    hit_confirms.push(HitConfirm {
        socket_idx,
        addr,
        remaining: HIT_CONFIRM_RETRIES,
        next_at: now + Duration::from_millis(HIT_CONFIRM_INTERVAL_MS),
        send_ping,
    });
}

async fn run(
    initial_sockets: &[Arc<UdpSocket>],
    plan: &Plan,
    frames: Frames,
    listen: bool,
    max_time: Duration,
    stats: &mut MultiportPunchStats,
    outcome: &mut RunOutcome,
) -> ResultType<MultiportPunchWinner> {
    let start = Instant::now();
    let deadline = start + max_time;
    let quiet_default = if plan.sym_cooldown_fallback {
        if listen { 2500 } else { 1800 }
    } else if plan.full_birthday {
        if listen { 9800 } else { 9000 }
    } else if plan.firewall_friendly {
        if plan.bilateral {
            if listen { 2000 } else { 1100 }
        } else if listen {
            3500
        } else {
            2200
        }
    } else if listen {
        5000
    } else {
        3500
    };
    let quiet_until = start + super::punch_early_abort_duration(quiet_default, max_time);
    let cap = if plan.sym_cooldown_fallback {
        super::multiport_punch_max_probes(24).min(32)
    } else if plan.silent_preopen {
        super::multiport_punch_max_probes((SILENT_BIRTHDAY_SOCKETS as u32) + 96).min(640)
    } else if plan.full_birthday {
        super::multiport_punch_max_probes(600).min(720)
    } else if plan.firewall_friendly {
        super::multiport_punch_max_probes(FIREWALL_MAX_PROBES).min(48)
    } else {
        super::multiport_punch_max_probes(600).min(1200)
    };
    let probe_cap = if plan.sym_cooldown_fallback {
        cap.saturating_sub(8)
    } else if plan.silent_preopen {
        cap.saturating_sub(48)
    } else if plan.firewall_friendly && !plan.full_birthday {
        cap.saturating_sub(8)
    } else {
        cap.saturating_sub(if plan.full_birthday { 64 } else { (cap / 8).min(60) })
    };
    let mut sockets: Vec<Arc<UdpSocket>> =
        if (plan.firewall_friendly && !plan.silent_preopen) || plan.sym_cooldown_fallback {
            initial_sockets
                .iter()
                .take(FIREWALL_MAX_SOCKETS)
                .cloned()
                .collect()
        } else {
            initial_sockets.to_vec()
        };
    let initial_len = sockets.len();
    let mut reads = FuturesUnordered::new();
    for (i, socket) in sockets.iter().enumerate() {
        reads.push(receive(i, socket.clone()));
    }
    let peer_ip = plan.known[0].ip();
    let use_preopen = super::is_public_ipv4(peer_ip) && super::punch_preopen_ttl().is_some();
    let mut preopened_sockets = vec![false; initial_len];
    let mut distinct_ports = HashSet::<u16>::with_capacity(if plan.firewall_friendly {
        FIREWALL_MAX_PORTS
    } else if plan.full_birthday {
        MAX_BIRTHDAY_TARGET_PORTS
    } else {
        32
    });
    let mut hard_rejects = 0u32;
    let hard_reject_limit = if plan.firewall_friendly { 2 } else { 3 };

    let mut stage = Strategy::Stealth;
    let mut seq = 0usize;
    let mut confirmed = vec![None; sockets.len()];
    let mut nomination: Option<(usize, SocketAddr, Instant)> = None;
    let mut next_confirm = start;
    let mut hit_confirms: Vec<HitConfirm> = Vec::new();
    let mut sweep_stopped = false;
    let mut birthday_sweep_sent = 0u32;
    let mut birthday_expanded = false;
    let mut silent_opened = 0usize;
    log::info!(
        "IPv4 UDP v1 plan: local={:?}(anchor={}), peer={:?}(anchor={}), listener={listen}, ff={}, multi={}, bilateral={}, full_birthday={}, silent_preopen={}, cooldown_fb={}, spread={}, stealth_ms={}, predict_ms={}, birthday_ms={}",
        plan.local.mapping,
        plan.local.anchor,
        plan.peer.mapping,
        plan.peer.anchor,
        plan.firewall_friendly,
        plan.multi,
        plan.bilateral,
        plan.full_birthday,
        plan.silent_preopen,
        plan.sym_cooldown_fallback,
        plan.spread.len(),
        plan.stealth_ms,
        plan.predict_ms,
        plan.birthday_ms,
    );

    // Pre-open local NAT/firewall on socket 0 with a short TTL before normal probes leave,
    // avoiding unsolicited packets slamming the peer's perimeter firewall while PunchHoleSent
    // is still in flight via the rendezvous server.
    let mut next_send_at = if use_preopen {
        let primary = plan.stealth_targets[0];
        if super::send_low_ttl_preopen(&sockets[0], primary, &frames.ping).await {
            preopened_sockets[0] = true;
            stats.probes_sent += 1;
            distinct_ports.insert(primary.port());
            start + Duration::from_millis(if listen { 55 } else { 30 })
        } else {
            start
        }
    } else {
        start
    };

    let mut coverage = 0usize;
    loop {
        let mut wake_at = deadline;
        if nomination.is_some() {
            wake_at = wake_at.min(next_confirm);
        } else {
            if !sweep_stopped {
                wake_at = wake_at.min(next_send_at);
            }
            if let Some(hit_at) = hit_confirms
                .iter()
                .filter(|h| h.remaining > 0)
                .map(|h| h.next_at)
                .min()
            {
                wake_at = wake_at.min(hit_at);
            }
        }
        if stats.probes_seen == 0 {
            wake_at = wake_at.min(quiet_until);
        }
        tokio::select! {
            biased;
            _ = time::sleep_until(deadline) => break,
            _ = time::sleep_until(wake_at) => {
                let now = Instant::now();
                if now >= quiet_until && stats.probes_seen == 0 {
                    break;
                }
                if let Some((i, addr, since)) = nomination {
                    if now.duration_since(since) < Duration::from_millis(800) {
                        if now >= next_confirm {
                            if send(&sockets[i], addr, &frames.confirm, &mut stats.probes_sent, cap).await {
                                hard_rejects += 1;
                            }
                            next_confirm = now + Duration::from_millis(80);
                        }
                        continue;
                    }
                    nomination = None;
                    continue;
                }
                for hit in &mut hit_confirms {
                    if hit.remaining > 0 && now >= hit.next_at {
                        hit.remaining -= 1;
                        hit.next_at = now + Duration::from_millis(HIT_CONFIRM_INTERVAL_MS);
                        let _ = send(&sockets[hit.socket_idx], hit.addr, &frames.pong, &mut stats.probes_sent, cap).await;
                        if hit.send_ping {
                            let _ = send(&sockets[hit.socket_idx], hit.addr, &frames.ping, &mut stats.probes_sent, cap).await;
                        }
                    }
                }
                if sweep_stopped || now < next_send_at {
                    continue;
                }
                let next = plan.stage(now.duration_since(start).as_millis() as u64);
                if stage != next {
                    log::debug!(
                        "IPv4 punch {next:?} after {}ms (listener={listen}, ff={}, {} sent, {} ports, {} replies)",
                        start.elapsed().as_millis(),
                        plan.firewall_friendly,
                        stats.probes_sent,
                        distinct_ports.len(),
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
                        let default_target = if plan.silent_preopen {
                            SILENT_BIRTHDAY_SOCKETS
                        } else {
                            DEFAULT_BIRTHDAY_SOCKETS
                        };
                        let target = super::env_value::<usize>("RUSTDESK_BIRTHDAY_SOCKETS")
                            .unwrap_or(default_target)
                            .clamp(sockets.len(), MAX_BIRTHDAY_SOCKETS);
                        let before = sockets.len();
                        let added = expand_birthday_sockets(&mut sockets, target).await;
                        if added > 0 {
                            confirmed.resize(sockets.len(), None);
                            for (i, socket) in sockets.iter().enumerate().skip(before) {
                                reads.push(receive(i, socket.clone()));
                            }
                            log::info!(
                                "IPv4 UDP v1 birthday sockets expanded: {} -> {} (target={}, silent_preopen={})",
                                before,
                                sockets.len(),
                                target,
                                plan.silent_preopen,
                            );
                        }
                    }
                }
                if stats.probes_sent >= probe_cap {
                    next_send_at = deadline;
                    continue;
                }
                if stage == Strategy::Birthday && plan.silent_preopen {
                    let (batch, interval) = plan.pacing(stage);
                    let addr = plan.known[0];
                    distinct_ports.insert(addr.port());
                    for _ in 0..batch {
                        if silent_opened >= sockets.len() || stats.probes_sent >= probe_cap {
                            break;
                        }
                        let idx = silent_opened;
                        silent_opened += 1;
                        if let Some(ttl) = silent_birthday_ttl(idx) {
                            if super::send_low_ttl_preopen_with_ttl(
                                &sockets[idx],
                                addr,
                                &frames.ping,
                                ttl,
                            )
                            .await
                            {
                                stats.probes_sent += 1;
                            }
                        }
                    }
                    next_send_at = if silent_opened >= sockets.len() || stats.probes_sent >= probe_cap {
                        log::debug!(
                            "IPv4 silent low-TTL pre-open completed: {}/{} sockets armed toward {}",
                            silent_opened,
                            sockets.len(),
                            addr,
                        );
                        deadline
                    } else {
                        Instant::now() + interval
                    };
                    continue;
                }
                let (batch, interval) = plan.pacing(stage);
                let mut aborted = false;
                let mut breathe_pause = false;
                let mut sweep_exhausted = false;
                for n in 0..batch {
                    if stats.probes_sent >= probe_cap {
                        break;
                    }
                    let is_birthday_wave = stage == Strategy::Birthday
                        && plan.full_birthday
                        && !plan.spread.is_empty();
                    if is_birthday_wave && seq >= plan.spread.len() {
                        sweep_exhausted = true;
                        break;
                    }
                    let (i, addr) = if stage == Strategy::Stealth {
                        seq += 1;
                        plan.target(Strategy::Stealth, seq - 1, 1)
                    } else if stage == Strategy::Direct && plan.predict_ms > 0 && !plan.firewall_friendly {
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
                    if distinct_ports.len() < MAX_BIRTHDAY_TARGET_PORTS {
                        distinct_ports.insert(addr.port());
                    }
                    // In firewall-friendly mode, pre-open each secondary socket once with low TTL
                    // before its first normal-TTL probe goes out.
                    if plan.firewall_friendly
                        && use_preopen
                        && i < preopened_sockets.len()
                        && !preopened_sockets[i]
                    {
                        preopened_sockets[i] = true;
                        stats.probes_sent += 1;
                        let _ = super::send_low_ttl_preopen(&sockets[i], addr, &frames.ping).await;
                        continue;
                    }
                    if send(&sockets[i], addr, &frames.ping, &mut stats.probes_sent, probe_cap).await {
                        hard_rejects += 1;
                        if stats.probes_seen == 0 && hard_rejects >= hard_reject_limit {
                            outcome.aborted_by_firewall = true;
                            aborted = true;
                            break;
                        }
                    }
                    if is_birthday_wave {
                        birthday_sweep_sent += 1;
                        if seq >= plan.spread.len() {
                            sweep_exhausted = true;
                            break;
                        }
                        if birthday_sweep_sent % BIRTHDAY_BREATHE_EVERY == 0 {
                            breathe_pause = true;
                            break;
                        }
                    }
                }
                if aborted {
                    log::warn!(
                        "IPv4 punch aborted at {stage:?} after {hard_rejects} firewall rejections ({} sent, {} ports)",
                        stats.probes_sent,
                        distinct_ports.len(),
                    );
                    break;
                }
                next_send_at = if sweep_exhausted || stats.probes_sent >= probe_cap {
                    deadline
                } else if breathe_pause {
                    Instant::now() + Duration::from_millis(BIRTHDAY_BREATHE_MS)
                } else {
                    Instant::now() + interval
                };
            }
            Some((i, result, buf)) = reads.next() => {
                let socket = &sockets[i];
                reads.push(receive(i, socket.clone()));
                let Ok((n, src)) = result else {
                    stats.recv_errors += 1;
                    if let Err(err) = result {
                        if super::is_hard_firewall_error(&err) {
                            hard_rejects += 1;
                        }
                    }
                    if stats.probes_seen == 0
                        && (hard_rejects >= hard_reject_limit || stats.recv_errors >= 24)
                    {
                        outcome.aborted_by_firewall = true;
                        log::warn!(
                            "IPv4 punch aborted at {stage:?} after firewall/ICMP rejections (hard={hard_rejects}, recv_err={})",
                            stats.recv_errors,
                        );
                        break;
                    }
                    continue;
                };
                if src.ip() != peer_ip { continue; }
                if listen && confirmed[i] == Some(src) && n >= std::mem::size_of::<KcpPacketHeader>() {
                    let packet = KcpPacket::from(BytesMut::from(&buf[..n]));
                    if packet.header().is_syn() && !packet.header().is_ack() {
                        outcome.distinct_ports_probed = distinct_ports.len();
                        return Ok((socket.clone(), src, Some(packet.inner())));
                    }
                    continue;
                }
                if n != frames.ping.len() { continue; }
                let data = &buf[..n];
                if memcmp(data, &frames.incoming) {
                    sweep_stopped = true;
                    let _ = send(socket, src, &frames.pong, &mut stats.probes_sent, cap).await;
                    if confirmed[i] != Some(src) {
                        let _ = send(socket, src, &frames.ping, &mut stats.probes_sent, cap).await;
                        if nomination.is_none() {
                            schedule_hit_confirm(&mut hit_confirms, i, src, true, Instant::now());
                        }
                    }
                } else if !listen && memcmp(data, &frames.reply) {
                    sweep_stopped = true;
                    if nomination.is_none() {
                        hit_confirms.clear();
                        nomination = Some((i, src, Instant::now()));
                        let _ = send(socket, src, &frames.confirm, &mut stats.probes_sent, cap).await;
                        next_confirm = Instant::now() + Duration::from_millis(80);
                    }
                } else if listen && memcmp(data, &frames.reply) {
                    sweep_stopped = true;
                    confirmed[i] = Some(src);
                    let _ = send(socket, src, &frames.pong, &mut stats.probes_sent, cap).await;
                    schedule_hit_confirm(&mut hit_confirms, i, src, false, Instant::now());
                } else if listen && memcmp(data, &frames.confirm) {
                    sweep_stopped = true;
                    confirmed[i] = Some(src);
                    for hit in &mut hit_confirms {
                        if hit.socket_idx == i && hit.addr == src {
                            hit.remaining = 0;
                        }
                    }
                    let _ = send(socket, src, &frames.ack, &mut stats.probes_sent, cap).await;
                } else if !listen && memcmp(data, &frames.ack)
                    && nomination.is_some_and(|(index, addr, _)| index == i && addr == src) {
                    outcome.distinct_ports_probed = distinct_ports.len();
                    return Ok((socket.clone(), src, None));
                } else {
                    continue;
                }
                stats.probes_seen += 1;
            }
        }
    }
    outcome.distinct_ports_probed = distinct_ports.len();
    bail!(
        "IPv4 punch timed out at {stage:?} (ff={}), {} sent, {} ports, {} valid replies",
        plan.firewall_friendly,
        stats.probes_sent,
        distinct_ports.len(),
        stats.probes_seen
    )
}
