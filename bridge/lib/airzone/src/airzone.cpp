#include "airzone.h"

#include <ArduinoJson.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>

namespace airzone {

// --- Transport -------------------------------------------------------------------------------

std::string base64(const std::string& in) {
    static const char* table = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    std::string out;
    out.reserve((in.size() + 2) / 3 * 4);
    size_t i = 0;
    while (i + 2 < in.size()) {
        uint32_t n = (uint8_t(in[i]) << 16) | (uint8_t(in[i + 1]) << 8) | uint8_t(in[i + 2]);
        out += table[(n >> 18) & 63];
        out += table[(n >> 12) & 63];
        out += table[(n >> 6) & 63];
        out += table[n & 63];
        i += 3;
    }
    if (i + 1 == in.size()) {
        uint32_t n = uint8_t(in[i]) << 16;
        out += table[(n >> 18) & 63];
        out += table[(n >> 12) & 63];
        out += "==";
    } else if (i + 2 == in.size()) {
        uint32_t n = (uint8_t(in[i]) << 16) | (uint8_t(in[i + 1]) << 8);
        out += table[(n >> 18) & 63];
        out += table[(n >> 12) & 63];
        out += table[(n >> 6) & 63];
        out += '=';
    }
    return out;
}

std::vector<std::string> multipart(const std::string& command, size_t chunk) {
    const std::string b64 = base64(command);
    std::vector<std::string> out;
    for (size_t start = 0, part = 0; start < b64.size(); start += chunk, ++part) {
        const bool last = start + chunk >= b64.size();
        out.push_back("{\"rx\":1,\"s\":" + std::to_string(part) + ",\"f\":" + (last ? "1" : "0") + ",\"d\":\"" +
                      b64.substr(start, chunk) + "\"}");
    }
    return out;
}

std::vector<std::string> frames(const std::string& command, int bleVersion) {
    if (bleVersion >= 3) return multipart(command);
    return {command};
}

std::string stripControl(const std::string& text) {
    std::string out;
    out.reserve(text.size());
    for (unsigned char c : text)
        if (c >= 0x20) out += char(c);
    return out;
}

Completeness completeness(const std::string& text) {
    const std::string clean = stripControl(text);
    JsonDocument doc;
    const DeserializationError err = deserializeJson(doc, clean);
    if (err == DeserializationError::IncompleteInput || err == DeserializationError::EmptyInput)
        return Completeness::incomplete;
    if (err) return Completeness::invalid;
    return doc.is<JsonObject>() ? Completeness::complete : Completeness::invalid;
}

Collector::Step Collector::feed(const uint8_t* data, size_t length) {
    if (length == 1 && data[0] == 0) return Step::notSupported;   // command not supported
    // readDeviceBuffer: at most 512 bytes, whitespace trimmed.
    std::string chunk(reinterpret_cast<const char*>(data), std::min<size_t>(length, 512));
    const auto first = chunk.find_first_not_of(" \t\r\n");
    if (first == std::string::npos) return Step::wait;
    chunk = chunk.substr(first, chunk.find_last_not_of(" \t\r\n") - first + 1);
    if (chunk == lastWritten_ || chunk == previous_) return Step::wait;   // echo or packet already received
    previous_ = chunk;
    accumulated_ += chunk;
    packets_++;
    if (completeness(accumulated_) == Completeness::complete) return Step::done;
    if (bleVersion_ == 0) {
        accumulated_.clear();
        return Step::wait;
    }
    lastWritten_ = kNext;
    return Step::next;
}

// --- Requests --------------------------------------------------------------------------------

std::string infoRequest() { return "{\"cmd\":\"info\"}"; }
std::string topologyRequest() { return "{\"cmd\": \"get_topology_info\"}"; }

std::string zoneStateRequest(int systemID, int zoneID) {
    return "{\"get\": {\"systemid\": " + std::to_string(systemID) + ", \"zoneid\": " + std::to_string(zoneID) +
           ", \"device_type\": \"az_zone\", \"params\": [\"zona_tempconsigna_tempconsigna\",\"zona_real_setpoint\","
           "\"zona_templocal_templocal\",\"zona_modooper_on\",\"zona_modooper_modo\","
           "\"sys_tempminconsigna_tempminconsigna\",\"sys_tempmaxconsigna_tempmaxconsigna\","
           "\"zona_batcob_bateria\",\"zona_batcob_cobertura\",\"zona_modos\"]} }";
}

std::string setpointText(double celsius) {
    const double half = std::round(celsius * 2) / 2;
    char buf[16];
    if (half == std::floor(half))
        snprintf(buf, sizeof buf, "%d", int(half));
    else
        snprintf(buf, sizeof buf, "%.1f", half);
    return buf;
}

bool validSetpoint(double celsius, double min, double max) {
    if (!std::isfinite(celsius) || std::round(celsius * 2) != celsius * 2) return false;
    return celsius >= min - 1e-6 && celsius <= max + 1e-6;
}

static std::string setPrefix(int systemID, int zoneID) {
    return "{\"set\": { \"systemid\":" + std::to_string(systemID) + ", \"zoneid\":" + std::to_string(zoneID) +
           ", \"device_type\":\"az_zone\", \"params\": {";
}

std::string setpointWrite(int systemID, int zoneID, double celsius) {
    return setPrefix(systemID, zoneID) + "\"zona_tempconsigna_tempconsigna\":\"" + setpointText(celsius) + "\"}} }";
}

std::string powerWrite(int systemID, int zoneID, bool on) {
    return setPrefix(systemID, zoneID) + "\"zona_modooper_on\":" + (on ? "1" : "0") + "}} }";
}

std::string modeWrite(int systemID, int zoneID, int mode) {
    return setPrefix(systemID, zoneID) + "\"zona_modooper_modo\":" + std::to_string(mode) + "}} }";
}

// --- Responses -------------------------------------------------------------------------------

static bool number(JsonVariantConst v, double& out) {
    if (v.is<const char*>()) {
        const char* s = v.as<const char*>();
        char* end = nullptr;
        out = strtod(s, &end);
        return end && end != s;
    }
    if (v.is<double>() || v.is<long>()) {
        out = v.as<double>();
        return true;
    }
    return false;
}

static int integer(JsonVariantConst v, int fallback) {
    double d;
    return number(v, d) ? int(std::lround(d)) : fallback;
}

int bleVersion(const std::string& json) {
    JsonDocument doc;
    if (deserializeJson(doc, stripControl(json))) return 0;
    return integer(doc["general"]["ble_version"], 0);
}

std::vector<Zone> parseTopology(const std::string& json) {
    std::vector<Zone> zones;
    JsonDocument doc;
    if (deserializeJson(doc, stripControl(json))) return zones;
    for (JsonVariantConst d : doc["devices"].as<JsonArrayConst>()) {
        if (std::string(d["device_type"] | "") != "az_zone") continue;
        Zone z;
        z.systemID = integer(d["systemid"], 1);
        z.zoneID = integer(d["zoneid"], integer(d["zone_number"], 0));
        z.name = d["name"] | "";
        if (z.zoneID > 0) zones.push_back(z);
    }
    std::sort(zones.begin(), zones.end(), [](const Zone& a, const Zone& b) { return a.zoneID < b.zoneID; });
    return zones;
}

ZoneState parseZoneState(const std::string& json) {
    ZoneState s;
    JsonDocument doc;
    if (deserializeJson(doc, stripControl(json))) return s;
    JsonVariantConst p = doc["info"]["params"];
    if (!p.is<JsonObjectConst>()) return s;
    double setpoint, ambient, lo, hi;
    if (!number(p["zona_tempconsigna_tempconsigna"], setpoint)) return s;
    s.valid = true;
    s.setpoint = setpoint;
    s.hasAmbient = number(p["zona_templocal_templocal"], ambient);
    s.ambient = s.hasAmbient ? ambient : 0;
    s.on = integer(p["zona_modooper_on"], 0) == 1;
    s.mode = integer(p["zona_modooper_modo"], -1);
    if (number(p["sys_tempminconsigna_tempminconsigna"], lo) && number(p["sys_tempmaxconsigna_tempmaxconsigna"], hi) &&
        hi >= lo) {
        s.min = lo;
        s.max = hi;
        s.hasBounds = true;
    }
    s.battery = integer(p["zona_batcob_bateria"], -1);
    s.coverage = integer(p["zona_batcob_cobertura"], -1);
    for (JsonVariantConst m : p["zona_modos"].as<JsonArrayConst>()) s.modes.push_back(integer(m, -1));
    return s;
}

std::string displayName(const std::string& controllerName, int zoneID) {
    if (controllerName.empty()) return "Zone " + std::to_string(zoneID);
    std::string out = controllerName;
    bool start = true;
    for (char& c : out) {
        if (std::isalpha(static_cast<unsigned char>(c))) {
            c = start ? char(std::toupper(static_cast<unsigned char>(c))) : char(std::tolower(static_cast<unsigned char>(c)));
            start = false;
        } else {
            start = c == ' ';
        }
    }
    return out;
}

}  // namespace airzone
