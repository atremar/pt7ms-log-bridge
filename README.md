# PT7MS Bridge

A macOS menu bar app that bridges digital-mode logging into
[RUMlogNG](https://rumlogng.swiss) and mirrors confirmed QSOs to cloud
logbooks.

PT7MS Bridge watches fldigi's ADIF log file, deduplicates new QSOs and
imports them into RUMlogNG via AppleScript. It also listens to
RUMlogNG's N1MM-compatible UDP broadcast — the proof that a QSO made it
into the master logbook — and fans those QSOs out to the cloud logbooks
you enable.

## Features

- **fldigi watcher** — watches `log.adif`, parses and dedupes, imports
  new QSOs into RUMlogNG (`SaveAdif`)
- **UDP listener** — N1MM-compatible `<contactinfo>` broadcast from
  RUMlogNG (add/edit/delete) as the fan-out trigger
- **Cloud fan-out** (opt-in per target):
  - [qrz.com](https://www.qrz.com) Logbook API — insert, edit and delete
    mirroring, API key per callsign
  - [Club Log](https://clublog.org) REST API — insert, edit and delete
    mirroring, Bearer token
- **Credentials in the macOS Keychain only** — never in files
- **Start at login** (opt-in) — registered via SMAppService
- **Upgrade guards** — detects and offers to remove the retired
  AutoImport LaunchAgents; gates cloud uploads while QSO Upload Utility
  (the RUMlogNG companion uploader) is running
- **Menu bar UI** — channel status, pending queue, bridge log

RUMlogNG stays the single source of truth: the bridge never starts it,
never writes its files directly, and only uploads what the broadcast
proves is in the logbook.

## Requirements

- macOS 13 or later
- [RUMlogNG](https://rumlogng.swiss) — the bridge imports into it;
  Apple Events permission is requested on first use
- [fldigi](https://fldigi.sourceforge.io) (optional, for the file watcher)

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
