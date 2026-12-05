<p align="center">
  <img src="docs/img/app-icon.png" width="128" alt="Cleem icon">
</p>

<h1 align="center">Cleem</h1>

<p align="center">
  <b>Control your Airzone air conditioning over Bluetooth. No cloud, no account, no subscription.</b><br>
  A native app for Mac, iPhone and iPad, an Apple Home bridge on a USB stick, and an open description of the
  controller's Bluetooth protocol.
</p>

<p align="center">
  <img alt="Platforms" src="https://img.shields.io/badge/platforms-macOS%2015%20%7C%20iOS%2018%20%7C%20iPadOS%2018-blue">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-6-orange">
  <img alt="License" src="https://img.shields.io/badge/license-MIT-green">
</p>

<p align="center">
  <img src="docs/img/hero.png" alt="Cleem on Mac and iPhone">
</p>

## Why

Airzone's Bluetooth controllers (CE8, Easyzone QAI BLE) are meant to be driven from the Airzone Cloud app, which
needs an account and an internet connection, even when your phone is two meters from the controller. On our
installation it went further: the app used Bluetooth for setup but wouldn't let us control the zones, and steered
us toward buying a separate Airzone Webserver module.

Yet the controller already answers over Bluetooth: temperatures, setpoints, power, mode and schedules are all
there. Cleem talks to it **directly over Bluetooth Low Energy**, from your own devices. No extra hardware needed,
no account, and nothing leaves your home.

## Features

- **Every zone at a glance**: room temperature, target, on/off, thermostat battery and radio signal.
- **Adjust in one tap**: ±0.5 °C steps, power per zone, and the installation's mode (heat, cool, dry, fan).
- **Schedules**: create, edit, enable and delete the weekly programs stored on the controller itself, so they
  run even when no phone is around.
- **Your names**: tap or click a zone's name to rename it. Names are saved on your device only; the controller
  keeps its own.
- **Built from what the controller reports**: zones, names, setpoint bounds and available modes are all read
  from the device. Nothing is hard-coded for one home.
- **Plays nice with others**: the controller accepts a single Bluetooth client, so Cleem lets go after a few idle
  minutes on Mac (right away on iPhone when the app goes to the background) and reconnects as soon as you're back.
- **Expert mode** for the curious: GATT services, raw parameters, JSON responses and a live protocol log.
- **Demo mode**: try the whole app without an Airzone controller.
- **Apple Home bridge**: a USB stick (ESP32-S3) plugged in near the controller puts every zone in the Home app,
  controllable from anywhere through your home hub, plus the Cleem interface (Expert Mode included) as a web page at
  http://cleem.local. See [bridge/](bridge/README.md).

## Apple Home bridge

The app works on its own. If you also want the air conditioning in Apple Home, the optional **Cleem Bridge** is a
LILYGO T-Dongle-S3 USB stick (ESP32-S3) that you flash once and plug into any USB
charger near the controller. It keeps the Bluetooth link to the controller and shows up in the Home app as a bridge:

- **Every zone becomes a thermostat** in Home: room temperature, target, Off / Heat / Cool, battery.
- **From anywhere, still no cloud**: with an Apple TV or HomePod as home hub, Siri, automations and remote
  control go through Apple Home; nothing goes through Airzone's servers.
- **The Cleem interface in a browser** at http://cleem.local: zones, mode, schedules and Expert Mode with the live
  protocol log, from any phone or computer on the home network.
- **Same safety rules as the app**: the same validated commands, byte for byte, and nothing stored on the stick
  but its settings.

```
iPhone (anywhere) → Apple TV / HomePod → Cleem Bridge (Wi-Fi) ⇄ Bluetooth ⇄ Airzone CE8
```

Setup, flashing and details: [bridge/README.md](bridge/README.md).

## Compatibility

Tested with an **Airzone CE8 / Easyzone QAI BLE** controller (firmware 3.61, `ble_version` 4) and four radio
thermostats. Controllers advertise over Bluetooth as `AZ8CB…`. Other Airzone Bluetooth controllers that the
Airzone Cloud app pairs with over BLE may work too: reports are very welcome.

## Try it

### Without a controller: demo mode

A simulated controller with four zones and a few schedules. Nothing is sent over Bluetooth.

```bash
app/build-app.sh && open -n build/Cleem.app --args -demo
```

In Xcode, add `-demo` under *Product › Scheme › Edit Scheme › Run › Arguments*, or set `CLEEM_DEMO=1`. The demo
also runs in the iOS simulator, which has no Bluetooth.

### On a Mac, without Xcode

Needs the Swift toolchain (Xcode or the Command Line Tools) and macOS 15 or later.

```bash
app/build-app.sh && open build/Cleem.app
```

On first launch, macOS asks for Bluetooth access. Pick your controller (its name starts with `AZ8CB`): later
launches reconnect to it automatically.

### On iPhone and iPad

1. Copy the signing template and put your Apple developer team ID in it (a free Apple account works):
   ```bash
   cp app/Config/Signing.local.xcconfig.example app/Config/Signing.local.xcconfig
   ```
2. Open `app/Cleem.xcodeproj`, pick your device and run.

`Signing.local.xcconfig` is gitignored. To install from the command line instead:

```bash
xcodebuild -project app/Cleem.xcodeproj -scheme Cleem -destination 'id=<UDID>' \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
xcrun devicectl device install app --device <UDID> <DerivedData>/Build/Products/Debug-iphoneos/Cleem.app
```

## The protocol

The controller speaks JSON over a single GATT characteristic, with base64 multipart framing, read-polling instead
of notifications, and `{"next": {} }` paging. Everything Cleem relies on is written down in
**[docs/protocol.md](docs/protocol.md)**: transport, framing, read and write commands, parameters, schedules and
the commands to never send.

## Project layout

```
app/
  Cleem.xcodeproj         the universal app (macOS, iOS, iPadOS)
  Sources/AirzoneKit/     protocol: framing, parsing, commands, schedules (Swift package, unit tested)
  Sources/Cleem/          SwiftUI app, BLE client, demo controller
  Tests/                  AirzoneKit tests (`swift test` in app/)
  Config/                 signing settings (shared defaults + your local, gitignored file)
  build-app.sh            builds build/Cleem.app without Xcode
bridge/                   Apple Home bridge firmware for an ESP32-S3 USB stick (PlatformIO)
docs/protocol.md          the Bluetooth protocol
```

## Safety

An HVAC controller isn't a toy. Cleem only sends a short list of commands that were checked against a real
controller, and schedule changes are confirmed before they're sent.

- It never writes system (`sys_*`) parameters: a bad system write can raise alarms that only a power cycle clears.
- It never sends `reset`, `reset_network`, `connect`, `disconnect`, `detect_system` or `scan`.
- It sets the controller's clock (`set_local_time`) only when you ask, from Expert mode › Overview.
- It needs no PIN: everything above works without one, and Cleem never sends `unlock`.
- Logs live in `~/Library/Logs/Cleem/journal.log` on Mac and in the app's Documents folder on iOS.

## Contributing

Issues and pull requests are welcome, and so are reports from other Airzone models and firmware versions. See
[CONTRIBUTING.md](CONTRIBUTING.md).

## Disclaimer

Cleem is an independent project, not affiliated with, endorsed by or supported by Airzone (Altra Corporación
Empresarial). "Airzone" is a trademark of its owner, used here only to describe compatibility. Use at your own
risk: you are responsible for what you send to your installation.

## License

[MIT](LICENSE)
