//! A tunnel to this iPhone, and what the app does over it.

use std::net::{Ipv4Addr, SocketAddr};
use std::path::Path;
use std::pin::Pin;
use std::sync::atomic::{AtomicU16, Ordering};
use std::time::Duration;

use idevice::afc::{AfcClient, opcode::AfcFopenMode};
use idevice::core_device_proxy::CoreDeviceProxy;
use idevice::heartbeat::HeartbeatClient;
use idevice::house_arrest::HouseArrestClient;
use idevice::installation_proxy::InstallationProxyClient;
use idevice::misagent::MisagentClient;
use idevice::pairing_file::PairingFile;
use idevice::provider::IdeviceProvider;
use idevice::remote_pairing::{RemotePairingClient, RpPairingFile, RpPairingSocket, connect_tls_psk_tunnel_native};
use idevice::rsd::RsdHandshake;
use idevice::tcp::{adapter::Adapter, handle::AdapterHandle};
use idevice::{Idevice, IdeviceError, IdeviceService, RsdService};
use tokio::io::AsyncReadExt;
use tokio::net::TcpStream;
use tokio::time::timeout;

use crate::net;

/// The address a loopback VPN answers for this iPhone.
const LOOPBACK_PEER: Ipv4Addr = Ipv4Addr::new(10, 7, 0, 1);
const REMOTE_PAIRING_PORT: u16 = 49152;
const LOCKDOWN_PORT: u16 = 62078;
const LABEL: &str = "ram 6itoon";
const DIAL: Duration = Duration::from_secs(6);
const SETUP: Duration = Duration::from_secs(20);
/// Long enough to look for the listener on every port.
const SEARCH: Duration = Duration::from_secs(75);
const STAGING: &str = "PublicStaging";

/// Where the listener was last found, until the app is started again.
static LISTENER_PORT: AtomicU16 = AtomicU16::new(REMOTE_PAIRING_PORT);

/// What went wrong, in a form the app can explain.
#[derive(Debug)]
pub struct Failure {
    pub code: &'static str,
    pub message: String,
}

impl Failure {
    pub fn new(code: &'static str, message: impl Into<String>) -> Self {
        Failure { code, message: message.into() }
    }
}

type Result<T> = std::result::Result<T, Failure>;

fn failed(code: &'static str) -> impl Fn(IdeviceError) -> Failure {
    move |e| Failure::new(code, describe(&e))
}

fn describe(error: &IdeviceError) -> String {
    let short = error.to_string();
    let long = format!("{error:?}");
    if long.contains(&short) || long.len() > 400 { short } else { format!("{short} ({long})") }
}

/// The records a pairing file holds. iLoader's have both kinds.
pub struct Pairing {
    pub lockdown: Option<PairingFile>,
    pub remote: Option<RpPairingFile>,
}

pub fn read_pairing(bytes: &[u8]) -> Pairing {
    Pairing {
        lockdown: PairingFile::from_bytes(bytes).ok(),
        remote: RpPairingFile::from_bytes(bytes).ok(),
    }
}

/// Reaches lockdownd and its services on one of this iPhone's own addresses.
#[derive(Debug)]
struct OwnAddress {
    address: Ipv4Addr,
    pairing: PairingFile,
}

type Later<T> = Pin<Box<dyn Future<Output = std::result::Result<T, IdeviceError>> + Send>>;

impl IdeviceProvider for OwnAddress {
    fn connect(&self, port: u16) -> Later<Idevice> {
        let address = self.address;
        Box::pin(async move {
            let stream = match timeout(DIAL, net::dial_own(address, port)).await {
                Ok(result) => result?,
                Err(_) => return Err(std::io::Error::from(std::io::ErrorKind::TimedOut).into()),
            };
            Ok(Idevice::new(Box::new(stream), LABEL))
        })
    }

    fn label(&self) -> &str {
        LABEL
    }

    fn get_pairing_file(&self) -> Later<PairingFile> {
        let pairing = self.pairing.clone();
        Box::pin(async move { Ok(pairing) })
    }
}

pub struct Device {
    adapter: AdapterHandle,
    services: RsdHandshake,
    heartbeat: Option<tokio::task::JoinHandle<()>>,
    /// "direct" or "vpn".
    pub route: &'static str,
}

impl Drop for Device {
    fn drop(&mut self) {
        if let Some(task) = self.heartbeat.take() {
            task.abort();
        }
    }
}

impl Device {
    /// Tries every way this pairing file allows: straight to lockdownd first,
    /// which needs no VPN, then through the loopback VPN.
    pub async fn connect(bytes: &[u8]) -> Result<Device> {
        let pairing = read_pairing(bytes);
        if pairing.lockdown.is_none() && pairing.remote.is_none() {
            return Err(Failure::new("bad_pairing", "no pairing record in the file"));
        }
        let interfaces = net::interfaces();
        let own = net::local_link(&interfaces);
        let vpn = net::loopback_vpn(&interfaces);
        let mut notes: Vec<String> = Vec::new();

        if let Some(record) = &pairing.lockdown {
            for address in &own {
                match limited(Self::direct(*address, record.clone())).await {
                    Ok(device) => return Ok(device),
                    Err(e) => notes.push(format!("direct: {}", e.message)),
                }
            }
        }

        let (mut rejected, mut unheard) = (false, false);
        if let Some(record) = &pairing.remote {
            match timeout(SEARCH, Self::through_vpn(record))
                .await
                .unwrap_or_else(|_| Err(Failure::new("no_route", "no answer")))
            {
                Ok(device) => return Ok(device),
                Err(e) => {
                    rejected = e.code == "pairing_rejected";
                    unheard = e.code == "no_listener";
                    notes.push(format!("vpn: {}", e.message));
                }
            }
        }

        let code = if rejected {
            "pairing_rejected"
        } else if unheard {
            "no_listener"
        } else if pairing.remote.is_some() && vpn.is_none() {
            "vpn_off"
        } else if own.is_empty() && vpn.is_none() {
            "no_wifi"
        } else {
            "no_route"
        };
        Err(Failure::new(code, if notes.is_empty() { "nothing to dial".into() } else { notes.join("; ") }))
    }

    async fn direct(address: Ipv4Addr, pairing: PairingFile) -> Result<Device> {
        let provider = OwnAddress { address, pairing };
        // lockdownd drops a network session that has no heartbeat.
        let mut heart = HeartbeatClient::connect(&provider).await.map_err(failed("no_route"))?;
        let heartbeat = tokio::spawn(async move {
            let mut interval = 15;
            while let Ok(next) = heart.get_marco(interval + 5).await {
                interval = next;
                if heart.send_polo().await.is_err() {
                    break;
                }
            }
        });
        let tunnel = async {
            let proxy = CoreDeviceProxy::connect(&provider).await?;
            let port = proxy.tunnel_info().server_rsd_port;
            let mut adapter = proxy.create_software_tunnel()?.to_async_handle();
            let stream = adapter.connect(port).await.map_err(IdeviceError::from)?;
            let services = RsdHandshake::new(stream).await?;
            Ok::<_, IdeviceError>((adapter, services))
        }
        .await;
        match tunnel {
            Ok((adapter, services)) => Ok(Device { adapter, services, heartbeat: Some(heartbeat), route: "direct" }),
            Err(e) => {
                heartbeat.abort();
                Err(failed("no_route")(e))
            }
        }
    }

    /// Opens iOS's remote pairing listener. It has the first port iOS hands
    /// out, or, when something else was faster after a restart, a later one.
    async fn listener() -> Result<RemotePairingClient<RpPairingSocket<TcpStream>>> {
        let known = LISTENER_PORT.load(Ordering::Relaxed);
        for port in [known, REMOTE_PAIRING_PORT] {
            match greet(port).await {
                Ok(client) => return Ok(client),
                // Nobody answers for the address at all: there's no VPN.
                Err(e) if e.code == "silent" => return Err(Failure::new("no_route", e.message)),
                Err(_) => {}
            }
        }
        let ports: Vec<u16> = (REMOTE_PAIRING_PORT + 1..=u16::MAX).filter(|p| *p != LOCKDOWN_PORT).collect();
        for open in open_ports(LOOPBACK_PEER, &ports).await {
            if let Ok(client) = greet(open).await {
                LISTENER_PORT.store(open, Ordering::Relaxed);
                return Ok(client);
            }
        }
        Err(Failure::new("no_listener", "nothing answers remote pairing"))
    }

    async fn through_vpn(record: &RpPairingFile) -> Result<Device> {
        let mut client = Self::listener().await?;
        limited(async {
            // Never `pair`: that would ask for a code nobody is shown.
            client.validate_pairing(&mut record.clone()).await.map_err(failed("pairing_rejected"))
        })
        .await?;
        let port = client.create_tcp_listener().await.map_err(failed("no_route"))?;
        let tunnel = connect_tls_psk_tunnel_native(dial(LOOPBACK_PEER, port).await?, client.encryption_key())
            .await
            .map_err(failed("no_route"))?;

        let address = |text: &str| {
            text.parse::<std::net::IpAddr>().map_err(|e| Failure::new("no_route", e.to_string()))
        };
        let ours = address(&tunnel.info.client_address)?;
        let theirs = address(&tunnel.info.server_address)?;
        let mtu = tunnel.info.mtu as usize;
        let port = tunnel.info.server_rsd_port;
        let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), ours, theirs);
        adapter.set_mss(mtu.min(8192) - 60);
        let mut adapter = adapter.to_async_handle();
        let stream = adapter.connect(port).await.map_err(|e| Failure::new("no_route", e.to_string()))?;
        let services = RsdHandshake::new(stream).await.map_err(failed("no_route"))?;
        Ok(Device { adapter, services, heartbeat: None, route: "vpn" })
    }

    pub fn property(&self, name: &str) -> Option<String> {
        self.services.properties.get(name)?.as_string().map(str::to_owned)
    }

    /// Copies the .ipa over and has the iPhone install it. `progress` gets
    /// ("upload" | "install", 0...1).
    pub async fn install(
        &mut self,
        ipa: &Path,
        bundle_id: &str,
        progress: &(dyn Fn(&'static str, f64) + Sync),
    ) -> Result<()> {
        let staged = format!("{STAGING}/ram6itoon-{bundle_id}.ipa");
        let mut afc = AfcClient::connect_rsd(&mut self.adapter, &mut self.services)
            .await
            .map_err(failed("upload"))?;
        // It's usually there already, which is an error too.
        let _ = afc.mk_dir(STAGING).await;
        let sent = Self::upload(&mut afc, ipa, &staged, progress).await;
        let result = match sent {
            Ok(()) => self.install_staged(&staged, bundle_id, progress).await,
            Err(e) => Err(e),
        };
        // A copy left behind would take the space of the whole app.
        let _ = timeout(DIAL, afc.remove(staged)).await;
        result
    }

    async fn upload(
        afc: &mut AfcClient,
        ipa: &Path,
        staged: &str,
        progress: &(dyn Fn(&'static str, f64) + Sync),
    ) -> Result<()> {
        let local = |e: std::io::Error| Failure::new("upload", e.to_string());
        let mut source = tokio::fs::File::open(ipa).await.map_err(local)?;
        let total = source.metadata().await.map_err(local)?.len().max(1);
        let mut target = afc.open(staged, AfcFopenMode::WrOnly).await.map_err(failed("upload"))?;
        let mut chunk = vec![0u8; 1 << 20];
        let mut done = 0u64;
        progress("upload", 0.0);
        let outcome = loop {
            let count = match source.read(&mut chunk).await {
                Ok(0) => break Ok(()),
                Ok(count) => count,
                Err(e) => break Err(local(e)),
            };
            match timeout(Duration::from_secs(60), target.write_entire(&chunk[..count])).await {
                Ok(Ok(())) => {}
                Ok(Err(e)) => break Err(failed("upload")(e)),
                Err(_) => break Err(Failure::new("upload", "timed out")),
            }
            done += count as u64;
            progress("upload", done as f64 / total as f64);
        };
        let closed = target.close().await.map_err(failed("upload"));
        outcome.and(closed)
    }

    async fn install_staged(
        &mut self,
        staged: &str,
        bundle_id: &str,
        progress: &(dyn Fn(&'static str, f64) + Sync),
    ) -> Result<()> {
        let mut client = InstallationProxyClient::connect_rsd(&mut self.adapter, &mut self.services)
            .await
            .map_err(failed("install"))?;
        let mut options = plist::Dictionary::new();
        options.insert("PackageType".into(), "Developer".into());
        options.insert("CFBundleIdentifier".into(), bundle_id.into());
        progress("install", 0.0);
        let report = |(percent, ()): (u64, ())| {
            progress("install", percent.min(100) as f64 / 100.0);
            async {}
        };
        client
            .install_with_callback(staged, Some(plist::Value::Dictionary(options)), report, ())
            .await
            .map_err(failed("install"))?;
        progress("install", 1.0);
        Ok(())
    }

    pub async fn install_profile(&mut self, profile: Vec<u8>) -> Result<()> {
        let mut client = MisagentClient::connect_rsd(&mut self.adapter, &mut self.services)
            .await
            .map_err(failed("profile"))?;
        client.install(profile).await.map_err(failed("profile"))
    }

    /// Writes a file into an app's Documents folder. The app has to share it,
    /// as SideStore does.
    pub async fn place(&mut self, bundle_id: &str, name: &str, data: &[u8]) -> Result<()> {
        let client = HouseArrestClient::connect_rsd(&mut self.adapter, &mut self.services)
            .await
            .map_err(failed("place"))?;
        let mut afc = client.vend_documents(bundle_id).await.map_err(failed("place"))?;
        let _ = afc.mk_dir("/Documents").await;
        let mut file = afc
            .open(format!("/Documents/{name}"), AfcFopenMode::Wr)
            .await
            .map_err(failed("place"))?;
        let written = file.write_entire(data).await.map_err(failed("place"));
        let closed = file.close().await.map_err(failed("place"));
        written.and(closed)
    }

    /// The apps that aren't Apple's, as (bundle id, name, version).
    pub async fn user_apps(&mut self) -> Result<Vec<(String, String, String)>> {
        let mut client = InstallationProxyClient::connect_rsd(&mut self.adapter, &mut self.services)
            .await
            .map_err(failed("apps"))?;
        let apps = client.get_apps(Some("User"), None).await.map_err(failed("apps"))?;
        let mut list: Vec<_> = apps
            .into_iter()
            .map(|(id, info)| {
                let text = |key: &str| {
                    info.as_dictionary().and_then(|d| d.get(key)).and_then(|v| v.as_string()).map(str::to_owned)
                };
                let name = text("CFBundleDisplayName").or_else(|| text("CFBundleName")).unwrap_or_else(|| id.clone());
                (id, name, text("CFBundleShortVersionString").unwrap_or_default())
            })
            .collect();
        list.sort();
        Ok(list)
    }

    pub async fn uninstall(&mut self, bundle_id: &str) -> Result<()> {
        let mut client = InstallationProxyClient::connect_rsd(&mut self.adapter, &mut self.services)
            .await
            .map_err(failed("uninstall"))?;
        client.uninstall(bundle_id, None).await.map_err(failed("uninstall"))
    }
}

async fn dial(address: Ipv4Addr, port: u16) -> Result<TcpStream> {
    match timeout(DIAL, TcpStream::connect(SocketAddr::from((address, port)))).await {
        Ok(Ok(stream)) => {
            stream.set_nodelay(true).ok();
            Ok(stream)
        }
        Ok(Err(e)) if e.kind() == std::io::ErrorKind::ConnectionRefused => Err(Failure::new("refused", e.to_string())),
        Ok(Err(e)) => Err(Failure::new("silent", e.to_string())),
        Err(_) => Err(Failure::new("silent", "timed out")),
    }
}

/// Connects and says hello. Only the remote pairing listener answers that.
async fn greet(port: u16) -> Result<RemotePairingClient<RpPairingSocket<TcpStream>>> {
    let mut client = RemotePairingClient::new(RpPairingSocket::new(dial(LOOPBACK_PEER, port).await?), LABEL);
    match timeout(Duration::from_secs(4), client.attempt_pair_verify()).await {
        Ok(Ok(_)) => Ok(client),
        Ok(Err(e)) => Err(failed("mute")(e)),
        Err(_) => Err(Failure::new("mute", "no answer")),
    }
}

/// Which of `ports` take a connection. Gives up when the address goes silent.
async fn open_ports(address: Ipv4Addr, ports: &[u16]) -> Vec<u16> {
    let mut open = Vec::new();
    for group in ports.chunks(48) {
        let mut knocks = tokio::task::JoinSet::new();
        for &port in group {
            knocks.spawn(async move {
                let answer = timeout(Duration::from_secs(2), TcpStream::connect(SocketAddr::from((address, port)))).await;
                (port, answer.map(|a| a.is_ok()))
            });
        }
        let mut silent = 0;
        while let Some(knock) = knocks.join_next().await {
            match knock {
                Ok((port, Ok(true))) => open.push(port),
                Ok((_, Err(_))) => silent += 1,
                _ => {}
            }
        }
        if silent == group.len() {
            break;
        }
    }
    open.sort_unstable();
    open
}

/// A peer that takes the connection and never answers must not hold the app.
async fn limited<T>(work: impl Future<Output = Result<T>>) -> Result<T> {
    timeout(SETUP, work).await.unwrap_or_else(|_| Err(Failure::new("no_route", "no answer")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_remote_record_is_recognised() {
        let bytes = RpPairingFile::generate("test").to_bytes();
        let pairing = read_pairing(&bytes);
        assert!(pairing.remote.is_some());
        assert!(pairing.lockdown.is_none());
        let none = read_pairing(b"not a plist");
        assert!(none.remote.is_none() && none.lockdown.is_none());
    }

    #[tokio::test]
    async fn an_open_port_is_found_among_closed_ones() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let from = port.saturating_sub(100).max(1);
        let ports: Vec<u16> = (from..=port.saturating_add(100)).collect();
        assert!(open_ports(Ipv4Addr::LOCALHOST, &ports).await.contains(&port));
    }

    #[tokio::test]
    async fn a_closed_port_refuses() {
        let port = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap().local_addr().unwrap().port();
        assert_eq!(dial(Ipv4Addr::LOCALHOST, port).await.err().unwrap().code, "refused");
    }

    #[tokio::test]
    async fn a_file_without_a_record_is_turned_down_at_once() {
        let error = Device::connect(b"<plist/>").await.err().unwrap();
        assert_eq!(error.code, "bad_pairing");
    }
}
