#include "expert.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <map>
#include <set>

#include "airzone.h"

namespace airzone {

// --- Reads -----------------------------------------------------------------------------------

std::string readRequest(const std::string& label) {
    if (label == "info") return infoRequest();
    if (label == "get_extrainfo") return "{\"cmd\":\"get_extrainfo\"}";
    if (label == "get_topology_info") return topologyRequest();
    if (label == "getservices") return "{\"cmd\":\"getservices\"}";
    if (label == "get_ws_state") return "{\"cmd\":\"get_ws_state\"}";
    if (label == "info_ws_sched") return "{\"info_ws_sched\": {}}";
    return "";
}

uint32_t readTimeoutMs(const std::string& label) {
    return label == "get_topology_info" ? kTopologyTimeoutMs : kTimeoutMs;
}

std::string cleanName(const std::string& s) {
    std::string out;
    for (unsigned char c : s)
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_') out += char(c);
    return out;
}

std::string paramListRequest(int systemID, int zoneID, const std::string& deviceType, const std::string& type) {
    if (type != "advanced" && type != "sched") return "";
    const std::string t = cleanName(deviceType);
    if (t.empty()) return "";
    return "{\"getparams\": { \"systemid\":" + std::to_string(systemID) + ", \"device_type\":\"" + t +
           "\", \"zoneid\":" + std::to_string(zoneID) + ", \"type\": \"" + type + "\"} }";
}

std::string paramValuesRequest(int systemID, int zoneID, const std::string& deviceType,
                               const std::vector<std::string>& params) {
    if (params.empty() || params.size() > kMaxParamsPerRequest) return "";
    const std::string t = cleanName(deviceType);
    if (t.empty()) return "";
    std::string list = "[";
    for (size_t i = 0; i < params.size(); ++i) {
        const std::string name = cleanName(params[i]);
        if (name.empty()) return "";
        if (i) list += ",";
        list += "\"" + name + "\"";
    }
    list += "]";
    return "{\"get\": {\"systemid\": " + std::to_string(systemID) + ", \"zoneid\": " + std::to_string(zoneID) +
           ", \"device_type\": \"" + t + "\", \"params\": " + list + "} }";
}

// --- Schedules ---------------------------------------------------------------------------------

static bool fail(std::string* error, const char* field) {
    if (error) *error = field;
    return false;
}

bool validSchedule(const Schedule& s, std::string* error) {
    if (s.number < 0 || s.number >= kMaxSchedules) return fail(error, "schedule_number");
    if (s.zones.empty()) return fail(error, "zones");
    std::set<std::pair<int, int>> seen;
    for (const auto& z : s.zones) {
        if (z.zoneID < 1 || z.zoneID > 99 || z.systemID < 0 || z.systemID > 99) return fail(error, "zones");
        if (!seen.insert({z.systemID, z.zoneID}).second) return fail(error, "zones");
    }
    if (s.days.empty()) return fail(error, "days");
    for (int d : s.days)
        if (d < 0 || d > 6) return fail(error, "days");
    if (s.hour < 0 || s.hour > 23 || s.minutes < 0 || s.minutes > 59) return fail(error, "time");
    // Printable ASCII name, no double quote or backslash (inserted into the JSON as is).
    if (s.name.empty() || s.name.size() > 24) return fail(error, "name");
    for (unsigned char c : s.name)
        if (c < 0x20 || c > 0x7E || c == '"' || c == '\\') return fail(error, "name");
    if (s.hasSetpoint) {
        if (!std::isfinite(s.setpoint) || s.setpoint < 10 || s.setpoint > 35 ||
            std::round(s.setpoint * 2) != s.setpoint * 2)
            return fail(error, "setpoint");
    }
    if (s.mode != -1 && s.mode != heat && s.mode != cool && s.mode != dry && s.mode != fan) return fail(error, "mode");
    return true;
}

/// JSON string like JSONSerialization: "/" is escaped as "\/".
static std::string jsonString(const std::string& s) {
    std::string out = "\"";
    for (char c : s) {
        if (c == '/') out += "\\/";
        else out += c;
    }
    return out + "\"";
}

static std::string intList(const std::vector<int>& values) {
    std::string out = "[";
    for (size_t i = 0; i < values.size(); ++i) out += (i ? "," : "") + std::to_string(values[i]);
    return out + "]";
}

std::string scheduleWrite(const Schedule& s) {
    if (!validSchedule(s)) return "";
    std::vector<int> days(s.days);
    std::sort(days.begin(), days.end());
    days.erase(std::unique(days.begin(), days.end()), days.end());

    std::map<int, std::vector<int>> bySystem;
    for (const auto& z : s.zones) bySystem[z.systemID].push_back(z.zoneID);
    std::string zones = "[";
    bool first = true;
    for (auto& [system, numbers] : bySystem) {
        std::sort(numbers.begin(), numbers.end());
        zones += std::string(first ? "" : ",") + "{\"systemid\":" + std::to_string(system) +
                 ",\"zone_numbers\":" + intList(numbers) + "}";
        first = false;
    }
    zones += "]";

    // Keys sorted at every level, like .sortedKeys.
    std::string exec = "{";
    if (s.mode != -1) exec += "\"zona_modooper_modo\":" + std::to_string(s.mode) + ",";
    exec += std::string("\"zona_modooper_on\":") + (s.power ? "1" : "0");
    if (s.hasSetpoint) exec += ",\"zona_tempconsigna_tempconsigna\":\"" + setpointText(s.setpoint) + "\"";
    exec += "}";

    const std::string conf = "{\"days\":" + intList(days) + ",\"exec\":" + exec + ",\"hour\":" + std::to_string(s.hour) +
                             ",\"minutes\":" + std::to_string(s.minutes) + "}";
    return "{\"mod_ws_sched\":{\"sched\":{\"conf\":" + conf + ",\"name\":" + jsonString(s.name) +
           ",\"prog_enabled\":" + (s.enabled ? "true" : "false") + ",\"schedule_number\":" + std::to_string(s.number) +
           ",\"type\":\"week\",\"zones\":" + zones + "}}}";
}

std::string scheduleDelete(int number) {
    if (number < 0 || number >= kMaxSchedules) return "";
    return "{\"del_ws_sched\":{\"sched\":{\"schedule_number\":" + std::to_string(number) + "}}}";
}

// --- Clock -----------------------------------------------------------------------------------

/// Days since 1970 → year, month, day (proleptic Gregorian calendar, H. Hinnant).
static void civil(int64_t days, int& y, int& m, int& d) {
    days += 719468;
    const int64_t era = (days >= 0 ? days : days - 146096) / 146097;
    const int64_t doe = days - era * 146097;
    const int64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    const int64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    const int64_t mp = (5 * doy + 2) / 153;
    d = int(doy - (153 * mp + 2) / 5 + 1);
    m = int(mp < 10 ? mp + 3 : mp - 9);
    y = int(yoe + era * 400 + (m <= 2 ? 1 : 0));
}

std::string isoTime(int64_t epochMs, int offsetMinutes) {
    const int64_t local = epochMs + int64_t(offsetMinutes) * 60000;
    const int64_t ms = ((local % 1000) + 1000) % 1000;
    const int64_t seconds = (local - ms) / 1000;
    int64_t days = seconds / 86400;
    int64_t rest = seconds % 86400;
    if (rest < 0) {
        rest += 86400;
        days -= 1;
    }
    int y, m, d;
    civil(days, y, m, d);
    char buf[48];
    snprintf(buf, sizeof buf, "%04d-%02d-%02dT%02d:%02d:%02d.%03d", y, m, d, int(rest / 3600), int(rest / 60 % 60),
             int(rest % 60), int(ms));
    std::string out = buf;
    if (offsetMinutes == 0) return out + "Z";
    const int a = std::abs(offsetMinutes);
    snprintf(buf, sizeof buf, "%c%02d:%02d", offsetMinutes < 0 ? '-' : '+', a / 60, a % 60);
    return out + buf;
}

std::string localTimeWrite(int64_t epochMs, int offsetMinutes) {
    // 2024-01-01 … 2100-01-01, real offsets from -12:00 to +14:00.
    if (epochMs < 1704067200000LL || epochMs > 4102444800000LL) return "";
    if (offsetMinutes < -720 || offsetMinutes > 840) return "";
    return "{\"set_local_time\":{\"utc_time\":\"" + isoTime(epochMs, 0) + "\",\"utc_offset\":" +
           std::to_string(offsetMinutes) + ",\"local_time\":\"" + isoTime(epochMs, offsetMinutes) + "\"}}";
}

}  // namespace airzone
