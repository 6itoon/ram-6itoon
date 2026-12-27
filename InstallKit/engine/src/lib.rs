//! The C interface of ram 6itoon's install engine.
//!
//! Every call blocks and belongs on a background thread. A function that can
//! fail returns NULL on success, or a JSON text `{"code": …, "message": …}`
//! that the caller gives back to `rk_string_free`.

mod device;
mod loopback;
mod net;
mod pairing;

use std::ffi::{CStr, CString, c_char, c_void};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::PathBuf;
use std::sync::{LazyLock, Mutex};

use base64::{Engine as _, engine::general_purpose::STANDARD};
use device::{Device, Failure};
use pairing::PairingHost;
use tokio::runtime::Runtime;

static RUNTIME: LazyLock<Runtime> = LazyLock::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .thread_name("ramkit")
        .enable_all()
        .build()
        .expect("runtime")
});

/// `(context, stage, fraction)`; `stage` is "upload" or "install".
pub type RKProgress = extern "C" fn(*mut c_void, *const c_char, f64);

pub struct RKDevice(Mutex<Device>);

fn owned(text: impl Into<Vec<u8>>) -> *mut c_char {
    let mut bytes = text.into();
    bytes.retain(|b| *b != 0);
    CString::new(bytes).unwrap_or_default().into_raw()
}

/// Runs `work`, turning a failure, or a panic, into the error text.
fn guarded(work: impl FnOnce() -> Result<(), Failure>) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(work))
        .unwrap_or_else(|_| Err(Failure::new("internal", "the engine stopped unexpectedly")));
    match result {
        Ok(()) => std::ptr::null_mut(),
        Err(e) => owned(serde_json::json!({ "code": e.code, "message": e.message }).to_string()),
    }
}

unsafe fn text(pointer: *const c_char) -> Result<String, Failure> {
    if pointer.is_null() {
        return Err(Failure::new("internal", "missing argument"));
    }
    Ok(unsafe { CStr::from_ptr(pointer) }.to_string_lossy().into_owned())
}

unsafe fn bytes<'a>(pointer: *const u8, length: usize) -> &'a [u8] {
    if pointer.is_null() { &[] } else { unsafe { std::slice::from_raw_parts(pointer, length) } }
}

unsafe fn with<T>(
    device: *mut RKDevice,
    work: impl FnOnce(&mut Device) -> Result<T, Failure>,
) -> Result<T, Failure> {
    let device = unsafe { device.as_ref() }.ok_or_else(|| Failure::new("internal", "no device"))?;
    work(&mut device.0.lock().unwrap_or_else(|e| e.into_inner()))
}

/// # Safety
/// `text` came from this library, or is NULL.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_string_free(text: *mut c_char) {
    if !text.is_null() {
        drop(unsafe { CString::from_raw(text) });
    }
}

/// Bit 1: a lockdown record. Bit 2: a remote pairing record. 0: neither.
///
/// # Safety
/// `data` points to `length` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_pairing_kind(data: *const u8, length: usize) -> i32 {
    let data = unsafe { bytes(data, length) };
    catch_unwind(|| {
        let pairing = device::read_pairing(data);
        pairing.lockdown.is_some() as i32 | (pairing.remote.is_some() as i32) << 1
    })
    .unwrap_or(0)
}

/// `{"own": ["192.168.1.7"], "vpn": "10.7.0.10" | null, "vpnIdle": seconds | null}`
#[unsafe(no_mangle)]
pub extern "C" fn rk_network() -> *mut c_char {
    let all = net::interfaces();
    let own: Vec<String> = net::local_link(&all).iter().map(|a| a.to_string()).collect();
    let vpn = net::loopback_vpn(&all).map(|a| a.to_string());
    owned(serde_json::json!({ "own": own, "vpn": vpn, "vpnIdle": loopback::idle_seconds() }).to_string())
}

/// Answers the WireGuard loopback tunnel until `rk_loopback_stop`.
#[unsafe(no_mangle)]
pub extern "C" fn rk_loopback_start() -> *mut c_char {
    guarded(|| loopback::start(loopback::PORT).map_err(|e| Failure::new("loopback", e.to_string())))
}

#[unsafe(no_mangle)]
pub extern "C" fn rk_loopback_stop() {
    loopback::stop();
}

/// # Safety
/// `data` points to `length` bytes; `out` is writable. The device goes to
/// `rk_device_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_connect(data: *const u8, length: usize, out: *mut *mut RKDevice) -> *mut c_char {
    let data = unsafe { bytes(data, length) };
    guarded(|| {
        let device = RUNTIME.block_on(Device::connect(data))?;
        unsafe { *out = Box::into_raw(Box::new(RKDevice(Mutex::new(device)))) };
        Ok(())
    })
}

/// # Safety
/// `device` came from `rk_connect` and isn't used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_device_free(device: *mut RKDevice) {
    if !device.is_null() {
        // Dropping a tunnel stops its tasks, which needs the runtime.
        let _guard = RUNTIME.enter();
        drop(unsafe { Box::from_raw(device) });
    }
}

/// `{"udid": …, "model": …, "version": …, "route": "direct" | "vpn"}`
///
/// # Safety
/// `device` came from `rk_connect`; `out` is writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_device_info(device: *mut RKDevice, out: *mut *mut c_char) -> *mut c_char {
    guarded(|| {
        let info = unsafe {
            with(device, |d| {
                Ok(serde_json::json!({
                    "udid": d.property("UniqueDeviceID"),
                    "model": d.property("ProductType"),
                    "version": d.property("OSVersion"),
                    "route": d.route,
                }))
            })
        }?;
        unsafe { *out = owned(info.to_string()) };
        Ok(())
    })
}

struct Report {
    call: RKProgress,
    context: *mut c_void,
}
// The caller promises a callback that may run on any thread.
unsafe impl Send for Report {}
unsafe impl Sync for Report {}

impl Report {
    fn send(&self, stage: &'static str, fraction: f64) {
        let stage = if stage == "upload" { c"upload" } else { c"install" };
        (self.call)(self.context, stage.as_ptr(), fraction);
    }
}

/// # Safety
/// `device` came from `rk_connect`, the texts are C strings, and `progress`
/// can be called from any thread until this returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_install(
    device: *mut RKDevice,
    ipa: *const c_char,
    bundle_id: *const c_char,
    progress: RKProgress,
    context: *mut c_void,
) -> *mut c_char {
    guarded(|| {
        let (ipa, bundle_id) = unsafe { (PathBuf::from(text(ipa)?), text(bundle_id)?) };
        let report = Report { call: progress, context };
        let send = |stage: &'static str, fraction: f64| report.send(stage, fraction);
        unsafe { with(device, |d| RUNTIME.block_on(d.install(&ipa, &bundle_id, &send))) }
    })
}

/// # Safety
/// `device` came from `rk_connect`; `data` points to `length` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_install_profile(device: *mut RKDevice, data: *const u8, length: usize) -> *mut c_char {
    let profile = unsafe { bytes(data, length) }.to_vec();
    guarded(|| unsafe { with(device, |d| RUNTIME.block_on(d.install_profile(profile))) })
}

/// `[{"id": …, "name": …, "version": …}]`
///
/// # Safety
/// `device` came from `rk_connect`; `out` is writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_user_apps(device: *mut RKDevice, out: *mut *mut c_char) -> *mut c_char {
    guarded(|| {
        let apps = unsafe { with(device, |d| RUNTIME.block_on(d.user_apps())) }?;
        let list: Vec<_> = apps
            .into_iter()
            .map(|(id, name, version)| serde_json::json!({ "id": id, "name": name, "version": version }))
            .collect();
        unsafe { *out = owned(serde_json::Value::Array(list).to_string()) };
        Ok(())
    })
}

/// # Safety
/// `device` came from `rk_connect`; `bundle_id` is a C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_uninstall(device: *mut RKDevice, bundle_id: *const c_char) -> *mut c_char {
    guarded(|| {
        let bundle_id = unsafe { text(bundle_id) }?;
        unsafe { with(device, |d| RUNTIME.block_on(d.uninstall(&bundle_id))) }
    })
}

/// # Safety
/// `device` came from `rk_connect`, the texts are C strings and `data` points
/// to `length` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_place_file(
    device: *mut RKDevice,
    bundle_id: *const c_char,
    name: *const c_char,
    data: *const u8,
    length: usize,
) -> *mut c_char {
    let data = unsafe { bytes(data, length) };
    guarded(|| {
        let (bundle_id, name) = unsafe { (text(bundle_id)?, text(name)?) };
        unsafe { with(device, |d| RUNTIME.block_on(d.place(&bundle_id, &name, data))) }
    })
}

/// A host this iPhone can pair with from Settings.
pub struct RKPairing(PairingHost);

/// `(context, code)`; the code is what to type into Settings.
pub type RKCode = extern "C" fn(*mut c_void, *const c_char);

/// Opens a host. `existing` is the current pairing file, or empty; `irk` is
/// NULL or the 16 bytes an earlier pairing returned. `announce` gets
/// `{"port": …, "identifier": …, "records": {…}}` for Bonjour.
///
/// # Safety
/// The pointers are valid for the lengths given; `out` and `announce` are
/// writable. The host goes to `rk_pairing_free`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_pairing_open(
    existing: *const u8,
    length: usize,
    irk: *const u8,
    out: *mut *mut RKPairing,
    announce: *mut *mut c_char,
) -> *mut c_char {
    let existing = unsafe { bytes(existing, length) };
    let irk = if irk.is_null() { None } else { unsafe { std::slice::from_raw_parts(irk, 16) }.try_into().ok() };
    guarded(|| {
        let host = RUNTIME.block_on(PairingHost::new(existing, irk))?;
        let records: serde_json::Map<_, _> = host.records().into_iter().map(|(k, v)| (k, v.into())).collect();
        let text = serde_json::json!({ "port": host.port, "identifier": host.identifier(), "records": records });
        unsafe {
            *announce = owned(text.to_string());
            *out = Box::into_raw(Box::new(RKPairing(host)));
        }
        Ok(())
    })
}

/// Waits until the iPhone has paired, or `rk_pairing_cancel`. `out` gets
/// `{"file": base64, "irk": base64, "device": name}`.
///
/// # Safety
/// `host` came from `rk_pairing_open`; `code` can be called from this thread
/// until this returns; `out` is writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_pairing_wait(
    host: *const RKPairing,
    code: RKCode,
    context: *mut c_void,
    out: *mut *mut c_char,
) -> *mut c_char {
    guarded(|| {
        let host = unsafe { host.as_ref() }.ok_or_else(|| Failure::new("internal", "no host"))?;
        let show = |digits: &str| {
            if let Ok(digits) = CString::new(digits) {
                code(context, digits.as_ptr());
            }
        };
        let paired = RUNTIME.block_on(host.0.wait(show))?;
        let text = serde_json::json!({
            "file": STANDARD.encode(&paired.file),
            "irk": STANDARD.encode(paired.irk),
            "device": paired.device,
        });
        unsafe { *out = owned(text.to_string()) };
        Ok(())
    })
}

/// Ends `rk_pairing_wait` from another thread.
///
/// # Safety
/// `host` came from `rk_pairing_open` and wasn't freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_pairing_cancel(host: *const RKPairing) {
    if let Some(host) = unsafe { host.as_ref() } {
        host.0.cancel();
    }
}

/// # Safety
/// `host` came from `rk_pairing_open`, and no `rk_pairing_wait` is running.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rk_pairing_free(host: *mut RKPairing) {
    if !host.is_null() {
        let _guard = RUNTIME.enter();
        drop(unsafe { Box::from_raw(host) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_bad_pairing_file_comes_back_as_json() {
        let mut device = std::ptr::null_mut();
        let error = unsafe { rk_connect(b"x".as_ptr(), 1, &mut device) };
        assert!(device.is_null());
        let text = unsafe { CStr::from_ptr(error) }.to_str().unwrap().to_owned();
        unsafe { rk_string_free(error) };
        let value: serde_json::Value = serde_json::from_str(&text).unwrap();
        assert_eq!(value["code"], "bad_pairing");
    }

    #[test]
    fn missing_arguments_are_errors_not_crashes() {
        extern "C" fn nothing(_: *mut c_void, _: *const c_char, _: f64) {}
        let null = std::ptr::null_mut();
        let error = unsafe { rk_install(null, std::ptr::null(), std::ptr::null(), nothing, std::ptr::null_mut()) };
        assert!(!error.is_null());
        unsafe { rk_string_free(error) };
        let error = unsafe { rk_uninstall(null, c"a.b".as_ptr()) };
        assert!(!error.is_null());
        unsafe { rk_string_free(error) };
        assert_eq!(unsafe { rk_pairing_kind(std::ptr::null(), 0) }, 0);
    }

    #[test]
    fn network_is_valid_json() {
        let pointer = rk_network();
        let text = unsafe { CStr::from_ptr(pointer) }.to_str().unwrap().to_owned();
        unsafe { rk_string_free(pointer) };
        assert!(serde_json::from_str::<serde_json::Value>(&text).unwrap()["own"].is_array());
    }
}
