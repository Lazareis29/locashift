# LocaShift for iPhone

Change your iPhone's GPS location from the iPhone itself: teleport, travel along real roads (Apple Maps directions) at walking/biking/driving speed, use a joystick, and save favorite spots. One tap on **STOP** returns to the real GPS.

It uses the same developer feature Xcode uses for "Simulate Location", reached through the [idevice](https://github.com/jkcoxson/idevice) library (MIT) and a WireGuard tunnel that stays inside the iPhone (LocaShift has its own built-in endpoint, using boringtun, BSD-3). No jailbreak.

## Requirements
- iPhone on iOS 17.4 or newer, with **Developer Mode** on
- **WireGuard** from the App Store (the official app)
- A **pairing file** for your iPhone (made once on a computer with iLoader)
- A free Apple ID to install the app (apps installed this way need re-installing every 7 days)

## Install
1. Download `LocaShift.ipa` from the latest [Release](../../releases).
2. On your Mac, open **iLoader**, plug in the iPhone, sign in with your Apple ID, choose **Import IPA**, and pick `LocaShift.ipa`.
3. On the iPhone: Settings → General → VPN & Device Management → trust your Apple ID.

## First run
1. In iLoader, use **Manage Pairing Files** to create a pairing file, then get it onto the iPhone (AirDrop, Files, or Finder → iPhone → Files → LocaShift as `pairingFile.plist`).
2. Open LocaShift → ⚙︎ Setup → **Import pairing file**.
3. Setup → "Add LocaShift tunnel to WireGuard" → choose WireGuard, turn the LocaShift tunnel ON, then tap **Test connection**.

## Use
Tap the map to drop a pin (or search), then **Teleport here** or **Travel here**. Keep LocaShift open in the app switcher while faking; it keeps itself running in the background. Press **STOP** to go back to real GPS.

## How it's built
`.github/workflows/ios.yml` builds idevice for iOS and the SwiftUI app on GitHub's Macs, and publishes an unsigned `.ipa` as a Release on every push to `main`.

## Build 10 connection checks

With an imported pairing file and the default iPhone address, LocaShift checks the connection on launch. Checking opens the location service without sending a simulated position. A successful check keeps the connection available for 45 seconds of inactivity. After that, the next command reconnects automatically.

Tap the existing status pill or the gear for details. **Repair Connection** forgets the automatically remembered port and tries again. Set the pairing port to 0 to enable automatic discovery. A manual port stays in effect until you change it.

If the tunnel is off, enable the existing LocaShift tunnel. Setup includes optional instructions for connecting it with an Apple Shortcuts automation when LocaShift opens. A VPN change may interrupt another VPN. Avoid disconnecting automatically when switching apps during a trip.

**STOP** cancels pending route requests and retries. If the phone fails to acknowledge the reset, restore the connection and tap **Retry STOP**. Check the result in Maps.

The WireGuard tunnel is local to the iPhone. Search and route requests can use online services including Apple Maps and Valhalla. Keep your pairing file private.

## Build 11 simulated speed

Choose Walk, Bike or Drive and tap **Speed · Auto**. Drag the slider, select Manual or tap a preset. The speed applies on the next simulation update. Automatic keeps the original road and turn behavior. In Manual, routes move at the selected speed and the joystick scales up to it at full tilt. Switching travel modes returns to Automatic and remembers the previous manual choice for each mode while the app stays open.

| Mode | Manual range in mph | Presets in mph |
| --- | --- | --- |
| Walk | 1–8 | 2, 3, 5 |
| Bike | 1–30 | 8, 12, 18 |
| Drive | 1–80 | 25, 45, 65 |

During Travel, **Pause** holds the simulated position. Change speed while paused and tap **Resume** to continue along the same route. **STOP** ends simulation. Use STOP for real GPS. These settings control simulated movement only. They cannot set the speed shown by Life360 independently of the route.

Run the macOS simulation tests with `bash tests/run-speed-tests.sh`.

## Build 12 · iPhone speed check

While stationary, try **Drive → Speed → 45 mph** on a simulated route. Tap **Speed** again and leave the panel open for 10–15 seconds. Smooth movement requests a new coordinate up to four times per second. Switch it off to compare one update per second. Idle and paused positions use the slower rate. More frequent sends can increase battery use.

| Reading | Meaning |
| --- | --- |
| Route speed | Speed used by the route engine. |
| Updates sent | Successful location commands per second over the last five seconds. |
| iPhone speed | The speed Core Location actually supplied to LocaShift. Unavailable means iOS supplied no valid speed. Zero is a distinct reading. |
| From positions | Straight-line estimate between the last two fresh iOS positions. GPS noise and corners affect it. |
| Time between fixes | Time between the last two positions received from iOS. |
| iOS simulation flag | How Core Location identifies the latest fix when source information is available. |

You can also use **Speed → Check iPhone speed** with LocaShift stopped. This observes the phone's location feed without sending a position. Use it to compare a different test source separately. The checker discards its readings when the sheet closes or the app leaves the foreground. It sends no measurements to a server.

A position can move even if iOS provides no speed. The location simulation service accepts a coordinate. The panel never substitutes an estimate for a missing iOS speed. Other apps choose how to classify motion and what to display. Their speed and driving indicators are unverified.

**STOP** ends a LocaShift route. Confirm the real position in Maps before relying on location services. The Mac test command above checks route timing, simulated link delays and Core Location samples without connecting to a phone.
