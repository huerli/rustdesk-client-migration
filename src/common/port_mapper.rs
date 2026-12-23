//! Lightweight gateway UDP port mapper supporting PCP (RFC 6887),
//! NAT-PMP (RFC 6886), and UPnP IGD (WANIPConnection / WANPPPConnection).
//! Used on Cone-side hosts to advertise an open inbound UDP port to peers
//! behind irregular symmetric CGNATs without port spraying.

use hbb_common::{
    config::Config,
    log, rand,
    tokio::{
        self,
        net::UdpSocket,
        time::{self, Duration, Instant},
    },
};
use std::{
    net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4},
    sync::Mutex,
};

const MAPPING_LIFETIME_SECS: u32 = 180;
const GATEWAY_UDP_PORT: u16 = 5351;
const SSDP_ADDR: SocketAddrV4 = SocketAddrV4::new(Ipv4Addr::new(239, 255, 255, 250), 1900);
const PROBE_BUDGET_MS: u64 = 450;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Protocol {
    Pcp,
    NatPmp,
    Upnp,
}

#[derive(Clone)]
enum MappingBackend {
    Pcp {
        gateway: Ipv4Addr,
        local_ip: Ipv4Addr,
        nonce: [u8; 12],
    },
    NatPmp {
        gateway: Ipv4Addr,
    },
    Upnp {
        control_url: String,
        service_type: String,
    },
}

pub(crate) struct PortMappingGuard {
    protocol: Protocol,
    internal_port: u16,
    external_port: u16,
    backend: MappingBackend,
    keep_until_lease_expiry: bool,
}

impl PortMappingGuard {
    pub(crate) fn protocol(&self) -> Protocol {
        self.protocol
    }

    pub(crate) fn external_port(&self) -> u16 {
        self.external_port
    }

    /// Disarm eager deletion once a direct P2P session has been established on this socket;
    /// active UDP traffic keeps the router pinhole alive and the short 180s lease expires cleanly.
    pub(crate) fn keep_for_active_session(&mut self) {
        self.keep_until_lease_expiry = true;
    }
}

impl Drop for PortMappingGuard {
    fn drop(&mut self) {
        if self.keep_until_lease_expiry {
            return;
        }
        let backend = self.backend.clone();
        let internal_port = self.internal_port;
        let external_port = self.external_port;
        if let Ok(handle) = tokio::runtime::Handle::try_current() {
            handle.spawn(async move {
                let _ = time::timeout(
                    Duration::from_millis(600),
                    delete_mapping(backend, internal_port, external_port),
                )
                .await;
            });
        }
    }
}

#[derive(Clone)]
struct CachedUpnp {
    gateway: Ipv4Addr,
    control_url: String,
    service_type: String,
    discovered_at: Instant,
}

lazy_static::lazy_static! {
    static ref UPNP_CACHE: Mutex<Option<CachedUpnp>> = Mutex::new(None);
}

fn enabled() -> bool {
    super::env_value::<u8>("RUSTDESK_PORT_MAPPER") != Some(0) && !Config::is_proxy()
}

fn is_proxy_fake_ip(ip: Ipv4Addr) -> bool {
    let o = ip.octets();
    o[0] == 198 && (o[1] & 0xfe) == 18
}

#[cfg(not(target_os = "ios"))]
async fn default_gateway_v4() -> Option<(Ipv4Addr, Ipv4Addr)> {
    tokio::task::spawn_blocking(|| {
        let extract = |iface: &default_net::Interface| -> Option<(Ipv4Addr, Ipv4Addr)> {
            let gw = iface.gateway.as_ref()?;
            let IpAddr::V4(gw_ip) = gw.ip_addr else {
                return None;
            };
            let local_ip = iface
                .ipv4
                .iter()
                .map(|n| n.addr)
                .find(|ip| !ip.is_unspecified() && !ip.is_loopback() && !is_proxy_fake_ip(*ip))?;
            if gw_ip.is_unspecified() || gw_ip.is_loopback() || is_proxy_fake_ip(gw_ip) {
                return None;
            }
            Some((gw_ip, local_ip))
        };
        if let Ok(iface) = default_net::get_default_interface() {
            if let Some(pair) = extract(&iface) {
                return Some(pair);
            }
        }
        default_net::get_interfaces().iter().find_map(extract)
    })
    .await
    .ok()
    .flatten()
}

#[cfg(target_os = "ios")]
async fn default_gateway_v4() -> Option<(Ipv4Addr, Ipv4Addr)> {
    None
}

pub(crate) async fn map_udp_port(local_port: u16) -> Option<PortMappingGuard> {
    if !enabled() || local_port < 1024 {
        return None;
    }
    let deadline = Instant::now() + Duration::from_millis(PROBE_BUDGET_MS);
    let (gateway, local_ip) = time::timeout_at(deadline, default_gateway_v4())
        .await
        .ok()??;
    if Instant::now() >= deadline {
        return None;
    }

    // Try PCP + NAT-PMP (fast LAN UDP <5ms) concurrently with UPnP IGD.
    let pcp_pmp = try_pcp_or_natpmp(gateway, local_ip, local_port, deadline);
    let upnp = try_upnp(gateway, local_ip, local_port, deadline);
    tokio::pin!(pcp_pmp);
    tokio::pin!(upnp);

    let mut pcp_done = false;
    let mut upnp_done = false;
    loop {
        tokio::select! {
            res = &mut pcp_pmp, if !pcp_done => {
                pcp_done = true;
                if let Some(guard) = res {
                    return Some(guard);
                }
                if upnp_done {
                    return None;
                }
            }
            res = &mut upnp, if !upnp_done => {
                upnp_done = true;
                if let Some(guard) = res {
                    return Some(guard);
                }
                if pcp_done {
                    return None;
                }
            }
            _ = time::sleep_until(deadline) => return None,
        }
    }
}

fn build_pcp_map_request(
    local_ip: Ipv4Addr,
    nonce: [u8; 12],
    internal_port: u16,
    external_port: u16,
    lifetime_secs: u32,
) -> [u8; 60] {
    let mut pkt = [0u8; 60];
    pkt[0] = 2; // PCP version 2
    pkt[1] = 1; // MAP opcode (R=0)
    pkt[4..8].copy_from_slice(&lifetime_secs.to_be_bytes());
    // IPv4-mapped IPv6 client address (::ffff:a.b.c.d)
    pkt[18] = 0xff;
    pkt[19] = 0xff;
    pkt[20..24].copy_from_slice(&local_ip.octets());
    // MAP payload
    pkt[24..36].copy_from_slice(&nonce);
    pkt[36] = 17; // UDP
    pkt[40..42].copy_from_slice(&internal_port.to_be_bytes());
    pkt[42..44].copy_from_slice(&external_port.to_be_bytes());
    // Suggested external IP: ::ffff:0.0.0.0
    pkt[54] = 0xff;
    pkt[55] = 0xff;
    pkt
}

fn parse_pcp_map_response(buf: &[u8], expected_nonce: &[u8; 12]) -> Option<u16> {
    if buf.len() < 60 || buf[0] != 2 || buf[1] != 0x81 || buf[3] != 0 {
        return None;
    }
    if &buf[24..36] != expected_nonce {
        return None;
    }
    let ext_port = u16::from_be_bytes([buf[42], buf[43]]);
    (ext_port >= 1024).then_some(ext_port)
}

fn build_natpmp_map_request(internal_port: u16, external_port: u16, lifetime_secs: u32) -> [u8; 12] {
    let mut pkt = [0u8; 12];
    pkt[0] = 0; // NAT-PMP version 0
    pkt[1] = 1; // Map UDP
    pkt[4..6].copy_from_slice(&internal_port.to_be_bytes());
    pkt[6..8].copy_from_slice(&external_port.to_be_bytes());
    pkt[8..12].copy_from_slice(&lifetime_secs.to_be_bytes());
    pkt
}

fn parse_natpmp_map_response(buf: &[u8], expected_internal: u16) -> Option<u16> {
    if buf.len() < 16 || buf[0] != 0 || buf[1] != 0x81 {
        return None;
    }
    let result_code = u16::from_be_bytes([buf[2], buf[3]]);
    if result_code != 0 {
        return None;
    }
    let int_port = u16::from_be_bytes([buf[8], buf[9]]);
    let ext_port = u16::from_be_bytes([buf[10], buf[11]]);
    if int_port != expected_internal || ext_port < 1024 {
        return None;
    }
    Some(ext_port)
}

async fn try_pcp_or_natpmp(
    gateway: Ipv4Addr,
    local_ip: Ipv4Addr,
    local_port: u16,
    deadline: Instant,
) -> Option<PortMappingGuard> {
    let socket = UdpSocket::bind(SocketAddr::new(IpAddr::V4(local_ip), 0))
        .await
        .ok()?;
    let target = SocketAddr::new(IpAddr::V4(gateway), GATEWAY_UDP_PORT);
    let nonce: [u8; 12] = rand::random();
    let pcp_req =
        build_pcp_map_request(local_ip, nonce, local_port, local_port, MAPPING_LIFETIME_SECS);
    let pmp_req = build_natpmp_map_request(local_port, local_port, MAPPING_LIFETIME_SECS);
    let _ = socket.send_to(&pcp_req, target).await;
    let _ = socket.send_to(&pmp_req, target).await;

    let mut buf = [0u8; 256];
    let pcp_deadline = deadline.min(Instant::now() + Duration::from_millis(180));
    while Instant::now() < pcp_deadline {
        match time::timeout_at(pcp_deadline, socket.recv_from(&mut buf)).await {
            Ok(Ok((n, src))) if src.ip() == IpAddr::V4(gateway) => {
                if let Some(ext_port) = parse_pcp_map_response(&buf[..n], &nonce) {
                    return Some(PortMappingGuard {
                        protocol: Protocol::Pcp,
                        internal_port: local_port,
                        external_port: ext_port,
                        backend: MappingBackend::Pcp {
                            gateway,
                            local_ip,
                            nonce,
                        },
                        keep_until_lease_expiry: false,
                    });
                }
                if let Some(ext_port) = parse_natpmp_map_response(&buf[..n], local_port) {
                    return Some(PortMappingGuard {
                        protocol: Protocol::NatPmp,
                        internal_port: local_port,
                        external_port: ext_port,
                        backend: MappingBackend::NatPmp { gateway },
                        keep_until_lease_expiry: false,
                    });
                }
            }
            Ok(Ok(_)) => continue,
            _ => break,
        }
    }
    None
}

fn cached_upnp(gateway: Ipv4Addr) -> Option<(String, String)> {
    let guard = UPNP_CACHE.lock().ok()?;
    let entry = guard.as_ref()?;
    if entry.gateway == gateway && entry.discovered_at.elapsed() < Duration::from_secs(600) {
        Some((entry.control_url.clone(), entry.service_type.clone()))
    } else {
        None
    }
}

fn store_upnp_cache(gateway: Ipv4Addr, control_url: String, service_type: String) {
    if let Ok(mut guard) = UPNP_CACHE.lock() {
        *guard = Some(CachedUpnp {
            gateway,
            control_url,
            service_type,
            discovered_at: Instant::now(),
        });
    }
}

fn extract_ssdp_location(response: &str) -> Option<String> {
    for line in response.lines() {
        let trimmed = line.trim();
        if trimmed.len() >= 9 && trimmed[..9].eq_ignore_ascii_case("location:") {
            let url = trimmed[9..].trim();
            if url.starts_with("http://") || url.starts_with("https://") {
                return Some(url.to_owned());
            }
        }
    }
    None
}

fn extract_xml_tag<'a>(xml: &'a str, tag: &str) -> Option<&'a str> {
    let open = format!("<{tag}>");
    let close = format!("</{tag}>");
    let start = xml.find(&open)? + open.len();
    let rest = &xml[start..];
    let end = rest.find(&close)?;
    Some(rest[..end].trim())
}

fn parse_upnp_control_url(location_url: &str, xml: &str) -> Option<(String, String)> {
    let service_types = [
        "urn:schemas-upnp-org:service:WANIPConnection:2",
        "urn:schemas-upnp-org:service:WANIPConnection:1",
        "urn:schemas-upnp-org:service:WANPPPConnection:1",
    ];
    for service_block in xml.split("<service>").skip(1) {
        let block = service_block.split("</service>").next().unwrap_or("");
        let Some(stype) = extract_xml_tag(block, "serviceType") else {
            continue;
        };
        if !service_types.iter().any(|wanted| *wanted == stype) {
            continue;
        }
        let Some(ctrl) = extract_xml_tag(block, "controlURL") else {
            continue;
        };
        let resolved = resolve_http_url(location_url, ctrl)?;
        return Some((resolved, stype.to_owned()));
    }
    None
}

fn resolve_http_url(base: &str, relative: &str) -> Option<String> {
    if relative.starts_with("http://") || relative.starts_with("https://") {
        return Some(relative.to_owned());
    }
    let scheme_end = base.find("://")? + 3;
    let authority_end = base[scheme_end..]
        .find('/')
        .map(|i| scheme_end + i)
        .unwrap_or(base.len());
    let origin = &base[..authority_end];
    if relative.starts_with('/') {
        Some(format!("{origin}{relative}"))
    } else {
        Some(format!("{origin}/{relative}"))
    }
}

async fn discover_upnp(gateway: Ipv4Addr, local_ip: Ipv4Addr, deadline: Instant) -> Option<(String, String)> {
    if let Some(cached) = cached_upnp(gateway) {
        return Some(cached);
    }
    let socket = UdpSocket::bind(SocketAddr::new(IpAddr::V4(local_ip), 0))
        .await
        .ok()?;
    let targets = [
        "urn:schemas-upnp-org:service:WANIPConnection:2",
        "urn:schemas-upnp-org:service:WANIPConnection:1",
        "urn:schemas-upnp-org:service:WANPPPConnection:1",
    ];
    for st in targets {
        let req = format!(
            "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: {st}\r\n\r\n"
        );
        let _ = socket.send_to(req.as_bytes(), SocketAddr::V4(SSDP_ADDR)).await;
    }

    let mut location = None;
    let mut buf = [0u8; 2048];
    let ssdp_deadline = deadline.min(Instant::now() + Duration::from_millis(200));
    while Instant::now() < ssdp_deadline {
        match time::timeout_at(ssdp_deadline, socket.recv_from(&mut buf)).await {
            Ok(Ok((n, src))) => {
                if let Ok(text) = std::str::from_utf8(&buf[..n]) {
                    if let Some(url) = extract_ssdp_location(text) {
                        // Prefer description served by the default gateway itself.
                        if src.ip() == IpAddr::V4(gateway) {
                            location = Some(url);
                            break;
                        }
                        if location.is_none() {
                            location = Some(url);
                        }
                    }
                }
            }
            _ => break,
        }
    }
    let location = location?;
    let remaining = deadline.saturating_duration_since(Instant::now());
    if remaining < Duration::from_millis(30) {
        return None;
    }
    let client = reqwest::Client::builder()
        .no_proxy()
        .timeout(remaining)
        .build()
        .ok()?;
    let xml = client.get(&location).send().await.ok()?.text().await.ok()?;
    let (control_url, service_type) = parse_upnp_control_url(&location, &xml)?;
    store_upnp_cache(gateway, control_url.clone(), service_type.clone());
    Some((control_url, service_type))
}

async fn try_upnp(
    gateway: Ipv4Addr,
    local_ip: Ipv4Addr,
    local_port: u16,
    deadline: Instant,
) -> Option<PortMappingGuard> {
    let (control_url, service_type) = discover_upnp(gateway, local_ip, deadline).await?;
    let remaining = deadline.saturating_duration_since(Instant::now());
    if remaining < Duration::from_millis(30) {
        return None;
    }
    let body = format!(
        "<?xml version=\"1.0\"?>\
         <s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">\
         <s:Body><u:AddPortMapping xmlns:u=\"{service_type}\">\
         <NewRemoteHost></NewRemoteHost>\
         <NewExternalPort>{local_port}</NewExternalPort>\
         <NewProtocol>UDP</NewProtocol>\
         <NewInternalPort>{local_port}</NewInternalPort>\
         <NewInternalClient>{local_ip}</NewInternalClient>\
         <NewEnabled>1</NewEnabled>\
         <NewPortMappingDescription>RustDesk</NewPortMappingDescription>\
         <NewLeaseDuration>{MAPPING_LIFETIME_SECS}</NewLeaseDuration>\
         </u:AddPortMapping></s:Body></s:Envelope>"
    );
    let client = reqwest::Client::builder()
        .no_proxy()
        .timeout(remaining)
        .build()
        .ok()?;
    let resp = client
        .post(&control_url)
        .header("Content-Type", "text/xml; charset=\"utf-8\"")
        .header("SOAPACTION", format!("\"{service_type}#AddPortMapping\""))
        .body(body)
        .send()
        .await
        .ok()?;
    if !resp.status().is_success() {
        log::debug!("UPnP AddPortMapping failed with HTTP {}", resp.status());
        return None;
    }
    Some(PortMappingGuard {
        protocol: Protocol::Upnp,
        internal_port: local_port,
        external_port: local_port,
        backend: MappingBackend::Upnp {
            control_url,
            service_type,
        },
        keep_until_lease_expiry: false,
    })
}

async fn delete_mapping(backend: MappingBackend, internal_port: u16, external_port: u16) {
    match backend {
        MappingBackend::Pcp {
            gateway,
            local_ip,
            nonce,
        } => {
            if let Ok(socket) = UdpSocket::bind(SocketAddr::new(IpAddr::V4(local_ip), 0)).await {
                let pkt = build_pcp_map_request(local_ip, nonce, internal_port, external_port, 0);
                let _ = socket
                    .send_to(&pkt, SocketAddr::new(IpAddr::V4(gateway), GATEWAY_UDP_PORT))
                    .await;
            }
        }
        MappingBackend::NatPmp { gateway } => {
            if let Ok(socket) = UdpSocket::bind("0.0.0.0:0").await {
                let pkt = build_natpmp_map_request(internal_port, external_port, 0);
                let _ = socket
                    .send_to(&pkt, SocketAddr::new(IpAddr::V4(gateway), GATEWAY_UDP_PORT))
                    .await;
            }
        }
        MappingBackend::Upnp {
            control_url,
            service_type,
        } => {
            let body = format!(
                "<?xml version=\"1.0\"?>\
                 <s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\">\
                 <s:Body><u:DeletePortMapping xmlns:u=\"{service_type}\">\
                 <NewRemoteHost></NewRemoteHost>\
                 <NewExternalPort>{external_port}</NewExternalPort>\
                 <NewProtocol>UDP</NewProtocol>\
                 </u:DeletePortMapping></s:Body></s:Envelope>"
            );
            if let Ok(client) = reqwest::Client::builder()
                .no_proxy()
                .timeout(Duration::from_millis(500))
                .build()
            {
                let _ = client
                    .post(&control_url)
                    .header("Content-Type", "text/xml; charset=\"utf-8\"")
                    .header("SOAPACTION", format!("\"{service_type}#DeletePortMapping\""))
                    .body(body)
                    .send()
                    .await;
            }
        }
    }
}
