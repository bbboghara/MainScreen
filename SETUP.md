# Setting up Main Screen, step by step

This guide covers everything both devices ask for the first time: installing, permissions and settings. It takes about ten minutes. Afterwards the tablet connects with one tap, or by itself.

You need:
- A Mac with macOS 13 or later (Apple silicon or Intel).
- An Android tablet with Android 8 or later and an H.265 video decoder.
- For USB: a USB data cable that fits your tablet (USB-C or micro-USB), not a charge-only one.
- For Wi-Fi: both on the same network, 5 GHz if possible.

Contents:
1. [On the Mac](#1-on-the-mac)
2. [On the tablet](#2-on-the-tablet)
3. [Connect over USB](#3-connect-over-usb)
4. [Connect over Wi-Fi](#4-connect-over-wi-fi)
5. [Touch and typing](#5-touch-and-typing)
6. [Sound on the tablet](#6-sound-on-the-tablet)
7. [A Mac without a monitor](#7-a-mac-without-a-monitor)
8. [Away from home with Tailscale](#8-away-from-home-with-tailscale)
9. [Settings worth knowing](#9-settings-worth-knowing)
10. [If something doesn't work](#10-if-something-doesnt-work)

---

## 1. On the Mac

### Install the app

Open **Terminal**, paste this line and press Return:

```bash
curl -fsSL https://mainscreen.threeb.dev/install.sh | bash
```

It puts **Main Screen** in Applications and starts it. Run the same line again later to update.

<details>
<summary>Prefer to download it by hand?</summary>

1. Download [MainScreen-mac.dmg](https://github.com/threebdev/MainScreen/releases/latest/download/MainScreen-mac.dmg) and open it.
2. Drag **Main Screen** onto **Applications**.
3. Open Main Screen. macOS says it can't check the app, because it isn't notarized by Apple. Click **Done**.
4. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to Main Screen, then confirm with your password or Touch ID.

This happens only once.
</details>

### Allow screen recording (required)

Main Screen needs this to send the picture to the tablet.

1. In Main Screen, on the **Overview** page, click **Open System Settings** under "Screen & System Audio Recording Required".
2. In **Privacy & Security → Screen & System Audio Recording**, turn on **Main Screen**.
3. When macOS asks, click **Quit & Reopen**.

The Overview page now shows **Screen & System Audio: Granted**.

### Allow accessibility (for touch and typing)

Without it the tablet is a display only. With it, you can tap, drag and type on the Mac from the tablet.

1. On the **Overview** page, under **Enable Touch Control**, click **Open Settings**.
2. In **Privacy & Security → Accessibility**, turn on **Main Screen**.

### Install adb (for USB only)

USB connections go through Android's `adb` tool. Wi-Fi works without it. With [Homebrew](https://brew.sh):

```bash
brew install --cask android-platform-tools
```

The Overview page shows **ADB installed** once it's found.

---

## 2. On the tablet

### Install the app

1. On the tablet, open [mainscreen.threeb.dev](https://mainscreen.threeb.dev) and tap **Download for Android**, or download [MainScreen-android.apk](https://github.com/threebdev/MainScreen/releases/latest/download/MainScreen-android.apk) directly.
2. Open the downloaded file.
3. If Android says your browser isn't allowed to install apps, tap **Settings**, turn on **Allow from this source**, then go back and tap **Install**.

For updates, the free app [Obtainium](https://obtainium.imranr.dev/) can watch `https://github.com/threebdev/MainScreen` and install each new version.

### Turn on USB debugging (for USB only)

1. Open **Settings → About tablet** and tap **Build number** seven times. On some tablets it's under **Software information**. Android says "You are now a developer".
2. Open **Settings → System → Developer options**, or search Settings for "Developer options".
3. Turn on **USB debugging**.

---

## 3. Connect over USB

The lowest delay, and the tablet charges at the same time.

1. Connect the tablet to the Mac with the USB cable.
2. On the tablet, Android asks **Allow USB debugging?** Tick **Always allow from this computer** and tap **Allow**.
3. On the Mac, Main Screen sets up the connection by itself. On **Display**, keep **USB** selected and click **Start** at the bottom left.
4. On the tablet, open Main Screen, keep the **USB** tab and check that the **Connection Checklist** is all green. Tap **Connect**.

The Mac now has another display. Arrange it in **System Settings → Displays**, or with **Arrange Displays…** on Main Screen's **Display** page.

---

## 4. Connect over Wi-Fi

No cable, and the tablet reconnects by itself next time.

1. On the Mac, open Main Screen. On **Display**, choose **Wi-Fi** and click **Start**.
2. If macOS asks to let Main Screen **find devices on your local network**, click **Allow**. Without it the tablet can't reach the Mac.
3. Open the **Connection** page. It shows a QR code.
4. On the tablet, open Main Screen and choose the **Wireless** tab. Tap **Scan QR Code**, allow the camera, and aim at the QR code.

The tablet saves the Mac under **Saved Macs**. Next time, open the app and tap **Connect** next to it.

No camera on the tablet? Tap **No camera? Enter code instead** and type the address, port and pairing code shown under the QR code on the Mac.

To remove every paired tablet, click **Reset Token (forget all)** on the Mac's Connection page. Each tablet then has to scan the QR code again.

---

## 5. Touch and typing

1. On the Mac, allow **Accessibility** (see [step 1](#allow-accessibility-for-touch-and-typing)) and keep **Enable Touch Input** on, under **General**.
2. Tap and drag on the tablet to click and move things on the Mac.
3. Tap the keyboard button in the corner to type. The row above the keyboard has Esc, Tab, ⌃, ⌥, ⌘, ⇧, the arrows and the function keys, so Mac shortcuts work. A keyboard, mouse or touchpad connected to the tablet works too.

Typing is encrypted, so it needs the tablet to be paired: scan the QR code once ([step 4](#4-connect-over-wi-fi)), even if you then use the cable.

---

## 6. Sound on the tablet

Needs macOS 14.2 or later.

1. Connect the tablet.
2. Tap the speaker button on the tablet, or choose **Tablet (Main Screen)** in **System Settings → Sound → Output** on the Mac.
3. Turn up the media volume on the tablet.

The Mac is silent while the sound plays on the tablet. Choose another output to hear the Mac again.

---

## 7. A Mac without a monitor

For a Mac mini or Mac Studio that uses the tablet as its only screen. Set this up while a monitor or the tablet is still connected.

1. On the **General** page, turn on **Launch at Login** and **Auto-start streaming on launch**.
2. Choose the **Startup mode**: USB or Wireless.
3. To keep Wi-Fi as a way in while USB mode is on, open **Connection** and turn on **Allow paired tablets over Wi‑Fi when no monitor is connected**.
4. In **System Settings → Users & Groups**, consider turning on automatic login, so Main Screen starts after a power cut without anyone typing a password.
5. For Wi-Fi, give the Mac a fixed address in your router (a DHCP reservation), so the tablet always finds it.

From then on, turning on the Mac is enough. Open Main Screen on the tablet and tap **Connect**.

---

## 8. Away from home with Tailscale

1. Install [Tailscale](https://tailscale.com) on the Mac and the tablet and sign in to the same account on both.
2. With Tailscale on, pair the tablet by QR code as in [step 4](#4-connect-over-wi-fi). The code now also carries the Mac's Tailscale address. If you paired before installing Tailscale, scan it again.
3. Away from home, turn on Tailscale on the tablet, open Main Screen and tap **Connect** next to your Mac.

The Mac has to be on, logged in and running Main Screen in Wireless mode, or in USB mode with **Allow paired tablets over Wi‑Fi when no monitor is connected** on. How smooth it feels depends on both internet connections.

---

## 9. Settings worth knowing

**On the Mac**

| Page | Setting | What it does |
|---|---|---|
| Display | USB / Wi-Fi | Which connection the display uses |
| Display | Resolution, HiDPI (Retina) | Size and sharpness of the tablet's display. HiDPI is sharper and needs more bandwidth |
| Display | Rotation | Portrait or landscape |
| Display | Quality, separately for USB and wireless | Frame rate, bitrate and sharpness. **Auto** picks what the connection can carry |
| Display | Enable Gaming Mode | Full bitrate and 120 Hz over USB, for the lowest delay |
| Audio | Sound on the tablet | Plays the Mac's sound on the tablet |
| Connection | QR code, paired tablets, Reset Token | Wi-Fi pairing, shown in Wi-Fi mode |
| General | Launch at Login, Auto-start, Startup mode | Start without touching the Mac |
| General | Enable Touch Input | Turn tablet control of the Mac on or off |

**On the tablet** (Advanced Settings, or the settings button while connected)

| Setting | What it does |
|---|---|
| Switch to USB automatically | Moves the picture to the cable when you plug it in, and back to Wi-Fi when you unplug it |
| Show Stats | Shows frame rate, bitrate, resolution and delay |
| Hide Settings Icon | Hides the settings button; swipe back to show it again |
| Overlay Opacity, Settings Button Position | Where and how strongly the buttons show |

---

## 10. If something doesn't work

- **The tablet shows nothing:** check that the Mac's Overview page says **Screen & System Audio: Granted**. If you turned it on and it still says Required, turn it off and on again, then quit and reopen Main Screen.
- **USB says "Connection refused":** check **ADB installed** on the Mac's Overview page, that USB debugging is on, and that the cable carries data. Unplug it and plug it in again, and accept **Allow USB debugging?** on the tablet.
- **Wi-Fi can't reach the Mac:** both devices must be on the same network, not a guest network. Click **Start** on the Mac before scanning. Check that Main Screen is allowed under **System Settings → Privacy & Security → Local Network**. If the Mac's address changed, scan a fresh QR code.
- **The tablet goes black when an app is full screen:** turn on **System Settings → Desktop & Dock → Displays have separate Spaces**, then log out and in again.
- **Touch doesn't work:** allow **Accessibility** for Main Screen and turn on **Enable Touch Input** under General.
- **No sound:** see [step 6](#6-sound-on-the-tablet), and check **Screen & System Audio Recording** is allowed.

Still stuck? [Report a problem](https://github.com/threebdev/MainScreen/issues/new/choose) and attach the Mac's log, from `~/Library/Logs/SideScreen/sidescreen.log`.
