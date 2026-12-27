//! Pairing this iPhone with the app that runs on it.
//!
//! Since iOS 27 a device can start pairing itself: it lists hosts that announce
//! `_remotepairing-pairable-host._tcp` at the bottom of the Developer Mode page
//! in Settings, connects to the one tapped, and asks for the code it shows. The
//! app announces the service (only the system's Bonjour may); this is the host.

use std::net::Ipv4Addr;
use std::sync::Mutex;

use idevice::remote_pairing::{PairableHost, PairableHostInfo, RpPairingFile, RpPairingSocket};
use tokio::net::TcpListener;
use tokio::sync::Semaphore;

use crate::device::Failure;

/// The name in Settings. The host's identifier is made from it, so changing it
/// would make iOS see another computer.
const NAME: &str = "ram 6itoon";
const MODEL: &str = "Mac17,7";

pub struct PairingHost {
    listener: Mutex<Option<TcpListener>>,
    file: RpPairingFile,
    info: PairableHostInfo,
    /// What the file held besides the remote record.
    other: plist::Dictionary,
    pub port: u16,
    canceled: Semaphore,
}

pub struct Paired {
    pub file: Vec<u8>,
    pub irk: [u8; 16],
    pub device: String,
}

fn failure(error: impl std::fmt::Display) -> Failure {
    Failure::new("pairing", error.to_string())
}

impl PairingHost {
    /// `existing` and `irk` come from an earlier pairing. With the same keys a
    /// copy of the pairing file in another app stays good.
    pub async fn new(existing: &[u8], irk: Option<[u8; 16]>) -> Result<Self, Failure> {
        let mut file = RpPairingFile::generate(NAME);
        if let Ok(old) = RpPairingFile::from_bytes(existing)
            && old.identifier == file.identifier
        {
            file = old;
        }
        let mut info = PairableHostInfo::generate(NAME, MODEL);
        if let Some(irk) = irk {
            info.alt_irk = irk;
        }
        let listener = TcpListener::bind((Ipv4Addr::UNSPECIFIED, 0)).await.map_err(failure)?;
        let port = listener.local_addr().map_err(failure)?.port();
        let other = plist::from_bytes::<plist::Dictionary>(existing).unwrap_or_default();
        Ok(PairingHost {
            listener: Mutex::new(Some(listener)),
            file,
            info,
            other,
            port,
            canceled: Semaphore::new(0),
        })
    }

    pub fn identifier(&self) -> &str {
        &self.file.identifier
    }

    pub fn records(&self) -> Vec<(String, String)> {
        self.info.mdns_txt_records(&self.file.identifier)
    }

    /// Ends a wait, also one that hasn't begun.
    pub fn cancel(&self) {
        self.canceled.close();
    }

    /// Waits for the iPhone. `show` gets the code to type into Settings.
    pub async fn wait(&self, show: impl Fn(&str)) -> Result<Paired, Failure> {
        let listener = self
            .listener
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .take()
            .ok_or_else(|| Failure::new("pairing", "already used"))?;
        tokio::select! {
            biased;
            _ = self.canceled.acquire() => Err(Failure::new("canceled", "canceled")),
            result = self.serve(&listener, show) => result,
        }
    }

    async fn serve(&self, listener: &TcpListener, show: impl Fn(&str)) -> Result<Paired, Failure> {
        loop {
            let (stream, _) = listener.accept().await.map_err(failure)?;
            let mut file = self.file.clone();
            let mut host = PairableHost::new(RpPairingSocket::new_device(stream), self.info.clone());
            let shown = std::cell::Cell::new(false);
            let outcome = host
                .accept(&mut file, |code| {
                    shown.set(true);
                    show(&code);
                    async {}
                })
                .await;
            match outcome {
                Ok(device) => {
                    return Ok(Paired {
                        file: merged(&self.other, &file)?,
                        irk: self.info.alt_irk,
                        device: device.name,
                    });
                }
                // Something else on the network knocked, or iOS only looked.
                Err(_) if !shown.get() => continue,
                Err(e) => return Err(Failure::new("pairing_code", e.to_string())),
            }
        }
    }
}

/// The new remote record, with a lockdown record the old file may have had.
fn merged(other: &plist::Dictionary, file: &RpPairingFile) -> Result<Vec<u8>, Failure> {
    let fresh: plist::Dictionary = plist::from_bytes(&file.to_bytes()).map_err(failure)?;
    let mut all = other.clone();
    for (key, value) in fresh {
        all.insert(key, value);
    }
    let mut out = Vec::new();
    plist::to_writer_xml(&mut out, &all).map_err(failure)?;
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn keys_are_kept_from_an_earlier_pairing() {
        let first = PairingHost::new(b"", None).await.unwrap();
        let mut old: plist::Dictionary = plist::from_bytes(&first.file.to_bytes()).unwrap();
        old.insert("HostID".into(), "from a computer".into());
        let mut bytes = Vec::new();
        plist::to_writer_xml(&mut bytes, &old).unwrap();

        let second = PairingHost::new(&bytes, Some([7; 16])).await.unwrap();
        assert_eq!(second.file.private_key_bytes(), first.file.private_key_bytes());
        assert_eq!(second.info.alt_irk, [7; 16]);
        let again: plist::Dictionary = plist::from_bytes(&merged(&second.other, &second.file).unwrap()).unwrap();
        assert_eq!(again.get("HostID").and_then(|v| v.as_string()), Some("from a computer"));
        assert!(RpPairingFile::from_bytes(&merged(&second.other, &second.file).unwrap()).is_ok());
    }

    #[tokio::test]
    async fn another_hosts_keys_are_not_taken_over() {
        let theirs = RpPairingFile::generate("SideStore").to_bytes();
        let host = PairingHost::new(&theirs, None).await.unwrap();
        assert_eq!(host.identifier(), RpPairingFile::generate(NAME).identifier);
        assert!(host.records().iter().any(|(k, v)| k == "name" && v == NAME));
    }

    #[tokio::test]
    async fn a_knock_is_ignored_and_cancel_ends_the_wait() {
        let host = std::sync::Arc::new(PairingHost::new(b"", None).await.unwrap());
        let port = host.port;
        let waiting = host.clone();
        let local = tokio::task::LocalSet::new();
        local
            .run_until(async move {
                let wait = tokio::task::spawn_local(async move { waiting.wait(|_| panic!("no code yet")).await });
                drop(tokio::net::TcpStream::connect((Ipv4Addr::LOCALHOST, port)).await.unwrap());
                tokio::time::sleep(std::time::Duration::from_millis(200)).await;
                assert!(!wait.is_finished());
                host.cancel();
                assert_eq!(wait.await.unwrap().err().unwrap().code, "canceled");
            })
            .await;
    }

    #[tokio::test]
    async fn cancel_before_the_wait_counts() {
        let host = PairingHost::new(b"", None).await.unwrap();
        host.cancel();
        assert_eq!(host.wait(|_| {}).await.err().unwrap().code, "canceled");
    }
}
