# LocaShift for iPhone

Change your iPhone's GPS location from the iPhone itself: teleport, travel along real roads (Apple Maps directions) at walking/biking/driving speed, use a joystick, and save favorite spots. One tap on **STOP** returns to the real GPS.

It uses the same developer feature Xcode uses for "Simulate Location", reached through the [idevice](https://github.com/jkcoxson/idevice) library (MIT) and the LocalDevVPN app. No jailbreak.

## Requirements
- iPhone on iOS 17.4 or newer, with **Developer Mode** on
- **LocalDevVPN** from the App Store
- A **pairing file** for your iPhone (made once on a computer with iLoader)
- A free Apple ID to install the app (apps installed this way need re-installing every 7 days)

## Install
1. Download `LocaShift.ipa` from the latest [Release](../../releases).
2. On your Mac, open **iLoader**, plug in the iPhone, sign in with your Apple ID, choose **Import IPA**, and pick `LocaShift.ipa`.
3. On the iPhone: Settings → General → VPN & Device Management → trust your Apple ID.

## First run
1. In iLoader, use **Manage Pairing Files** to create a pairing file, then get it onto the iPhone (AirDrop, Files, or Finder → iPhone → Files → LocaShift as `pairingFile.plist`).
2. Open LocaShift → ⚙︎ Setup → **Import pairing file**.
3. Turn on LocalDevVPN, then tap **Test connection**.

## Use
Tap the map to drop a pin (or search), then **Teleport here** or **Travel here**. Keep LocaShift open in the app switcher while faking; it keeps itself running in the background. Press **STOP** to go back to real GPS.

## How it's built
`.github/workflows/ios.yml` builds idevice for iOS and the SwiftUI app on GitHub's Macs, and publishes an unsigned `.ipa` as a Release on every push to `main`.
