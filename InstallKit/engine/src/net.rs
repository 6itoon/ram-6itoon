//! Which of this iPhone's own addresses can be dialled, and the socket that
//! reaches `lockdownd` on them.

use std::ffi::CStr;
use std::io;
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV6};

use tokio::net::{TcpSocket, TcpStream};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Interface {
    pub name: String,
    pub address: Ipv4Addr,
}

/// Every IPv4 address of an interface that is up.
pub fn interfaces() -> Vec<Interface> {
    let mut found = Vec::new();
    unsafe {
        let mut head: *mut libc::ifaddrs = std::ptr::null_mut();
        if libc::getifaddrs(&mut head) != 0 {
            return found;
        }
        let mut cursor = head;
        while !cursor.is_null() {
            let entry = &*cursor;
            cursor = entry.ifa_next;
            if entry.ifa_addr.is_null() || entry.ifa_flags as libc::c_int & libc::IFF_UP == 0 {
                continue;
            }
            if (*entry.ifa_addr).sa_family as libc::c_int != libc::AF_INET {
                continue;
            }
            let addr = &*(entry.ifa_addr as *const libc::sockaddr_in);
            found.push(Interface {
                name: CStr::from_ptr(entry.ifa_name).to_string_lossy().into_owned(),
                address: Ipv4Addr::from(u32::from_be(addr.sin_addr.s_addr)),
            });
        }
        libc::freeifaddrs(head);
    }
    found
}

/// Wi-Fi (`en*`) and Personal Hotspot (`bridge*`) addresses, Wi-Fi first.
/// `lockdownd` answers connections that come from one of these.
pub fn local_link(all: &[Interface]) -> Vec<Ipv4Addr> {
    let usable = |i: &&Interface| !i.address.is_loopback() && !i.address.is_link_local();
    let of = |prefix: &str| -> Vec<Ipv4Addr> {
        all.iter()
            .filter(usable)
            .filter(|i| i.name.starts_with(prefix))
            .map(|i| i.address)
            .collect()
    };
    let mut list = of("en");
    list.extend(of("bridge"));
    list
}

/// The address of a loopback VPN (SideStore's WireGuard tunnel, LocalDevVPN):
/// a tunnel interface inside 10.7.0.0/16.
pub fn loopback_vpn(all: &[Interface]) -> Option<Ipv4Addr> {
    all.iter()
        .find(|i| {
            let o = i.address.octets();
            (i.name.starts_with("utun") || i.name.starts_with("ipsec")) && o[0] == 10 && o[1] == 7
        })
        .map(|i| i.address)
}

/// Connects to `port` on one of this iPhone's own addresses.
///
/// A plain socket is refused by the app sandbox. A dual-stack IPv6 socket bound
/// to the loopback interface, dialling the address in its IPv4-mapped form, is
/// delivered locally and arrives with an on-link source address, which is what
/// lockdownd asks for since iOS 26.4.
pub async fn dial_own(address: Ipv4Addr, port: u16) -> io::Result<TcpStream> {
    let socket = TcpSocket::new_v6()?;
    #[cfg(unix)]
    {
        use std::os::fd::AsRawFd;
        let fd = socket.as_raw_fd();
        set_option(fd, libc::IPV6_V6ONLY, 0)?;
        #[cfg(target_vendor = "apple")]
        {
            let index = unsafe { libc::if_nametoindex(c"lo0".as_ptr()) };
            if index == 0 {
                return Err(io::Error::last_os_error());
            }
            set_option(fd, libc::IPV6_BOUND_IF, index as libc::c_int)?;
        }
    }
    let target = SocketAddr::V6(SocketAddrV6::new(address.to_ipv6_mapped(), port, 0, 0));
    let stream = socket.connect(target).await?;
    stream.set_nodelay(true).ok();
    Ok(stream)
}

#[cfg(unix)]
fn set_option(fd: libc::c_int, name: libc::c_int, value: libc::c_int) -> io::Result<()> {
    let result = unsafe {
        libc::setsockopt(
            fd,
            libc::IPPROTO_IPV6,
            name,
            &value as *const libc::c_int as *const libc::c_void,
            std::mem::size_of::<libc::c_int>() as libc::socklen_t,
        )
    };
    if result == 0 { Ok(()) } else { Err(io::Error::last_os_error()) }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn on(name: &str, address: [u8; 4]) -> Interface {
        Interface { name: name.into(), address: address.into() }
    }

    #[test]
    fn wifi_comes_before_hotspot_and_others_are_left_out() {
        let all = [
            on("lo0", [127, 0, 0, 1]),
            on("pdp_ip0", [10, 11, 12, 13]),
            on("bridge100", [172, 20, 10, 1]),
            on("en0", [192, 168, 1, 7]),
            on("en2", [169, 254, 3, 4]),
            on("utun4", [10, 7, 0, 10]),
        ];
        assert_eq!(local_link(&all), vec![Ipv4Addr::new(192, 168, 1, 7), Ipv4Addr::new(172, 20, 10, 1)]);
        assert_eq!(loopback_vpn(&all), Some(Ipv4Addr::new(10, 7, 0, 10)));
        assert_eq!(loopback_vpn(&all[..5]), None);
    }

    #[tokio::test]
    async fn mapped_dial_reaches_an_ipv4_listener() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let (dialled, accepted) = tokio::join!(dial_own(Ipv4Addr::LOCALHOST, port), listener.accept());
        dialled.unwrap();
        accepted.unwrap();
    }
}
