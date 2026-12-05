// The stick's web page on the local network (http://cleem.local): the same interface as the Cleem app,
// Expert Mode included. Open on the local network, no password; writes go through
// the same checks as the app (see lib/airzone/expert.h and ble_link.cpp).
#pragma once

#include <string>

/// Apple Home pairing code, shown on the page until the stick is paired.
void webSetPairing(const std::string& code, const std::string& payload);
/// Call from loop(): starts the server once Wi-Fi is connected, then handles requests.
void webLoop(bool paired);
