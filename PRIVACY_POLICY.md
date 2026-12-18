# Main Screen — Privacy Policy

_Last updated: 2026-12-18_

Main Screen turns an Android tablet or phone into the primary or secondary display of a Mac. It has two parts, a Mac app and an Android app. This policy describes what both do with your data.

Main Screen is an independent app, based on Side Screen by Tran Vuong Quoc Dat. This policy covers Main Screen only.

## Summary

**Main Screen does not send any personal data to its developer.** There are no accounts, no advertising and no crash reports. Your screen, sound, touches and typing go only between your Mac and your tablet.

The Android app contains libraries made by Google. The one that scans QR codes sends Google technical information about its use, as described under [Third parties](#third-parties).

## What goes between the Mac and the tablet

- **Screen content.** The Mac sends its picture to the tablet as video. It is shown and not stored.
- **Sound.** When you choose the tablet as the sound output, the Mac sends what it plays to the tablet. It is played and not stored. The tablet's microphone is not used.
- **Touch, mouse and typing.** What you do on the tablet is sent to the Mac so that you can control it. What you type is not stored or written to the logs.
- **Tablet name and identifier.** The Android app makes a random identifier the first time it runs, and sends it with the tablet's name so that the Mac can bring back that tablet's settings. It does not come from a serial number. Clearing the app's data or reinstalling makes a new one.

How it travels depends on the connection:

- **USB cable:** through the cable.
- **Wireless debugging:** over your network, encrypted by Android. Debugging turned on with the older `adb tcpip` command is not encrypted, and typing is turned off there.
- **Wi-Fi:** over your local network. It is encrypted when both apps are versions that support it. With an older version of either app, the picture, sound and touches are not encrypted, and typing is turned off.
- **Tailscale or another VPN:** over the internet, through a service you choose and set up yourself. Its own privacy policy applies to it.

## What is stored on your devices

- **On the tablet:** the names, addresses and pairing keys of your saved Macs, the random identifier, your settings, and a small log for finding problems. Uninstalling the app removes them from the tablet. If Android's backup is turned on, Android may include the app's data in your own backup.
- **On the Mac:** the pairing key, the names and settings of tablets you have used, your settings, and a log at `~/Library/Logs/SideScreen/`. The log can include device names and network addresses. Old parts are deleted as it grows.

The logs stay on your devices unless you share them yourself, for example in a problem report. Reports on GitHub are public, so remove private details first.

## Permissions

**Android**

| Permission | Why it is needed |
|---|---|
| Camera | To scan the pairing QR code shown on the Mac. No photos or videos are stored. |
| Internet / Network state | To connect to the Mac. |
| Wake lock | To keep the screen on while it is used as a display. |

**Mac**

| Permission | Why it is needed |
|---|---|
| Screen Recording | To send the picture to the tablet. |
| System Audio Recording | To send the Mac's sound to the tablet, only while the tablet is the chosen output. |
| Accessibility | To carry out touches, mouse actions and typing from the tablet. |
| Local Network | To let the tablet connect over Wi-Fi. |

## Third parties

- **Google ML Kit** scans the QR code on the tablet. Google says the camera's images and what is read from them are not sent to it. The library does send Google technical information for diagnostics and usage statistics, such as the device model, the Android version, the app's version, an identifier for the installation, and how well scanning works. See [Google's description](https://developers.google.com/ml-kit/android-data-disclosure).
- **Google Play** libraries ask the Play Store on the device whether there is an update, and may ask for a rating, if the app was installed from there. Main Screen is not on Google Play at present.

The Mac app, built as the [README](README.md#build-from-source) describes, does not contact any server on the internet. Links in the apps open GitHub in your browser only when you click them.

## Children

Main Screen is not directed at children, and its developer does not collect data from anyone.

## Changes

If this policy changes, the new version will be published at the same address with a new date.

## Contact

Questions about this policy: email privacy@threeb.dev, or open an issue at https://github.com/threebdev/MainScreen/issues. Issues are public, so please leave out private details.
