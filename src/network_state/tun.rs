//! Per-socket routing for Clash/Mihomo. Never modify system routes or proxy profiles.
mod verge;

use base::config::keys::OPTION_ENABLE_TUN_BYPASS as OPTION;
use default_net::Interface;
use hbb_common::{
    config::{self, Config},
    log,
    socket_client::{is_fake_proxy_ip, set_direct_socket_policy, DirectSocketPolicy},
};
use std::{
    net::{IpAddr, SocketAddr},
    sync::{
        atomic::{AtomicBool, Ordering},
        OnceLock, RwLock,
    },
    time::Duration,
};

#[cfg(any(target_os = "linux", target_os = "macos"))]
use std::os::fd::AsRawFd as SocketHandle;
#[cfg(windows)]
use std::os::windows::io::AsRawSocket as SocketHandle;

static STATE: OnceLock<RwLock<State>> = OnceLock::new();
static LOGGED_INITIAL: AtomicBool = AtomicBool::new(false);

#[derive(Clone, Default, PartialEq)]
struct Routes {
    v4: Option<os::Device>,
    v6: Option<os::Device>,
    tunnel_ips: Vec<IpAddr>,
    physical: Vec<(IpAddr, os::Device)>,
}

#[derive(Clone, Default, PartialEq)]
struct State {
    routes: Routes,
    bypass_option: bool,
}

fn is_proxy_tun_name(s: &str) -> bool {
    let name = s.trim().to_ascii_lowercase();
    name.contains("mihomo")
        || name.contains("clash")
        || name == "meta"
        || name.starts_with("meta ")
        || name.starts_with("meta-")
        || name.starts_with("meta_")
        || name.contains("sing-box")
        || name.starts_with("singtun")
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
fn interface_has_proxy_ip(interface: &Interface) -> bool {
    interface
        .ipv4
        .iter()
        .any(|net| is_fake_proxy_ip(IpAddr::V4(net.addr)))
        || interface
            .ipv6
            .iter()
            .any(|net| is_fake_proxy_ip(IpAddr::V6(net.addr)))
}

#[cfg(target_os = "linux")]
fn is_tun_interface(interface: &Interface) -> bool {
    interface.is_tun() || os::is_tun_sysfs(&interface.name)
}

#[cfg(target_os = "macos")]
fn is_tun_interface(interface: &Interface) -> bool {
    interface.is_tun()
}

#[cfg(target_os = "linux")]
fn proxy_tun(interface: &Interface) -> bool {
    interface.is_up()
        && !interface.is_loopback()
        && ([
            Some(interface.name.as_str()),
            interface.friendly_name.as_deref(),
            interface.description.as_deref(),
        ]
        .into_iter()
        .flatten()
        .any(is_proxy_tun_name)
            || (is_tun_interface(interface) && interface_has_proxy_ip(interface)))
}

#[cfg(target_os = "macos")]
fn proxy_tun(interface: &Interface) -> bool {
    interface.is_tun()
        && ((interface.name.starts_with("utun") && interface_has_proxy_ip(interface))
            || [
                Some(interface.name.as_str()),
                interface.friendly_name.as_deref(),
                interface.description.as_deref(),
            ]
            .into_iter()
            .flatten()
            .any(is_proxy_tun_name))
}

impl Routes {
    #[cfg(any(target_os = "linux", target_os = "macos"))]
    fn addresses(interfaces: &[Interface]) -> Self {
        let mut routes = Self::default();
        let custom = if interfaces.iter().any(proxy_tun) {
            None
        } else if interfaces
            .iter()
            .any(|i| i.is_up() && !i.is_loopback() && is_tun_interface(i))
        {
            verge::device()
        } else {
            return routes;
        };
        for interface in interfaces.iter().filter(|i| i.is_up() && !i.is_loopback()) {
            let ips = interface
                .ipv4
                .iter()
                .map(|n| IpAddr::V4(n.addr))
                .chain(interface.ipv6.iter().map(|n| IpAddr::V6(n.addr)));
            if proxy_tun(interface)
                || (is_tun_interface(interface)
                    && custom
                        .as_deref()
                        .is_some_and(|name| name.eq_ignore_ascii_case(&interface.name)))
            {
                routes.tunnel_ips.extend(ips);
            } else if let Some(device) = os::physical_device(interface) {
                routes.physical.extend(ips.map(|ip| (ip, device.clone())));
            }
        }
        routes
    }

    fn detect(interfaces: &[Interface]) -> Self {
        #[cfg(windows)]
        let mut routes = os::addresses(interfaces);
        #[cfg(any(target_os = "linux", target_os = "macos"))]
        let mut routes = Self::addresses(interfaces);
        if routes.tunnel_ips.is_empty() {
            return Self::default();
        }
        #[cfg(target_os = "macos")]
        let (v4, v6) = (
            os::default_device(true, interfaces),
            os::default_device(false, interfaces),
        );
        #[cfg(not(target_os = "macos"))]
        let (v4, v6) = (os::default_device(true), os::default_device(false));
        routes.v4 = v4;
        routes.v6 = v6;
        routes
    }

    fn device(&self, ip: IpAddr) -> Option<&os::Device> {
        if ip.is_ipv4() {
            self.v4.as_ref()
        } else {
            self.v6.as_ref()
        }
    }
}

impl State {
    fn detect(interfaces: &[Interface]) -> Self {
        let bypass_option =
            !Config::is_proxy() && config::option2bool(OPTION, &Config::get_option(OPTION));
        let routes = Routes::detect(interfaces);
        Self {
            routes,
            bypass_option,
        }
    }

    fn is_active(&self) -> bool {
        self.bypass_option && !self.routes.tunnel_ips.is_empty()
    }
}

fn log_state(next: &State) {
    if next.is_active() {
        if next.routes.v4.is_none() && next.routes.v6.is_none() {
            log::warn!(
                "Proxy TUN detected ({:?}), but no physical default route was found; falling back to system routing",
                next.routes.tunnel_ips
            );
        } else {
            log::info!(
                "Proxy TUN bypass active: IPv4 {:?}, IPv6 {:?}, tunnel IPs {:?}",
                next.routes.v4,
                next.routes.v6,
                next.routes.tunnel_ips
            );
        }
    } else {
        log::info!("Proxy TUN bypass inactive");
    }
}

fn state() -> &'static RwLock<State> {
    // An outgoing connection may start before the monitor's first sample.
    STATE.get_or_init(|| {
        #[cfg(windows)]
        let interfaces = [];
        #[cfg(any(target_os = "linux", target_os = "macos"))]
        let interfaces = default_net::get_interfaces();
        RwLock::new(State::detect(&interfaces))
    })
}

pub(super) fn refresh(interfaces: &[Interface]) -> bool {
    let next = State::detect(interfaces);
    let mut initialized_here = false;
    let lock = STATE.get_or_init(|| {
        initialized_here = true;
        RwLock::new(next.clone())
    });
    if initialized_here {
        if next.is_active() {
            LOGGED_INITIAL.store(true, Ordering::Relaxed);
            log_state(&next);
        }
        return false;
    }
    let mut current = lock.write().unwrap();
    if *current == next {
        if next.is_active() && !LOGGED_INITIAL.swap(true, Ordering::Relaxed) {
            log_state(&next);
        }
        return false;
    }
    let effective_changed = current.is_active() != next.is_active()
        || (next.is_active()
            && (current.routes.v4 != next.routes.v4
                || current.routes.v6 != next.routes.v6
                || current.routes.tunnel_ips != next.routes.tunnel_ips));
    if effective_changed || current.routes != next.routes {
        LOGGED_INITIAL.store(true, Ordering::Relaxed);
        log_state(&next);
    }
    *current = next;
    effective_changed
}

fn active() -> bool {
    state().read().unwrap().is_active()
}

fn apply(socket: &impl SocketHandle, ip: IpAddr, device: Option<&os::Device>) {
    if let Some(device) = device {
        if let Err(error) = os::bind(socket, device, ip.is_ipv4()) {
            hbb_common::throttled_log!(
                Duration::from_secs(60),
                warn,
                "Cannot select TUN bypass interface {:?}, using system routing: {}",
                device,
                error
            );
        }
    }
}

// An ICE host candidate or accepted connection already has a source address. Binding
// that address alone does not constrain the outgoing interface under policy routing.
fn apply_local(socket: &impl SocketHandle, local: SocketAddr) {
    let ip = local.ip().to_canonical();
    let current = state().read().unwrap();
    let device = if ip.is_unspecified() {
        current.routes.device(ip)
    } else {
        current
            .routes
            .physical
            .iter()
            .find(|(addr, _)| *addr == ip)
            .map(|(_, dev)| dev)
    };
    apply(socket, ip, device);
}

fn public_peer(ip: IpAddr) -> bool {
    if is_fake_proxy_ip(ip) {
        return false;
    }
    // Leave LAN, overlay networks, and proxy DNS placeholders to the system.
    let local = match ip {
        IpAddr::V4(v) => {
            v.is_private()
                || v.is_link_local()
                || matches!(v.octets(), [100, 64..=127, _, _])
        }
        IpAddr::V6(v) => v.segments()[0] & 0xfe00 == 0xfc00 || v.is_unicast_link_local(),
    };
    !local && !ip.is_loopback() && !ip.is_unspecified()
}

pub(crate) fn configure_accepted(stream: &hbb_common::tokio::net::TcpStream, peer: SocketAddr) {
    if public_peer(peer.ip().to_canonical()) && active() {
        if let Ok(local) = stream.local_addr() {
            apply_local(stream, local);
        }
    }
}

pub(super) fn install() {
    let _ = state();
    set_direct_socket_policy(DirectSocketPolicy {
        active,
        tcp: |socket, target| {
            let ip = target.ip().to_canonical();
            if public_peer(ip) {
                apply(socket, ip, state().read().unwrap().routes.device(ip));
            }
        },
        udp: |socket| {
            if let Ok(local) = socket.local_addr() {
                apply_local(socket, local);
            }
        },
        allow_ice_ip: |ip| {
            !is_fake_proxy_ip(ip) && !state().read().unwrap().routes.tunnel_ips.contains(&ip)
        },
    });
}

#[cfg(windows)]
mod os {
    use super::{Routes, SocketHandle};
    use std::{io, net::IpAddr, ptr, slice, sync::OnceLock};
    use windows::Win32::{
        NetworkManagement::IpHelper::{
            FreeMibTable, GetIfEntry2, GetIpForwardTable2, GetIpInterfaceEntry,
            GetUnicastIpAddressTable, IF_TYPE_PROP_VIRTUAL, IF_TYPE_TUNNEL, MIB_IF_ROW2,
            MIB_IPINTERFACE_ROW,
        },
        Networking::WinSock::{
            setsockopt, WSAGetLastError, AF_INET, AF_INET6, AF_UNSPEC, IPPROTO_IP, IPPROTO_IPV6,
            IPV6_UNICAST_IF, IP_UNICAST_IF, SOCKET, SOCKET_ERROR,
        },
    };

    pub(super) type Device = u32;

    // default-net skips IF_TYPE_PROP_VIRTUAL (53), used by Mihomo's Windows tunnel.
    pub(super) fn addresses(_: &[super::Interface]) -> Routes {
        let mut table = ptr::null_mut();
        let mut routes = Routes::default();
        let custom = OnceLock::new();
        unsafe {
            if GetUnicastIpAddressTable(AF_UNSPEC, &mut table).is_err() {
                return routes;
            }
            let rows = slice::from_raw_parts((*table).Table.as_ptr(), (*table).NumEntries as usize);
            let mut entries = Vec::with_capacity(rows.len());
            let mut tunnel_indices = std::collections::BTreeSet::new();
            for row in rows {
                let mut adapter = MIB_IF_ROW2 {
                    InterfaceIndex: row.InterfaceIndex,
                    ..Default::default()
                };
                if GetIfEntry2(&mut adapter).is_err() || adapter.OperStatus.0 != 1 {
                    continue;
                }
                let ip = match row.Address.si_family {
                    AF_INET => IpAddr::from(row.Address.Ipv4.sin_addr.S_un.S_addr.to_ne_bytes()),
                    AF_INET6 => IpAddr::from(row.Address.Ipv6.sin6_addr.u.Byte),
                    _ => continue,
                };
                if adapter.InterfaceAndOperStatusFlags._bitfield & 1 != 0 {
                    routes.physical.push((ip, row.InterfaceIndex));
                    continue;
                }
                let alias = String::from_utf16_lossy(&adapter.Alias);
                let alias = alias.trim_end_matches('\0');
                let desc = String::from_utf16_lossy(&adapter.Description);
                let desc = desc.trim_end_matches('\0');
                let is_virtual = matches!(adapter.Type, IF_TYPE_PROP_VIRTUAL | IF_TYPE_TUNNEL);
                if [alias, desc].into_iter().any(super::is_proxy_tun_name)
                    || (is_virtual
                        && (super::is_fake_proxy_ip(ip)
                            || custom
                                .get_or_init(super::verge::device)
                                .as_deref()
                                .is_some_and(|name| name.eq_ignore_ascii_case(alias))))
                {
                    tunnel_indices.insert(row.InterfaceIndex);
                }
                entries.push((row.InterfaceIndex, ip));
            }
            FreeMibTable(table.cast());
            for (idx, ip) in entries {
                if tunnel_indices.contains(&idx) {
                    routes.tunnel_ips.push(ip);
                }
            }
        }
        routes
    }

    pub(super) fn default_device(v4: bool) -> Option<Device> {
        let family = if v4 { AF_INET } else { AF_INET6 };
        let mut table = ptr::null_mut();
        // The OS owns the contiguous table until FreeMibTable. Only copy the selected index.
        unsafe {
            GetIpForwardTable2(family, &mut table).ok().ok()?;
            let rows = slice::from_raw_parts((*table).Table.as_ptr(), (*table).NumEntries as usize);
            let best = rows
                .iter()
                .filter(|r| r.DestinationPrefix.PrefixLength == 0 && r.ValidLifetime != 0)
                .filter_map(|route| {
                    let index = route.InterfaceIndex;
                    let mut adapter = MIB_IF_ROW2 {
                        InterfaceIndex: index,
                        ..Default::default()
                    };
                    GetIfEntry2(&mut adapter).ok().ok()?;
                    // HardwareInterface is bit 0. Virtual adapters can report Ethernet types.
                    if adapter.InterfaceAndOperStatusFlags._bitfield & 1 == 0 {
                        return None;
                    }
                    let mut ip = MIB_IPINTERFACE_ROW {
                        Family: family,
                        InterfaceIndex: index,
                        ..Default::default()
                    };
                    GetIpInterfaceEntry(&mut ip).ok().ok()?;
                    ip.Connected
                        .then_some((route.Metric.saturating_add(ip.Metric), index))
                })
                .min();
            FreeMibTable(table.cast());
            best.map(|(_, index)| index)
        }
    }

    pub(super) fn bind(socket: &impl SocketHandle, index: &Device, v4: bool) -> io::Result<()> {
        // Winsock expects the v4 index in network byte order, but the v6 index in host order.
        let (level, option, value) = if v4 {
            (IPPROTO_IP, IP_UNICAST_IF, index.to_be_bytes())
        } else {
            (IPPROTO_IPV6, IPV6_UNICAST_IF, index.to_ne_bytes())
        };
        unsafe {
            if setsockopt(
                SOCKET(socket.as_raw_socket() as usize),
                level.0,
                option,
                Some(&value),
            ) == SOCKET_ERROR
            {
                return Err(io::Error::from_raw_os_error(WSAGetLastError().0));
            }
        }
        Ok(())
    }
}

#[cfg(target_os = "linux")]
mod os {
    use super::SocketHandle;
    use hbb_common::libc;
    use std::{ffi::CString, fs, io, path::Path};

    pub(super) type Device = CString;

    pub(super) fn is_tun_sysfs(name: &str) -> bool {
        Path::new("/sys/class/net")
            .join(name)
            .join("tun_flags")
            .exists()
    }

    fn uplink_tier(name: &str) -> Option<u8> {
        let net = Path::new("/sys/class/net").join(name);
        if net.join("tun_flags").exists() {
            return None;
        }
        let has_carrier = fs::read_to_string(net.join("carrier"))
            .ok()
            .and_then(|s| s.trim().parse::<u8>().ok())
            != Some(0);
        if !has_carrier {
            return None;
        }
        if net.join("device").exists() {
            Some(0)
        } else if net.join("bridge").exists() || net.join("bonding").exists() {
            Some(1)
        } else {
            None
        }
    }

    pub(super) fn physical_device(interface: &super::Interface) -> Option<Device> {
        uplink_tier(&interface.name)?;
        CString::new(interface.name.as_str()).ok()
    }

    pub(super) fn default_device(v4: bool) -> Option<Device> {
        let file = if v4 {
            "/proc/net/route"
        } else {
            "/proc/net/ipv6_route"
        };
        let routes = fs::read_to_string(file).ok()?;
        routes
            .lines()
            .filter_map(|line| {
                let f: Vec<_> = line.split_whitespace().collect();
                let (name, metric, flags) = if v4 {
                    if f.get(1)? != &"00000000" || f.get(7)? != &"00000000" {
                        return None;
                    }
                    (*f.first()?, f.get(6)?.parse::<u32>().ok()?, *f.get(3)?)
                } else {
                    if f.get(1)? != &"00" || f.get(3)? != &"00" {
                        return None;
                    }
                    (
                        *f.get(9)?,
                        u32::from_str_radix(f.get(5)?, 16).ok()?,
                        *f.get(8)?,
                    )
                };
                let flags = u32::from_str_radix(flags, 16).ok()?;
                if flags & 0x201 != 1 || super::is_proxy_tun_name(name) {
                    return None;
                }
                let tier = uplink_tier(name)?;
                Some((tier, metric, name))
            })
            .min()
            .and_then(|(_, _, name)| CString::new(name).ok())
    }

    pub(super) fn bind(socket: &impl SocketHandle, name: &Device, _: bool) -> io::Result<()> {
        let result = unsafe {
            libc::setsockopt(
                socket.as_raw_fd(),
                libc::SOL_SOCKET,
                libc::SO_BINDTODEVICE,
                name.as_ptr().cast(),
                name.as_bytes_with_nul().len() as libc::socklen_t,
            )
        };
        if result == 0 {
            Ok(())
        } else {
            Err(io::Error::last_os_error())
        }
    }
}

#[cfg(target_os = "macos")]
mod os {
    use super::SocketHandle;
    use default_net::{interface::InterfaceType, Interface};
    use hbb_common::libc;
    use std::{io, mem, ptr};

    pub(super) type Device = u32;

    const NET_RT_DUMP2: libc::c_int = 7;
    const RTF_REJECT: libc::c_int = 0x8;
    const RTF_BLACKHOLE: libc::c_int = 0x1000;
    const RTF_CONDEMNED: libc::c_int = 0x2000000;
    const RTF_DEAD: libc::c_int = 0x20000000;

    fn roundup(len: usize) -> usize {
        if len == 0 {
            4
        } else {
            (len + 3) & !3
        }
    }

    fn is_physical(interface: &Interface, v4: bool) -> bool {
        let has_addr = if v4 {
            !interface.ipv4.is_empty()
        } else {
            !interface.ipv6.is_empty()
        };
        has_addr
            && interface.is_up()
            && !interface.is_loopback()
            && !interface.is_tun()
            && matches!(
                interface.if_type,
                InterfaceType::Ethernet | InterfaceType::Wireless80211 | InterfaceType::Ppp
            )
    }

    pub(super) fn physical_device(interface: &Interface) -> Option<Device> {
        (is_physical(interface, true) || is_physical(interface, false)).then_some(interface.index)
    }

    fn dump_routes(af: libc::c_int) -> Option<Vec<u8>> {
        let mut mib = [libc::CTL_NET, libc::PF_ROUTE, 0, af, NET_RT_DUMP2, 0];
        for _ in 0..3 {
            let mut len: libc::size_t = 0;
            let rc = unsafe {
                libc::sysctl(
                    mib.as_mut_ptr(),
                    mib.len() as libc::c_uint,
                    ptr::null_mut(),
                    &mut len,
                    ptr::null_mut(),
                    0,
                )
            };
            if rc != 0 || len == 0 {
                return None;
            }
            let mut buf = vec![0u8; len.saturating_add(1024)];
            let mut out_len = buf.len();
            let rc = unsafe {
                libc::sysctl(
                    mib.as_mut_ptr(),
                    mib.len() as libc::c_uint,
                    buf.as_mut_ptr().cast(),
                    &mut out_len,
                    ptr::null_mut(),
                    0,
                )
            };
            if rc == 0 {
                buf.truncate(out_len);
                return Some(buf);
            }
            if io::Error::last_os_error().raw_os_error() != Some(libc::ENOMEM) {
                return None;
            }
        }
        None
    }

    fn is_default_route(af: libc::c_int, addrs: libc::c_int, payload: &[u8]) -> bool {
        let (addr_off, addr_end) = if af == libc::AF_INET { (4, 8) } else { (8, 24) };
        let mut pos = 0usize;
        let mut dst_zero = false;
        let mut mask_zero = (addrs & libc::RTA_NETMASK) == 0;
        for bit in [libc::RTA_DST, libc::RTA_GATEWAY, libc::RTA_NETMASK] {
            if addrs & bit == 0 {
                continue;
            }
            if pos >= payload.len() {
                return false;
            }
            let sa_len = payload[pos] as usize;
            let step = roundup(sa_len);
            if pos.saturating_add(step) > payload.len() {
                return false;
            }
            let end = sa_len.min(addr_end);
            if bit == libc::RTA_DST {
                dst_zero = if sa_len == 0 {
                    true
                } else if sa_len >= 2 && payload[pos + 1] as libc::c_int == af {
                    end <= addr_off || payload[pos + addr_off..pos + end].iter().all(|&b| b == 0)
                } else {
                    false
                };
            } else if bit == libc::RTA_NETMASK {
                mask_zero =
                    sa_len == 0 || end <= addr_off || payload[pos + addr_off..pos + end].iter().all(|&b| b == 0);
            }
            pos += step;
        }
        dst_zero && mask_zero
    }

    pub(super) fn default_device(v4: bool, interfaces: &[Interface]) -> Option<Device> {
        let af = if v4 { libc::AF_INET } else { libc::AF_INET6 };
        let buf = dump_routes(af)?;
        let hdr_size = mem::size_of::<libc::rt_msghdr2>();
        let required = libc::RTF_UP | libc::RTF_GATEWAY;
        let excluded = libc::RTF_HOST | RTF_REJECT | RTF_BLACKHOLE | RTF_CONDEMNED | RTF_DEAD;
        let mut offset = 0usize;
        let mut scoped_fallback = None;
        while offset.saturating_add(hdr_size) <= buf.len() {
            let rtm = unsafe { ptr::read_unaligned(buf.as_ptr().add(offset).cast::<libc::rt_msghdr2>()) };
            let msglen = usize::from(rtm.rtm_msglen);
            if msglen < hdr_size || offset.saturating_add(msglen) > buf.len() {
                break;
            }
            if (rtm.rtm_flags & required) == required
                && (rtm.rtm_flags & excluded) == 0
                && is_default_route(af, rtm.rtm_addrs, &buf[offset + hdr_size..offset + msglen])
            {
                let idx = u32::from(rtm.rtm_index);
                if interfaces.iter().any(|i| i.index == idx && is_physical(i, v4)) {
                    if rtm.rtm_flags & libc::RTF_IFSCOPE == 0 {
                        return Some(idx);
                    }
                    if scoped_fallback.is_none() {
                        scoped_fallback = Some(idx);
                    }
                }
            }
            offset += msglen;
        }
        scoped_fallback
    }

    pub(super) fn bind(socket: &impl SocketHandle, index: &Device, v4: bool) -> io::Result<()> {
        let (level, option) = if v4 {
            (libc::IPPROTO_IP, libc::IP_BOUND_IF)
        } else {
            (libc::IPPROTO_IPV6, libc::IPV6_BOUND_IF)
        };
        let value: libc::c_uint = *index;
        let result = unsafe {
            libc::setsockopt(
                socket.as_raw_fd(),
                level,
                option,
                (&value as *const libc::c_uint).cast(),
                mem::size_of::<libc::c_uint>() as libc::socklen_t,
            )
        };
        if result == 0 {
            Ok(())
        } else {
            Err(io::Error::last_os_error())
        }
    }
}
