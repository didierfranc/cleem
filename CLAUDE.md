# Cleem (airzone-ble)

Local Bluetooth control of Airzone CE8 / Easyzone QAI BLE controllers.
Protocol (decoded and verified): docs/protocol.md. Contributor rules: CONTRIBUTING.md.
Universal app (macOS, iOS, iPadOS): app/Cleem.xcodeproj; Mac without Xcode: `app/build-app.sh`.
Apple Home bridge (LILYGO T-Dongle-S3, ESP32-S3): bridge/ (PlatformIO, HomeSpan + NimBLE).
Demo mode, no controller needed: `open -n build/Cleem.app --args -demo` (or `CLEEM_DEMO=1`).
Log: ~/Library/Logs/Cleem/journal.log (macOS), Documents/Logs (iOS).

## Hard rules
- These apply to the bridge too: its protocol (bridge/lib/airzone) must match AirzoneKit byte for byte.
- Only send requests from `AirzoneRequest` (app/Sources/AirzoneKit/Commands.swift), plus the validated writes
  (setpoint, power, mode, schedules, and `set_local_time` from Expert Mode › Overview, on demand only).
  No new write command without the maintainer's explicit approval, a format confirmed by capture, and a test that
  restores the initial state.
- Never `reset`, `reset_network`, `connect`, `disconnect`, `detect_system`, `scan`; never write `sys_*`.
- No PIN is needed: never send `unlock`.
- Captures, APKs and extractions stay out of the repository. No personal data (device names, team IDs, MACs) in commits.

## Commands
- `cd app && swift test` · `app/build-app.sh`
- `cd bridge && pio test -e native` · `pio run -e t-dongle-s3 [-t upload]`
- Bridge web page without the stick: `python3 bridge/tools/mock_bridge.py` → http://localhost:8080
- Signing: app/Config/Signing.local.xcconfig (gitignored), from Signing.local.xcconfig.example.
