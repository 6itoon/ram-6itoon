# ram 6itoon

<p align="center">
  <img src="GetMoreRam/Assets.xcassets/AppLogo.imageset/AppLogo.png" width="120" alt="ram 6itoon">
</p>

<p align="center">
  <b>Increased Memory Limit</b> for sideloaded iOS apps — without Xcode<br>
  فعال‌سازی محدودیت حافظه بیشتر برای اپ‌های سایدلود شده، بدون نیاز به Xcode
</p>

<p align="center">
  <a href="https://github.com/6itoon/ram-6itoon/releases"><img src="https://img.shields.io/github/v/release/6itoon/ram-6itoon?style=flat-square&color=4C8BF5" alt="Release"></a>
  <a href="https://github.com/6itoon/ram-6itoon/actions"><img src="https://img.shields.io/github/actions/workflow/status/6itoon/ram-6itoon/build.yml?style=flat-square&label=build" alt="Build"></a>
  <img src="https://img.shields.io/badge/iOS-17%2B-blue?style=flat-square" alt="iOS">
  <img src="https://img.shields.io/badge/language-EN%20%7C%20FA-purple?style=flat-square" alt="Languages">
</p>

---

## What is this?

**ram 6itoon** is a lightweight on-device tool (based on [GetMoreRam](https://github.com/hugeBlack/GetMoreRam) + [StosSign](https://github.com/stossy11/StosSign)) that enables the **Increased Memory Limit** entitlement on your sideloaded apps.

You sign in with the same Apple ID used to sideload the target app, refresh App IDs, enable the entitlement, then reinstall the app from SideStore / AltStore / iloader.

---

## Features

| Feature | Description |
|--------|-------------|
| **Install apps (beta)** | Signs and installs an .ipa file, a link or an app from an AltStore source right on the iPhone, with more RAM from the start |
| **No Xcode** | Works entirely on-device |
| **Sign-in that works (Dec 2026)** | Automatic client info: reports a Mac on macOS 26.6 spelled “Mac OS X” — fixes HTTP 503, -80045, -80046 and -23782 |
| **Up-to-date Anisette list** | iLoader by default + Mac ADI servers (SideStore New, StikStore, jkcoxson), each tagged with its ADI library; sign-in moves on by itself if one doesn't answer |
| **Server tester** | Checks every server, shows latency, one tap to use the fastest |
| **Identity per ADI library** | Switching servers no longer breaks with -45061; switching back doesn't need a new 2FA code |
| **More capabilities** | Increased Memory Limit, **Extended Virtual Addressing** (Dolphin, UTM, MeloNX) and Increased Debugging Memory Limit |
| **Enable All** | Add the selected capabilities to every App ID in one go |
| **SideStore / AltStore source** | Add the source once and updates arrive automatically |
| **Weekly limit & expiry** | Free-account App ID limit tracker, expiry countdown, reminders, delete App IDs |
| **Search & status** | Search App IDs, see which already have the entitlement, pull to refresh, copy bundle ID |
| **Logs** | In-app log viewer with share/copy, personal data redacted |
| **Friendly errors** | Known Apple error codes come with a plain-language fix |
| **Sign out / quick sign in** | Saved Apple ID kept on this device only (no iCloud sync) |
| **Persian (فارسی)** | Full UI localization |
| **SideStore import** | Import exported SideStore account JSON |
| **Modern UI** | Dark glass theme inspired by SideInstaller, haptics, animations |

---

## Install

1. Download the latest **IPA** from [Releases](https://github.com/6itoon/ram-6itoon/releases)
2. Sideload with **SideStore**, **AltStore**, **iloader**, or **SideInstaller**
3. Open the app

Or build from source — GitHub Actions produces a fakesigned IPA on every push to `main`.

---

## How to use

1. Open **Settings** → **Sign in** with the Apple ID you used to sign the target app  
   *(or Import SideStore Account if you already exported it)*
2. Go to **App IDs** → **Refresh**
3. Tap the app you want
4. Tap **Add Increased Memory Limit**
5. Reinstall that app from SideStore / AltStore
6. Done — check that Increased Memory Limit is enabled

---

## Installing apps (beta)

The **Install** tab signs and installs apps on the iPhone itself, modelled on [SideInstaller by FrizzleM](https://github.com/FrizzleM/SideInstaller).

1. **Settings** → sign in
2. **Install** → **Advanced** → **Pairing**
   - iOS 27: *Start Pairing*, then in Settings › Privacy & Security › Developer Mode tap *Pair with ram 6itoon* and type the code from the notification
   - or import a pairing file, or take SideStore's (a SideStore version from September 2026 or later)
3. **Connection** → *Test the Connection*. A pairing file made by a computer connects directly on Wi-Fi; one the iPhone made itself needs the loopback VPN SideStore uses, and the page has a file for WireGuard
4. Pick an app from the menu, or your own `.ipa`, a link or a source, and tap **Install**

If Apple says you already have a certificate, use *Get It from SideStore* on the certificate page. The app never revokes one unless you confirm it.
A free Apple ID allows three apps at a time, ten App IDs a week and seven days per app; **Refresh** renews them.

Links other apps can open: `ram6itoon://install?url=<percent-encoded https link to an .ipa>`.

---

## SideStore / AltStore source

Add this source in SideStore or AltStore (or tap **Settings › Updates** in the app):

```
https://raw.githubusercontent.com/6itoon/ram-6itoon/main/source.json
```

---

## If login fails

1. Settings › Anisette › **Test Servers** and use the fastest *recommended* one (Mac ADI)
2. Leave **Client Info** on **Automatic**
3. Errors **-45061 / -22410 / “adi_pb too large”** → Troubleshooting › **Reset Anisette Identity**
4. Still failing → **Clean Up Keychain**, force-quit, reopen, sign in **once**
5. Accept any new agreements at [developer.apple.com/account](https://developer.apple.com/account)
6. Avoid spamming login — rate limits cause more failures
7. Open **Logs** and share them when asking for help (emails and IDs are redacted)

---

## Anisette servers (Dec 2026)

| Name | URL | Library |
|------|-----|---------|
| iLoader (default) | `https://ani.iloader.app` | Mac ADI |
| SideStore (New) | `https://new.ani.sidestore.io` | Mac ADI |
| StikStore | `https://ani3.stikstore.app` | Mac ADI |
| StikStore 2 | `https://ani2.stikstore.app` | Mac ADI |
| iLoader 2 | `https://ani2.iloader.app` | Mac ADI |
| jkcoxson | `https://mac-ani.jkcoxson.com` | Mac ADI (own identities) |
| jkcoxson 2 | `https://ani.jkcoxson.com` | Mac ADI (own identities) |

lillq's pool, the default until 1.3.2, is offline.

Android ADI servers (`ani.sidestore.io`, …) no longer work for sign-in: Apple answers them with -80046.

---

## Changelog

### 1.5.1
- **Fixed:** files couldn't be picked (pairing file, .ipa, SideStore account)
- **New:** install page with an app menu, Stable / Nightly and one Install button
- **New:** on iOS 27 the iPhone pairs with the app from Settings, without a pairing file
- **Fixed:** connecting after coming back from WireGuard, moved ports, stale profiles, installs behind other apps

### 1.5
- **New:** Install tab (beta): sign and install apps on the iPhone, from a file, a link or an AltStore source, with the memory capabilities added on the way
- **New:** uses SideStore's pairing file and certificate; refresh and remove installed apps

### 1.4.3
- **Fixed:** sign-in stays on the same server after the verification code and keeps identities Apple took before
- **Fixed:** order of Persian sentences that begin with a Latin word, mixed digits
- **Fixed:** the password field always opens a Latin keyboard

### 1.4.1
- **Improved:** the server fallback tries the reachable servers first
- **Fixed:** scrolled text ran through the status bar

### 1.4
- **Fixed:** sign-in through the default server: lillq's pool is offline, so the default is now iLoader and everyone still on lillq is moved
- **Fixed:** error -20970 with the right password: since 2026-12-25 Apple only looks at a sign-in that names its app
- **Fixed:** error -29004: Apple refuses most new anisette identities at random; the app makes others, up to 20 on each of two servers (the first sign-in can take a few minutes)
- **Fixed:** error -22410 from an identity made as another client, and -45061 between jkcoxson's and the other Mac servers
- **New:** if the chosen server doesn't answer, sign-in tries the next recommended one

### 1.3.2
- **Fixed:** expiry reminders with the Persian calendar; "not enabled" shown for App IDs with only Extended Virtual Addressing
- **Fixed:** signing out closes the open App ID page; Cancel stops anisette provisioning at once

### 1.3.1
- **Fixed:** false success messages when deleting or signing out during Enable All
- **Fixed:** a refresh lost the outcome of a running change; Cancel now stops a sign-in at once

### 1.3
- **Fixed:** sign-in errors, team picker, cancelling, Persian digits in the verification code, slow code entry
- **Fixed:** stale "Enabled" marks, hidden refusal reasons, "cancelled" on pull to refresh
- **Fixed:** anisette identities mixed up by overlapping requests or server changes
- **Fixed:** reminders that started late or outlived their App ID
- After updating, tap **Enable All** once: the "Enabled" marks are rebuilt

### 1.2
- **New:** Extended Virtual Addressing and Increased Debugging Memory Limit, capability picker
- **New:** SideStore / AltStore source, updated on every release
- **New:** weekly App ID limit, expiry countdown and reminders, delete App IDs
- **Improved:** fresh anisette data before every request

### 1.1
- **Fixed:** the client time sent to Apple was local time marked as UTC — off by your timezone (3:30 h in Iran), breaking sign-in
- **Fixed:** changing Anisette server kept an identity from another ADI library (-45061)
- **Fixed:** outdated server list / client info causing 503, -80046, -23782
- **Fixed:** keychain items were saved as iCloud-synchronizable, which silently failed on sideloaded apps
- **Fixed:** a failed sign-in wiped the typed Apple ID and password
- **Fixed:** “Server Response” showed a raw object dump; several force-unwraps that could crash
- **New:** server tester, identity per library, Enable All, search, status badges, logs, error hints, sign out, client info override, haptics
- Minimum iOS is now 17 (matches the APIs the app already used)

---

## Build

```bash
git clone https://github.com/6itoon/ram-6itoon.git
cd ram-6itoon
InstallKit/build-engine.sh   # once; needs Rust (https://rustup.rs)
open GetMoreRam.xcodeproj
```

Or push to `main` / run the **Xcode - Build** workflow — IPA appears under Actions artifacts and Nightly Release.

---

## Language

- **English**
- **Persian (فارسی)** — follows system language

---

## Credits

- [Stossy11](https://github.com/stossy11) — StosSign  
- [hugeBlack](https://github.com/hugeBlack/GetMoreRam) — original GetMoreRam  
- [SideStore](https://github.com/SideStore) — Anisette approach  
- [nab138 / iloader](https://github.com/nab138/iloader) — Windows Anisette server approach for -80045 / 503  
- [FrizzleM / SideInstaller](https://github.com/FrizzleM/SideInstaller) — UI inspiration, and the model for the Install tab  
- [jkcoxson / idevice](https://github.com/jkcoxson/idevice) (MIT) — talking to the iPhone  
- [zhlynn / zsign](https://github.com/zhlynn/zsign) (MIT) — signing  
- [Cloudflare / boringtun](https://github.com/cloudflare/boringtun) (BSD) — the loopback tunnel  
- **6itoon** — this fork (ram 6itoon)

---

## Disclaimer

For personal / educational use with your own Apple ID and apps. You are responsible for complying with Apple’s terms and local law.

---

<p align="center">
  made with care · ram 6itoon
</p>
