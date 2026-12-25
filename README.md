# PT7MS Bridge

A macOS menu bar app that connects your logging programs with
[RUMlogNG](https://dl2rum.de/rumsoft/RUMLog.html) and mirrors your QSOs
to the cloud logbooks — automatically, in real time, while you operate.

The Bridge listens to UDP broadcasts from your logging programs
(N1MM-style XML or ADIF — both work), checks each QSO against its own
duplicate memory and routes it where it belongs: into RUMlogNG, the
master logbook, or straight to the cloud logbooks you enable. QSOs made
in fldigi arrive the same way — the Bridge watches fldigi's ADIF log
file and imports new QSOs into RUMlogNG.

RUMlogNG stays the single source of truth: the Bridge never starts it,
never writes its files directly, and only touches a QSO when a broadcast
proves it is in the logbook.

## How it fits together

- **fldigi** — the Bridge watches fldigi's ADIF log file, deduplicates
  new QSOs and imports them into RUMlogNG.
- **N1MM UDP (port 12060)** — RUMlogNG broadcasts every logged, edited
  or deleted QSO N1MM-style; the Bridge mirrors it to the cloud
  logbooks you enable.
- **UDP In (port 2333)** — a second listener for any logger that
  broadcasts ADIF (WSJT-X, VarAC, …). Three modes, switchable any time:
  - **Observe** — everything goes to the bridge log; nothing is
    forwarded. Use it to see what a logger sends.
  - **RUMlog Ingest** — new QSOs are imported into RUMlogNG; from there
    they reach the cloud logbooks.
  - **Routing** — new QSOs go straight to the enabled cloud logbooks;
    RUMlogNG is not involved.

## Cloud logbooks (opt-in per target)

- [qrz.com](https://www.qrz.com) Logbook API — insert, edit and delete
  mirroring, API key per callsign
- [Club Log](https://clublog.org) REST API — insert, edit and delete
  mirroring, Bearer token

## Also included

- **Credentials in the macOS Keychain only** — never in files
- **Start at login** (opt-in) — registered via SMAppService
- **Upgrade guards** — detects and offers to remove the retired
  AutoImport LaunchAgents; gates cloud uploads while QSO Upload Utility
  (the RUMlogNG companion uploader) is running
- **Menu bar UI** — channel status, pending queue, bridge log
- **Raw archive** (opt-in per channel) — saves incoming data exactly as
  it arrived, for troubleshooting

## Requirements

- macOS 13 or later
- [RUMlogNG](https://dl2rum.de/rumsoft/RUMLog.html) — the Bridge imports
  into it; Apple Events permission is requested on first use
- [fldigi](https://www.w1hkj.org) (optional, for the file watcher)

## Install

Download the latest DMG from
[Releases](https://github.com/atremar/pt7ms-log-bridge/releases), open it
and drag **PT7MS Bridge** to `/Applications`. Builds are signed with
Developer ID and notarized with Apple.

On first import the app asks macOS for permission to control RUMlogNG;
the menu bar shows the permission state at any time.

## Build from source

```sh
# requires xcodegen (brew install xcodegen)
xcodegen generate --spec PT7MSBridge/project.yml
xcodebuild -project PT7MSBridge/PT7MSBridge.xcodeproj -scheme PT7MSBridge build

# tests
xcodebuild -project PT7MSBridge/PT7MSBridge.xcodeproj -scheme PT7MSBridge test
```

## Design

Architecture, decisions and protocol notes:
[docs/design-doc.md](docs/design-doc.md)

## Privacy

No telemetry. Cloud uploads are strictly opt-in per target; API keys
and tokens live in the macOS Keychain. The app is deliberately **not
sandboxed** (it needs file-system events and Apple Events) — see the
design doc for the reasoning.

## License

[MIT](LICENSE)
