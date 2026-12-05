# Cleem Bridge

Your Airzone zones in **Apple Home**, from a USB stick plugged in near the controller. The bridge talks to the
controller over Bluetooth, like the Cleem app, and shows every zone to HomeKit as a thermostat. With an Apple TV
or HomePod as home hub, you can control them from anywhere, with no cloud account and no port to open.

```
iPhone (anywhere) → Apple TV / HomePod → Cleem Bridge (Wi-Fi) ⇄ Bluetooth ⇄ Airzone CE8
```

> **Status:** tested on a LILYGO T-Dongle-S3 with an Airzone CE8 (ble_version 4): Apple Home pairing, zones,
> setpoints, the web page and the live log.

## Hardware

A **LILYGO T-Dongle-S3** (ESP32-S3, USB-A plug, 0.96" screen). Plug it into any USB charger within Bluetooth
range of the controller. Its antenna is much smaller than a phone's: where an iPhone or a Mac still sees the
controller around −80 dBm, the stick may not. Put it as close as you can (a USB extension cable helps); Expert
Mode › Bluetooth shows the signal.

## Setup

1. **Wi-Fi.** On first start the screen shows a QR code. Scan it with the iPhone camera to join `Cleem-Setup`,
   pick your home Wi-Fi on the page that opens, and save. The bridge restarts.
2. **Controller.** It looks for the controller over Bluetooth (name `AZ8CB…`, the closest one), connects and reads
   the zones. From then on it only ever connects to that controller, even if a neighbour's is closer; a 10 s
   button press forgets it. It doesn't search forever: after 3 tries the screen shows *Not found*; move the stick
   closer, then press the button once or choose *Search Again* in the web page's ⋯ menu.
3. **Apple Home.** The screen shows the Apple Home QR code and setup code. In the Home app, tap **+ › Add
   Accessory** and scan it. Home warns that the accessory is not certified: that's expected for HomeKit
   accessories built outside Apple's MFi program, as with Home Assistant or Homebridge. Until it's paired, the
   web page also shows the QR code and the code under its bell. Once paired, the screen shows the zones for a
   minute and turns off; a short press wakes it. The pairing survives restarts, power cuts and new firmware: only
   the 10 s reset erases it.

Each zone becomes a thermostat (room temperature, target, Off / Heat / Cool) with its thermostat battery level.

## Web page

On the home network, open **http://cleem.local** (or the bridge's IP address) in any browser: the same interface
as the Cleem app, from a phone or a computer.

- **Zones**: room temperature, target (± in half degrees, sent 1.2 s after the last tap), power, battery and
  signal; tap a zone's name to rename it in this browser only.
- **Mode** of the installation, among those the controller offers.
- **Schedules**: list, create, edit, enable/disable and delete the controller's weekly schedules.
- **Expert Mode** (⋯ menu): Overview (connection, controller info, read requests, controller clock with *Set
  Controller Time*), Bluetooth (and *Release for 5 min*), every device from the topology with its raw parameters
  (*Read all*, *Read state*, read by name), the recent responses and the live protocol log. The bridge stores no
  log: it streams each line to the open page (and to the USB serial port), so the history lives in your browser.

The page is open to anyone on the local network, with no password, like the Airzone thermostats themselves. It
never sends JSON to the controller: it sends fields (zone, value, days…) that the bridge checks and turns into the
same commands as the Cleem app. Writes also need a header that other websites can't add, so a page open in your
browser can't drive the air conditioning behind your back. Apple Home uses port 1201; port 80 is the page.

To try the page without the stick: `python3 bridge/tools/mock_bridge.py`, then http://localhost:8080 (a simulated
installation; nothing is sent anywhere).

## Button

| Press | Action |
|---|---|
| Short | Wake the screen; if the controller wasn't found, search again |
| 3 s | Release Bluetooth for 5 minutes, so the Cleem app can connect (the controller accepts a single client) |
| 10 s | Erase everything (Wi-Fi, Apple Home pairing, controller) and restart |

## What it sends

The same short list as the Cleem app, and nothing else:

- reads: `info`, `get_topology_info`, `get` of the zone parameters (every minute); from the web page's Expert Mode,
  also `get_extrainfo`, `getservices`, `info_ws_sched`, `getparams` (advanced or sched) and `get` of named
  parameters (10 at most per request);
- writes: setpoint (within the controller's bounds, half-degree steps), zone power, and the installation mode on the
  master zone (only a mode listed in `zona_modos`); from the web page, weekly schedules (`mod_ws_sched`,
  `del_ws_sched`) and `set_local_time` when you confirm *Set Controller Time*.

It never sends `sys_*` writes, `reset`, `unlock` or any command from the forbidden list in
[docs/protocol.md](../docs/protocol.md). The payloads are built byte for byte like the app's, and tested against
the app's own output.

HomeKit has no fan or dry mode: when the installation is in one of them, zones that are on show as **Cool**;
choosing Cool switches the installation to real cooling. Heat and Cool are only offered when the controller lists
them, and the mode is the whole installation's (it's written on the master zone, like the thermostat does).

If the controller is out of reach, Home shows the last known state and requests are dropped rather than replayed
later. Controller schedules keep running on their own.

## Build and flash

Needs [PlatformIO](https://platformio.org) (`pip install platformio`, Python 3.10 or later).

```bash
cd bridge
pio test -e native            # protocol tests, on your computer
pio run -e t-dongle-s3 -t upload
pio device monitor            # logs over USB
```

If the upload doesn't start, hold the stick's button while plugging it in, then upload again.

## Layout

```
lib/airzone/       protocol (port of AirzoneKit) and HomeKit mapping, tested natively
src/ble_link.cpp   Bluetooth: scan, connect, read every minute, validated writes
src/main.cpp       HomeKit accessories (HomeSpan), screen states, button
src/web.cpp        web page and JSON API on port 80 (http://cleem.local)
src/jobs.cpp       web requests run by the Bluetooth task, recent responses
src/journal.cpp    protocol log, streamed to the page and the USB serial port (nothing stored)
src/portal.cpp     Wi-Fi setup access point and captive page
src/screen.cpp     ST7735 display (LovyanGFX)
web/index.html     the page (embedded gzipped at build time by tools/embed_web.py)
tools/mock_bridge.py  simulated bridge to work on the page
```
