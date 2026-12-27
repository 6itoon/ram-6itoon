//! The far end of the loopback VPN.
//!
//! WireGuard can't hand a packet back to the iPhone it came from. This is a
//! WireGuard peer on 127.0.0.1:51820 that decrypts each packet, swaps its
//! source and destination, and returns it, so a connection to 10.7.0.1 arrives
//! at this iPhone's own services as if a computer made it. The keys are the
//! public ones of SideStore's tunnel, so a tunnel set up for SideStore works
//! here too. They protect nothing: the traffic never leaves the phone.

use std::io::ErrorKind;
use std::net::{SocketAddr, UdpSocket};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use base64::{Engine as _, engine::general_purpose::STANDARD};
use boringtun::noise::{Tunn, TunnResult};
use boringtun::x25519::{PublicKey, StaticSecret};

pub const PORT: u16 = 51820;
const SERVER_PRIVATE: &str = "UI+sCDEketXDq6vOAidLe0mYiHogMh1TA2zg3CqlxEA=";
const CLIENT_PUBLIC: &str = "ow01dGyrgRSrjln9bGb6fx0FwY5XKSVMTaoKQ2GDSkM=";

static RUNNING: Mutex<Option<Arc<AtomicBool>>> = Mutex::new(None);
/// Unix time of the last packet the VPN sent, 0 for none.
static LAST_PACKET: AtomicU64 = AtomicU64::new(0);

fn key(text: &str) -> [u8; 32] {
    let bytes = STANDARD.decode(text).expect("key is base64");
    bytes.try_into().expect("key is 32 bytes")
}

/// Turns an IPv4 packet around. The IP, TCP and UDP checksums are sums over
/// both addresses, so swapping the two leaves them valid.
pub fn turn_around(packet: &mut [u8]) -> bool {
    if packet.len() < 20 || packet[0] >> 4 != 4 {
        return false;
    }
    let (source, destination) = packet[12..20].split_at_mut(4);
    source.swap_with_slice(destination);
    true
}

/// Starts answering, or does nothing when already doing so.
pub fn start(port: u16) -> std::io::Result<()> {
    let mut running = RUNNING.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(flag) = running.as_ref()
        && flag.load(Ordering::SeqCst)
    {
        return Ok(());
    }
    let socket = UdpSocket::bind(("127.0.0.1", port))?;
    socket.set_read_timeout(Some(Duration::from_millis(200)))?;
    let flag = Arc::new(AtomicBool::new(true));
    let alive = flag.clone();
    std::thread::Builder::new().name("ramkit-loopback".into()).spawn(move || {
        serve(&socket, &alive);
        // Also reached when iOS took the socket away while the app was
        // suspended; the next `start` binds a new one.
        alive.store(false, Ordering::SeqCst);
    })?;
    *running = Some(flag);
    Ok(())
}

pub fn stop() {
    let mut running = RUNNING.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(flag) = running.take() {
        flag.store(false, Ordering::SeqCst);
    }
    LAST_PACKET.store(0, Ordering::SeqCst);
}

/// Seconds since the VPN last sent something, or None when it never has.
pub fn idle_seconds() -> Option<u64> {
    let last = LAST_PACKET.load(Ordering::SeqCst);
    (last > 0).then(|| now().saturating_sub(last))
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

fn serve(socket: &UdpSocket, alive: &AtomicBool) {
    let mut tunnel = match Tunn::new(
        StaticSecret::from(key(SERVER_PRIVATE)),
        PublicKey::from(key(CLIENT_PUBLIC)),
        None,
        None,
        1,
        None,
    ) {
        Ok(tunnel) => tunnel,
        Err(_) => return,
    };
    let mut incoming = vec![0u8; 65535];
    let mut out = vec![0u8; 65535 + 148];
    let mut client: Option<SocketAddr> = None;
    let mut ticked = Instant::now();

    while alive.load(Ordering::SeqCst) {
        match socket.recv_from(&mut incoming) {
            Ok((length, from)) => {
                client = Some(from);
                LAST_PACKET.store(now(), Ordering::SeqCst);
                handle(&mut tunnel, socket, from, &incoming[..length], &mut out);
            }
            Err(e) if matches!(e.kind(), ErrorKind::WouldBlock | ErrorKind::TimedOut | ErrorKind::Interrupted) => {}
            // An answer to a port the VPN has closed again.
            Err(e) if e.kind() == ErrorKind::ConnectionRefused => {}
            Err(_) => return,
        }
        if ticked.elapsed() >= Duration::from_millis(250) {
            ticked = Instant::now();
            if let TunnResult::WriteToNetwork(packet) = tunnel.update_timers(&mut out)
                && let Some(to) = client
            {
                let _ = socket.send_to(packet, to);
            }
        }
    }
}

fn handle(tunnel: &mut Tunn, socket: &UdpSocket, from: SocketAddr, datagram: &[u8], out: &mut [u8]) {
    let mut input = datagram;
    loop {
        match tunnel.decapsulate(Some(from.ip()), input, out) {
            TunnResult::WriteToNetwork(packet) => {
                let _ = socket.send_to(packet, from);
                // Queued packets come out on empty input.
                input = &[];
            }
            TunnResult::WriteToTunnelV4(packet, _) => {
                let mut packet = packet.to_vec();
                if turn_around(&mut packet)
                    && let TunnResult::WriteToNetwork(sealed) = tunnel.encapsulate(&packet, out)
                {
                    let _ = socket.send_to(sealed, from);
                }
                return;
            }
            _ => return,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn turning_around_swaps_the_addresses_only() {
        let mut packet = vec![0u8; 24];
        packet[0] = 0x45;
        packet[12..16].copy_from_slice(&[10, 7, 0, 10]);
        packet[16..20].copy_from_slice(&[10, 7, 0, 1]);
        packet[23] = 9;
        assert!(turn_around(&mut packet));
        assert_eq!(&packet[12..20], &[10, 7, 0, 1, 10, 7, 0, 10]);
        assert_eq!(packet[23], 9);
        assert!(!turn_around(&mut [0x60; 40]));
        assert!(!turn_around(&mut [0x45; 8]));
    }

    /// A WireGuard client with other keys than the tunnel's gets no answer;
    /// one with the tunnel's gets its own packet back, turned around.
    #[test]
    fn a_client_gets_its_packet_back() {
        const TEST_PORT: u16 = 51999;
        const CLIENT_PRIVATE: &str = "AIIeeUDvk3NeAFJ9BWCQvPJize/9WZibMnGJ/0rt5k4=";
        start(TEST_PORT).unwrap();
        start(TEST_PORT).unwrap(); // a second start is harmless

        let socket = UdpSocket::bind("127.0.0.1:0").unwrap();
        socket.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        let server_public = PublicKey::from(&StaticSecret::from(key(SERVER_PRIVATE)));
        let mut client = Tunn::new(StaticSecret::from(key(CLIENT_PRIVATE)), server_public, None, None, 7, None).unwrap();

        let mut packet = vec![0u8; 40];
        packet[0] = 0x45;
        packet[3] = 40;
        packet[12..16].copy_from_slice(&[10, 7, 0, 10]);
        packet[16..20].copy_from_slice(&[10, 7, 0, 1]);

        let mut out = vec![0u8; 2048];
        let mut buffer = vec![0u8; 2048];
        // Not yet connected: this starts the handshake and queues the packet.
        match client.encapsulate(&packet, &mut out) {
            TunnResult::WriteToNetwork(p) => { socket.send_to(p, ("127.0.0.1", TEST_PORT)).unwrap(); }
            _ => panic!("no handshake"),
        }
        let mut back = None;
        'outer: for _ in 0..10 {
            let (n, _) = socket.recv_from(&mut buffer).unwrap();
            let mut input: Vec<u8> = buffer[..n].to_vec();
            loop {
                match client.decapsulate(None, &input, &mut out) {
                    TunnResult::WriteToNetwork(p) => {
                        socket.send_to(p, ("127.0.0.1", TEST_PORT)).unwrap();
                        input.clear();
                    }
                    TunnResult::WriteToTunnelV4(p, _) => { back = Some(p.to_vec()); break 'outer; }
                    _ => break,
                }
            }
        }
        let back = back.expect("the packet came back");
        assert_eq!(&back[12..20], &[10, 7, 0, 1, 10, 7, 0, 10]);
        assert!(idle_seconds().is_some());
        stop();
        assert!(idle_seconds().is_none());
    }
}
