#include "ble_link.h"

#include <NimBLEDevice.h>
#include <Preferences.h>

#include <algorithm>
#include <cmath>

#include "config.h"
#include "homekit_map.h"
#include "jobs.h"
#include "journal.h"
#include "shared.h"

using namespace airzone;

namespace {

NimBLEClient* client = nullptr;
NimBLERemoteCharacteristic* comm = nullptr;
int bleVersionValue = 0;
std::string lastError;   // reason for the last failed exchange

void setLink(Link link) {
    shared.update([&](Snapshot& s) { s.link = link; });
}

/// What the page shows during a request ("set setpoint z2 = 21"), and the per-zone state.
void setBusy(const std::string& label, int zoneKey = 0, const char* progress = nullptr) {
    shared.update([&](Snapshot& s) {
        s.busy = label;
        if (zoneKey) {
            if (progress) s.progress[zoneKey] = progress;
            else s.progress.erase(zoneKey);
        }
    });
}

std::string savedAddress() {
    Preferences p;
    p.begin("cleem", true);
    std::string a = p.getString("ble", "").c_str();
    p.end();
    return a;
}

void saveAddress(const std::string& address) {
    Preferences p;
    p.begin("cleem", false);
    p.putString("ble", address.c_str());
    p.end();
}

void disconnect() {
    if (client && client->isConnected()) client->disconnect();
    comm = nullptr;
}

bool connected() { return client && client->isConnected() && comm; }

/// Writes a frame with response. Refuses a frame longer than the negotiated MTU: NimBLE would
/// truncate it silently if the controller refused the long write.
bool writeText(const std::string& text) {
    if (!comm || !client) return false;
    const size_t max = client->getMTU() > 3 ? client->getMTU() - 3 : 20;
    if (text.size() > max) {
        journal(LogKind::error, "frame of %u bytes exceeds MTU payload %u, not sent", unsigned(text.size()),
                unsigned(max));
        disconnect();
        return false;
    }
    return comm->writeValue(reinterpret_cast<const uint8_t*>(text.data()), text.size(), true);
}

/// Sends a command and gathers the response, like BLEManager.exchange in Cleem (see Collector).
bool exchange(const std::string& payload, std::string& response, uint32_t timeoutMs = kTimeoutMs) {
    lastError.clear();
    if (!connected()) {
        lastError = "not connected";
        return false;
    }
    journalText(LogKind::tx, payload);
    const auto list = frames(payload, bleVersionValue);
    for (const auto& f : list) {
        if (!writeText(f)) {
            lastError = "write failed";
            journal(LogKind::error, "write failed");
            return false;
        }
        delay(kAfterWriteMs);
    }
    Collector collector(list.back(), bleVersionValue);
    const uint32_t start = millis();
    while (millis() - start < timeoutMs) {
        if (!connected()) {
            lastError = "disconnected";
            return false;
        }
        NimBLEAttValue value = comm->readValue();
        const int before = collector.packets();
        const Collector::Step step = collector.feed(value.data(), value.length());
        if (collector.packets() != before)
            journalText(LogKind::rx, std::string(reinterpret_cast<const char*>(value.data()), value.length()));
        switch (step) {
            case Collector::Step::done:
                response = collector.response();
                return true;
            case Collector::Step::notSupported:
                lastError = "not supported by the controller";
                journal(LogKind::error, "command not supported");
                return false;
            case Collector::Step::next:
                if (!writeText(kNext)) {
                    lastError = "write failed";
                    return false;
                }
                delay(kAfterWriteMs);
                break;
            case Collector::Step::wait:
                delay(kPollMs);
                break;
        }
    }
    lastError = "timeout";
    journal(LogKind::error, "timeout after %lu s", (unsigned long)(timeoutMs / 1000));
    return false;
}

bool readZone(const Zone& z) {
    std::string json;
    if (!exchange(zoneStateRequest(z.systemID, z.zoneID), json)) return false;
    const ZoneState s = parseZoneState(json);
    if (!s.valid) return false;
    shared.update([&](Snapshot& snap) {
        snap.states[z.key()] = s;
        if (!s.modes.empty()) {   // only the master zone returns zona_modos
            snap.masterKey = z.key();
            snap.modes = s.modes;
            snap.installationMode = s.mode;
        } else if (snap.masterKey == 0 || snap.masterKey == z.key()) {
            snap.installationMode = s.mode;
        }
        snap.statesVersion++;
        snap.lastRead = millis();
    });
    return true;
}

void readAllZones() {
    for (const auto& z : shared.get().zones) readZone(z);
}

/// Write response: the controller returns the zone's info.params.
bool writeChecked(const std::string& payload) {
    std::string json;
    if (!exchange(payload, json)) return false;
    if (json.find("\"info\"") != std::string::npos) return true;
    journal(LogKind::error, "write: response without info.params");
    return false;
}

void startRelease() {
    disconnect();
    shared.update([](Snapshot& s) {
        s.released = true;
        s.releasedAt = millis();
        s.link = Link::released;
        s.busy.clear();
        s.progress.clear();
    });
    failQueuedJobs("Bluetooth released");
    journal(LogKind::info, "Bluetooth released for %lu min", (unsigned long)(RELEASE_BLE_MS / 60000));
}

/// While offline, requests from Home and the page are dropped (they would land much
/// later); "release Bluetooth" is still honored.
void drainCommands() {
    Command c;
    while (xQueueReceive(commands, &c, 0) == pdTRUE) {
        if (c.kind == Command::release) startRelease();
        else if (c.kind == Command::job) failQueuedJobs("controller offline");
        else if (c.kind == Command::search) continue;   // already searching
        else journal(LogKind::info, "controller offline, request dropped");
    }
}

/// Searches for the controller. Once a controller is known, only its address is accepted:
/// never a neighbor's, even a closer one. Cleared only by a factory reset.
bool connectController() {
    setLink(Link::searching);
    NimBLEScan* scan = NimBLEDevice::getScan();
    scan->setActiveScan(true);
    // Continuous scan: the CE8 is often far away (−80 dBm seen from a Mac); the ESP32
    // coexistence scheduler still leaves Wi-Fi its share.
    scan->setInterval(100);
    scan->setWindow(100);
    NimBLEScanResults results = scan->getResults(10000, false);
    const std::string saved = savedAddress();
    const NimBLEAdvertisedDevice* best = nullptr;
    const NimBLEUUID advertised("BBAA");   // service advertised by the CE8 (as seen by CoreBluetooth)
    for (int i = 0; i < results.getCount(); ++i) {
        const NimBLEAdvertisedDevice* d = results.getDevice(i);
        if (!saved.empty()) {
            if (d->getAddress().toString() == saved) best = d;
            continue;
        }
        const bool named = d->getName().rfind(kNamePrefix, 0) == 0;
        if (!named && !d->isAdvertisingService(advertised)) continue;
        if (!best || d->getRSSI() > best->getRSSI()) best = d;
    }
    if (!best) {
        // Diagnostics: what the stick hears, to tell "out of range" from "name missing".
        std::string seen;
        int named = 0;
        for (int i = 0; i < results.getCount(); ++i) {
            const NimBLEAdvertisedDevice* d = results.getDevice(i);
            if (d->getName().empty()) continue;
            if (++named > 8) break;
            char item[64];
            snprintf(item, sizeof item, "%s%.24s %d", seen.empty() ? "" : ", ", d->getName().c_str(), d->getRSSI());
            seen += item;
        }
        journal(LogKind::info, "scan: %d devices, controller not seen%s%s%s", results.getCount(),
                saved.empty() ? "" : " (saved ", saved.empty() ? "" : saved.c_str(), saved.empty() ? "" : ")");
        if (!seen.empty()) journal(LogKind::info, "named: %s", seen.c_str());
        scan->clearResults();
        return false;
    }
    const std::string name = best->getName().empty() ? std::string(kNamePrefix) + "..." : best->getName();
    const int rssi = best->getRSSI();
    const std::string address = best->getAddress().toString();
    journal(LogKind::info, "found %s (%d dBm)", name.c_str(), rssi);
    shared.update([&](Snapshot& s) {
        s.link = Link::connecting;
        s.controller = name;
        s.rssi = rssi;
        s.address = address;
    });

    if (!client) {
        client = NimBLEDevice::createClient();
        client->setConnectTimeout(10000);
    }
    const bool ok = client->connect(best);
    scan->clearResults();
    if (!ok) {
        journal(LogKind::error, "connection failed");
        setLink(Link::notFound);
        return false;
    }
    const int mtu = client->getMTU();
    journal(LogKind::info, "connected, MTU %d", mtu);
    NimBLERemoteService* service = client->getService(kServiceUUID);
    comm = service ? service->getCharacteristic(kCharUUID) : nullptr;
    if (!comm) {
        journal(LogKind::error, "AABB/C300 not found");
        disconnect();
        setLink(Link::notFound);
        return false;
    }

    // raw info, then topology and a first state for each zone.
    bleVersionValue = 0;
    std::string json;
    if (!exchange(infoRequest(), json)) {
        disconnect();
        return false;
    }
    bleVersionValue = bleVersion(json);
    setDocument("info", json);
    if (!exchange(topologyRequest(), json, kTopologyTimeoutMs)) {
        disconnect();
        return false;
    }
    const auto zones = parseTopology(json);
    if (zones.empty()) {   // unexpected response: never erase known zones
        journal(LogKind::error, "topology without zones, ignored");
        disconnect();
        return false;
    }
    setDocument("get_topology_info", json);
    if (saved.empty()) saveAddress(address);   // this is now "the" controller
    journal(LogKind::info, "ble_version %d, %d zone(s)", bleVersionValue, int(zones.size()));
    shared.update([&](Snapshot& s) {
        bool changed = s.zones.size() != zones.size();
        for (size_t i = 0; !changed && i < zones.size(); ++i)
            changed = s.zones[i].key() != zones[i].key() || s.zones[i].name != zones[i].name;
        s.zones = zones;
        if (changed) s.zonesVersion++;
        s.link = Link::connected;
        s.ready = true;
        s.bleVersion = bleVersionValue;
        s.mtu = mtu;
        s.connectedAt = millis();
    });
    readAllZones();
    return true;
}

const Zone* findZone(const Snapshot& snap, int key) {
    for (const auto& z : snap.zones)
        if (z.key() == key) return &z;
    return nullptr;
}

void handleSetpoint(const Command& c, const Snapshot& snap) {
    const Zone* zone = findZone(snap, c.zoneKey);
    auto it = snap.states.find(c.zoneKey);
    if (!zone || it == snap.states.end() || !it->second.hasBounds) return;
    const double value = std::round(double(c.value) * 2) / 2;
    if (!validSetpoint(value, it->second.min, it->second.max)) {
        journal(LogKind::error, "setpoint %.1f refused (bounds %.1f-%.1f)", value, it->second.min, it->second.max);
        readZone(*zone);   // brings Home and the page back in sync
        return;
    }
    const std::string label = "set setpoint z" + std::to_string(zone->zoneID) + " = " + setpointText(value);
    setBusy(label, zone->key(), "Sending…");
    writeChecked(setpointWrite(zone->systemID, zone->zoneID, value));
    delay(1500);
    readZone(*zone);
    setBusy("", zone->key());
}

void handlePower(const Command& c, const Snapshot& snap) {
    const Zone* zone = findZone(snap, c.zoneKey);
    if (!zone) return;
    const bool on = c.value > 0.5f;
    setBusy("set power z" + std::to_string(zone->zoneID) + " = " + (on ? "1" : "0"), zone->key(), "Sending…");
    writeChecked(powerWrite(zone->systemID, zone->zoneID, on));
    delay(1500);
    readZone(*zone);
    setBusy("", zone->key());
}

/// Installation mode, written to the master zone: only a mode offered by zona_modos.
void handleMode(const Command& c, const Snapshot& snap) {
    const int mode = int(c.value);
    const Zone* master = findZone(snap, snap.masterKey);
    const bool selectable = mode == heat || mode == cool || mode == dry || mode == fan;
    const bool available = std::find(snap.modes.begin(), snap.modes.end(), mode) != snap.modes.end();
    if (!master || !selectable || !available) {
        journal(LogKind::error, "mode %d refused (not in zona_modos)", mode);
        return;
    }
    setBusy("set mode = " + std::to_string(mode), master->key(), "Sending…");
    writeChecked(modeWrite(master->systemID, master->zoneID, mode));
    delay(1500);
    readAllZones();   // the mode applies to the whole installation
    setBusy("", master->key());
}

void handleTarget(const Command& c, const Snapshot& snap) {
    const Zone* zone = findZone(snap, c.zoneKey);
    const Zone* master = findZone(snap, snap.masterKey);
    auto it = snap.states.find(c.zoneKey);
    if (!zone || it == snap.states.end()) return;
    const hk::Plan plan = hk::planTarget(int(c.value), it->second, snap.installationMode, snap.modes);
    if (!plan.ok || (plan.setMode && !master)) {
        journal(LogKind::error, "zone %d: state %d not available", zone->zoneID, int(c.value));
        readZone(*zone);
        return;
    }
    setBusy("Apple Home: zone " + std::to_string(zone->zoneID), zone->key(), "Sending…");
    bool ok = true;
    if (plan.setMode) {
        journal(LogKind::info, "mode %d (master zone %d)", plan.mode, master->zoneID);
        if (!writeChecked(modeWrite(master->systemID, master->zoneID, plan.mode))) {
            journal(LogKind::error, "mode write failed, power left unchanged");
            ok = false;
        }
    }
    if (ok && plan.setPower) writeChecked(powerWrite(zone->systemID, zone->zoneID, plan.powerOn));
    delay(1500);
    if (plan.setMode)
        readAllZones();   // the mode applies to the whole installation
    else
        readZone(*zone);
    setBusy("", zone->key());
}

/// Web page requests, one at a time.
void runJobs() {
    Job j;
    while (takeJob(j)) {
        if (!connected()) {
            finishJob(j.id, false, "", "controller offline");
            continue;
        }
        setBusy(j.label);
        if (j.write) journal(LogKind::info, "%s", j.label.c_str());
        std::string json;
        bool ok = exchange(j.payload, json, j.timeoutMs);
        std::string error = ok ? "" : lastError;
        if (ok && !j.expect.empty() && json.find(j.expect) == std::string::npos) {
            ok = false;
            error = "unexpected response";
            journal(LogKind::error, "%s: unexpected response", j.label.c_str());
        }
        if (ok && j.label == "set_local_time") {
            shared.update([&](Snapshot& s) {
                s.timeSetAt = millis();
                s.timeSetEpochMs = j.epochMs;
            });
            journal(LogKind::info, "controller clock: set_local_time acknowledged");
        }
        finishJob(j.id, ok, json, error);
        setBusy("");
    }
}

void bleTask(void*) {
    NimBLEDevice::init("");
    NimBLEDevice::setMTU(517);
    uint32_t lastRefresh = 0;
    int attemptsLeft = SEARCH_ATTEMPTS;
    for (;;) {
        if (portalActive) {   // leave the radio to the setup network
            delay(500);
            continue;
        }
        // "Release Bluetooth": the Cleem app can connect meanwhile.
        const Snapshot now = shared.get();
        if (now.released) {
            if (millis() - now.releasedAt < RELEASE_BLE_MS) {
                Command ignored;
                if (xQueueReceive(commands, &ignored, pdMS_TO_TICKS(1000)) == pdTRUE && ignored.kind == Command::job)
                    failQueuedJobs("Bluetooth released");
                continue;
            }
            shared.update([](Snapshot& s) { s.released = false; });
            attemptsLeft = SEARCH_ATTEMPTS;
        }
        if (!connected()) {
            comm = nullptr;
            if (attemptsLeft == 0) {
                // No endless searching: wait for "Search again" (web page or button).
                Command c;
                if (xQueueReceive(commands, &c, pdMS_TO_TICKS(1000)) != pdTRUE) continue;
                if (c.kind == Command::search || c.kind == Command::refresh) {
                    attemptsLeft = SEARCH_ATTEMPTS;
                    journal(LogKind::info, "search restarted");
                } else if (c.kind == Command::release) {
                    startRelease();
                } else if (c.kind == Command::job) {
                    failQueuedJobs("controller offline");
                } else {
                    journal(LogKind::info, "controller offline, request dropped");
                }
                continue;
            }
            drainCommands();
            if (shared.get().released) continue;
            if (!connectController()) {
                if (--attemptsLeft == 0) {
                    setLink(Link::notFound);
                    journal(LogKind::error, "controller not found after %d searches, waiting for Search again",
                            SEARCH_ATTEMPTS);
                    continue;
                }
                setLink(Link::searching);
                for (int i = 0; i < 20 && !shared.get().released; ++i) {   // 10 s, button included
                    delay(500);
                    drainCommands();
                }
                continue;
            }
            attemptsLeft = SEARCH_ATTEMPTS;
            lastRefresh = millis();
        }

        Command c;
        const uint32_t elapsed = millis() - lastRefresh;
        const uint32_t wait = elapsed < ZONE_REFRESH_MS ? ZONE_REFRESH_MS - elapsed : 0;
        if (xQueueReceive(commands, &c, pdMS_TO_TICKS(wait)) == pdTRUE) {
            const Snapshot snap = shared.get();
            switch (c.kind) {
                case Command::setpoint: handleSetpoint(c, snap); break;
                case Command::target: handleTarget(c, snap); break;
                case Command::power: handlePower(c, snap); break;
                case Command::mode: handleMode(c, snap); break;
                case Command::release: startRelease(); break;
                case Command::refresh:
                    setBusy("refresh");
                    readAllZones();
                    setBusy("");
                    lastRefresh = millis();
                    break;
                case Command::job: runJobs(); break;
                case Command::search: break;   // already connected
            }
            if (pendingJobs()) runJobs();   // in case the wake-up found no room in the queue
        } else {
            readAllZones();
            lastRefresh = millis();
        }
    }
}

}  // namespace

void startBleLink() {
    xTaskCreatePinnedToCore(bleTask, "ble", 12288, nullptr, 1, nullptr, 0);
}

void forgetController() {
    Preferences p;
    p.begin("cleem", false);
    p.remove("ble");
    p.end();
}
