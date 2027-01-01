# PT7MS Bridge

A menu bar app for the macOS shack: it connects your logging programs with
[RUMlogNG](https://dl2rum.de/rumsoft/RUMLog.html) and mirrors your QSOs to
the cloud logbooks — automatically, in real time, while you are on the air.

Work a station, log it in your favorite program, and the Bridge does the
rest: it picks up every QSO the moment it is logged, keeps a duplicate
memory so nothing goes in twice, and routes each contact where it belongs
— into RUMlogNG as your master logbook, and on to the cloud logbooks you
enable. Edits and deletions ride along: fix a callsign or drop a busted
QSO in your logger, and the cloud logbooks follow.

RUMlogNG stays the single source of truth. The Bridge never touches its
files directly, and only uploads a QSO when a broadcast from your logger
proves it is really in the log. If RUMlogNG is not running, your QSOs
simply wait — nothing is lost, nothing is sent twice. Optionally, the
Bridge can start RUMlogNG automatically whenever it is down (Settings →
Startup, off by default).

![The Bridge routing page: the RX sources on the left, RUMlogNG as the
hub in the center, the cloud logbooks on the right — the edges are
colored by health.](docs/design/routing-screenshot.png)

## How it fits together

- **fldigi** — the Bridge watches fldigi's ADIF log file
  (`~/.fldigi/temp/log.adif`), checks new QSOs against its duplicate
  memory and imports them into RUMlogNG. Digital-mode contacts land in
  the master log without touching fldigi.
- **N1MM UDP (port 12060)** — RUMlogNG broadcasts every logged, edited
  or deleted QSO in N1MM style; the Bridge picks up the broadcast and
  mirrors it to the cloud logbooks you enable. The broadcast is the
  proof: what your log says is what gets uploaded.
- **UDP In (port 2333)** — a second listener for any logger that can
  send ADIF over UDP (WSJT-X, VarAC, …). Three modes, switchable any
  time without a restart:
  - **Observe** — everything your logger sends goes to the bridge log;
    nothing is forwarded. Ideal to see what a logger actually puts on
    the wire.
  - **RUMlogNG Ingest** — new QSOs are imported into RUMlogNG; from
    there they reach the cloud logbooks through the normal broadcast.
  - **Routing** — new QSOs go straight to the enabled cloud logbooks;
    RUMlogNG is not involved.
- **File In** — pick an ADIF file and put its QSOs to work:
  - **Compare** — for your RUMlogNG ADIF export: the Bridge checks
    every QSO in the file against the selected cloud logbooks and shows
    what is already there and what is missing. Missing QSOs are only
    imported after you confirm — nothing is sent without your OK.
  - **RUMlogNG Ingest** — for logs from other programs: the file's QSOs
    are imported into RUMlogNG; duplicates are skipped. From there they
    travel on like any contact you logged yourself — RUMlogNG
    broadcasts them and the Bridge mirrors them to your cloud
    logbooks. Do not want an old log uploaded? Switch the cloud
    logbooks off before the import — your QSOs wait as pending and
    nothing goes up twice: the duplicate memory catches every echo.

## RUMlogNG setup

The Bridge only listens — it never polls. Point RUMlogNG's UDP broadcast
at it (**RUMlogNG → Settings → UDP**):

- **"contact info N1MM"** → `127.0.0.1`, port **12060** — the standard
  RUMlogNG → Bridge path: every logged, edited or deleted QSO is
  broadcast as N1MM contact info; the Bridge's N1MM UDP listener
  mirrors it to your enabled cloud logbooks.
- **"contact info ADIF"** → `127.0.0.1`, port **2333** — optional, for
  other loggers (WSJT-X, VarAC, …): their QSOs arrive as an ADIF
  envelope; the Bridge's UDP In listener observes, ingests or routes
  them, depending on the mode you picked.

Without the N1MM line the Bridge receives nothing from RUMlogNG — set
it once and forget it.

**"no STATION_CALLSIGN" in the bridge log?** RUMlogNG does not know
your callsign yet. Enter it under **RUMlogNG → Preferences → General →
My callsign** and restart RUMlogNG — new broadcasts then carry the
field, which the Bridge uses to pick the qrz.com key and the Clublog
log per QSO.

## Cloud logbooks

- [qrz.com](https://www.qrz.com) Logbook API — insert, edit and delete
  mirroring, API key per callsign
- [Clublog](https://clublog.org) REST API — insert, edit and delete
  mirroring, Bearer token

## Also included

- **Credentials in the macOS Keychain only** — never in files
- **Start at login** (opt-in) — registered via SMAppService
- **Upgrade guards** — detects and offers to remove the retired
  AutoImport LaunchAgents; gates cloud uploads while QSO Upload Utility
  (the RUMlogNG companion uploader) is running, so nothing goes up twice
- **Menu bar UI** — channel status, pending queue, bridge log; the
  routing page shows the whole flow at a glance: who feeds the log,
  where QSOs go, what is waiting
- **Global hotkey ⌃⌥B** — opens the Bridge window from any app
  (toggle in Settings; switch it off if another tool owns the combo)
- **Raw archive** (opt-in per channel) — saves incoming data exactly as
  it arrived, for troubleshooting

## Requirements

- macOS 13 or later
- [RUMlogNG](https://dl2rum.de/rumsoft/RUMLog.html) — the Bridge imports
  into it; Apple Events permission is requested on first use
- [fldigi](https://www.w1hkj.org)

## Install

1. Download the latest DMG:
   [github.com/atremar/pt7ms-log-bridge/releases/latest](https://github.com/atremar/pt7ms-log-bridge/releases/latest)
2. Double-click the downloaded `.dmg` file.
3. Drag **PT7MS Bridge** onto the `Applications` folder in the window
   that opens.
4. Eject the DMG (drag its icon to the Eject area) — the downloaded
   file can be deleted.
5. Start **PT7MS Bridge** from Launchpad or `/Applications`.

- macOS may ask whether to open an app "downloaded from the
  internet" — click **Open**. Builds are signed with Developer ID
  and notarized with Apple.
- The Bridge has no Dock icon: it lives in the **menu bar**. Click
  its icon there for status and settings.
- On first import the app asks for permission to control RUMlogNG —
  click **OK**. The menu bar shows the permission state at any time.
- Updates: turn on **Automatically check for updates** in the
  Bridge's settings and it will let you know when a new version is
  out (about once a day, GitHub only — the check stays off until
  you allow it).

To remove the Bridge: quit it from the menu bar, then drag it from
`/Applications` to the Trash.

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
and tokens live in the macOS Keychain. QSOs and log data are treated as
public — the bridge log and the raw archive contain them unredacted.
The app is deliberately **not** sandboxed (it needs file-system events
and Apple Events) — see the design doc for the reasoning.

## Support

If the Bridge makes Mac shack life easier, a [GitHub
Sponsorship](https://github.com/sponsors/atremar) is appreciated — one-time
or monthly, no strings attached. The app stays free and fully featured.

## License

[MIT](LICENSE)
