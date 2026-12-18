//! Per-socket routing for Clash/Mihomo. Never modify system routes or proxy profiles.
use default_net::Interface;
use hbb_common::{
    config::{self, Config},
    log,
    socket_client::{set_direct_socket_policy, DirectSocketPolicy},
};
use std::{
    net::IpAddr,
    sync::{OnceLock, RwLock},
    time::Duration,
};

#[cfg(target_os = "linux")]
use std::os::fd::AsRawFd as SocketHandle;
#[cfg(windows)]
use std::os::windows::io::AsRawSocket as SocketHandle;

const OPTION: &str = "enable-tun-bypass";
static ROUTES: OnceLock<RwLock<Routes>> = OnceLock::new();

#[derive(Default, PartialEq)]
struct Routes {
    v4: Option<os::Device>,
    v6: Option<os::Device>,
    tunnel_ips: Vec<IpAddr>,
}

#[cfg(target_os = "linux")]
fn proxy_tun(interface: &Interface) -> bool {
    interface.is_up()
        && [
            Some(interface.name.as_str()),
            interface.friendly_name.as_deref(),
            interface.description.as_deref(),
        ]
        .into_iter()
        .flatten()
        .any(|s| {
            let name = s.to_ascii_lowercase();
            name.contains("mihomo") || name.contains("clash") || name == "meta tunnel"
        })
}

impl Routes {
    #[cfg(target_os = "linux")]
    fn tunnel_ips(interfaces: &[Interface]) -> Vec<IpAddr> {
        let mut tunnel_ips = Vec::new();
        for interface in interfaces.iter().filter(|i| proxy_tun(i)) {
            tunnel_ips.extend(interface.ipv4.iter().map(|a| IpAddr::V4(a.addr)));
            tunnel_ips.extend(interface.ipv6.iter().map(|a| IpAddr::V6(a.addr)));
        }
        tunnel_ips
    }

    fn detect(interfaces: &[Interface]) -> Self {
        #[cfg(windows)]
        let tunnel_ips = os::tunnel_ips(interfaces);
        #[cfg(target_os = "linux")]
        let tunnel_ips = Self::tunnel_ips(interfaces);
        if tunnel_ips.is_empty() {
            return Self::default();
        }
        Self {
            v4: os::default_device(true),
            v6: os::default_device(false),
            tunnel_ips,
        }
    }

    fn device(&self, ip: IpAddr) -> Option<&os::Device> {
        if ip.is_ipv4() {
            self.v4.as_ref()
        } else {
            self.v6.as_ref()
        }
    }
}

fn routes() -> &'static RwLock<Routes> {
    // An outgoing connection may start before the monitor's first sample.
    ROUTES.get_or_init(|| {
        #[cfg(windows)]
        let interfaces = [];
        #[cfg(target_os = "linux")]
        let interfaces = default_net::get_interfaces();
        RwLock::new(Routes::detect(&interfaces))
    })
}

pub(super) fn refresh(interfaces: &[Interface]) {
    let next = Routes::detect(interfaces);
    let mut current = ROUTES.get_or_init(Default::default).write().unwrap();
    if *current != next {
        log::info!(
            "Proxy TUN bypass interfaces: IPv4 {:?}, IPv6 {:?}",
            next.v4,
            next.v6
        );
        *current = next;
    }
}

fn active() -> bool {
    !routes().read().unwrap().tunnel_ips.is_empty()
        && !Config::is_proxy()
        && config::option2bool(OPTION, &Config::get_option(OPTION))
}

fn apply(socket: &impl SocketHandle, ip: IpAddr) {
    let routes = routes().read().unwrap();
    if let Some(device) = routes.device(ip) {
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

pub(super) fn install() {
    set_direct_socket_policy(DirectSocketPolicy {
        active,
        tcp: |socket, target| {
            // Leave LAN, overlay networks, and proxy DNS placeholders to the system.
            let ip = target.ip();
            let local = match ip {
                IpAddr::V4(v) => {
                    v.is_private()
                        || v.is_link_local()
                        || matches!(v.octets(), [100, 64..=127, _, _] | [198, 18..=19, _, _])
                }
                IpAddr::V6(v) => v.segments()[0] & 0xfe00 == 0xfc00 || v.is_unicast_link_local(),
            };
            if !local && !ip.is_loopback() && !ip.is_unspecified() {
                apply(socket, ip);
            }
        },
        udp: |socket| {
            if let Ok(addr) = socket.local_addr() {
                // ICE host sockets already have a source on a specific interface.
                if addr.ip().is_unspecified() {
                    apply(socket, addr.ip());
                }
            }
        },
        allow_ice_ip: |ip| {
            let routes = routes().read().unwrap();
            routes.device(ip).is_none() || !routes.tunnel_ips.contains(&ip)
        },
    });
}

#[cfg(windows)]
mod os {
    use super::SocketHandle;
    use std::{io, net::IpAddr, ptr, slice};
    use windows::Win32::{
        NetworkManagement::IpHelper::{
            FreeMibTable, GetIfEntry2, GetIpForwardTable2, GetIpInterfaceEntry,
            GetUnicastIpAddressTable, MIB_IF_ROW2, MIB_IPINTERFACE_ROW,
        },
        Networking::WinSock::{
            setsockopt, WSAGetLastError, AF_INET, AF_INET6, AF_UNSPEC, IPPROTO_IP, IPPROTO_IPV6,
            IPV6_UNICAST_IF, IP_UNICAST_IF, SOCKET, SOCKET_ERROR,
        },
    };

    pub(super) type Device = u32;

    // default-net skips IF_TYPE_PROP_VIRTUAL (53), used by Mihomo's Windows tunnel.
    pub(super) fn tunnel_ips(_: &[super::Interface]) -> Vec<IpAddr> {
        let mut table = ptr::null_mut();
        let mut ips = Vec::new();
        unsafe {
            if GetUnicastIpAddressTable(AF_UNSPEC, &mut table).is_err() {
                return ips;
            }
            let rows = slice::from_raw_parts((*table).Table.as_ptr(), (*table).NumEntries as usize);
            for row in rows {
                let mut adapter = MIB_IF_ROW2 {
                    InterfaceIndex: row.InterfaceIndex,
                    ..Default::default()
                };
                if GetIfEntry2(&mut adapter).is_err() || adapter.OperStatus.0 != 1 {
                    continue;
                }
                if ![adapter.Alias, adapter.Description].iter().any(|s| {
                    let name = String::from_utf16_lossy(s).to_ascii_lowercase();
                    name.contains("mihomo")
                        || name.contains("clash")
                        || name.starts_with("meta tunnel")
                }) {
                    continue;
                }
                match row.Address.si_family {
                    AF_INET => ips.push(IpAddr::from(
                        row.Address.Ipv4.sin_addr.S_un.S_addr.to_ne_bytes(),
                    )),
                    AF_INET6 => ips.push(IpAddr::from(row.Address.Ipv6.sin6_addr.u.Byte)),
                    _ => {}
                }
            }
            FreeMibTable(table.cast());
        }
        ips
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
                if flags & 0x201 != 1
                    || !Path::new("/sys/class/net")
                        .join(name)
                        .join("device")
                        .exists()
                {
                    return None;
                }
                Some((metric, name))
            })
            .min()
            .and_then(|(_, name)| CString::new(name).ok())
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
