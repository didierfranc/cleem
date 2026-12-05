// BLE protocol of the Airzone CE8 controller, ported from AirzoneKit (app/Sources/AirzoneKit).
// See docs/protocol.md. No Arduino dependency: tested on the Mac with `pio test -e native`.
//
// Rules (CLAUDE.md): only the info / get_topology_info / get reads and the validated writes
// (setpoint, on/off, mode) are built here. Never sys_*, reset, unlock, etc.
#pragma once

#include <cstdint>
#include <string>
#include <utility>
#include <vector>

namespace airzone {

// --- Transport -------------------------------------------------------------------------------

constexpr const char* kServiceUUID = "0000aabb-0000-1000-8000-00805f9b34fb";
constexpr const char* kCharUUID = "0000c300-0000-1000-8000-00805f9b34fb";
constexpr const char* kNamePrefix = "AZ8CB";       // name advertised by the CE8
constexpr const char* kNext = "{\"next\": {} }";   // written as is (never multipart) to get the rest of a response
constexpr size_t kMultipartChunk = 0x1DF;          // BLE_MULTIPART_DATA_SIZE_DEFAULT
constexpr uint32_t kAfterWriteMs = 150;            // wait after a write
constexpr uint32_t kPollMs = 90;                   // SLEEP_TIME_BETWEEN_REQUEST
constexpr uint32_t kTimeoutMs = 20000;
constexpr uint32_t kTopologyTimeoutMs = 100000;

std::string base64(const std::string& in);

/// writeMultipart (ble_version ≥ 3): base64 split into chunks, each wrapped in {"rx":1,"s":n,"f":0|1,"d":"…"}.
std::vector<std::string> multipart(const std::string& command, size_t chunk = kMultipartChunk);
std::vector<std::string> frames(const std::string& command, int bleVersion);

/// Removes the control characters (< 0x20) the controller sometimes slips into names.
std::string stripControl(const std::string& text);

/// Result of parsing the accumulated text: complete, incomplete (ask for more) or invalid.
enum class Completeness { complete, incomplete, invalid };
Completeness completeness(const std::string& text);

/// Assembles a response packet by packet, like BLEManager.exchange in Cleem: ignores empty reads,
/// the echo of the last write and a re-read packet; asks for more ({"next": {} }) until the JSON
/// is complete (ble_version > 0).
class Collector {
  public:
    enum class Step { wait, next, done, notSupported };

    Collector(std::string lastWritten, int bleVersion) : lastWritten_(std::move(lastWritten)), bleVersion_(bleVersion) {}

    /// One read of the C300 characteristic. `next`: write kNext then read again; `wait`: read again after 90 ms.
    Step feed(const uint8_t* data, size_t length);
    const std::string& response() const { return accumulated_; }
    int packets() const { return packets_; }

  private:
    std::string lastWritten_, previous_, accumulated_;
    int bleVersion_;
    int packets_ = 0;
};

// --- Requests (byte for byte like the Airzone app 4.28.2) ------------------------------------

std::string infoRequest();       // sent raw: its response gives ble_version
std::string topologyRequest();
std::string zoneStateRequest(int systemID, int zoneID);   // the 10 parameters Cleem reads

/// Equivalent of JS String(number) for a half-degree setpoint: 18 → "18", 18.5 → "18.5".
std::string setpointText(double celsius);
/// True if the setpoint is a whole half degree within the bounds read; false otherwise.
bool validSetpoint(double celsius, double min, double max);

std::string setpointWrite(int systemID, int zoneID, double celsius);
std::string powerWrite(int systemID, int zoneID, bool on);
std::string modeWrite(int systemID, int zoneID, int mode);

// --- Responses -------------------------------------------------------------------------------

struct Zone {
    int systemID = 1;
    int zoneID = 0;
    std::string name;   // controller name ("ZONA 01")
    /// Unique ID in the installation (several systems can have a zone 1).
    int key() const { return systemID * 100 + zoneID; }
};

enum Mode : int { stop = 0, fan = 3, heat = 5, dry = 6, emergencyHeat = 7, cool = 9 };

struct ZoneState {
    bool valid = false;
    bool on = false;
    double setpoint = 0, ambient = 0;
    bool hasAmbient = false;             // null if the thermostat stops responding (battery, radio)
    double min = 0, max = 0;             // setpoint bounds (sys_tempmin/maxconsigna)
    bool hasBounds = false;
    int mode = -1;                       // zona_modooper_modo
    std::vector<int> modes;              // zona_modos: only the master zone fills it in
    int battery = -1, coverage = -1;
};

int bleVersion(const std::string& infoJSON);                // 0 if missing
std::vector<Zone> parseTopology(const std::string& json);  // az_zone zones, sorted by zoneid
ZoneState parseZoneState(const std::string& json);

/// "ZONA 01" → "Zona 01" (like localizedCapitalized in Cleem).
std::string displayName(const std::string& controllerName, int zoneID);

}  // namespace airzone
