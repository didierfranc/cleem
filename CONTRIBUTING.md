# Contributing to Cleem

Thanks for helping! Bug reports, protocol findings and pull requests are all welcome.

## Reporting a new controller or firmware

Open an issue with:

- the controller model and the advertised Bluetooth name prefix (e.g. `AZ8CB`, never the full name);
- `wsver`, `mver` and `ble_version` from Expert mode › Overview (the `info` response);
- what works and what doesn't.

Please remove anything that identifies your installation: full device names, MAC addresses, PINs.

## Development

```bash
# App (macOS, iOS, iPadOS)
cd mac && swift test                      # AirzoneKit unit tests
app/build-app.sh && open -n build/Cleem.app --args -demo
```

Use the demo mode (`-demo` or `CLEEM_DEMO=1`) for UI work: no controller needed, nothing is sent over Bluetooth.
For iOS, copy `app/Config/Signing.local.xcconfig.example` to `Signing.local.xcconfig` and set your team. Never
commit that file.

## Protocol safety rules

These are hard rules for any change that talks to a controller:

- Only send requests that exist in `AirzoneRequest` (`app/Sources/AirzoneKit/Commands.swift`), plus the
  validated writes (zone setpoint, power, mode, schedules).
- A new write command needs its exact format confirmed (capture or official app), a test on a real controller
  that restores the initial state, and a note in [docs/protocol.md](docs/protocol.md).
- Never write `sys_*` parameters. Never send `reset`, `reset_network`, `connect`, `disconnect`, `detect_system`,
  `scan` or `set_local_time`.
- No PIN is needed for anything Cleem does: never send `unlock`, and never put a PIN in code, logs or commits.
- Bluetooth captures, APKs and decompiled sources stay out of the repository.

## Style

- Swift: SwiftUI, Swift 6 toolchain, small focused types. Protocol logic belongs in `AirzoneKit` with a test.
- UI strings in English.
