// Expert Mode and schedule requests, ported byte for byte from AirzoneKit (Commands.swift,
// Schedules.swift). Every payload is built here from validated values: the web page never sends
// raw JSON to the controller.
#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace airzone {

// --- Reads (AirzoneRequest) -------------------------------------------------------------------

/// Simple read by label: info, get_extrainfo, get_topology_info, getservices, get_ws_state,
/// info_ws_sched. Empty string if the label is not in the list.
std::string readRequest(const std::string& label);
/// Response timeout: 100 s for the topology, 20 s otherwise.
uint32_t readTimeoutMs(const std::string& label);

/// Keeps ASCII letters, digits and "_" (Self.clean).
std::string cleanName(const std::string& s);

constexpr size_t kMaxParamsPerRequest = 10;   // ITEMS_FOR_FRAGMENT

/// getparams: `type` "advanced" or "sched". Empty string if rejected.
std::string paramListRequest(int systemID, int zoneID, const std::string& deviceType, const std::string& type);
/// get: 1 to 10 parameter names. Empty string if rejected.
std::string paramValuesRequest(int systemID, int zoneID, const std::string& deviceType,
                               const std::vector<std::string>& params);

// --- Schedules (mod_ws_sched / del_ws_sched) ----------------------------------------------------

constexpr int kMaxSchedules = 24;

struct ScheduleZone {
    int systemID = 1;
    int zoneID = 0;
};

struct Schedule {
    int number = 0;
    std::string name;
    bool enabled = true;
    std::vector<ScheduleZone> zones;
    std::vector<int> days;   // 0 = Monday … 6 = Sunday
    int hour = 0, minutes = 0;
    bool power = true;
    bool hasSetpoint = false;
    double setpoint = 0;     // 10–35 °C, in half degrees
    int mode = -1;           // -1: unchanged; otherwise heat, cool, dry or fan
};

/// Same rules as ScheduleWrite. `error` receives the rejected field.
bool validSchedule(const Schedule& s, std::string* error = nullptr);
/// `{"mod_ws_sched":{"sched":…}}` with sorted keys (JSONSerialization .sortedKeys). Empty if rejected.
std::string scheduleWrite(const Schedule& s);
/// `{"del_ws_sched":{"sched":{"schedule_number":N}}}`. Empty if rejected.
std::string scheduleDelete(int number);

// --- Clock (set_local_time) ---------------------------------------------------------------------

/// ISO 8601 with milliseconds, `Z` if the offset is zero, otherwise `±HH:MM` (moment.js).
std::string isoTime(int64_t epochMs, int offsetMinutes);
/// Like LocalTimeWrite: time of the requesting device, UTC offset in minutes (daylight saving included).
/// Empty if the date or the offset is implausible.
std::string localTimeWrite(int64_t epochMs, int offsetMinutes);

}  // namespace airzone
