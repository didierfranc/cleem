// Mapping between an Airzone zone state and a HomeKit thermostat, plus the setup code and the
// QR code payload. Pure functions, tested on the Mac.
#pragma once

#include <cstdint>
#include <string>
#include <vector>

#include "airzone.h"

namespace hk {

// TargetHeatingCoolingState / CurrentHeatingCoolingState (HAP); "Auto" (3) is not offered.
enum State : int { off = 0, heat = 1, cool = 2 };

/// What the thermostat shows: off if the zone is off, otherwise the installation mode.
/// Fan and dry have no HomeKit equivalent: they show as "Cool", and picking "Cool" then switches
/// the installation to cooling.
int targetState(const airzone::ZoneState& zone, int installationMode);

/// Actually heating or cooling? Estimated from the temperature and the setpoint.
int currentState(const airzone::ZoneState& zone, int installationMode);

/// States offered in Home, from zona_modos read on the master zone (all if unknown).
/// `targetState` is clamped to this list by `clampTarget`.
std::vector<int> validTargets(const std::vector<int>& modes);

int clampTarget(int target, const std::vector<int>& valid);

/// Writes to make when Home requests `target` for a zone.
struct Plan {
    bool ok = true;           // false: request impossible (mode unavailable)
    bool setMode = false;     // write zona_modooper_modo on the master zone
    int mode = 0;
    bool setPower = false;    // write zona_modooper_on on the zone
    bool powerOn = false;
};
Plan planTarget(int target, const airzone::ZoneState& zone, int installationMode, const std::vector<int>& modes);

/// Setpoint shown in Home: clamped to the advertised range (the controller accepts values below it).
double displayedSetpoint(const airzone::ZoneState& zone);

// --- Pairing ---------------------------------------------------------------------------------

/// 8-digit codes rejected by HomeKit: all identical digits, 12345678, 87654321.
bool allowedSetupCode(const std::string& code);
/// Setup code drawn from `random` (called until an accepted code comes up).
std::string makeSetupCode(uint32_t (*random)());
/// "12345678" → "123-45-678"
std::string formatSetupCode(const std::string& code);
/// Apple Home QR code payload (X-HM://…), like HapQR in HomeSpan. `category` 2 = bridge.
std::string setupPayload(uint32_t setupCode, const std::string& setupID, uint8_t category);

}  // namespace hk
