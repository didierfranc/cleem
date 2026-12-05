#include "homekit_map.h"

#include <algorithm>
#include <cmath>

namespace hk {

using airzone::Mode;

static bool contains(const std::vector<int>& list, int value) {
    return std::find(list.begin(), list.end(), value) != list.end();
}

static bool heating(int mode) { return mode == Mode::heat || mode == Mode::emergencyHeat; }
static bool coolingFamily(int mode) { return mode == Mode::cool || mode == Mode::dry || mode == Mode::fan; }

int targetState(const airzone::ZoneState& zone, int installationMode) {
    if (!zone.on) return off;
    if (heating(installationMode)) return heat;
    if (coolingFamily(installationMode)) return cool;
    return off;   // "stop" or unknown mode
}

int currentState(const airzone::ZoneState& zone, int installationMode) {
    if (!zone.on || !zone.hasAmbient) return off;
    if (heating(installationMode) && zone.ambient < zone.setpoint) return heat;
    if (installationMode == Mode::cool && zone.ambient > zone.setpoint) return cool;
    return off;   // setpoint reached, fan or dry
}

std::vector<int> validTargets(const std::vector<int>& modes) {
    if (modes.empty()) return {off, heat, cool};
    std::vector<int> out{off};
    if (contains(modes, Mode::heat)) out.push_back(heat);
    if (contains(modes, Mode::cool)) out.push_back(cool);
    return out;
}

int clampTarget(int target, const std::vector<int>& valid) {
    return contains(valid, target) ? target : off;
}

Plan planTarget(int target, const airzone::ZoneState& zone, int installationMode, const std::vector<int>& modes) {
    Plan p;
    if (target == off) {
        p.setPower = zone.on;
        p.powerOn = false;
        return p;
    }
    if (target == heat && !heating(installationMode)) {
        p.setMode = true;
        p.mode = Mode::heat;
    } else if (target == cool && installationMode != Mode::cool) {   // fan or dry → real cooling
        p.setMode = true;
        p.mode = Mode::cool;
    } else if (target != heat && target != cool) {
        p.ok = false;
        return p;
    }
    // The mode is only written if it is listed in zona_modos (like ZoneModeWrite in Cleem).
    if (p.setMode && !contains(modes, p.mode)) {
        p.ok = false;
        return p;
    }
    p.setPower = !zone.on;
    p.powerOn = true;
    return p;
}

double displayedSetpoint(const airzone::ZoneState& zone) {
    if (!zone.hasBounds) return zone.setpoint;
    return std::min(std::max(zone.setpoint, zone.min), zone.max);
}

// --- Pairing ---------------------------------------------------------------------------------

bool allowedSetupCode(const std::string& code) {
    if (code.size() != 8) return false;
    for (char c : code)
        if (c < '0' || c > '9') return false;
    if (code == "12345678" || code == "87654321") return false;
    return std::any_of(code.begin(), code.end(), [&](char c) { return c != code[0]; });
}

std::string makeSetupCode(uint32_t (*random)()) {
    for (;;) {
        std::string code;
        for (int i = 0; i < 8; ++i) code += char('0' + random() % 10);
        if (allowedSetupCode(code)) return code;
    }
}

std::string formatSetupCode(const std::string& code) {
    if (code.size() != 8) return code;
    return code.substr(0, 3) + "-" + code.substr(3, 2) + "-" + code.substr(5, 3);
}

std::string setupPayload(uint32_t setupCode, const std::string& setupID, uint8_t category) {
    const uint64_t ip = 2;   // HapQR::IP
    uint64_t n = (uint64_t(category) << 31) | (ip << 27) | (setupCode & 0x07FFFFFF);
    char digits[10] = {0};
    for (int i = 8; i >= 0; --i) {
        int d = int(n % 36);
        digits[i] = char(d < 10 ? '0' + d : 'A' + d - 10);
        n /= 36;
    }
    std::string id = setupID.substr(0, 4);
    id.resize(4, ' ');
    return std::string("X-HM://") + digits + id;
}

}  // namespace hk
