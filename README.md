<a id="readme-top"></a>

<div align="center">

<img src="resources/logo/main-screen-icon.png" alt="Main Screen" width="128"/>

<h1>Main Screen</h1>

<p><em>Use your Android tablet as the primary or secondary display of a Mac, over USB or Wi-Fi</em></p>

<p>An independent app based on <a href="https://github.com/tranvuongquocdat/SideScreen">Side Screen</a> by Tran Vuong Quoc Dat, changed since December 2026 and released under GPL-3.0. The original developer does not make or support Main Screen.</p>

![Swift](https://img.shields.io/badge/Swift-FA7343?style=for-the-badge&logo=swift&logoColor=white)
![Kotlin](https://img.shields.io/badge/Kotlin-7F52FF?style=for-the-badge&logo=kotlin&logoColor=white)
![macOS](https://img.shields.io/badge/macOS_13+-000000?style=for-the-badge&logo=apple&logoColor=white)
![Android](https://img.shields.io/badge/Android_8+-3DDC84?style=for-the-badge&logo=android&logoColor=white)
![Universal Binary](https://img.shields.io/badge/Universal_Binary-Apple_Silicon_+_Intel-000000?style=for-the-badge&logo=apple&logoColor=white)

</div>

---

<div align="center">
  <img src="resources/screenshots/main_screen.jpg" alt="The Mac's desktop on the tablet, its only screen, with the Main Screen window open" width="800"/>
</div>

---

## About

Main Screen makes an Android tablet the primary or secondary display of a Mac, over a USB cable or over the network. It can be the only screen of a Mac without a monitor, such as a Mac mini, or an extra one beside your monitor. Together with [Tailscale](https://tailscale.com) it also works as a remote desktop, so you can use the Mac from somewhere else. The tablet can play the Mac's sound too.

Highlights:

- **Works without a monitor.** Paired tablets can connect over Wi-Fi when the Mac has no other screen, and the tablet reconnects by itself.
- **Typing from the tablet.** The tablet's keyboard types on the Mac, with a row for ⌘, ⌥, ⌃, arrows and function keys.
- **Sound on the tablet.** The tablet is on the Mac's list of sound outputs, next to speakers and earphones, and has a speaker button.
- **Encrypted network connections.** Video, touch and typing are encrypted when both apps support it. The pairing key is not sent when connecting.
- **Remote desktop over Tailscale.** See, hear, touch and type on the Mac when you are away from it.
- **Switches to USB by itself** when you plug in the cable, and back to wireless when you unplug it.
- **Several saved Macs** on one tablet, each with its own Connect button.
- **A log that survives restarts** and says why USB is not connecting.
- **Typing with a physical keyboard** on the tablet, without lost keys.

<p align="right"><a href="#readme-top">↑ Back to top</a></p>

---

## Features

### USB or Wireless

Two ways to connect, same picture quality. **USB** plugs in the cable for the lowest possible latency — adb-reverse port forwarding is set up automatically. **Wireless** lets you scan a QR code from the Mac once and the tablet auto-reconnects on every future launch over WiFi (5 GHz strongly recommended). Pairing gives the tablet a key made on your Mac; reset it any time to revoke access.

**Switches to USB by itself.** Plug in the cable while connected wirelessly, and the picture moves to USB after a short pause. Unplug it, and the tablet goes back to wireless. This needs USB debugging on the tablet and a Mac that accepts both: **USB** mode with **Allow paired tablets over Wi-Fi when no monitor is connected** turned on, and no monitor. Turn it off with **Switch to USB automatically** in the tablet's settings.

### Remote Desktop with Tailscale

Put the Mac and the tablet on the same [Tailscale](https://tailscale.com) network (or another VPN that connects the two) and the tablet can reach the Mac from another place, with the picture, touch and typing. You don't need to open a port on your router. See [how to set it up](#remote-desktop-with-tailscale-1).

### Virtual Display

Create a true virtual display on your Mac. Drag windows to your tablet like a real monitor — not mirroring, but extending.

### Ultra-Low Latency

Hardware-accelerated H.265 encoding on Mac and decoding on Android. Async pipeline architecture delivers frames in under 30ms.

### Touch Support

Use your tablet's touchscreen to interact with macOS. Touch prediction compensates for network latency, making taps and drags feel natural.

### Typing from the Tablet

Tap the keyboard button to type on the Mac with the tablet's on-screen keyboard. A row above it holds the Mac keys: esc, tab, ⌃, ⌥, ⌘, ⇧, arrows and function keys. A keyboard connected to the tablet works too.

<div align="center">
  <img src="resources/screenshots/tablet_typing.png" alt="Tablet app: on-screen keyboard with the row of Mac keys" width="700"/>
</div>

### Sound on the Tablet
Choose **Tablet (Main Screen)** in the Mac's Sound settings, or tap the speaker button on the tablet. The Mac is silent while its sound plays on the tablet. Needs macOS 14.2 or later, and macOS may ask for permission to record system audio.

### HiDPI (Retina) Support

Enable HiDPI mode to render at 2× resolution internally — text and icons are sharp at any logical resolution, just like a MacBook Retina display. Perfect for users with 2K/4K tablets who want a readable workspace without sacrificing sharpness.

### Gaming Mode

Enable Gaming Boost for optimized settings: 1 Gbps bitrate, ultra-low latency encoding, 120 FPS.

### Customizable

Configure the resolution (up to 4K/8K), and the frame rate, bitrate and sharpness separately for the USB cable and for wireless. **Auto** sets bitrate, frame rate (up to 60 FPS) and sharpness from the speed and delay of the connection.

<div align="center">
  <img src="resources/screenshots/mac_overview.png" alt="Mac app: Overview page" height="400"/>
  &nbsp;&nbsp;
  <img src="resources/screenshots/tablet_start.png" alt="Tablet app: start screen" height="400"/>
</div>

### Headless / portable Mac

Run a Mac with no display of its own — a Mac Studio or Mini on the go, or a laptop in clamshell — using the tablet as its only screen. Enable Launch at Login and Auto-start streaming, and the Mac boots straight into serving the tablet, with nothing to press on the Mac.

<p align="right"><a href="#readme-top">↑ Back to top</a></p>

---

## Requirements

| | macOS Host | Android Client |
|---|---|---|
| **OS** | macOS 13 (Ventura)+ | Android 8.0 (API 26)+ |
| **Hardware** | Apple Silicon or Intel | H.265 hardware decoder |
| **USB mode** | USB port + `adb` (`brew install android-platform-tools`) | USB data cable + USB Debugging enabled |
| **Wireless mode** | Same WiFi network as the tablet (5 GHz recommended) | Camera (for QR scan) + Google Play Services (for ML Kit barcode) |

---

## Installation

Install the app on the Mac and on the tablet. Every version is on the [releases page](https://github.com/threebdev/MainScreen/releases). **[The step-by-step setup guide](SETUP.md)** walks through the permissions and settings on both.

**Mac:** paste this line in Terminal. It installs Main Screen in Applications and starts it; run it again to update.

```bash
curl -fsSL https://mainscreen.threeb.dev/install.sh | bash
```

Or download [MainScreen-mac.dmg](https://github.com/threebdev/MainScreen/releases/latest/download/MainScreen-mac.dmg). The app is not notarized by Apple, so macOS blocks its first start: open **System Settings → Privacy & Security** and click **Open Anyway**.

**Android tablet:** download [MainScreen-android.apk](https://github.com/threebdev/MainScreen/releases/latest/download/MainScreen-android.apk) on the tablet and open it. When Android asks, allow your browser to install apps. For updates, [Obtainium](https://obtainium.imranr.dev/) can watch this repository's releases.

> **⚠️ ADB Required**
> The Mac app needs `adb` to communicate with your Android device. If the app doesn't show "Running" after launch, you likely need to install ADB:
>
> 1. Install Homebrew (if you don't have it):
>    ```bash
>    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
>    ```
> 2. Install ADB:
>    ```bash
>    brew install --cask android-platform-tools
>    ```

### Build from source

```bash
git clone https://github.com/threebdev/MainScreen.git
cd MainScreen

# macOS
cd MacHost && swift build -c release

# Android (from the top folder)
cd AndroidClient && ./gradlew assembleDebug
```

---

## Usage

### USB mode (default — lowest latency)

1. Connect tablet to Mac with a **USB cable**
2. Launch **Main Screen** on Mac (runs in menu bar — port forwarding is set up automatically)
3. Open **Main Screen** on tablet → keep on the **USB** tab → tap **Connect**
4. Done — drag windows to your new display

### Wireless mode (no cable)

1. Launch **Main Screen** on Mac → toggle to the **Wireless** tab → a QR code appears
2. Open **Main Screen** on tablet → switch to the **Wireless** tab → tap **Scan QR Code** → grant camera permission → aim at the QR on the Mac
3. The tablet remembers the Mac. Subsequent launches auto-reconnect — no rescan.

Wireless mode needs both devices on the same WiFi network, or on the same VPN. **5 GHz is strongly recommended** — 2.4 GHz can introduce noticeable jitter on dynamic content. If you need to revoke access, click **Reset Token (forget all)** on the Mac and re-pair each tablet.

USB mode remains the lowest-latency option for drawing or fast-paced gaming. Wireless adds 10–50 ms depending on WiFi quality.

### Remote desktop with Tailscale

1. Install Tailscale on the Mac and on the tablet, and sign in to the same Tailscale network on both
2. With Tailscale on, pair the tablet once by QR code, as in wireless mode. The code includes the Mac's Tailscale address. If you paired before you installed Tailscale, scan the code again
3. Away from home, turn on Tailscale on the tablet, open **Main Screen** and tap **Connect** next to your Mac

The Mac has to be awake, logged in and running Main Screen in **Wireless** mode, so turn on the settings under *Headless mode* below. A Mac without a monitor can also stay in USB mode with **Allow paired tablets over Wi-Fi when no monitor is connected** turned on. How smooth it feels depends on both internet connections. File transfer is not included.

### Headless mode (no Mac interaction)

In Settings → Startup, turn on **Launch at Login** and **Auto-start streaming on launch**, then pick the **Startup mode** (USB or Wireless). On your next login the server starts automatically — just open Main Screen on the tablet and tap Connect (USB) or Reconnect (Wireless).

First-time setup still needs a screen once to grant Screen Recording permission; after that the Mac runs fully headless. For wireless headless use, give the Mac a static IP or DHCP reservation, and consider enabling macOS Screen Sharing as a fallback way in.

---

## Configuration

| Setting | Options | Default |
|---------|---------|---------|
| Resolution | 720p to 8K, 30+ presets + custom | 1920x1200 |
| Frame rate, USB | 15–120 FPS | 60 |
| Frame rate, wireless | 15–120 FPS | 60, with Auto off |
| Bitrate, USB | 20–5000 Mbps | 1000 Mbps |
| Bitrate, wireless | 2–200 Mbps | 20 Mbps, with Auto off |
| Auto | On/Off, for each | On for wireless |
| Sharpness | Ultra Low, Low, Medium, High, for each | Ultra Low |
| HiDPI (Retina) | On/Off | Off |
| Gaming Boost | On/Off (1 Gbps, 120 Hz) | Off |
| Touch Input | On/Off | On |

---

## Troubleshooting

<details>
<summary><strong>"Connection refused" on Android</strong></summary>

The Mac app sets up `adb reverse` automatically when streaming starts. If it still fails, make sure `adb` is installed (via Android SDK or Homebrew: `brew install android-platform-tools`) and your device has USB debugging enabled.
</details>

<details>
<summary><strong>High latency or stuttering</strong></summary>

- Lower resolution or frame rate
- Ensure H.265 hardware codec support on your device
- For USB mode, use a high-quality USB cable (not charge-only)
- For wireless mode, ensure both devices are on **5 GHz WiFi**, not 2.4 GHz; reduce refresh rate to 60 Hz if jitter persists
</details>

<details>
<summary><strong>Wireless: "Couldn't reach Mac" / connection times out</strong></summary>

- Both devices must be on the same WiFi network (and same subnet — some mesh routers isolate "guest" devices)
- Click **Start** on the Mac before scanning the QR — the listener only binds when the server is running
- If the Mac changes WiFi or its LAN IP, scan a fresh QR (the cached one points to the old address)
- macOS may prompt for **Local Network** permission on first wireless toggle — grant it; without it, LAN inbound is silently dropped
</details>

<details>
<summary><strong>Wireless: "Re-pair required" after restart / reinstall</strong></summary>

The Mac's auth token resets when you click **Reset Token (forget all)** or reinstall the app. Tap **Scan QR Code** on the Android client and scan the new QR shown on the Mac.
</details>

<details>
<summary><strong>Tablet goes black whenever an app is fullscreen on the Mac</strong></summary>

This is macOS, not the stream: with **"Displays have separate Spaces"** turned off, macOS blanks every other display — including the virtual one the tablet shows — as soon as any app enters fullscreen. Turn it on in **System Settings → Desktop & Dock → Mission Control → Displays have separate Spaces**, then log out and back in. The Mac app shows a warning in its Status panel when this setting is off.
</details>

<details>
<summary><strong>No sound on the tablet</strong></summary>

- Both apps have to be versions with sound, and the Mac needs macOS 14.2 or later. The speaker button and the **Tablet (Main Screen)** output appear once such a tablet has connected.
- Choose **Tablet (Main Screen)** in **System Settings → Sound → Output**, or tap the speaker button.
- Allow Main Screen in **System Settings → Privacy & Security → Screen & System Audio Recording**.
- Turn up the media volume on the tablet.

The Mac stays silent when the connection to the tablet drops, so that it does not suddenly play out loud. Choose another output to hear the Mac itself again.
</details>

<details>
<summary><strong>Virtual display not appearing</strong></summary>

Grant Screen Recording permission: **System Preferences → Privacy & Security → Screen Recording → Enable Main Screen**
</details>

---

## Contact

- Bugs and ideas: [open an issue](https://github.com/threebdev/MainScreen/issues)
- Anything else: support@threeb.dev
- News: [@threebdev on X](https://x.com/threebdev)

---

## License

[GNU General Public License v3.0](LICENSE). Main Screen is free to use, change and share. If you distribute it or something built on it, that has to be under the same license, with its source code.

Main Screen is based on Side Screen 1.3.0, which was released under the [MIT License](LICENSE-MIT). That license keeps applying to the original code up to that version.

---

<div align="center">

Built on [Side Screen](https://github.com/tranvuongquocdat/SideScreen) by **Tran Vuong Quoc Dat** and its contributors.

</div>
