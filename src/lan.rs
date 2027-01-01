#[cfg(not(target_os = "ios"))]
use hbb_common::whoami;
use hbb_common::{
    allow_err,
    anyhow::bail,
    config::Config,
    config::{self, RENDEZVOUS_PORT},
    log,
    protobuf::Message as _,
    rendezvous_proto::*,
    ResultType,
};
#[cfg(any(target_os = "android", target_os = "ios"))]
use hbb_common::tokio::{
    self,
    sync::mpsc::{unbounded_channel, UnboundedReceiver, UnboundedSender},
};

use std::net::{IpAddr, Ipv4Addr, SocketAddr, ToSocketAddrs, UdpSocket};
#[cfg(any(target_os = "android", target_os = "ios"))]
use std::{
    collections::{HashMap, HashSet},
    time::Instant,
};

#[cfg(not(any(target_os = "android", target_os = "ios")))]
mod desktop;
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub(crate) use desktop::discover;
#[cfg(all(feature = "flutter", not(any(target_os = "android", target_os = "ios"))))]
pub(crate) use desktop::{is_discovering, refresh};

type Message = RendezvousMessage;

#[cfg(target_os = "linux")]
mod linux_pktinfo {
    use hbb_common::libc;
    use std::{
        io, mem,
        net::{Ipv4Addr, SocketAddr, SocketAddrV4, UdpSocket},
        os::fd::AsRawFd,
        ptr,
    };

    #[derive(Clone, Copy)]
    pub(super) struct PktInfo {
        pub ifindex: u32,
        pub dst_ip: Ipv4Addr,
    }

    pub(super) fn enable(socket: &UdpSocket) -> bool {
        let on: libc::c_int = 1;
        unsafe {
            libc::setsockopt(
                socket.as_raw_fd(),
                libc::IPPROTO_IP,
                libc::IP_PKTINFO,
                (&on as *const libc::c_int).cast(),
                mem::size_of::<libc::c_int>() as libc::socklen_t,
            ) == 0
        }
    }

    pub(super) fn recv(
        socket: &UdpSocket,
        buf: &mut [u8],
    ) -> io::Result<(usize, SocketAddr, Option<PktInfo>)> {
        let mut addr: libc::sockaddr_in = unsafe { mem::zeroed() };
        let mut iov = libc::iovec {
            iov_base: buf.as_mut_ptr().cast(),
            iov_len: buf.len(),
        };
        let mut ctrl = [0u8; 128];
        let mut msg: libc::msghdr = unsafe { mem::zeroed() };
        msg.msg_name = (&mut addr as *mut libc::sockaddr_in).cast();
        msg.msg_namelen = mem::size_of::<libc::sockaddr_in>() as libc::socklen_t;
        msg.msg_iov = &mut iov;
        msg.msg_iovlen = 1;
        msg.msg_control = ctrl.as_mut_ptr().cast();
        msg.msg_controllen = ctrl.len() as _;

        let n = unsafe { libc::recvmsg(socket.as_raw_fd(), &mut msg, 0) };
        if n < 0 {
            return Err(io::Error::last_os_error());
        }
        if addr.sin_family as libc::c_int != libc::AF_INET {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "unexpected non-IPv4 LAN discovery packet",
            ));
        }
        let peer_ip = Ipv4Addr::from(u32::from_be(addr.sin_addr.s_addr));
        let peer_port = u16::from_be(addr.sin_port);
        let peer = SocketAddr::V4(SocketAddrV4::new(peer_ip, peer_port));

        let mut info = None;
        unsafe {
            let mut cmsg = libc::CMSG_FIRSTHDR(&msg);
            while !cmsg.is_null() {
                if (*cmsg).cmsg_level == libc::IPPROTO_IP && (*cmsg).cmsg_type == libc::IP_PKTINFO {
                    let pkt = ptr::read_unaligned(libc::CMSG_DATA(cmsg) as *const libc::in_pktinfo);
                    info = Some(PktInfo {
                        ifindex: if pkt.ipi_ifindex > 0 {
                            pkt.ipi_ifindex as u32
                        } else {
                            0
                        },
                        dst_ip: Ipv4Addr::from(u32::from_be(pkt.ipi_addr.s_addr)),
                    });
                    break;
                }
                cmsg = libc::CMSG_NXTHDR(&msg, cmsg);
            }
        }
        Ok((n as usize, peer, info))
    }

    pub(super) fn send(
        socket: &UdpSocket,
        payload: &[u8],
        peer: SocketAddrV4,
        ifindex: u32,
        src_ip: Ipv4Addr,
    ) -> io::Result<usize> {
        let mut dst: libc::sockaddr_in = unsafe { mem::zeroed() };
        dst.sin_family = libc::AF_INET as libc::sa_family_t;
        dst.sin_port = peer.port().to_be();
        dst.sin_addr = libc::in_addr {
            s_addr: u32::from(*peer.ip()).to_be(),
        };
        let mut iov = libc::iovec {
            iov_base: payload.as_ptr() as *mut libc::c_void,
            iov_len: payload.len(),
        };
        let mut ctrl = [0u8; 128];
        let space =
            unsafe { libc::CMSG_SPACE(mem::size_of::<libc::in_pktinfo>() as _) } as usize;
        if space > ctrl.len() {
            return socket.send_to(payload, SocketAddr::V4(peer));
        }
        let mut msg: libc::msghdr = unsafe { mem::zeroed() };
        msg.msg_name = (&mut dst as *mut libc::sockaddr_in).cast();
        msg.msg_namelen = mem::size_of::<libc::sockaddr_in>() as libc::socklen_t;
        msg.msg_iov = &mut iov;
        msg.msg_iovlen = 1;
        msg.msg_control = ctrl.as_mut_ptr().cast();
        msg.msg_controllen = space as _;

        unsafe {
            let cmsg = libc::CMSG_FIRSTHDR(&msg);
            if cmsg.is_null() {
                return socket.send_to(payload, SocketAddr::V4(peer));
            }
            (*cmsg).cmsg_level = libc::IPPROTO_IP;
            (*cmsg).cmsg_type = libc::IP_PKTINFO;
            (*cmsg).cmsg_len = libc::CMSG_LEN(mem::size_of::<libc::in_pktinfo>() as _) as _;
            let pkt = libc::in_pktinfo {
                ipi_ifindex: ifindex as libc::c_int,
                ipi_spec_dst: libc::in_addr {
                    s_addr: u32::from(src_ip).to_be(),
                },
                ipi_addr: libc::in_addr { s_addr: 0 },
            };
            ptr::write_unaligned(libc::CMSG_DATA(cmsg) as *mut libc::in_pktinfo, pkt);
        }

        let n = unsafe { libc::sendmsg(socket.as_raw_fd(), &msg, 0) };
        if n >= 0 {
            Ok(n as usize)
        } else {
            socket.send_to(payload, SocketAddr::V4(peer))
        }
    }
}

pub(crate) fn is_usable_lan_ipv4(addr: Ipv4Addr) -> bool {
    !addr.is_loopback()
        && !addr.is_unspecified()
        && !addr.is_link_local()
        && !matches!(addr.octets(), [198, 18..=19, _, _])
}

#[cfg(target_os = "linux")]
fn linux_preferred_dhcp_ipv4(ifindex: u32) -> Option<Ipv4Addr> {
    if ifindex == 0 {
        return None;
    }
    let nm_path = format!("/run/NetworkManager/devices/{ifindex}");
    if let Ok(content) = std::fs::read_to_string(&nm_path) {
        let mut in_dhcp4 = false;
        for raw in content.lines() {
            let line = raw.trim();
            if line.starts_with('[') && line.ends_with(']') {
                in_dhcp4 = line.eq_ignore_ascii_case("[dhcp4]");
                continue;
            }
            if in_dhcp4 {
                if let Some(ip) = line
                    .strip_prefix("dhcp4.ip_address=")
                    .or_else(|| line.strip_prefix("ip_address="))
                {
                    if let Ok(parsed) = ip.trim().parse::<Ipv4Addr>() {
                        return Some(parsed);
                    }
                }
            }
        }
    }
    let sd_path = format!("/run/systemd/netif/leases/{ifindex}");
    if let Ok(content) = std::fs::read_to_string(&sd_path) {
        for raw in content.lines() {
            if let Some(ip) = raw.trim().strip_prefix("ADDRESS=") {
                if let Ok(parsed) = ip.trim().parse::<Ipv4Addr>() {
                    return Some(parsed);
                }
            }
        }
    }
    None
}

#[cfg(not(target_os = "ios"))]
pub(crate) fn ordered_interface_ipv4_nets(
    iface: &default_net::Interface,
) -> Vec<default_net::ip::Ipv4Net> {
    let mut nets: Vec<default_net::ip::Ipv4Net> = Vec::new();
    for &net in &iface.ipv4 {
        if is_usable_lan_ipv4(net.addr) && !nets.iter().any(|n| n.addr == net.addr) {
            nets.push(net);
        }
    }
    if nets.len() <= 1 {
        return nets;
    }
    if let Some(IpAddr::V4(gw)) = iface.gateway.as_ref().map(|g| g.ip_addr) {
        let mut with_gw = Vec::with_capacity(nets.len());
        let mut without_gw = Vec::new();
        for net in nets {
            if net.network() <= gw && gw <= net.broadcast() {
                with_gw.push(net);
            } else {
                without_gw.push(net);
            }
        }
        with_gw.extend(without_gw);
        nets = with_gw;
    }
    #[cfg(target_os = "linux")]
    if let Some(pref) = linux_preferred_dhcp_ipv4(iface.index) {
        if let Some(pos) = nets.iter().position(|n| n.addr == pref) {
            if pos > 0 {
                let net = nets.remove(pos);
                nets.insert(0, net);
            }
        }
    }
    nets
}

#[cfg(windows)]
pub(crate) fn get_interfaces() -> Vec<default_net::Interface> {
    use default_net::{
        gateway::Gateway,
        interface::{Interface, InterfaceType},
        ip::{Ipv4Net, Ipv6Net},
        mac::MacAddr,
    };
    use std::{
        ffi::CStr,
        net::{IpAddr, Ipv4Addr, Ipv6Addr},
    };
    use windows::Win32::{
        Foundation::{ERROR_BUFFER_OVERFLOW, NO_ERROR},
        NetworkManagement::IpHelper::{
            GetAdaptersAddresses, GAA_FLAG_INCLUDE_GATEWAYS, IP_ADAPTER_ADDRESSES_LH,
        },
        Networking::WinSock::{
            AF_INET, AF_INET6, AF_UNSPEC, IFF_BROADCAST, IFF_LOOPBACK, IFF_MULTICAST,
            IFF_POINTTOPOINT, IFF_UP, SOCKADDR_IN, SOCKADDR_IN6,
        },
    };

    // netdev's Windows get_interfaces() calls blocking SendARP() for every adapter gateway,
    // which stalls for 2-4s on virtual TUN or multi-subnet NICs and backs up LAN discovery.
    let mut buf_len: u32 = 16 * 1024;
    let mut storage: Vec<u64> = vec![0; (buf_len as usize).div_ceil(8)];
    let mut ret = ERROR_BUFFER_OVERFLOW.0;
    for _ in 0..4 {
        let ptr = storage.as_mut_ptr().cast::<IP_ADAPTER_ADDRESSES_LH>();
        ret = unsafe {
            GetAdaptersAddresses(
                u32::from(AF_UNSPEC.0),
                GAA_FLAG_INCLUDE_GATEWAYS,
                None,
                Some(ptr),
                &mut buf_len,
            )
        };
        if ret != ERROR_BUFFER_OVERFLOW.0 {
            break;
        }
        let needed = (buf_len as usize).max(16 * 1024);
        storage.resize(needed.div_ceil(8), 0);
        buf_len = (storage.len() * 8) as u32;
    }
    if ret != NO_ERROR.0 || buf_len == 0 {
        return Vec::new();
    }

    let read_wide = |p: *const u16| -> Option<String> {
        if p.is_null() {
            return None;
        }
        let mut len = 0usize;
        unsafe {
            while *p.add(len) != 0 {
                len += 1;
            }
            Some(String::from_utf16_lossy(std::slice::from_raw_parts(p, len)))
        }
    };

    let mut interfaces = Vec::new();
    let mut cur = storage.as_ptr().cast::<IP_ADAPTER_ADDRESSES_LH>();
    while !cur.is_null() {
        unsafe {
            let adapter = &*cur;
            cur = adapter.Next;
            let Ok(if_type) = InterfaceType::try_from(adapter.IfType) else {
                continue;
            };
            let index = adapter.Anonymous1.Anonymous.IfIndex;
            let mut flags = 0u32;
            if adapter.OperStatus.0 == 1 {
                flags |= IFF_UP;
            }
            match if_type {
                InterfaceType::Ethernet
                | InterfaceType::TokenRing
                | InterfaceType::Wireless80211
                | InterfaceType::HighPerformanceSerialBus => {
                    flags |= IFF_BROADCAST | IFF_MULTICAST;
                }
                InterfaceType::Ppp | InterfaceType::Tunnel => {
                    flags |= IFF_POINTTOPOINT | IFF_MULTICAST;
                }
                InterfaceType::Loopback => {
                    flags |= IFF_LOOPBACK | IFF_MULTICAST;
                }
                InterfaceType::Atm => {
                    flags |= IFF_BROADCAST | IFF_POINTTOPOINT | IFF_MULTICAST;
                }
                _ => {}
            }
            let name = if adapter.AdapterName.0.is_null() {
                String::new()
            } else {
                CStr::from_ptr(adapter.AdapterName.0.cast())
                    .to_string_lossy()
                    .into_owned()
            };
            let friendly_name = read_wide(adapter.FriendlyName.0);
            let description = read_wide(adapter.Description.0);
            let mac_octets: [u8; 6] = if adapter.PhysicalAddressLength >= 6 {
                [
                    adapter.PhysicalAddress[0],
                    adapter.PhysicalAddress[1],
                    adapter.PhysicalAddress[2],
                    adapter.PhysicalAddress[3],
                    adapter.PhysicalAddress[4],
                    adapter.PhysicalAddress[5],
                ]
            } else {
                [0; 6]
            };

            let mut ipv4 = Vec::new();
            let mut ipv6 = Vec::new();
            let mut cur_u = adapter.FirstUnicastAddress;
            while !cur_u.is_null() {
                let u = &*cur_u;
                cur_u = u.Next;
                if u.Address.lpSockaddr.is_null() {
                    continue;
                }
                let family = (*u.Address.lpSockaddr).sa_family;
                if family == AF_INET {
                    let sa = &*u.Address.lpSockaddr.cast::<SOCKADDR_IN>();
                    let ip = Ipv4Addr::from(sa.sin_addr.S_un.S_addr.to_ne_bytes());
                    ipv4.push(Ipv4Net::new(ip, u.OnLinkPrefixLength));
                } else if family == AF_INET6 {
                    let sa = &*u.Address.lpSockaddr.cast::<SOCKADDR_IN6>();
                    let ip = Ipv6Addr::from(sa.sin6_addr.u.Byte);
                    ipv6.push(Ipv6Net::new(ip, u.OnLinkPrefixLength));
                }
            }

            let mut gateway = None;
            if !ipv4.is_empty() {
                let mut cur_g = adapter.FirstGatewayAddress;
                while !cur_g.is_null() {
                    let g = &*cur_g;
                    cur_g = g.Next;
                    if g.Address.lpSockaddr.is_null() {
                        continue;
                    }
                    if (*g.Address.lpSockaddr).sa_family == AF_INET {
                        let sa = &*g.Address.lpSockaddr.cast::<SOCKADDR_IN>();
                        let ip = Ipv4Addr::from(sa.sin_addr.S_un.S_addr.to_ne_bytes());
                        gateway = Some(Gateway {
                            mac_addr: MacAddr::zero(),
                            ip_addr: IpAddr::V4(ip),
                        });
                        break;
                    }
                }
            }

            interfaces.push(Interface {
                index,
                name,
                friendly_name,
                description,
                if_type,
                mac_addr: Some(MacAddr::from_octets(mac_octets)),
                ipv4,
                ipv6,
                flags,
                transmit_speed: Some(adapter.TransmitLinkSpeed),
                receive_speed: Some(adapter.ReceiveLinkSpeed),
                gateway,
            });
        }
    }
    interfaces
}

#[cfg(not(windows))]
pub(crate) fn get_interfaces() -> Vec<default_net::Interface> {
    default_net::get_interfaces()
}

#[cfg(not(target_os = "ios"))]
pub(crate) fn local_lan_ips() -> Vec<String> {
    let mut gw_private = Vec::new();
    let mut other_private = Vec::new();
    let mut public_ips = Vec::new();
    for iface in get_interfaces() {
        if !iface.is_up() || iface.is_loopback() || iface.is_tun() {
            continue;
        }
        let has_gw = iface.gateway.is_some();
        for net in ordered_interface_ipv4_nets(&iface) {
            let ip = net.addr.to_string();
            if gw_private.contains(&ip)
                || other_private.contains(&ip)
                || public_ips.contains(&ip)
            {
                continue;
            }
            if net.addr.is_private() {
                if has_gw {
                    gw_private.push(ip);
                } else {
                    other_private.push(ip);
                }
            } else {
                public_ips.push(ip);
            }
        }
    }
    gw_private.extend(other_private);
    gw_private.extend(public_ips);
    gw_private
}

#[cfg(not(target_os = "ios"))]
pub(crate) fn local_lan_ipv4_nets() -> Vec<default_net::ip::Ipv4Net> {
    let mut nets = Vec::new();
    for iface in get_interfaces() {
        #[cfg(not(target_os = "android"))]
        if !iface.is_up()
            || !iface.is_broadcast()
            || iface.is_loopback()
            || iface.is_point_to_point()
        {
            continue;
        }
        #[cfg(target_os = "android")]
        if !iface.is_up() || iface.is_loopback() || iface.is_tun() {
            continue;
        }
        for net in ordered_interface_ipv4_nets(&iface) {
            if (1..=30).contains(&net.prefix_len)
                && !nets.iter().any(|n: &default_net::ip::Ipv4Net| {
                    n.network() == net.network() && n.prefix_len == net.prefix_len
                })
            {
                nets.push(net);
            }
        }
    }
    nets
}

#[cfg(not(target_os = "ios"))]
pub(crate) fn is_ip_in_local_lan_subnets(
    ip: &str,
    local_nets: &[default_net::ip::Ipv4Net],
) -> bool {
    #[cfg(target_os = "android")]
    if local_nets.is_empty() {
        return true;
    }
    let Ok(v4) = ip.parse::<Ipv4Addr>() else {
        return false;
    };
    local_nets
        .iter()
        .any(|net| net.network() < v4 && v4 < net.broadcast())
}

pub(crate) fn sync_known_peer_ip(peer_id: &str, ip: IpAddr) {
    #[cfg(all(feature = "flutter", not(any(target_os = "android", target_os = "ios"))))]
    if let IpAddr::V4(v4) = ip {
        if !peer_id.is_empty() && v4.is_private() && is_usable_lan_ipv4(v4) {
            let ip_str = v4.to_string();
            let needs_refresh = config::LanPeers::load()
                .peers
                .iter()
                .any(|p| p.id == peer_id && (!p.online || !p.ip_mac.contains_key(&ip_str)));
            if needs_refresh {
                crate::ui_interface::discover();
            }
        }
    }
    #[cfg(not(all(feature = "flutter", not(any(target_os = "android", target_os = "ios")))))]
    let _ = (peer_id, ip);
}

#[cfg(not(target_os = "ios"))]
fn mac_for_ip(interfaces: &[default_net::Interface], ip: &IpAddr) -> String {
    for interface in interfaces {
        let matched = match ip {
            IpAddr::V4(local_ipv4) => interface.ipv4.iter().any(|x| x.addr == *local_ipv4),
            IpAddr::V6(local_ipv6) => interface.ipv6.iter().any(|x| x.addr == *local_ipv6),
        };
        if matched {
            if let Some(mac_addr) = interface.mac_addr {
                return mac_addr.address();
            }
        }
    }
    String::new()
}

#[cfg(not(target_os = "ios"))]
fn resolve_reply_endpoint(
    peer_addr: &SocketAddr,
    pkt_ifindex: Option<u32>,
    pkt_dst: Option<Ipv4Addr>,
    interfaces: &[default_net::Interface],
) -> Option<(IpAddr, String, Option<u32>)> {
    if let SocketAddr::V4(peer_v4) = peer_addr {
        let peer_ip = *peer_v4.ip();
        let routed_ip = if pkt_ifindex.unwrap_or(0) == 0 {
            get_ipaddr_by_peer(peer_addr)
        } else {
            None
        };
        let matched = interfaces
            .iter()
            .find(|iface| {
                if !iface.is_up() || iface.is_loopback() {
                    return false;
                }
                if let Some(idx) = pkt_ifindex.filter(|&i| i > 0) {
                    return iface.index == idx;
                }
                if let Some(IpAddr::V4(rip)) = routed_ip {
                    return iface.ipv4.iter().any(|n| n.addr == rip);
                }
                false
            })
            .or_else(|| {
                interfaces.iter().find(|iface| {
                    iface.is_up()
                        && !iface.is_loopback()
                        && iface
                            .ipv4
                            .iter()
                            .any(|n| n.network() <= peer_ip && peer_ip <= n.broadcast())
                })
            });

        if let Some(iface) = matched {
            let nets = ordered_interface_ipv4_nets(iface);
            let preferred = nets
                .iter()
                .copied()
                .find(|n| n.network() <= peer_ip && peer_ip <= n.broadcast())
                .or_else(|| nets.first().copied());
            if let Some(pref) = preferred {
                if let Some(dst_ip) = pkt_dst {
                    let is_bcast = dst_ip.is_broadcast() || dst_ip == pref.broadcast();
                    let same_subnet_secondary = !is_bcast
                        && dst_ip != pref.addr
                        && iface.ipv4.iter().any(|n| {
                            n.addr == dst_ip
                                && n.network() == pref.network()
                                && n.prefix_len == pref.prefix_len
                        });
                    if same_subnet_secondary {
                        return None;
                    }
                }
                let mac = iface
                    .mac_addr
                    .as_ref()
                    .map(|m| m.address())
                    .unwrap_or_default();
                return Some((IpAddr::V4(pref.addr), mac, Some(iface.index)));
            }
        }
    }
    let self_addr = get_ipaddr_by_peer(peer_addr)?;
    let mac = mac_for_ip(interfaces, &self_addr);
    Some((self_addr, mac, None))
}

#[cfg(not(target_os = "ios"))]
pub(super) fn start_listening() -> ResultType<()> {
    const IFACE_CACHE_TTL: std::time::Duration = std::time::Duration::from_secs(2);
    let addr = SocketAddr::from(([0, 0, 0, 0], get_broadcast_port()));
    let socket = std::net::UdpSocket::bind(addr)?;
    socket.set_read_timeout(Some(std::time::Duration::from_millis(1000)))?;
    #[cfg(target_os = "linux")]
    let pktinfo_enabled = linux_pktinfo::enable(&socket);
    let mut cached_interfaces: Option<(std::time::Instant, Vec<default_net::Interface>)> = None;
    log::info!("lan discovery listener started");
    loop {
        let mut buf = [0; 2048];
        #[cfg(target_os = "linux")]
        let received = if pktinfo_enabled {
            linux_pktinfo::recv(&socket, &mut buf).map(|(len, peer, info)| {
                (
                    len,
                    peer,
                    info.map(|i| i.ifindex),
                    info.map(|i| i.dst_ip),
                )
            })
        } else {
            socket
                .recv_from(&mut buf)
                .map(|(len, peer)| (len, peer, None, None))
        };
        #[cfg(not(target_os = "linux"))]
        let received = socket
            .recv_from(&mut buf)
            .map(|(len, peer)| (len, peer, None::<u32>, None::<Ipv4Addr>));

        if let Ok((len, addr, pkt_ifindex, pkt_dst)) = received {
            if let Ok(msg_in) = Message::parse_from_bytes(&buf[0..len]) {
                match msg_in.union {
                    Some(rendezvous_message::Union::PeerDiscovery(p)) => {
                        if p.cmd == "ping"
                            && config::option2bool(
                                "enable-lan-discovery",
                                &Config::get_option("enable-lan-discovery"),
                            )
                        {
                            let id = Config::get_id();
                            if p.id == id {
                                continue;
                            }
                            let interfaces = match &mut cached_interfaces {
                                Some((at, cached)) if at.elapsed() < IFACE_CACHE_TTL => {
                                    cached.as_slice()
                                }
                                slot => {
                                    let (_, cached) =
                                        slot.insert((std::time::Instant::now(), get_interfaces()));
                                    cached.as_slice()
                                }
                            };
                            if let Some((self_addr, mac, reply_ifindex)) =
                                resolve_reply_endpoint(&addr, pkt_ifindex, pkt_dst, interfaces)
                            {
                                let mut msg_out = Message::new();
                                let mut hostname = crate::whoami_hostname();
                                // The default hostname is "localhost" which is a bit confusing
                                if hostname == "localhost" {
                                    hostname = "unknown".to_owned();
                                }
                                let peer = PeerDiscovery {
                                    cmd: "pong".to_owned(),
                                    mac,
                                    id,
                                    hostname,
                                    username: crate::platform::get_active_username(),
                                    platform: whoami::platform().to_string(),
                                    misc: self_addr.to_string(),
                                    ..Default::default()
                                };
                                msg_out.set_peer_discovery(peer);
                                let payload = msg_out.write_to_bytes()?;
                                #[cfg(target_os = "linux")]
                                if let (SocketAddr::V4(peer_v4), IpAddr::V4(src_v4)) =
                                    (addr, self_addr)
                                {
                                    if pktinfo_enabled {
                                        linux_pktinfo::send(
                                            &socket,
                                            &payload,
                                            peer_v4,
                                            reply_ifindex.unwrap_or(0),
                                            src_v4,
                                        )
                                        .ok();
                                        continue;
                                    }
                                }
                                #[cfg(not(target_os = "linux"))]
                                let _ = reply_ifindex;
                                socket.send_to(&payload, addr).ok();
                            }
                        }
                    }
                    _ => {}
                }
            }
        }
    }
}

#[cfg(any(target_os = "android", target_os = "ios"))]
#[tokio::main(flavor = "current_thread")]
pub async fn discover() -> ResultType<()> {
    let sockets = send_query()?;
    let rx = spawn_wait_responses(sockets);
    handle_received_peers(rx).await?;

    log::info!("discover ping done");
    Ok(())
}

pub fn send_wol(id: String) {
    let interfaces = get_interfaces();
    for peer in &config::LanPeers::load().peers {
        if peer.id == id {
            for (_, mac) in peer.ip_mac.iter() {
                if let Ok(mac_addr) = mac.parse() {
                    for interface in &interfaces {
                        for ipv4 in &interface.ipv4 {
                            // remove below mask check to avoid unexpected bug
                            // if (u32::from(ipv4.addr) & u32::from(ipv4.netmask)) == (u32::from(peer_ip) & u32::from(ipv4.netmask))
                            log::info!("Send wol to {mac_addr} of {}", ipv4.addr);
                            allow_err!(wol::send_wol(mac_addr, None, Some(IpAddr::V4(ipv4.addr))));
                        }
                    }
                }
            }
            break;
        }
    }
}

#[inline]
fn get_broadcast_port() -> u16 {
    (RENDEZVOUS_PORT + 3) as _
}

#[cfg(any(target_os = "android", target_os = "ios"))]
fn get_mac(_ip: &IpAddr) -> String {
    #[cfg(not(target_os = "ios"))]
    if let Ok(mac) = get_mac_by_ip(_ip) {
        mac.to_string()
    } else {
        "".to_owned()
    }
    #[cfg(target_os = "ios")]
    "".to_owned()
}

#[cfg(target_os = "android")]
fn get_mac_by_ip(ip: &IpAddr) -> ResultType<String> {
    for interface in get_interfaces() {
        match ip {
            IpAddr::V4(local_ipv4) => {
                if interface.ipv4.iter().any(|x| x.addr == *local_ipv4) {
                    if let Some(mac_addr) = interface.mac_addr {
                        return Ok(mac_addr.address());
                    }
                }
            }
            IpAddr::V6(local_ipv6) => {
                if interface.ipv6.iter().any(|x| x.addr == *local_ipv6) {
                    if let Some(mac_addr) = interface.mac_addr {
                        return Ok(mac_addr.address());
                    }
                }
            }
        }
    }
    bail!("No interface found for ip: {:?}", ip);
}

// Mainly from https://github.com/shellrow/default-net/blob/cf7ca24e7e6e8e566ed32346c9cfddab3f47e2d6/src/interface/shared.rs#L4
fn get_ipaddr_by_peer<A: ToSocketAddrs>(peer: A) -> Option<IpAddr> {
    let socket = match UdpSocket::bind("0.0.0.0:0") {
        Ok(s) => s,
        Err(_) => return None,
    };

    match socket.connect(peer) {
        Ok(()) => (),
        Err(_) => return None,
    };

    match socket.local_addr() {
        Ok(addr) => return Some(addr.ip()),
        Err(_) => return None,
    };
}

#[cfg(any(target_os = "android", target_os = "ios"))]
fn create_broadcast_sockets() -> Vec<UdpSocket> {
    let mut ipv4s = Vec::new();
    // TODO: maybe we should use a better way to get ipv4 addresses.
    // But currently, it's ok to use `[Ipv4Addr::UNSPECIFIED]` for discovery.
    // `default_net::get_interfaces()` causes undefined symbols error when `flutter build` on iOS simulator x86_64
    #[cfg(not(any(target_os = "ios")))]
    for interface in default_net::get_interfaces() {
        for ipv4 in &interface.ipv4 {
            ipv4s.push(ipv4.addr.clone());
        }
    }
    ipv4s.push(Ipv4Addr::UNSPECIFIED); // for robustness
    let mut sockets = Vec::new();
    for v4_addr in ipv4s {
        // removing v4_addr.is_private() check, https://github.com/rustdesk/rustdesk/issues/4663
        if let Ok(s) = UdpSocket::bind(SocketAddr::from((v4_addr, 0))) {
            if s.set_broadcast(true).is_ok() {
                sockets.push(s);
            }
        }
    }
    sockets
}

#[cfg(any(target_os = "android", target_os = "ios"))]
fn send_query() -> ResultType<Vec<UdpSocket>> {
    let sockets = create_broadcast_sockets();
    if sockets.is_empty() {
        bail!("Found no bindable ipv4 addresses");
    }

    let mut msg_out = Message::new();
    // We may not be able to get the mac address on mobile platforms.
    // So we need to use the id to avoid discovering ourselves.
    #[cfg(any(target_os = "android", target_os = "ios"))]
    let id = crate::ui_interface::get_id();
    // `crate::ui_interface::get_id()` will cause error:
    // `get_id()` uses async code with `current_thread`, which is not allowed in this context.
    //
    // No need to get id for desktop platforms.
    // We can use the mac address to identify the device.
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    let id = "".to_owned();
    let peer = PeerDiscovery {
        cmd: "ping".to_owned(),
        id,
        ..Default::default()
    };
    msg_out.set_peer_discovery(peer);
    let out = msg_out.write_to_bytes()?;
    let maddr = SocketAddr::from(([255, 255, 255, 255], get_broadcast_port()));
    for socket in &sockets {
        allow_err!(socket.send_to(&out, maddr));
    }
    log::info!("discover ping sent");
    Ok(sockets)
}

#[cfg(any(target_os = "android", target_os = "ios"))]
fn wait_response(
    socket: UdpSocket,
    timeout: Option<std::time::Duration>,
    tx: UnboundedSender<config::DiscoveryPeer>,
) -> ResultType<()> {
    let mut last_recv_time = Instant::now();

    let local_addr = socket.local_addr();
    let try_get_ip_by_peer = match local_addr.as_ref() {
        Err(..) => true,
        Ok(addr) => addr.ip().is_unspecified(),
    };
    let mut mac: Option<String> = None;

    socket.set_read_timeout(timeout)?;
    loop {
        let mut buf = [0; 2048];
        if let Ok((len, addr)) = socket.recv_from(&mut buf) {
            if let Ok(msg_in) = Message::parse_from_bytes(&buf[0..len]) {
                match msg_in.union {
                    Some(rendezvous_message::Union::PeerDiscovery(p)) => {
                        last_recv_time = Instant::now();
                        if p.cmd == "pong" {
                            if !crate::common::is_valid_untrusted_peer_id(&p.id) {
                                log::warn!(
                                    "Ignoring LAN discovery response from {} with invalid peer id",
                                    addr
                                );
                                continue;
                            }

                            let local_mac = if try_get_ip_by_peer {
                                if let Some(self_addr) = get_ipaddr_by_peer(&addr) {
                                    get_mac(&self_addr)
                                } else {
                                    "".to_owned()
                                }
                            } else {
                                match mac.as_ref() {
                                    Some(m) => m.clone(),
                                    None => {
                                        let m = if let Ok(local_addr) = local_addr {
                                            get_mac(&local_addr.ip())
                                        } else {
                                            "".to_owned()
                                        };
                                        mac = Some(m.clone());
                                        m
                                    }
                                }
                            };

                            if local_mac.is_empty() && p.mac.is_empty() || local_mac != p.mac {
                                allow_err!(tx.send(config::DiscoveryPeer {
                                    id: p.id.clone(),
                                    ip_mac: HashMap::from([
                                        (addr.ip().to_string(), p.mac.clone(),)
                                    ]),
                                    username: p.username.clone(),
                                    hostname: p.hostname.clone(),
                                    platform: p.platform.clone(),
                                    online: true,
                                }));
                            }
                        }
                    }
                    _ => {}
                }
            }
        }
        if last_recv_time.elapsed().as_millis() > 3_000 {
            break;
        }
    }
    Ok(())
}

#[cfg(any(target_os = "android", target_os = "ios"))]
fn spawn_wait_responses(sockets: Vec<UdpSocket>) -> UnboundedReceiver<config::DiscoveryPeer> {
    let (tx, rx) = unbounded_channel::<_>();
    for socket in sockets {
        let tx_clone = tx.clone();
        std::thread::spawn(move || {
            allow_err!(wait_response(
                socket,
                Some(std::time::Duration::from_millis(10)),
                tx_clone
            ));
        });
    }
    rx
}

#[cfg(any(target_os = "android", target_os = "ios"))]
async fn handle_received_peers(mut rx: UnboundedReceiver<config::DiscoveryPeer>) -> ResultType<()> {
    let mut peers = config::LanPeers::load().peers;
    peers.iter_mut().for_each(|peer| {
        peer.online = false;
    });

    let mut response_set = HashSet::new();
    let mut last_write_time: Option<Instant> = None;
    loop {
        tokio::select! {
            data = rx.recv() => match data {
                Some(mut peer) => {
                    let in_response_set = !response_set.insert(peer.id.clone());
                    if let Some(pos) = peers.iter().position(|x| x.is_same_peer(&peer) ) {
                        let peer1 = peers.remove(pos);
                        if in_response_set {
                            peer.ip_mac.extend(peer1.ip_mac);
                            peer.online = true;
                        }
                    }
                    peers.insert(0, peer);
                    if last_write_time.map(|t| t.elapsed().as_millis() > 300).unwrap_or(true)  {
                        config::LanPeers::store(&peers);
                        #[cfg(feature = "flutter")]
                        crate::flutter_ffi::main_load_lan_peers();
                        last_write_time = Some(Instant::now());
                    }
                }
                None => {
                    break
                }
            }
        }
    }

    config::LanPeers::store(&peers);
    #[cfg(feature = "flutter")]
    crate::flutter_ffi::main_load_lan_peers();
    Ok(())
}
