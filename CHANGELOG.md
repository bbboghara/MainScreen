# Changelog

All notable changes to Main Screen are written down in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased] — first release of Main Screen

Main Screen starts from Side Screen 1.3.0. Everything below is new compared with that version. Most of it needs both the Mac app and the tablet app from this release.

### Added
- **Works without a monitor.** With "Allow paired tablets over Wi-Fi when no monitor is connected" (Settings → Connection, off at first), a Mac in USB mode also lets already paired tablets in over Wi-Fi while no monitor is attached. No pairing code is offered this way.
- **Type on the Mac from the tablet.** The tablet's on-screen keyboard types on the Mac, with a row of Mac keys (Esc, Tab, Control, Option, Command, arrows and more). A keyboard connected to the tablet works too. Typing works over USB and over encrypted Wi-Fi or VPN connections, and follows the Touch Control setting.
- **Sound on the tablet.** Choose "Tablet (Main Screen)" in the Mac's Sound settings, like speakers or earphones, or tap the speaker button on the tablet. The Mac is silent meanwhile. Needs macOS 14.2 or later.
- **Encrypted Wi-Fi connections.** Video, touch and typing are encrypted between the Mac and the tablet, and the pairing key is not sent when connecting.
- **Remote desktop through Tailscale or another VPN.** The pairing QR carries the Mac's VPN address next to its Wi-Fi address, and the tablet uses the one that answers.
- **Switches to USB by itself.** Plug in the cable during a wireless connection and the picture moves to USB, then back when you unplug it. It can be turned off in the tablet's settings.
- **Separate quality for USB and wireless.** Each has its own bitrate, frame rate and sharpness, under Display on the Mac. Wireless debugging counts as wireless.
- **Auto quality.** Sets bitrate, frame rate (up to 60 FPS) and sharpness from the speed and delay of the connection, and leaves frames out instead of sending them late. On for wireless at first, off for the cable.
- **More than one saved Mac.** The tablet's Wireless tab lists every Mac it is paired with, each with Connect, Rename and Delete.
- **A mouse or touchpad on the tablet works on the Mac.** The wheel scrolls, the pointer moves without a click, the right and middle buttons click, and dragging selects and moves things.
- **Both apps show how the tablet is connected:** USB cable, wireless debugging, Wi-Fi, or Wi-Fi through a VPN.
- **Mac: the log survives a restart.** It is at `~/Library/Logs/SideScreen/sidescreen.log`, with full dates and three older files of 5 MB. It also says why USB is not connecting: no device, a tablet that has not allowed USB debugging, or adb missing.

### Fixed
- **Mac: the picture comes back after "Stop Sharing"** in the menu bar, when the tablet is the only screen. With a monitor attached, Stop Sharing still stops the stream.
- **Mac: the first tablet's screen stays the main one** when another virtual display appears, so the menu bar, the Dock and the windows stay where they are. A real monitor is always the main one.
- **Mac: streaming goes on after the Restart button** in the settings.
- **Mac: the "Sound on the tablet" switch in the settings works.**
- **Mac: the bitrate setting works.** The encoder ignored it, so every value gave the same stream.
- **Mac: a connection that is not a tablet no longer ends the stream.** Port scans, rejected tokens, code pairing and the USB checklist leave a running stream alone.
- **Mac: only a tablet gets through the USB port.** A web page open on the Mac could take the tablet's place there and move the pointer.
- **Mac: low refresh rates no longer leave the Mac without a display.** The display runs at 30 Hz or more while the stream keeps the chosen rate.
- **Mac: Reset Token takes effect at once.** It disconnects the Wi-Fi tablet and refuses the old token without a restart.
- **Mac: a finger's drag ends when the tablet disconnects,** and a damaged touch message no longer stops the app.
- **Android: reconnects by itself.** When the connection drops or the Mac restarts, the tablet keeps trying until the Mac answers, over USB and Wi-Fi. A link that went dead without notice is noticed after 12 seconds. Based on a change by nnfldn to [Side Screen](https://github.com/tranvuongquocdat/SideScreen/pull/133).
- **Android: no key of a physical keyboard is lost.** Tab, arrows, Enter and Space used to need two or three presses after touching the screen.
- **Android: a saved Mac no longer gets lost.** Deleting one asks first, and a failed connection or a blocked camera leaves the list on screen.
- **Android: pairing with a code keeps both the local and the VPN address.**

### Changed
- **License: GPL-3.0.** Main Screen is released under the GNU General Public License v3.0. The code it takes from Side Screen 1.3.0 stays under the MIT License as well.
- **Its own tablet app ID: `dev.threeb.mainscreen`.** The tablet app installs next to Side Screen instead of clashing with it. A copy installed under the old ID has to be paired again.

---

## Earlier versions

Main Screen is based on [Side Screen](https://github.com/tranvuongquocdat/SideScreen) 1.3.0 by Tran Vuong Quoc Dat. Its history up to that version is in [Side Screen's changelog](https://github.com/tranvuongquocdat/SideScreen/blob/1b956ecc813c1336969faca9ea1061330c1c4f60/CHANGELOG.md).
