// Wi-Fi setup: "Cleem-Setup" network protected by a password shown as a QR code,
// captive page to choose the home Wi-Fi, then restart.
#pragma once

/// Blocking: never returns (restarts once the Wi-Fi is saved).
void runSetupPortal();
