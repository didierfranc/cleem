#!/usr/bin/env python3
"""Simulated Cleem Bridge stick, to try the web page without the stick or the controller.

    python3 bridge/tools/mock_bridge.py [port]     then http://localhost:8080

Same routes and same checks as src/web.cpp (X-Cleem header, validation), fake installation
with 4 zones. Nothing is sent anywhere.
"""
import json
import os
import re
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
START = time.time()
LOCK = threading.Lock()


def millis():
    return int((time.time() - START) * 1000)


ZONES = [
    {"system": 1, "zone": z, "rawName": f"ZONA 0{z}", "on": z != 2, "setpoint": sp, "ambient": amb,
     "min": 15.0, "max": 30.0, "battery": bat, "coverage": cov}
    for z, sp, amb, bat, cov in [(1, 21.0, 20.4, 90, 72), (2, 19.0, 18.1, 60, 55), (3, 20.5, 21.3, None, 80), (4, 22.0, 22.1, 100, 95)]
]
STATE = {"mode": 5, "modes": [3, 5, 6, 9, 7], "master": 104, "busy": "", "released_at": None, "time_set": None,
         "progress": {}}
SCHEDULES = [
    {"schedule_number": 0, "name": "Night off", "type": "week", "prog_enabled": True,
     "zones": [{"systemid": 1, "zone_numbers": [1, 2, 3, 4]}],
     "conf": {"days": [0, 1, 2, 3, 4, 5, 6], "hour": 3, "minutes": 0, "exec": {"zona_modooper_on": 0}}},
    {"schedule_number": 1, "name": "Morning", "type": "week", "prog_enabled": False,
     "zones": [{"systemid": 1, "zone_numbers": [1, 4]}],
     "conf": {"days": [0, 1, 2, 3, 4], "hour": 7, "minutes": 5,
              "exec": {"zona_modooper_on": 1, "zona_tempconsigna_tempconsigna": "21", "zona_modooper_modo": 5}}},
]
TOPOLOGY = {"devices": [{"device_type": "az_system", "systemid": 1, "zoneid": 0, "fw": "3.62"},
                        {"device_type": "az_outputs", "systemid": 1, "zoneid": 0}] +
                       [{"device_type": "az_zone", "systemid": 1, "zoneid": z["zone"], "name": z["rawName"]} for z in ZONES]}
INFO = {"general": {"ble_version": 3, "fw_version": "1.12", "hw_version": "CE8", "name": "AZ8CB0000"}}
LOG, JOBS, FINISHED = [], {}, []
SEQ = [0]
NEXT_JOB = [1]


def log(kind, text):
    with LOCK:
        SEQ[0] += 1
        LOG.append({"seq": SEQ[0], "at": millis(), "kind": kind, "text": text[:400]})
        del LOG[:-20]   # long enough for open streams to send it; the stick itself keeps nothing


def keep(job):
    job["at"] = millis()
    job["bytes"] = len(job.get("response", ""))
    FINISHED.append(job)
    del FINISHED[:-16]


def submit(label, payload, write=False, work=None):
    with LOCK:
        if sum(1 for j in JOBS.values() if j["state"] in ("queued", "running")) >= 4:
            return None
        jid = NEXT_JOB[0]
        NEXT_JOB[0] += 1
        JOBS[jid] = {"id": jid, "label": label, "state": "queued", "write": write}

    def run():
        time.sleep(0.4)
        with LOCK:
            JOBS[jid]["state"] = "running"
            STATE["busy"] = label
        log("t", payload)
        time.sleep(0.8)
        try:
            response = work() if work else "{}"
            ok, error = True, ""
        except ValueError as e:
            response, ok, error = "", False, str(e)
        if response:
            for i in range(0, len(response), 180):
                log("r", response[i:i + 180])
        with LOCK:
            job = JOBS[jid]
            job.update(state="done" if ok else "failed", response=response, error=error)
            keep(job)
            STATE["busy"] = ""
    threading.Thread(target=run, daemon=True).start()
    return jid


def zone_state(z):
    return {"info": {"params": {"zona_modooper_on": int(z["on"]), "zona_modooper_modo": STATE["mode"],
                                "zona_tempconsigna_tempconsigna": z["setpoint"], "zona_templocal_templocal": z["ambient"],
                                "zona_real_setpoint": z["setpoint"], "zona_modos": STATE["modes"] if z["zone"] == 4 else []}}}


def schedules_json():
    return json.dumps({"sched": SCHEDULES, "max_sched_num": 24})


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, code, body, ctype="application/json"):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def json(self, obj, code=200):
        self.send(code, json.dumps(obj))

    def error(self, code, message):
        self.json({"error": message}, code)

    def args(self):
        url = urlparse(self.path)
        args = {k: v[0] for k, v in parse_qs(url.query).items()}
        if self.command == "POST":
            body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
            args.update({k: v[0] for k, v in parse_qs(body, keep_blank_values=True).items()})
        return url.path, args

    def do_GET(self):
        path, a = self.args()
        if path == "/":
            with open(os.path.join(ROOT, "web", "index.html"), "rb") as f:
                return self.send(200, f.read(), "text/html; charset=utf-8")
        if path == "/api/state":
            return self.json(self.state())
        if path == "/api/log/stream":
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            with LOCK:
                seen = SEQ[0]   # like the stick: only lines written after opening
            last = time.time()
            try:
                self.wfile.write(b"retry: 3000\n\n"); self.wfile.flush()
                while True:
                    with LOCK:
                        new = [e for e in LOG if e["seq"] > seen]
                    out = "".join(f"data: {json.dumps(e)}\n\n" for e in new)
                    if new:
                        seen = new[-1]["seq"]
                    elif time.time() - last > 15:
                        out = ": ping\n\n"
                    if out:
                        self.wfile.write(out.encode()); self.wfile.flush(); last = time.time()
                    time.sleep(0.2)
            except (BrokenPipeError, ConnectionResetError):
                return
        if path == "/api/responses":
            with LOCK:
                items = [{k: j.get(k) for k in ("id", "label", "state", "write", "bytes", "at", "error")} for j in reversed(FINISHED)]
            return self.json({"now": millis(), "responses": items})
        if path == "/api/job":
            j = JOBS.get(int(a.get("id", 0)))
            if not j:
                return self.error(404, "unknown job")
            return self.json({k: j.get(k) for k in ("id", "label", "state", "bytes", "error") if j.get(k) is not None})
        if path == "/api/response":
            j = JOBS.get(int(a.get("id", 0)))
            if not j:
                return self.error(404, "unknown response")
            return self.send(200, j.get("response", ""), "text/plain; charset=utf-8")
        if path == "/api/doc":
            docs = {"info": json.dumps(INFO), "get_topology_info": json.dumps(TOPOLOGY)}
            if a.get("name") not in docs:
                return self.error(404, "unknown document")
            return self.send(200, docs[a["name"]], "text/plain; charset=utf-8")
        self.error(404, "not found")

    def state(self):
        now = millis()
        released = STATE["released_at"] is not None and now - STATE["released_at"] < 300000
        zones = []
        for z in ZONES:
            key = z["system"] * 100 + z["zone"]
            o = {"key": key, "system": z["system"], "zone": z["zone"], "name": z["rawName"].title(), "rawName": z["rawName"],
                 "on": z["on"], "setpoint": z["setpoint"], "ambient": z["ambient"], "min": z["min"], "max": z["max"],
                 "zoneMode": STATE["mode"]}
            if z["battery"] is not None:
                o["battery"] = z["battery"]
            o["coverage"] = z["coverage"]
            if key in STATE["progress"]:
                o["progress"] = STATE["progress"][key]
            zones.append(o)
        found = STATE.get("found_at") is not None and now >= STATE["found_at"]
        link = "released" if released else "connected" if found else "searching" if STATE.get("found_at") else "notFound"
        if not found and not released:
            return {"now": now, "version": "0.1.0", "link": link, "ready": False, "online": False, "controller": "",
                    "rssi": 0, "address": "", "bleVersion": 0, "mtu": 0, "connectedAt": 0, "lastRead": 0, "busy": "",
                    "pending": 0, "released": False, "mode": -1, "modes": [], "master": 0, "zones": [],
                    "homekit": {"paired": False, "code": "518-08-582", "payload": "X-HM://0024BRZUUCLEM"},
                    "wifi": {"ssid": "Home", "rssi": -58, "ip": "192.168.1.50"}, "heap": 112000}
        s = {"now": now, "version": "0.1.0", "link": link, "ready": True,
             "online": not released, "controller": "AZ8CB0000", "rssi": -67, "address": "00:00:00:00:00:00",
             "bleVersion": 3, "mtu": 517, "connectedAt": 1500, "lastRead": now - 12000, "busy": STATE["busy"],
             "pending": sum(1 for j in JOBS.values() if j["state"] in ("queued", "running")), "released": released,
             "mode": STATE["mode"], "modes": STATE["modes"], "master": STATE["master"], "zones": zones,
             "homekit": {"paired": False, "code": "518-08-582", "payload": "X-HM://0024BRZUUCLEM"},
             "wifi": {"ssid": "Home", "rssi": -58, "ip": "192.168.1.50"}, "heap": 112000,
             "minHeap": 98000, "uptime": now // 1000, "resetReason": "power on"}
        if released:
            s["releaseLeft"] = (300000 - (now - STATE["released_at"])) // 1000
        if STATE["time_set"]:
            s["timeSetAgo"] = (now - STATE["time_set"][0]) // 1000
            s["timeSetEpochMs"] = STATE["time_set"][1]
        return s

    def do_POST(self):
        path, a = self.args()
        if self.headers.get("X-Cleem") != "1":
            return self.error(403, "missing X-Cleem header")
        released = STATE["released_at"] is not None and millis() - STATE["released_at"] < 300000
        if path in ("/api/zone", "/api/mode", "/api/read", "/api/params", "/api/get", "/api/schedule",
                    "/api/schedule/delete", "/api/time") and released:
            return self.error(409, "Bluetooth released")
        if path == "/api/zone":
            z = next((z for z in ZONES if z["system"] * 100 + z["zone"] == int(a.get("key", 0))), None)
            if not z:
                return self.error(404, "zone not read yet")
            key = z["system"] * 100 + z["zone"]
            if "setpoint" in a:
                v = float(a["setpoint"])
                if v * 2 != round(v * 2) or not z["min"] <= v <= z["max"]:
                    return self.error(400, "setpoint out of range")
                self.later(key, f"set setpoint z{z['zone']}", lambda: z.update(setpoint=v))
            elif "power" in a:
                on = a["power"] == "1"
                self.later(key, f"set power z{z['zone']}", lambda: z.update(on=on))
            return self.json({"ok": True})
        if path == "/api/mode":
            m = int(a.get("mode", -1))
            if m not in (3, 5, 6, 9) or m not in STATE["modes"]:
                return self.error(400, "mode not offered by this installation")
            self.later(STATE["master"], "set mode", lambda: STATE.update(mode=m))
            return self.json({"ok": True})
        if path == "/api/refresh":
            log("i", "refresh")
            return self.json({"ok": True})
        if path == "/api/search":
            if STATE.get("found_at") is None:
                STATE["found_at"] = millis() + 4000
                log("i", "search restarted")
            return self.json({"ok": True})
        if path == "/api/release":
            STATE["released_at"] = millis()
            log("i", "Bluetooth released for 5 min")
            return self.json({"ok": True})
        if path == "/api/read":
            req = a.get("req")
            docs = {"info": lambda: json.dumps(INFO), "get_extrainfo": lambda: '{"extrainfo":{"wifi":0}}',
                    "get_topology_info": lambda: json.dumps(TOPOLOGY), "getservices": lambda: '{"services":["ble"]}',
                    "info_ws_sched": schedules_json}
            if req not in docs:
                return self.error(400, "request not allowed")
            return self.job(submit(req, req, work=docs[req]))
        if path == "/api/params":
            if a.get("list") not in ("advanced", "sched"):
                return self.error(400, "list must be advanced or sched")
            names = [f"param_{i:02d}" for i in range(23)] if a.get("type") != "az_zone" else \
                ["zona_modooper_on", "zona_tempconsigna_tempconsigna", "zona_templocal_templocal"] + [f"zona_p{i}" for i in range(12)]
            return self.job(submit(f"getparams {a['type']} s{a['sys']} z{a['zone']} {a['list']}", "getparams",
                                   work=lambda: json.dumps({"infoparams": {"params": names}})))
        if path == "/api/get":
            names = [n.strip() for n in a.get("names", "").split(",") if n.strip()]
            if not 1 <= len(names) <= 10 or any(not re.fullmatch(r"\w+", n) for n in names):
                return self.error(400, "1 to 10 parameter names (letters, digits, _)")
            return self.job(submit(f"get {a['type']} s{a['sys']} z{a['zone']} ({len(names)})", "get",
                                   work=lambda: json.dumps({"info": {"params": {n: (i * 7) % 31 for i, n in enumerate(names) if n != "unknown"}}})))
        if path == "/api/schedule":
            return self.schedule(a)
        if path == "/api/schedule/delete":
            n = int(a.get("number", -1))
            if not 0 <= n < 24:
                return self.error(400, "number")

            def delete():
                SCHEDULES[:] = [s for s in SCHEDULES if s["schedule_number"] != n]
                return "{}"
            return self.job(submit(f"del_ws_sched #{n}", "del", True, delete))
        if path == "/api/time":
            epoch, offset = int(a.get("epoch", 0)), int(a.get("offset", 9999))
            if not -720 <= offset <= 840:
                return self.error(400, "time")

            def settime():
                STATE["time_set"] = (millis(), epoch)
                return "{}"
            log("i", f"controller clock: sending local_time (utc_offset {offset})")
            return self.job(submit("set_local_time", "set_local_time", True, settime))
        self.error(404, "not found")

    def schedule(self, a):
        try:
            n = int(a["number"])
            name = a["name"]
            zones = [int(k) for k in a["zones"].split(",")]
            days = sorted({int(d) for d in a["days"].split(",")})
            hour, minutes = int(a["hour"]), int(a["minutes"])
        except (KeyError, ValueError):
            return self.error(400, "fields")
        if not 0 <= n < 24 or not name or len(name) > 24 or not re.fullmatch(r'[\x20-\x7e]*', name) or '"' in name or "\\" in name:
            return self.error(400, "name")
        if not days or any(not 0 <= d <= 6 for d in days) or not 0 <= hour <= 23 or not 0 <= minutes <= 59:
            return self.error(400, "days")
        execs = {"zona_modooper_on": int(a["power"])}
        if a.get("setpoint"):
            execs["zona_tempconsigna_tempconsigna"] = a["setpoint"].rstrip("0").rstrip(".") if "." in a["setpoint"] else a["setpoint"]
        if a.get("mode"):
            execs["zona_modooper_modo"] = int(a["mode"])
        sched = {"schedule_number": n, "name": name, "type": "week", "prog_enabled": a["enabled"] == "1",
                 "zones": [{"systemid": 1, "zone_numbers": sorted(k % 100 for k in zones)}],
                 "conf": {"days": days, "hour": hour, "minutes": minutes, "exec": execs}}

        def save():
            SCHEDULES[:] = [s for s in SCHEDULES if s["schedule_number"] != n] + [sched]
            return json.dumps({"sched": sched})
        return self.job(submit(f"mod_ws_sched #{n}", json.dumps({"mod_ws_sched": {"sched": sched}}), True, save))

    def job(self, jid):
        if jid is None:
            return self.error(503, "busy: too many requests queued")
        self.json({"job": jid})

    def later(self, key, label, change):
        STATE["progress"][key] = "Sending…"
        STATE["busy"] = label
        log("t", label)

        def run():
            time.sleep(1.5)
            change()
            STATE["progress"].pop(key, None)
            STATE["busy"] = ""
        threading.Thread(target=run, daemon=True).start()


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    port = int(args[0]) if args else 8080
    STATE["found_at"] = None if "--not-found" in sys.argv else 0   # --not-found: controller not found
    log("i", "connected, MTU 517")
    log("i", "ble_version 3, 4 zone(s)")
    print(f"Cleem Bridge simulated: http://localhost:{port}")
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
