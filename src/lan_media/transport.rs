//! A single-use, mutually authenticated QUIC connection. The authenticated
//! desktop session exchanges only the ephemeral certificates and UDP ports.
//! It remains the trust boundary (direct IP TCP itself may be unencrypted).
use super::{control, wire, Action, LanMedia, Message};
use hbb_common::{
    anyhow::{anyhow, ensure, Result},
    bytes::Bytes,
    socket_client::configure_udp,
    tokio::net::UdpSocket,
};
use quinn::{
    crypto::rustls::{QuicClientConfig, QuicServerConfig},
    rustls::{
        self,
        pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer},
        server::WebPkiClientVerifier,
    },
    Connection, Endpoint, TransportConfig,
};
use std::{net::SocketAddr, sync::Arc, time::Duration};

const NAME: &str = "rustdesk-lan.invalid";
const ALPN: &[u8] = b"rustdesk-lan/1";

#[derive(Clone, Copy)]
pub(super) struct Path {
    local: SocketAddr,
    peer: SocketAddr,
}

impl Path {
    pub(super) fn new(local: SocketAddr, peer: SocketAddr) -> Option<Self> {
        fn lan(addr: SocketAddr) -> bool {
            match addr.ip() {
                std::net::IpAddr::V4(v) => v.is_private() || v.is_loopback() || v.is_link_local(),
                std::net::IpAddr::V6(v) => {
                    v.is_unique_local() || v.is_loopback() || v.is_unicast_link_local()
                }
            }
        }
        let mut local = local;
        let mut peer = peer;
        local.set_ip(local.ip().to_canonical());
        peer.set_ip(peer.ip().to_canonical());
        if !lan(local) || !lan(peer) || local.is_ipv4() != peer.is_ipv4() {
            return None;
        }
        local.set_port(0);
        Some(Self { local, peer })
    }
}

pub(super) struct Local {
    socket: std::net::UdpSocket,
    key: PrivateKeyDer<'static>,
    cert: CertificateDer<'static>,
    peer: SocketAddr,
}

impl Local {
    pub(super) async fn bind(path: Path, action: Action) -> Result<(Self, Message)> {
        let socket = UdpSocket::bind(path.local).await?;
        configure_udp(&socket);
        let pair = rcgen::generate_simple_self_signed(vec![NAME.into()])?;
        let cert = pair.cert.der().clone();
        let msg = control(LanMedia {
            action: action.into(),
            port: socket.local_addr()?.port().into(),
            certificate: Bytes::copy_from_slice(cert.as_ref()),
            ..Default::default()
        });
        Ok((
            Self {
                socket: socket.into_std()?,
                key: PrivatePkcs8KeyDer::from(pair.key_pair.serialize_der()).into(),
                cert,
                peer: path.peer,
            },
            msg,
        ))
    }

    pub(super) async fn connect(mut self, remote: LanMedia, server: bool) -> Result<Link> {
        ensure!((1024..=65535).contains(&remote.port), "invalid UDP port");
        ensure!(
            (1..=2048).contains(&remote.certificate.len()),
            "invalid certificate size"
        );
        self.peer.set_port(remote.port as u16);
        let cert = CertificateDer::from(remote.certificate.to_vec());
        let mut roots = rustls::RootCertStore::empty();
        roots.add(cert.clone())?;
        let provider = Arc::new(rustls::crypto::ring::default_provider());
        let mut config = TransportConfig::default();
        config
            .max_concurrent_uni_streams(0u32.into())
            .max_concurrent_bidi_streams(0u32.into())
            .datagram_receive_buffer_size(Some(if server { 8192 } else { wire::MAX_VIDEO }))
            .datagram_send_buffer_size(64 * 1024)
            .keep_alive_interval(Some(Duration::from_millis(400)))
            .max_idle_timeout(Some(Duration::from_millis(1800).try_into()?));
        let config = Arc::new(config);
        let endpoint = |server_config| {
            Endpoint::new(
                Default::default(),
                server_config,
                self.socket,
                Arc::new(quinn::TokioRuntime),
            )
        };
        let (ep, conn) = if server {
            let verifier =
                WebPkiClientVerifier::builder_with_provider(Arc::new(roots), provider.clone())
                    .build()?;
            let mut tls = rustls::ServerConfig::builder_with_provider(provider)
                .with_protocol_versions(&[&rustls::version::TLS13])?
                .with_client_cert_verifier(verifier)
                .with_single_cert(vec![self.cert], self.key)?;
            tls.alpn_protocols = vec![ALPN.to_vec()];
            tls.send_tls13_tickets = 0;
            let mut server =
                quinn::ServerConfig::with_crypto(Arc::new(QuicServerConfig::try_from(tls)?));
            server.migration(false).transport_config(config);
            let ep = endpoint(Some(server))?;
            let incoming = loop {
                let incoming = ep
                    .accept()
                    .await
                    .ok_or_else(|| anyhow!("UDP endpoint closed"))?;
                if incoming.remote_address() == self.peer {
                    break incoming;
                }
                incoming.ignore();
            };
            let connecting = incoming.accept()?;
            ep.set_server_config(None);
            (ep, connecting.await?)
        } else {
            let mut tls = rustls::ClientConfig::builder_with_provider(provider)
                .with_protocol_versions(&[&rustls::version::TLS13])?
                .with_root_certificates(roots)
                .with_client_auth_cert(vec![self.cert], self.key)?;
            tls.alpn_protocols = vec![ALPN.to_vec()];
            let mut client = quinn::ClientConfig::new(Arc::new(QuicClientConfig::try_from(tls)?));
            client.transport_config(config);
            let ep = endpoint(None)?;
            let conn = ep.connect_with(client, self.peer, NAME)?.await?;
            (ep, conn)
        };
        let link = Link { endpoint: ep, conn };
        let identity = link
            .conn
            .peer_identity()
            .and_then(|id| id.downcast::<Vec<CertificateDer<'static>>>().ok());
        ensure!(
            identity.as_ref().and_then(|c| c.first()) == Some(&cert),
            "unexpected LAN certificate"
        );
        ensure!(
            link.conn.remote_address() == self.peer,
            "unexpected LAN address"
        );
        ensure!(
            link.conn.max_datagram_size().unwrap_or(0) >= wire::DATAGRAM,
            "insufficient UDP MTU"
        );

        // Confirm both DATAGRAM directions before switching the TCP session.
        if server {
            ensure!(
                link.conn.read_datagram().await?.as_ref() == b"probe",
                "probe"
            );
            link.conn.send_datagram(Bytes::from_static(b"reply"))?;
            ensure!(
                link.conn.read_datagram().await?.as_ref() == b"ready",
                "ready"
            );
        } else {
            link.conn.send_datagram(Bytes::from_static(b"probe"))?;
            ensure!(
                link.conn.read_datagram().await?.as_ref() == b"reply",
                "reply"
            );
            link.conn.send_datagram(Bytes::from_static(b"ready"))?;
        }
        Ok(link)
    }
}

pub(super) struct Link {
    endpoint: Endpoint,
    pub(super) conn: Connection,
}

impl Drop for Link {
    fn drop(&mut self) {
        self.endpoint.close(0u32.into(), b"");
    }
}
