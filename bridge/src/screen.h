// T-Dongle-S3 ST7735 160×80 screen (LovyanGFX): QR codes and status.
#pragma once

#include <string>

namespace screen {

void begin();
void backlight(bool on);

/// QR code on the left (80×80), up to three lines of text on the right.
void qr(const std::string& payload, const char* title, const std::string& line1, const std::string& line2 = "");
/// Message without QR code: title and two lines.
void message(const char* title, const std::string& line1, const std::string& line2 = "");
/// One zone: name, temperature, setpoint and state.
void zone(const std::string& name, float ambient, float setpoint, bool on, const char* footer);

}  // namespace screen
