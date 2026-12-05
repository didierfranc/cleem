// Cleem Bridge: settings for the LILYGO T-Dongle-S3 stick.
#pragma once

#define CLEEM_BRIDGE_VERSION "0.1.0"

// Pinout (Xinyuan-LilyGO/T-Dongle-S3 repository, factory_screen example).
#define PIN_TFT_MOSI 3
#define PIN_TFT_SCLK 5
#define PIN_TFT_CS 4
#define PIN_TFT_DC 2
#define PIN_TFT_RST 1
#define PIN_TFT_BL 38   // backlight, active low
#define PIN_BUTTON 0    // BOOT button, active low

// Setup network created on first power-up.
#define SETUP_AP_SSID "Cleem-Setup"

// Intervals.
#define ZONE_REFRESH_MS 60000UL        // zone re-read (like the Cleem app)
#define SCREEN_TIMEOUT_MS 60000UL      // screen off once paired
#define RELEASE_BLE_MS (5 * 60000UL)   // "release Bluetooth" for the Cleem app
#define SEARCH_ATTEMPTS 3              // controller searches before waiting for "Search again"
#define HOLD_RELEASE_MS 3000UL         // long press: release Bluetooth
#define HOLD_RESET_MS 10000UL          // very long press: reset everything

// Local network: web page on port 80 (http://cleem.local), HomeKit on another port.
#define HOMEKIT_PORT 1201
