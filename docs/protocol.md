# Airzone CE8 Bluetooth protocol

How the Airzone CE8 controller (Easyzone QAI with Bluetooth) talks over BLE, as decoded from the official
Airzone Cloud Android app (version 4.28.2) and checked against a real controller (firmware 3.61, modem 2.4.2.0,
`ble_version` 4). Everything below marked *verified* was observed on that controller; the rest comes from the app
and is labeled as such.

> This is unofficial, independent interoperability work. It may be incomplete or wrong for other firmware versions.
> Writing the wrong thing to an HVAC controller can raise alarms that only a power cycle clears: read the
> [safety notes](#safety) first.

## Transport (verified)

- Service `0000aabb-0000-1000-8000-00805f9b34fb`, a single characteristic `0000c300-0000-1000-8000-00805f9b34fb`
  (read, write, notify). **Notifications are unusable**: the CCCD is missing.
- Advertised name: `AZ8CB` followed by a few hex characters.
- Writes with response; the negotiated MTU allows 512-byte writes.
- To get a response, wait 150 ms after writing, then read `C300` every 90 ms (`SLEEP_TIME_BETWEEN_REQUEST`).
  - The first read returns an **echo** of what was just written: skip it.
  - A one-byte `00` buffer means the command isn't supported.
- **Paging**: responses arrive in packets of roughly 220–300 bytes. While the accumulated text isn't complete JSON
  (and `ble_version` > 0), write exactly `{"next": {} }` (raw, never multipart) and read again. Concatenate until
  the JSON is complete.
- Timeouts: 20 s; 100 s for `get_topology_info` and the Wi-Fi scan.
- Only **one BLE client** at a time: disconnect from one device before connecting from another.

## Multipart framing (`ble_version` ≥ 3, verified)

`info` is first sent raw; its response gives `general.ble_version`. After that, every command is:

1. encoded as base64 (UTF-8 JSON);
2. split into 479-character chunks (`BLE_MULTIPART_DATA_SIZE_DEFAULT` = 0x1DF);
3. each chunk written as `{"rx":1,"s":<index>,"f":<1 if last else 0>,"d":"<base64>"}`.

Intermediate chunks are written without reading; the response is read after the last one.

## Read commands (verified)

| Request | Response |
|---|---|
| `{"cmd":"info"}` | `general.wsver` (controller firmware), `mver` (modem), `ble_version`, `ws_type` |
| `{"cmd": "get_topology_info"}` | `devices`: `az_outputs`, `az_system`, one `az_zone` per zone (zoneid 1…n, named "ZONA 01"…) |
| `{"getparams": { "systemid":S, "device_type":"T", "zoneid":Z, "type": "advanced"} }` | `infoparams.params`: parameter names (22 for a zone, 30 for the system); `type` can also be `sched` |
| `{"get": {"systemid": S, "zoneid": Z, "device_type": "T", "params": [≤10 names]} }` | `info.params`: values; an unknown name returns `null` |
| `{"info_ws_sched": {}}` | `{"sched":[…]}`, see [Schedules](#schedules) |

None of these reads needed the PIN. With `ble_version` ≥ 5 the app uses `get2` instead of `getparams` + `get`
(not seen here).

## Useful parameters

| Parameter | Example | Meaning |
|---|---|---|
| `zona_modooper_on` | 1 | on (1) / off (0) |
| `zona_modooper_modo` | 5 | mode, see below |
| `zona_modos` | `[0,3,5,6,9]` | available modes; only set on the master thermostat |
| `zona_tempconsigna_tempconsigna` | "17.0" | setpoint, °C |
| `zona_real_setpoint` | "17.0" | effective setpoint |
| `zona_templocal_templocal` | "17.6" | room temperature |
| `zona_batcob_bateria` / `_cobertura` | 80 / 82 | thermostat battery % / radio signal % |
| `zona_firmtacto_firmtacto` | "3.66" | thermostat firmware |
| `zona_thermostat_type` | thinkradio | thermostat model |
| `sys_tempminconsigna_…` / `sys_tempmaxconsigna_…` | 18.0 / 30.0 | setpoint bounds |
| `sys_get_num_radio` | 4 | radio thermostats |
| `sys_firmsistema_firmsistema` | 3.61 | controller firmware |

Modes (`DEVICE_MODES` in the app): 0 stop, 3 fan, 5 heat, 6 dry, 7 emergency heat, 9 cool. The mode belongs to the
whole installation and is carried by the **master** zone: the only one that returns `zona_modos`.

## Write commands

Sent multipart like any other command, without the PIN.

### Setpoint and power (verified)

The app's `setParams` format, setpoint as a string (`String(celsius)`):

```json
{"set": {"systemid":1, "zoneid":1, "device_type":"az_zone", "params": {"zona_tempconsigna_tempconsigna":"18"}}}
```

- The response (≈750 bytes over 4 packets) is the zone's "advanced" `info.params` **without** the setpoint:
  confirm with a `get` of `zona_tempconsigna_tempconsigna`.
- The controller accepts setpoints below `sys_tempminconsigna`: clients must enforce the bounds themselves.
- Power: `{"zona_modooper_on":0}` / `{"zona_modooper_on":1}` (number); the setpoint is unchanged.

### Mode (from the app, not yet verified)

`{"zona_modooper_modo": n}` (number, `parseInt(web2SSMode(mode))` in the app), written to the master zone.

### Schedules

Read with `{"info_ws_sched": {}}` → `{"sched":[…]}` (verified). One entry, as built by the app's `saveBleSchedule`:

```json
{"schedule_number":0,"name":"Morning","type":"week","prog_enabled":true,
 "zones":[{"systemid":1,"zone_numbers":[1,2]}],
 "conf":{"days":[0,1,2,3,4],"hour":7,"minutes":30,
         "exec":{"zona_modooper_on":1,"zona_tempconsigna_tempconsigna":"21","zona_modooper_modo":5}}}
```

- `type`: `week`, `calendar` (zones only, adds `start_month`/`start_day`/`end_month`/`end_day`), `acs`, `vmc`, `relay`.
- `days`: 0 = Monday … 6 = Sunday. Calendar months are probably 0-based (the app's picker is 0…11), not verified.
- `exec`: `zona_modooper_on` 0/1, `zona_tempconsigna_tempconsigna` as a **string** (read back as `"19.000000"`),
  `zona_modooper_modo` (mode code).
- `schedule_number`: first free index from 0; 24 schedules at most (`max_sched_num`).
- Create or update (verified): `{"mod_ws_sched": {"sched": <entry>}}`. The response is the full `sched` list.
- Delete (verified): `{"del_ws_sched":{"sched":{"schedule_number":N}}}`. The response is the remaining list.
- Quirks (verified): the controller may append control bytes after a name (`\u0001\u0002\u0003`, a tab), which
  makes the JSON invalid as is: strip characters below U+0020 before parsing. The list quickly spans several packets.

### Clock

Schedules run on the controller's own clock. The official app sets it on every BLE connection (`ble_version` ≥ 2);
there is no command to read it back.

```json
{"set_local_time":{"utc_time":"2026-12-06T00:51:00.500Z","utc_offset":60,"local_time":"2026-12-06T01:51:00.500+01:00"}}
```

- `utc_time` is `moment().utc().toISOString()`, `local_time` is `moment().toISOString(true)`, `utc_offset` is in
  minutes (daylight saving included). The app may add `"region"` (a country code); Cleem leaves it out.
- The response is a JSON object. Cleem sends this only when asked, from Expert mode › Overview.

## Safety

- **Never write `sys_*` parameters.** A wrong system write can raise a global alarm (an RS-485 project triggered an
  R32 refrigerant leak alarm on a whole installation that only a power cycle cleared).
- Commands with side effects, found in the app and **never sent** by this project:
  `reset`, `reset_network`, `connect`, `disconnect`, `detect_system`, `scan`, `network_ack`, `set_ws_state`,
  `setservices`, `extrainfo` (writes `modbusaddr`), `ap_lock`, `local_discover`.
- `{"cmd":"unlock","pin":N}` opens the installer functions with the controller's PIN. Nothing in this document
  needs it.
