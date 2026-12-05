import Foundation

/// Simulated Airzone controller for demo mode: answers the same JSON requests as the real one
/// (info, topology, zone get/set, schedules) from an in-memory state.
/// Nothing is sent over Bluetooth.
@MainActor
final class DemoController {
    private let names = ["Living Room", "Bedroom", "Office", "Kids Room"]
    private let masterZone = 4
    private var zones: [Int: [String: Any]]
    private var schedules: [[String: Any]]

    init() {
        func zone(_ on: Int, _ setpoint: String, _ ambient: String, battery: Int, signal: Int) -> [String: Any] {
            ["zona_modooper_on": on, "zona_tempconsigna_tempconsigna": setpoint, "zona_real_setpoint": setpoint,
             "zona_templocal_templocal": ambient, "zona_modooper_modo": 5,
             "sys_tempminconsigna_tempminconsigna": "18.0", "sys_tempmaxconsigna_tempmaxconsigna": "30.0",
             "zona_batcob_bateria": battery, "zona_batcob_cobertura": signal, "zona_firmtacto_firmtacto": "3.66",
             "zona_thermostat_type": "thinkradio"]
        }
        zones = [
            1: zone(1, "21.0", "20.4", battery: 90, signal: 84),
            2: zone(1, "19.5", "19.1", battery: 75, signal: 78),
            3: zone(0, "20.0", "18.2", battery: 60, signal: 71),
            4: zone(1, "20.5", "21.3", battery: 95, signal: 88),
        ]
        zones[masterZone]?["zona_modos"] = [0, 3, 5, 6, 9]
        schedules = [
            ["schedule_number": 0, "name": "Wake up", "type": "week", "prog_enabled": true,
             "zones": [["systemid": 1, "zone_numbers": [1, 2]]],
             "conf": ["days": [0, 1, 2, 3, 4], "hour": 6, "minutes": 45,
                      "exec": ["zona_modooper_on": 1, "zona_tempconsigna_tempconsigna": "21.000000"]]],
            ["schedule_number": 1, "name": "Night", "type": "week", "prog_enabled": true,
             "zones": [["systemid": 1, "zone_numbers": [1, 2, 3, 4]]],
             "conf": ["days": [0, 1, 2, 3, 4, 5, 6], "hour": 23, "minutes": 30,
                      "exec": ["zona_modooper_on": 0]]],
            ["schedule_number": 2, "name": "Weekend", "type": "week", "prog_enabled": false,
             "zones": [["systemid": 1, "zone_numbers": [3]]],
             "conf": ["days": [5, 6], "hour": 9, "minutes": 0,
                      "exec": ["zona_modooper_on": 1, "zona_tempconsigna_tempconsigna": "20.000000"]]],
        ]
    }

    /// JSON response to a request (raw JSON text, as after packet reassembly).
    func respond(to payload: String) -> String {
        let request = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] ?? [:]
        return json(answer(request))
    }

    private func answer(_ r: [String: Any]) -> [String: Any] {
        switch r["cmd"] as? String {
        case "info":
            return ["general": ["wsver": "3.61", "mver": "2.4.2.0", "mstatus": 0, "ble_version": 4, "ws_type": 4]]
        case "get_topology_info":
            var devices: [[String: Any]] = [["device_type": "az_system", "systemid": 1]]
            for (i, name) in names.enumerated() {
                devices.append(["device_type": "az_zone", "systemid": 1, "zoneid": i + 1, "name": name])
            }
            return ["devices": devices]
        default: break
        }
        if let g = r["getparams"] as? [String: Any] {
            let keys = (g["device_type"] as? String) == "az_zone" ? zones[int(g["zoneid"])]?.keys.sorted() ?? [] : []
            return ["infoparams": ["params": keys]]
        }
        if let g = r["get"] as? [String: Any] {
            let zone = zones[int(g["zoneid"])] ?? [:]
            var params: [String: Any] = [:]
            for name in g["params"] as? [String] ?? [] { params[name] = zone[name] ?? NSNull() }
            return ["info": ["params": params]]
        }
        if let s = r["set"] as? [String: Any], let changes = s["params"] as? [String: Any] {
            let id = int(s["zoneid"])
            for (key, value) in changes {
                if key == "zona_modooper_modo" {
                    // The mode applies to the whole installation.
                    for z in zones.keys { zones[z]?[key] = value }
                } else {
                    zones[id]?[key] = value
                    if key == "zona_tempconsigna_tempconsigna" { zones[id]?["zona_real_setpoint"] = value }
                }
            }
            var params = zones[id] ?? [:]
            params["zona_tempconsigna_tempconsigna"] = nil
            return ["info": ["params": params]]
        }
        if r["set_local_time"] != nil {
            return [:]
        }
        if r["info_ws_sched"] != nil {
            return ["sched": schedules]
        }
        if let m = r["mod_ws_sched"] as? [String: Any], var entry = m["sched"] as? [String: Any] {
            let number = int(entry["schedule_number"])
            if var conf = entry["conf"] as? [String: Any], var exec = conf["exec"] as? [String: Any],
               let sp = exec["zona_tempconsigna_tempconsigna"] as? String, let value = Double(sp) {
                exec["zona_tempconsigna_tempconsigna"] = String(format: "%.6f", value)
                conf["exec"] = exec; entry["conf"] = conf
            }
            schedules.removeAll { int($0["schedule_number"]) == number }
            schedules.append(entry)
            schedules.sort { int($0["schedule_number"]) < int($1["schedule_number"]) }
            return ["sched": schedules]
        }
        if let d = r["del_ws_sched"] as? [String: Any], let entry = d["sched"] as? [String: Any] {
            let number = int(entry["schedule_number"])
            schedules.removeAll { int($0["schedule_number"]) == number }
            return ["sched": schedules]
        }
        return [:]
    }

    private func int(_ value: Any?) -> Int {
        (value as? Int) ?? Int(value as? String ?? "") ?? 0
    }

    private func json(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
