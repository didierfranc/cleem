// Cleem Bridge: the zones of an Airzone CE8 controller in Apple Home, from a LILYGO T-Dongle-S3 stick.
//
// 1. First power-up: the screen shows a QR code to join "Cleem-Setup" and choose the Wi-Fi.
// 2. The stick searches for the controller over Bluetooth (name AZ8CB…) and reads the zones.
// 3. The screen shows the Apple Home QR code; each zone becomes a thermostat in Home.
//
// Button: short press = screen back on; 3 s = release Bluetooth for 5 min (for the Cleem app);
// 10 s = erase everything (Wi-Fi, pairing, controller).
#include <Arduino.h>
#include <HomeSpan.h>
#include <Preferences.h>

#include <algorithm>
#include <functional>
#include <map>

#include "airzone.h"
#include "ble_link.h"
#include "config.h"
#include "homekit_map.h"
#include "portal.h"
#include "screen.h"
#include "shared.h"
#include "web.h"

Shared shared;
QueueHandle_t commands;
std::atomic<bool> portalActive{false};

namespace {

constexpr uint8_t kCategoryBridge = 2;
constexpr uint32_t kHoldMs = 6000;   // after a Home request, time to write and re-read
volatile HS_STATUS hsStatus = HS_INITIAL_SETUP;
std::string setupCode, setupID;

/// Saved zone (NVS): accessories exist from boot, before the connection,
/// so Home keeps rooms and automations when the stick restarts.
struct CachedZone {
    airzone::Zone zone;
    double min = 0, max = 0;
    bool hasBounds = false;
    bool hasBattery = true;
};
std::map<int, CachedZone> cache;   // by Zone::key()
std::vector<int> cachedModes;

// --- Zone thermostat ---------------------------------------------------------------------------

struct ZoneThermostat : Service::Thermostat {
    int key;
    std::vector<int> valid;
    SpanCharacteristic* current;
    SpanCharacteristic* target;
    SpanCharacteristic* ambient;
    SpanCharacteristic* setpoint;
    double min = 0, max = 0;
    bool hasRange = false;
    bool holding = false;   // don't show the old state again during a Home request
    uint32_t holdStart = 0;

    ZoneThermostat(int key, const CachedZone& c, const std::vector<int>& modes) : key(key), valid(hk::validTargets(modes)) {
        current = new Characteristic::CurrentHeatingCoolingState(0);
        target = new Characteristic::TargetHeatingCoolingState(0);
        if (valid.size() == 1) target->setValidValues(1, valid[0]);
        else if (valid.size() == 2) target->setValidValues(2, valid[0], valid[1]);
        else target->setValidValues(3, valid[0], valid[1], valid[2]);
        ambient = new Characteristic::CurrentTemperature(20);
        setpoint = new Characteristic::TargetTemperature(c.hasBounds ? float(c.min) : 20.0f);
        if (c.hasBounds) setRange(c.min, c.max);
        new Characteristic::TemperatureDisplayUnits(0);   // Celsius
    }

    void setRange(double lo, double hi) {
        setpoint->setRange(float(lo), float(hi), 0.5f);
        min = lo;
        max = hi;
        hasRange = true;
    }

    boolean update() override {
        bool sent = false;
        if (target->updated()) sent |= sendCommand(Command::target, key, target->getNewVal());
        if (setpoint->updated()) sent |= sendCommand(Command::setpoint, key, setpoint->getNewVal<float>());
        if (sent) {
            holding = true;
            holdStart = millis();
        }
        return sent;
    }

    /// Copies the read state; returns true if the setpoint range changed (HomeKit database to republish).
    bool apply(const airzone::ZoneState& s, int installationMode) {
        if (!s.valid) return false;
        if (s.hasAmbient) setIfChanged(ambient, float(s.ambient));
        setIfChanged(current, hk::currentState(s, installationMode));
        if (holding && millis() - holdStart < kHoldMs) return false;
        holding = false;
        bool rangeChanged = false;
        if (s.hasBounds && (!hasRange || s.min != min || s.max != max)) {   // bounds can follow the mode
            setRange(s.min, s.max);
            rangeChanged = true;
        }
        setIfChanged(target, hk::clampTarget(hk::targetState(s, installationMode), valid));
        double shown = hk::displayedSetpoint(s);
        if (hasRange) shown = std::min(std::max(shown, min), max);
        setIfChanged(setpoint, float(shown));
        return rangeChanged;
    }

    static void setIfChanged(SpanCharacteristic* c, float value) {
        if (std::fabs(c->getVal<float>() - value) > 0.01f) c->setVal(value);
    }
    static void setIfChanged(SpanCharacteristic* c, int value) {
        if (c->getVal() != value) c->setVal(value);
    }
};

struct ZoneBattery : Service::BatteryService {
    SpanCharacteristic* level;
    SpanCharacteristic* low;

    ZoneBattery() {
        level = new Characteristic::BatteryLevel(100);
        new Characteristic::ChargingState(2);   // not rechargeable
        low = new Characteristic::StatusLowBattery(0);
    }

    void apply(int battery) {
        if (battery < 0) return;
        battery = std::min(battery, 100);
        if (level->getVal() != battery) level->setVal(battery);
        const int isLow = battery < 20;
        if (low->getVal() != isLow) low->setVal(isLow);
    }
};

struct ZoneAccessory {
    ZoneThermostat* thermostat;
    ZoneBattery* battery;   // null for a thermostat without battery
};
std::map<int, ZoneAccessory> accessories;   // by Zone::key(); aid = 1 + key (aid 1 = bridge)

void addZone(const CachedZone& c, const std::vector<int>& modes) {
    const auto& z = c.zone;
    const std::string name = airzone::displayName(z.name, z.zoneID);
    const std::string serial = "zone-" + std::to_string(z.systemID) + "-" + std::to_string(z.zoneID);
    new SpanAccessory(1 + z.key());
    new Service::AccessoryInformation();
    new Characteristic::Identify();
    new Characteristic::Name(name.c_str());   // HomeSpan copies the strings
    new Characteristic::Manufacturer("Airzone");
    new Characteristic::Model("Zone via Cleem Bridge");
    new Characteristic::SerialNumber(serial.c_str());
    new Characteristic::FirmwareRevision(CLEEM_BRIDGE_VERSION);
    ZoneAccessory a;
    a.thermostat = new ZoneThermostat(z.key(), c, modes);
    a.battery = c.hasBattery ? new ZoneBattery() : nullptr;
    accessories[z.key()] = a;
}

void saveCache() {
    String text;
    for (const auto& [key, c] : cache)
        text += String(c.zone.systemID) + "|" + c.zone.zoneID + "|" + c.zone.name.c_str() + "|" + c.min + "|" + c.max +
                "|" + (c.hasBounds ? 1 : 0) + "|" + (c.hasBattery ? 1 : 0) + "\n";
    String modes;
    for (int m : cachedModes) modes += String(m) + ",";
    Preferences p;
    p.begin("cleem", false);
    p.putString("zones", text);
    p.putString("modes", modes);
    p.end();
}

void loadCache() {
    Preferences p;
    p.begin("cleem", true);
    const String text = p.getString("zones", "");
    const String modeText = p.getString("modes", "");
    p.end();
    int start = 0;
    while (start < int(text.length())) {
        int end = text.indexOf('\n', start);
        if (end < 0) end = text.length();
        const String line = text.substring(start, end);
        start = end + 1;
        String f[7];
        int from = 0;
        for (int i = 0; i < 7; ++i) {
            const int bar = line.indexOf('|', from);
            f[i] = bar < 0 ? line.substring(from) : line.substring(from, bar);
            from = bar < 0 ? line.length() : bar + 1;
        }
        CachedZone c;
        c.zone.systemID = f[0].toInt();
        c.zone.zoneID = f[1].toInt();
        c.zone.name = f[2].c_str();
        c.min = f[3].toFloat();
        c.max = f[4].toFloat();
        c.hasBounds = f[5] == "1";
        c.hasBattery = f[6] != "0";
        if (c.zone.zoneID > 0) cache[c.zone.key()] = c;
    }
    for (int from = 0; from < int(modeText.length());) {
        const int comma = modeText.indexOf(',', from);
        if (comma < 0) break;
        cachedModes.push_back(modeText.substring(from, comma).toInt());
        from = comma + 1;
    }
}

/// The controller topology is authoritative: adds new zones (even with no state read, with what
/// is known), removes those that are gone. Never removes a zone for a missing state.
void syncZoneList(const Snapshot& snap) {
    bool changed = false;
    if (!snap.modes.empty()) cachedModes = snap.modes;
    std::map<int, CachedZone> next;
    for (const auto& z : snap.zones) {
        CachedZone c = cache.count(z.key()) ? cache[z.key()] : CachedZone{};
        c.zone = z;
        auto it = snap.states.find(z.key());
        if (it != snap.states.end()) {
            if (it->second.hasBounds) {
                c.min = it->second.min;
                c.max = it->second.max;
                c.hasBounds = true;
            }
            c.hasBattery = it->second.battery >= 0;
        }
        next[z.key()] = c;
        if (!accessories.count(z.key())) {
            addZone(c, cachedModes);
            changed = true;
        }
    }
    for (auto it = accessories.begin(); it != accessories.end();) {
        if (next.count(it->first)) {
            ++it;
            continue;
        }
        homeSpan.deleteAccessory(1 + it->first);
        it = accessories.erase(it);
        changed = true;
    }
    cache = next;
    saveCache();
    if (changed) homeSpan.updateDatabase();
}

/// Copies each zone's state into Home; republishes the database if a setpoint range changed.
void applyStates(const Snapshot& snap) {
    bool rangeChanged = false;
    for (auto& [key, a] : accessories) {
        auto it = snap.states.find(key);
        if (it == snap.states.end()) continue;
        if (a.thermostat->apply(it->second, snap.installationMode)) {
            rangeChanged = true;
            auto c = cache.find(key);
            if (c != cache.end()) {
                c->second.min = it->second.min;
                c->second.max = it->second.max;
                c->second.hasBounds = true;
            }
        }
        if (a.battery) a.battery->apply(it->second.battery);
    }
    if (rangeChanged) {
        saveCache();
        homeSpan.updateDatabase();
    }
}

// --- Pairing ---------------------------------------------------------------------------------

uint32_t randomWord() { return esp_random(); }

/// Pairing code and QR code identifier, unique to each stick. Returns true if the code is
/// new: it is saved only once HomeSpan has taken it (see setup).
bool loadPairing() {
    Preferences p;
    p.begin("cleem", false);
    setupCode = p.getString("code", "").c_str();
    setupID = p.getString("qrid", "").c_str();
    if (setupID.size() != 4) {
        static const char* alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
        setupID.clear();
        for (int i = 0; i < 4; ++i) setupID += alphabet[esp_random() % 32];
        p.putString("qrid", setupID.c_str());
    }
    p.end();
    if (hk::allowedSetupCode(setupCode)) return false;
    setupCode = hk::makeSetupCode(randomWord);
    return true;
}

void saveSetupCode() {
    Preferences p;
    p.begin("cleem", false);
    p.putString("code", setupCode.c_str());
    p.end();
}

bool paired() { return hsStatus == HS_PAIRED || hsStatus == HS_CONNECTED; }

// --- Screen ----------------------------------------------------------------------------------

std::string shownKey;
uint32_t wokeAt = 0;
bool screenOn = true;

void show(const std::string& key, const std::function<void()>& draw) {
    if (key == shownKey) return;
    shownKey = key;
    draw();
}

void wakeScreen() {
    wokeAt = millis();
    if (!screenOn) {
        screenOn = true;
        screen::backlight(true);
    }
}

void updateScreen(const Snapshot& snap) {
    const uint32_t now = millis();
    if (snap.released && now - snap.releasedAt < RELEASE_BLE_MS) {
        const int left = int((RELEASE_BLE_MS - (now - snap.releasedAt)) / 60000) + 1;
        show("released" + std::to_string(left), [&] {
            screen::message("Bluetooth free", "Cleem app can connect", std::to_string(left) + " min left");
        });
        return;
    }
    if (hsStatus == HS_WIFI_CONNECTING || hsStatus == HS_INITIAL_SETUP) {
        show("wifi", [] { screen::message("Wi-Fi", "Connecting...", "Wrong network? Hold 10 s"); });
        return;
    }
    if (!snap.ready) {
        if (snap.link == Link::notFound)
            show("notfound", [] { screen::message("Controller", "Not found", "Press button to search again"); });
        else if (snap.link == Link::connecting)
            show("connecting", [&] { screen::message("Controller", "Connecting...", snap.controller); });
        else
            show("searching", [] { screen::message("Controller", "Searching...", "Bluetooth AZ8CB..."); });
        return;
    }
    if (!paired()) {
        wakeScreen();   // the QR code stays on screen until Home is paired
        show("pair", [] {
            const std::string payload = hk::setupPayload(atoi(setupCode.c_str()), setupID, kCategoryBridge);
            screen::qr(payload, "Apple Home", hk::formatSetupCode(setupCode), "Scan in Home app");
        });
        return;
    }
    // Paired: zones cycle, then the screen turns off.
    if (screenOn && now - wokeAt > SCREEN_TIMEOUT_MS) {
        screenOn = false;
        screen::backlight(false);
    }
    if (!screenOn || snap.zones.empty()) return;
    const auto& z = snap.zones[(now / 4000) % snap.zones.size()];
    auto it = snap.states.find(z.key());
    if (it == snap.states.end()) return;
    const auto& s = it->second;
    const bool online = snap.link == Link::connected;
    char key[64];
    snprintf(key, sizeof key, "zone%d-%.1f-%.1f-%d-%d", z.key(), s.ambient, s.setpoint, s.on, online);
    show(key, [&] {
        screen::zone(airzone::displayName(z.name, z.zoneID), float(s.ambient), float(s.setpoint), s.on,
                     online ? "Apple Home - connected" : "Controller offline");
    });
}

// --- Button ----------------------------------------------------------------------------------

bool pressed = false;
uint32_t pressedAt = 0;

void factoryReset() {
    screen::backlight(true);
    screen::message("Reset", "Erasing everything...");
    delay(1000);
    homeSpan.processSerialCommand("E");   // erases all NVS (Wi-Fi, pairing, controller, code) and restarts
}

void checkButton() {
    const bool down = digitalRead(PIN_BUTTON) == LOW;
    const uint32_t now = millis();
    if (down && !pressed) {
        pressed = true;
        pressedAt = now;
    }
    if (down && pressed && now - pressedAt > HOLD_RESET_MS) factoryReset();
    if (!down && pressed) {
        pressed = false;
        const uint32_t held = now - pressedAt;
        wakeScreen();
        shownKey.clear();
        if (held >= HOLD_RELEASE_MS) sendCommand(Command::release, 0);
        else if (shared.get().link == Link::notFound) sendCommand(Command::search, 0);   // short press
    }
}

}  // namespace

void setup() {
    Serial.begin(115200);
    pinMode(PIN_BUTTON, INPUT_PULLUP);
    screen::begin();
    commands = xQueueCreate(8, sizeof(Command));

    const bool newCode = loadPairing();
    homeSpan.setLogLevel(1);
    homeSpan.setQRID(setupID.c_str());
    homeSpan.setSketchVersion(CLEEM_BRIDGE_VERSION);
    homeSpan.setApFunction(runSetupPortal);
    homeSpan.enableAutoStartAP();
    homeSpan.setStatusCallback([](HS_STATUS s) { hsStatus = s; });
    homeSpan.setPortNum(HOMEKIT_PORT);     // port 80 serves the web page
    homeSpan.setHostNameSuffix("");        // cleem.local
    homeSpan.begin(Category::Bridges, "Cleem Bridge", "cleem", "Cleem Bridge");
    if (newCode) {
        homeSpan.setPairingCode(setupCode.c_str());   // SRP computation, only then is the code kept
        saveSetupCode();
    }
    webSetPairing(hk::formatSetupCode(setupCode),
                  hk::setupPayload(atoi(setupCode.c_str()), setupID, kCategoryBridge));

    new SpanAccessory(1);
    new Service::AccessoryInformation();
    new Characteristic::Identify();
    new Characteristic::Manufacturer("Cleem");
    new Characteristic::Model("Cleem Bridge");
    new Characteristic::FirmwareRevision(CLEEM_BRIDGE_VERSION);

    loadCache();
    for (const auto& [key, c] : cache) addZone(c, cachedModes);

    startBleLink();
    wokeAt = millis();
}

void loop() {
    homeSpan.poll();

    static uint32_t zonesVersion = 0, statesVersion = 0, revision = UINT32_MAX, lastApply = 0;
    static bool listSynced = false;
    static Snapshot snap;
    if (shared.revision() != revision) {
        revision = shared.revision();
        snap = shared.get();
    }
    if (snap.ready && (!listSynced || snap.zonesVersion != zonesVersion)) {
        syncZoneList(snap);
        zonesVersion = snap.zonesVersion;
        listSynced = true;
    }
    // On every re-read, and every second to resume display at the end of a Home request.
    if (snap.statesVersion != statesVersion || millis() - lastApply > 1000) {
        statesVersion = snap.statesVersion;
        lastApply = millis();
        applyStates(snap);
    }

    checkButton();
    updateScreen(snap);
    webLoop(paired());
}
