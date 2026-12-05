// State shared between the Bluetooth task (ble_link) and the main loop (HomeKit, screen).
// Zones are identified by Zone::key() (systemid × 100 + zoneid).
#pragma once

#include <Arduino.h>

#include <atomic>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#include "airzone.h"

enum class Link { starting, searching, notFound, connecting, connected, released };

struct Snapshot {
    Link link = Link::starting;
    std::string controller;                     // Bluetooth name (AZ8CB…)
    int rssi = 0;
    std::vector<airzone::Zone> zones;           // topology, sorted by zoneid
    std::map<int, airzone::ZoneState> states;   // by Zone::key()
    int installationMode = -1;                  // master zone mode
    std::vector<int> modes;                     // zona_modos of the master zone
    int masterKey = 0;
    uint32_t zonesVersion = 0;                  // changes when the zone list changes
    uint32_t statesVersion = 0;                 // changes on every re-read
    bool ready = false;                         // topology read from the controller
    bool released = false;                      // Bluetooth left free for the Cleem app
    uint32_t releasedAt = 0;
    // Details for the web page (Expert Mode › Overview)
    std::string address;                        // controller Bluetooth address
    int bleVersion = 0;
    int mtu = 0;
    uint32_t connectedAt = 0;                   // millis()
    uint32_t lastRead = 0;                      // millis() of the last zone re-read
    std::string busy;                           // request in progress ("set setpoint z2"…), empty otherwise
    std::map<int, std::string> progress;        // per zone: "Sending…"
    uint32_t timeSetAt = 0;                     // millis() of the last successful set_local_time
    int64_t timeSetEpochMs = 0;                 // time sent then
};

/// Request from Home, the web page or the button, run by the Bluetooth task.
struct Command {
    enum Kind : uint8_t {
        setpoint,   // value: setpoint in °C
        target,     // value: HomeKit state (0 off, 1 heat, 2 cool)
        release,
        power,      // value: 0 or 1
        mode,       // value: installation Airzone mode (master zone)
        refresh,    // re-read all zones
        job,        // web page jobs (jobs.h)
        search,     // restart the controller search (web page, button)
    } kind;
    int zoneKey;
    float value;
};

class Shared {
  public:
    Snapshot get() {
        std::lock_guard<std::mutex> lock(mutex_);
        return data_;
    }
    template <typename F> void update(F&& change) {
        std::lock_guard<std::mutex> lock(mutex_);
        change(data_);
        revision_++;
    }
    /// Changes on every update: the main loop copies the state only when it has moved.
    uint32_t revision() const { return revision_; }

  private:
    std::mutex mutex_;
    Snapshot data_;
    std::atomic<uint32_t> revision_{0};
};

extern Shared shared;
extern QueueHandle_t commands;          // Command queue, read by the Bluetooth task
extern std::atomic<bool> portalActive;  // Wi-Fi setup in progress: Bluetooth waits

inline bool sendCommand(Command::Kind kind, int zoneKey, float value = 0) {
    Command c{kind, zoneKey, value};
    return xQueueSend(commands, &c, 0) == pdTRUE;
}
