---
title: DesignDoc — PT7MS Bridge
version: '1.107'
timestamp: '2026-12-31T00:00:34-0300'
type: design-doc
created: '2026-12-12'
author: meno
project: pt7ms-log-bridge
status: active
---

# Design Doc: **PT7MS Bridge** (fldigi → RUMlogNG, auto-import)

## Summary

Ein einfacher Importpfad für macOS-HAMs: Fldigi-Logs (`~/.fldigi/temp/log.adif`)
werden von einem SwiftUI-Menübelt gelesen, lokal auf Dupes geprüft, dann über die
offizielle RUMlogNG-Scripting-Schnittstelle (`SaveAdif`) importiert. Die
Installation wird für nicht-macOS-affine Nutzer vereinfacht: DMG-Download,
einmalige Installationsbestätigung, fertig — der klassische LaunchAgent/AppleScript-Workflow entfällt.

- **App-Name:** PT7MS Bridge
- **Bundle-ID:** `com.atremar.pt7ms.bridge`
- **Repo:** `pt7ms-log-bridge` (`/Users/meno/DATA/REPO/pt7ms-log-bridge`, Projektordner
  `PT7MSBridge/`; bis 13.12.2026 `fldigi2rumlog` — Umbenennung für GitHub)
- **Naming-Constraint:** keine Verwendung der Marke „RUMlog"; Branding über
    Rufzeichen PT7MS.

## Kontext & Ziele

- Zielgruppe: macOS-HAMs, die fldigi + RUMlogNG nutzen, ohne Shell/launchd-Know-how.
- Verhalten soll identisch zum heutigen Ablauf sein, nur robuster und mit einer UI,
  die Zustand und Fehler sichtbar macht.
- macOS ≥ 13 (Ventura), arm64 + x86_64 (Universal Binary).

**Nicht-Ziele**

- Kein Multi-Instance-Support (Meno hat das, aber Zielgruppe hat Single-Instance).
- Kein App-Store-Vertrieb (nur Developer-ID + Notarization).
- Keine Manipulation von RUMlogNGs eigenem Logbestand — reine one-way-Verarbeitung,
  `SaveAdif`-Schnittstelle wird genutzt wie vorgesehen.
- Kein eigenes Internet-Backend, keine Telemetrie.

## Options compared

| Kriterium | Swift/SwiftUI-Menübelt (gewählt) | LaunchAgents optimieren (Status quo++) | Python + py2app-Bundle |
|---|---|---|---|
| Zielgruppen-Install | ✅ DMG, mit Notarization kaum Reibung | ❌ cp von Plists, osascript/Automation-Rechte, Terminal-Graffiti | ⚠️ grosser Bundle, fragile Notarization, py-Abhängigkeiten im Bundle |
| Automatischer Watch | ✅ FSEvents im App-Prozess, kein launchd | ⚠️ bleib launchd-abhängig | ✅ möglich |
| RUMlogNG-Integration | ✅ NSAppleScript, sauberer TCC-Prompt, Bundle-Identity sichtbar | ❌ TCC osascript/Grauzone, unklare Identity | ⚠️ via PyObjc-Brücke möglich, Mehraufwand |
| Dupes/Timing-Fehler behoben | ✅ eigene Persistenz | ❌ nein, Quickfix-Niveau | ✅ möglich |
| UX sichtbar | ✅ Queue/History/Wizard | ❌ nur Logs in tmp | ⚠️ machbar, wirkt weniger „natürlich" |
| Kosten | Swift-Lernkurve (Meno: 0, bewusst gewollt) | niedrig | niedrig-mittel |
| Risiko | Anlaufzeit | Legacy-Zustand bleibt | Wartung/Bundle-Grauzonen, Retina-UI |

**Trade-off:** Der Hauptpunkt ist Verteilbarkeit + saubere TCC-Integration. Bei einer
Zielgruppe mit ~0 macOS-Terminal-Komfort schlägt das alle Alternativen. Die Anlaufzeit
in Swift ist einmalig; die py2app-Route hätte laufende Bundle-Grauzonen.

## Decision

**Swift/SwiftUI Menübelt (Statusbar App)** mit NSAppleScript-Integration und
FSEvents-Watch. Begründung:

- Nur so gibt es einen sauberen einmaligen TCC-Prompt („PT7MS Bridge möchte
  RUMlogNG steuern") mit richtiger App-Identität statt osascript-Heuristiken.
- Signiert + notarisiert → Gatekeeper-Download-Bestätigung für Laien verständlich
  („Öffnen" statt „xattr -d").
- Dedupe-Persistenz + Import-Queue im App-Prozess, kein launchd-Race zwischen zwei Agents.
- LaunchAgents `com.AutoImport1/2` werden abgelöst — in-App-Erkennung und
  -Entfernung implementiert (24.12.2026, siehe Rollout).

## Design

### Komponenten

```
┌──────────────────── PT7MS Bridge.app ─────────────┐
│ AppShell (NSStatusItem, Window)                   │
│ ├─ SetupWizard (FirstRun)                         │
│ ├─ Hub: ImportEngine (Dedupe, Retry, Status)      │
│ │   ├─ RXChannel: FldigiChannel (FSEvents on     │
│ │   │   log.adif, Debounce)                       │
│ │   ├─ QSOFormatParser: AdifFormatParser          │
│ │   │   (Records → AdifRecord-Normalisat)         │
│ │   └─ TXChannel: RumlogNGIngest (NSAppleScript   │
│ │       SaveAdif)                                 │
│ ├─ Store (JSON, dedupe by hash)                   │
│ ├─ Hub: FanoutEngine (Upload-Queue, Retry/Backoff)│
│ │   ├─ RXChannel: UdpBroadcastChannel (2× UDP)     │
│ │   ├─ QSOFormatParser: N1MMContactInfoParser     │
│ │   └─ TXChannel: QrzLogbookTX + ClubLogTX        │
│ │       ├─ FanoutStore (fanout.json, State/QSO+TX)│
│ │       └─ KeychainStore (QRZ API-Key)            │
│ ├─ Hub: UdpIngestEngine (role Ingest, SaveAdif    │
│ │   → RUMlogNG, Store: udp-ingest.json)           │
│ └─ MainWindow (Sidebar: General / RX / TX / About / Quit) │
└────────────────────────────────────────────┘
```

**SetupWizard (FirstRun): zurückgestellt** (Entscheidung 15.12.2026) — Onboarding zur Apple-Event-Berechtigung läuft über awaitingPermission-Badge + System-Settings-Link (implementiert); der Wizard wird bei Bedarf später ergänzt. Basis: Review-Konsolidierung C-22 (`docs/reviews/2026-12-15-review-consolidation-GLM.md`).

Architektur-Prinzip: **Channel-Protokolle (13.12.2026 implementiert,
`Sources/Core/Channels/`):** `RXChannel` (liefert `AdifRecord`-Batches +
`ChannelState`), `TXChannel` (`send(records)`), `QSOFormatParser`
(Format → Normalisat, transport-unabhängig). Das Normalisat `AdifRecord` ist
nicht ADIF-Parser-Output, sondern ein **normalisierter QSO mit ADIF-Feld-Map**
(`rawFields`) — auch Nicht-ADIF-Formate (Cabrillo, N1MM-XML, WSJT-X UDP)
normalisieren darauf, `adifText` rendert generisch daraus. Neue Kanäle =
Protokoll implementieren + im Hub registrieren; Dedupe/Ingest/State bleiben
unangetastet. Erster Kanal: `FldigiChannel` (verhaltensidentisch zum bisherigen
fldigi-Pfad), erster TX: `RumlogNGIngest`. Stand 24.12.2026: Fan-out-Kanäle
implementiert — `QrzLogbookTX`/`ClubLogTX` als TX; die UDP-Listener sind
universell (`UdpBroadcastChannel`, 2 Instanzen — N1MM/Envelope/ADIF-Sniffing,
siehe „UDP-Listener-Rollen“) und der Ingest für UDP-Quellen läuft über
`UdpIngestEngine` (eigener Store, Rolle Ingest).

### UI-Architektur

Entscheidung vom 13.12.2026 (Vorbereitung auf Multi-Routing, WSJT-X/UDP);
Stand v1.2 nach Live-Feedback:

- **Design-Sprache „System Settings“ für Settings-Seiten und Sidebar (28.12.2026):**
  die Settings-Seiten im Hauptfenster erhalten die macOS-System-Settings-Anatomie:
  Gruppen als Section-Cards (14 pt-Ecken, subtile Füllung — dark 3,5 % weiß /
  light 2,5 % schwarz —, 0,5 pt Hairline-Border, Hairline-Divider zwischen den
  Zeilen) und Zeilen als „Titel + Subtitle links, Accessory (Toggle/Picker/
  Button) rechts“ — die bisherigen Captions unter den Controls wandern in die
  Subtitles. Bausteine in `SettingsUI.swift` (`SettingsCard`, `SettingsRow`);
  migriert werden alle `settingsSection`-Aufrufstellen (Settings, fldigi,
  N1MM UDP, UDP In, File In, qrz.com, Clublog, Status-Tab Target/Policy,
  RUMlogNG-Target). Die Sidebar bekommt Gradient-Icon-Badges (weißes SF Symbol
  auf abgerundetem Verlaufsquadrat, Farbmapping je Eintrag: Routing blau,
  Settings grau, Log slate, History orange, fldigi grün, N1MM UDP türkis,
  UDP In violett, File In indigo, RUMlogNG braun, qrz.com blau, Clublog amber,
  About weiß mit dunklem Symbol) plus abgerundetes Selection-Highlight und
  Hover-Feedback. Bewusst nicht übernommen: die Settings-Suche (12 Sidebar-
  Einträge — Overkill). Gruppen-Header bleiben wie beschlossen (27.12.2026:
  RX/TX ja, erster Block ohne). Provenienz: Design-Sprache inspiriert von
  BetterCmdTab (GPL-3.0) — Nachbau in eigenem SwiftUI-Code, keine
  Code-Übernahme.
- **Lifecycle (29.12.2026):** LSUIElement — Fensteröffnung aus dem
  Popover mit `NSApp.activate` + `openWindow`; **das rote X und ⌘Q
  beenden die Bridge nicht** — sie lebt im Menu Belt weiter
  (`applicationShouldTerminateAfterLastWindowClosed` = false,
  `.appTermination`-Command-Gruppe ersetzt). Der explizite Quit
  (Sidebar / Popover) ist der einzige Ausgang.
- **Globaler Hotkey (29.12.2026):** ⌃⌥B öffnet das Bridge-Fenster aus
  jedem Programm — Carbon `RegisterEventHotKey` + `InstallEventHandler`
  (keine Dependency; der C-Handler postet eine statische Notification,
  der Controller beobachtet sie — kein Kontext-Capture). **Feste
  Kombination, kein Recorder** (Entscheidung 29.12.2026: die
  Konfiguration reduziert sich auf den An/Aus-Toggle in Settings →
  Global Hotkey; ein Recorder wäre erst bei realen Konfliktfällen
  gerechtfertigt). Default **an** — das Feature ist der Punkt; wer
  ⌃⌥B braucht, schaltet es aus. Konflikt sichtbar:
  `eventHotKeyExistsErr` erscheint als rote Meldung in der Settings-
  Card. Fensteröffnung: der Window-Content capturiert `openWindow` in
  den Controller (die Window-Scene wird beim Launch präsentiert, ein
  geschlossenes Fenster braucht `openWindow` zur Rückkehr). Doku:
  README „Also included“ + Popover-Hint am Open-Bridge-Button.
- **Menu-Bar-Icon:** nur Farbzustand — glanceable. Gesamtzustand über
  alle Channels (22.12.2026, ersetzt die fldigi-Strecken-Sprache):
  dreifarbig wie die Popover-Dots — rot = Fehler mit Handlungsbedarf,
  grün = mind. ein Kanal aktiv und gesund (fldigi-warten
  eingeschlossen), grau = alle Kanäle aus. Record-Zähler (pending /
  Hauptfenster. **Resolver (22.12.2026):** `MenuBarSignal.resolve` =
  `max()` über die `ChannelSeverity` aller Health-Provider (inkl.
  `rumlogTarget`, der nie grün beiträgt — sonst bliebe grau unmöglich).

  | Bedingung | Icon |
  |---|---|
  | RUMlogNG nicht laufend | rot |
  | Automation-Permission fehlt (Target) | rot |
  | fldigi error (z. B. Watch-Verzeichnis fehlt) | rot |
  | UDP-Listener failed (z. B. Port-Konflikt) | rot |
  | QRZ enabled, aber Auth-Halt (kein gültiger Key) | rot |
  | clublog enabled, aber Auth-Halt (kein gültiger Token) | rot |
  | alle Kanäle disabled, RUMlog up | grau |
  | sonst — mind. ein Kanal aktiv & gesund | grün |
- **Popover (transient):** Zeilenliste je Channel (Redesign 22.12.2026, ersetzt
  die Ein-Block-Statusanzeige). Aufbau: Header-Zeile (Punkt + „PT7MS Bridge“ +
  rechts „RUMlog up/down/permission“ — health-getrieben, 30.12.2026:
  Permission-Hold = rot statt grün) — Trennstrich — je eine Zeile pro Channel mit
  Status-Kurztext und Statistik inline. Deaktivierte Channels zeigen „off“
  grau, ohne Statistik, die Zeile bleibt sichtbar. Danach „Open Bridge…“ +
  Quit. Keine History, keine Settings, keine Import-Aktionen — die leben im
  Hauptfenster (Status-Tab).
- **Channel-Health-Renderer (22.12.2026, ersetzt das Factory-Pattern):**
  `ChannelHealth.swift` definiert `ChannelID` (fldigiRX, n1mmUDP, qrzTX,
  clublogTX, rumlogTarget), `ChannelSeverity` (off < healthy < attention) und
  `ChannelHealth` (id, severity, stateText, detailText, statsText,
  statsFailedText). `ChannelRow` rendert einen `ChannelHealth`: Severity →
  Farbe (off=grau, healthy=grün, attention=rot), Statistik inline, rote
  Detailzeile nur bei attention. Die Status-Modelle liefern Provider:
  `StatusModel.channelHealth` (fldigi), `StatusModel.rumlogHealth`,
  `FanoutStatusModel.udpHealth(clublogEnabled:)`,
  `FanoutStatusModel.qrzHealth(enabled:)`,
  `FanoutStatusModel.clublogHealth(enabled:)`. Neue Channels binden nur
  einen Provider + eine Zeile im Popover-Builder an — keine kopierte
  View-Logik. **Dotsprache im Popover (dreifarbig, alle Zeilen,
  22.12.2026):** Dot = Kanal-Gesundheit, grün heißt „keiner muss etwas
  tun“; der Target-Zustand steht in der Header-Zeile.

  | Dot | Bedeutung | fldigi (Kurztext) | N1MM UDP | qrz.com | clublog |
  |---|---|---|---|---|---|
  | grün | aktiviert und funktioniert | watching · importing · RUMlog down · waiting | receiving | up | up |
  | rot | Handlungsbedarf | error | error | auth hold | auth hold |
  | grau | aus | off, ohne Statistik | off, ohne Statistik | off, ohne Statistik | off, ohne Statistik |

  Details: fldigi ist auch bei wartender Quelle (`waitingForSource`, die
  Datei entsteht mit dem ersten QSO) und bei „RUMlog down“ grün; UDP
  zeigt `receiving`, solange der Listener läuft — die frühere
  Waiting/Receiving-Nuance (22.12.2026) ist eingestellt (29.12.2026):
  ob der Logger aktuell sendet, ist nicht der Zustand der Bridge („noch
  kein Broadcast“ ist ambiguent), und die Status-Seiten verwendeten das
  Wort ohnehin bedingungslos; der Diagnose-Hinweis steht
  im UDP-Status-Tab, kein roter Fehlalarm. Auth-Halte
  der TX-Kanäle sind rot im Popover, mit Handlungstext (Entscheidung
  22.12.2026: rot unter rotem Icon ist ehrlicher als grün; zuvor nur im
  Hauptfenster). UDP-„uploaded“ aggregiert über die aktiven TX-Targets
  (qrz.com immer, clublog wenn enabled) — die Per-Target-Zähler stehen
  in den TX-Zeilen. Die Nuance trägt der State-Kurztext; Hauptfenster
  behält die Strecken-Sprache (Amber für Warten); das Icon teilt die
  Dreifarb-Sprache als Gesamtzustand über alle Channels (s.
  Menu-Bar-Icon). `rumlogTarget` ist kein Popover-Row (steht in der
  Header-Zeile) und versorgt nur den Icon-Resolver. Der Status-Tab-Dot
  im Hauptfenster folgt der Strecken-Sprache (24.12.2026 revertiert):
  rot, wenn das Ingest-Ziel down ist — RUMlogNG nicht laufend = rot
  wie in der Icon-Tabelle; amber nur fürs Warten auf die Quelle;
  30.12.2026: Permission-Hold = grün („Waiting“, siehe Permission-
  Attribution oben). Der „RUMlog up/down“-Kurztext im Header entfiel
  Der „RUMlog up/down“-Kurztext im Header entfiel
  (30.12.2026) — er war beim Permission-Hold falsch („up“) und der
  Zielzustand lebt auf der Target-Seite/im Popover-Kopf; das Watch-
  Verzeichnis sitzt als Caption inline im Header (analog zum Port bei
  N1MM UDP, 30.12.2026). State-Texte gekürzt/angegeglicht:
  „Watching fldigi log“ → „Watching“, „Disabled“ → „off“,
  Permission-Hold → „Watching“ (grün).
  `NSHostingController.sizingOptions(.preferredContentSize)` lässt den
  Popover mit der Zeilenzahl mitwachsen.
- **Hauptfenster:** `NavigationSplitView`. Sidebar als explizite Button-Zeilen
  (kein `List(selection:)` — Selection-API reagierte im Live-Test nicht zuverlässig):
  - *General*-Gruppe (Header entfallen 27.12.2026 — Routing ist nicht
    General; *General* heißt jetzt *Settings*; die Kanal-Tabs sind
    aufgelöst — die UDP-In-Seite zeigt Status, den Mode-Inhalt und
    Settings in einem Scroll) → vier Punkte: *Routing* (Default-Selection
    beim Fensteröffnen — Beschreibung unten), *Settings* (Startup:
    SMAppService-Autostart-Toggle, implementiert 24.12.2026 — launchd
    ist die einzige Wahrheit, kein settings.json-Feld; Approval-Hinweis
    + Installationsort-Warnung; Legacy-Agent-Eintrag bei Fund, siehe
    Rollout; Diagnostics: Bridge-Log-Pfad, UTC-Toggle) und
    *Log* (Live-Log-Tail, `BridgeLogTailView`, volle Fensterhöhe,
    Pfad-Caption — der eine Log-Ort, 23.12.2026 aus den
    TX-Status-Tabs konsolidiert; das Log ist ein Monitor, keine
    Setting, deshalb eigener Punkt unter Settings).
  - *History* → die Hub-History (27.12.2026, aus den Kanalseiten
    konsolidiert): der Fan-out-Store als eine Tabelle — die
    N1MM-Broadcasts, das UDP-In-Routing, die File-In-Importe; die
    Spalten Date/Time, Call, Band·Mode, Format, Channel, qrz, Clublog +
    Retry failed / Reset all… (die Buttons wanderten mit; die
    Channel-Spalte zeigt den Empfangsweg — N1MM UDP / UDP In / File In —
    das Format allein ist mehrdeutig). Die
    N1MM-UDP-Seite zeigt Status + Settings direkt (die Tabs sind
    aufgelöst); das UDP-In-Routing verweist auf die Sidebar.
  - *Routing* → erster Punkt in der Sidebar (24.12.2026; zuvor eigene
    Sidebar-Section, 23.12.2026 implementiert):
    die volle Strecke als Z-Fluss-Diagramm — die UDP-Listener links
    (fldigi, UDP In, N1MM UDP — alle Eingänge zur Bridge), RUMlogNG
    als SSOT-Hub Mitte (Dual-Rolle: TX-Ziel des Ingest, Quelle des
    Broadcasts), TX-Ziele rechts: fldigi ─▶ RUMlogNG; UDP In ─▶
    RUMlogNG (Ingest) bzw. ─▶ Clouds (Routing); RUMlogNG ─▶
    (UDP-Broadcast) ─▶ N1MM UDP ─▶ qrz.com/clublog. Kante = Dreisprache: grau, wenn
    ein Endpunkt off ist; sonst schlimmste Endpunkt-Severity
    (`ingestEdgeSeverity`/`broadcastEdgeSeverity`/
    `fanoutEdgeSeverity`, gespeist aus den ChannelHealth-Providern —
    eine Farb-Mapping-Stelle via `ChannelSeverity.dotColor`). Die
    Ingest-Kanten sind zusätzlich rot beim Permission-Hold
    (30.12.2026 — die Route ist blockiert, obwohl beide Endpunkte
    laufen). Der
    RUMlogNG-Knoten spiegelt die Target-Health (`rumlogHealth`): up
    grün, down/permission rot — Statetext identisch zum Popover-Kopf
    (30.12.2026; vorher nur up/down über `rumlogRunning`, der
    Permission-Hold zeigte fälschlich „up“). Visualisierung first —
    konfigurierbare Routings erst bei realem Bedarf, keine Änderung
    an der Pipeline. Offen für die geplanten Kanäle (23.12.2026
    geklärt): weitere RX-Quellen links (ADIF-Rückimport, Cabrillo,
    WSJT-X), weitere TX-Ziele rechts (hamqth & Co, ADIF/Cabrillo-
    Export); der ADIF-Abgleich wäre ein zweiter Kanal unter dem Hub
    (statischer Broadcast-Ersatz parallel zu N1MM UDP). Die
    Knoten-Positionen sind heute statisch — sobald eine Seite mehr
    als ~3 Knoten hat, werden sie spaltenbasiert berechnet
    ((i+0.5)/n) statt fix gesetzt.
  - *RX* → „fldigi“ (Status immer sichtbar — kompakt, nur Live-Daten;
    die statischen Target/Policy-Karten wanderten 30.12.2026 auf die
    Target-RUMlogNG-Seite (Dedupe statt Doppel-Auslage im
    immer-sichtbaren Statusblock); UI-Text-Fix: Retry-Angabe 60 s →
    15 s — die 26.12.2026-Änderung war nie ins UI-Text übernommen —,
    darunter zwei Tabs: *History* (Default) und *Settings*
    (Source/Archive/Import); 25.12.2026; History mit „Clear history…“ —
    Entries raus, Dedupe bleibt — und „Reset all…“ — Voll-Reset:
    Dedupe-Memory + komplette History, Bestätigungsdialog mit
    Re-Import-Warnung, Inhalt in log.adif wird neu importiert),
    „N1MM UDP“ (Status immer sichtbar —
    Listener-Health, Queue-Counters —, darunter zwei Tabs: *History*
    (Default) mit dem Upload-State pro QSO und *Settings*;
    „Reset all…“ = kompletter Reset inkl. Dedupe-Memory — ein
    Re-Broadcast führt den QSO neu zu) und „UDP In“ (gleiches Muster:
    *Status* immer sichtbar — Listener-Health, Port, Zähler, je nach
    Rolle der Ingest-Block (Counters, TCC-Badge, „Send pending now“)
    oder der Observation-Hinweis —, darunter zwei Tabs: *History*
    (Default; je Mode eine eigene Tabelle: Ingest — die udp-ingest-
    Einträge mit Call, Date/Time, **Format** (das gesniffte Drahtformat:
    N1MM / Envelope / ADIF) und Status, Header mit „Reset all…“
    (Entries + Dedupe-Memory); Routing — die Fan-out-Tabelle
    wiederverwendet (geteilter Store); Beobachtung — die Datagramm-Liste
    (Zeit, Größe, Format, Call bzw. Counts — in-memory, Tail 50;
    26.12.2026))
    und *Settings* mit Mode-Picker (Beobachtung/Ingest/Routing,
    wirksam ohne Neustart), Listener-Toggle, Port und Raw-Archive;
    und „File In“ (**eine Seite ohne Tabs, 26.12.2026** — Status, Mode-
    Picker und Logbuch-Auswahl und Ergebnisse untereinander): Status
    (Mode, Datei, Record-Count, die Check-Zähler bzw. die Ingest-Zähler,
    der File-Picker („Import ADIF file…“) oben rechts neben dem Mode-
    Headline, der Start-Button), Settings (Mode-Picker Compare/RUMlogNG
    Ingest; im Compare-Mode die Logbuch-Auswahl — Toggle je TX-Provider,
    effektiv nur wenn global aktiviert UND hier ausgewählt; Club Log
    ausgegraut mit Hinweis, bis der Query-Endpoint existiert) und die
    Ergebnis-Liste (eine Liste: die Check-Zeilen, deren Dots von
    Check-Ergebnissen in Live-Sendezustände morphen, sobald der
    bestätigte Import läuft).
    Drei-Schritt-Flow (26.12.2026, der Upload-Picker ist entfallen —
    Dry Run ist obligatorisch): das Parsen erkennt nur — der Status
    meldet „N QSOs detected“ und der Start-Button („Check logbooks for
    missing QSOs“) löst den Lauf aus; das Datei-Wählen allein importiert
    nichts. 1. Der Check läuft immer zuerst (Read-only, kein Upload,
    keine Dedupe-Writes). 2. Der Report landet in der Ergebnis-Liste.
    3. Bei fehlenden QSOs bietet der Report den Import-Button („Import N
    missing QSO(s)“) — sichtbar, solange der Report steht und der Import
    noch nicht lief; der Klick startet den Delta-Import (nur die QSOs,
    die dem Ziel nachweislich fehlen). Der auto-präsente
    Bestätigungsdialog (26.12. vormittags) kam nur 1x, war bei
    Fokusverlust leer und hing nicht am Report — durch den Button
    ersetzt. Die Records
    bleiben geladen, bis eine neue Datei gewählt wird; ein wiederholter
    Start ist ungefährlich (die Dedupe-Ebenen überspringen Bekanntes).
    Disabled-Targets werden auf der Seite benannt.
    **File-In-Watchfolder (Entscheidung 29.12.2026, Backlog):** zusätzlich
    zum Datei-Picker watcht File In einen Inbox-Ordner
    (`~/Documents/PT7MSbridge/file-in-inbox/`, neben Log/Archive) — neue
    `.adif`-Dateien laufen automatisch durch denselben Flow wie eine
    Picker-Auswahl (Parse → „N QSOs detected“ → rolleabhängig
    Compare-Check bzw. Ingest; die Rolle folgt dem Mode-Picker).
    Opt-in-Toggle auf der File-In-Seite, Default aus — ein stiller
    Ingest von hineingeworfenen Dateien darf nicht überraschen.
    Verarbeitete Dateien wandern nach `file-in-inbox/processed/`
    (keine Re-Processing-Schleife, die Ablage ist der Nachweis).
    Motivation: autonome Test-Ausführung durch den Agent
    (`docs/test-cases.md` — der NSOpenPanel-Eingang ist der einzige
    nicht fernsteuerbare Schritt) plus praktischer Zweitnutzen
    (ADIF-Datei in den Ordner werfen = verarbeitet).
  - *TX* → „RUMlogNG“ (State-Kopfzeile direkt auf der Seite — Muster der
    anderen Kanalseiten, 30.12.2026; Health-getriebener Statetext
    „RUMlog up“/„RUMlog down“/„RUMlog permission“ — identisch zum
    Popover-Kopf, 30.12.2026;
    Cards Settings (Autostart-Toggle + TCC-Permission-Status) **oben**,
    Target (nur Identity) **darunter** — 30.12.2026 aus der
    Settings-Seite hierher, die Card „RUMlogNG“ entfiel dort; die
    Policy-Karte entfiel vollständig — ihre Zeilen lebten 1:1 auch auf
    dieser Seite), „qrz.com“ und
    „clublog“ je eine Seite ohne Tabs (keine History-Tabelle, die sie
    verdiente — 23.12.2026): Status oben als Kopfzeilen-Block direkt
    (Dot, Zähler, Beschreibung — 30.12.2026 ohne Card-Chrome, an die
    anderen Kanalseiten angeglichen), Settings darunter (opt-in-Toggle,
    Key-/Token-Feld → Keychain) —
    Troubleshooting in einem Scroll (Halt-Status direkt über dem
    Credential-Feld). Die Bridge-Log-Anzeige (`BridgeLogTailView`,
    Auto-Scroll) lebt einmalig als eigener Sidebar-Punkt
    (General → Log).
  - *About* → Detail-View im Fenster (kein Standard-Popup): Version (Bundle),
    Autor, GitHub-Link (derzeit Dummy).
  - *Quit* → beendet die App.
- **Settings-Scene (⌘,) entfallen** — General lebt in der Sidebar (Hygiene: kein
  zweiter Ort für dieselben Settings).
- Lifecycle: LSUIElement — Fensteröffnung aus dem Popover mit
  `NSApp.activate(ignoringOtherApps: true)`, sonst erscheint das Fenster hinter
  der aktiven App.

### Datenfluss

1. **FldigiChannel (RX):** FSEvents-Callback auf den konfigurierten fldigi-Log-Pfad
   (`AppSettings.fldigiLogPath`, Default `~/.fldigi/temp/log.adif`). Pfadwechsel
   im Settings-UI re-armt den Watcher live (`settingsChanged` → Store-Rebuild +
   Re-Arm + sofortiger Poll); fehlerhafte Pfade führen zu sichtbarem Error-Status.
   **Channel-Schalter `fldigiEnabled` (Default an, 22.12.2026):** „Aus ist Aus“ —
   die ganze Strecke (Watch, Import, Retry) steht still, pendente Records bleiben
   unangetastet liegen, der manuelle Retrigger ist blockiert; nichts geht
   verloren. Wieder an: Watch resumed, Permission-Probe erneut, pendente
   Records werden binnen 15 s nachgeholt (26.12.2026, vorher 60 s — der
   Retry-Tick ist eine billige Probe). Status „Disabled“ (Popover-Zeile
   „off“ grau ohne Statistik; Menübelt-Icon grau, rot wenn RUMlogNG
   nicht läuft).
2. **Parser:** Bei Ereignis nicht sofort parsen, sondern mit Debounce (500ms–2s)
   Dateiende prüfen: Datei muss in Ruhe sein (mtime stabilization), um Partial-Records
   zu vermeiden. Letzter Record ohne `<EOR>` wird verworfen und beim nächsten Watch nachgeholt.
3. **Dedupe:** Hash aus Callsign+Datum+Bande+Mode (analog RUMlog „No Dupes"-Kriterien
   time, band, mode + Callsign). Store hält zuletzt gesehene Hashes persistiert.
4. **RumlogNGIngest (TX):** NSAppleScript `tell application "RUMlogNG" SaveAdif <text>` —
   nur neue Records. **Wichtig:** RUMlogNG muss laufen; App prüft via
   `NSRunningApplication` und zeigt im Menübelt-Zustand „RUMlogNG nicht gestartet".
5. **Cleanup:** Nach erfolgreichem Import wird der Batch archiviert und — Einstellung
   `clearSourceAfterImport` (Default an, Entscheidung 13.12.2026) — die Source-Datei
   `~/.fldigi/temp/log.adif` **geleert** (löschen + sofort als leere Datei neu anlegen;
   ursprünglich nur gelöscht, aber dann blieb der Status dauerhaft „waiting for
   source“ — mit Leeren bleibt er „watching“/grün). Frisches Inode schließt das
   NUL-Loch-Risiko eines Writers mit non-append-fd aus; fldigi appendet den nächsten
   QSO-Record normal. Die temp-Datei ist fldigis Handoff-Export für externe Programme,
   das Logbook (`logbook.adif`) bleibt unangetastet. Guards gegen Datenverlust:
   Leeren nur bei vollständig erfolgreichem Import, leerem Dateiende (kein
   Teil-Record) und Inhalts-Identität — die Datei muss beim Leeren noch exakt
   den gelesenen und geparsten Text enthalten (C-10, Review 15.12.2026; ersetzt
   den mtime-Vergleich, dessen nachträgliches Stat das Read-Fenster nicht
   beschreibt). Bekanntes Restfenster: ein Schreiben exakt zwischen dem
   identifizierenden Zweit-Read und dem Entfernen (Mikrosekunden, nie vollständig
   schließbar) — ein dort verlorener Record ist aus fldigis `logbook.adif`
   Bei Fehlern bleibt die Datei stehen, Records pending. Das Dedupe-Gedächtnis liegt unabhängig im Store
   (store.json `{knownKeys, entries}`), History-Löschen berührt es nicht — nur der explizite
   „Reset all…“ (History-Tab, Entscheidung 16.12.2026) löscht zusätzlich das Dedupe-Gedächtnis
   (Re-Import-Risiko im Dialog benannt); der App-gestoppte Reset inkl. Archiv bleibt im
   Dev-Skript `scripts/reset-state.sh`.
7. **Fan-out (seit 14.12.2026):** `UdpBroadcastChannel` (universell —
   N1MM/Envelope/ADIF-Sniffing; seit Phase 2, 24.12.2026, NWListener, Port
   konfigurierbar, Default 12060) empfängt N1MM-ContactInfo-Broadcasts;
   `FanoutEngine` dedupliziert pro Strecke (`fanout.json`) und übergibt neue
   Records dem aktivierten `QrzLogbookTX`: strikt sequenziell, ein
   HTTP-INSERT pro QSO, Pacing ~1 QSO/s, Timeout 15 s, identifizierbarer
   User-Agent (QRZ-Pflicht). Key-Auswahl pro Record anhand
   `STATION_CALLSIGN` (Rufzeichen-Wechsel im sendenden Logger = anderes
   Logbook = anderer Key); fehlender Call/Key hält die Queue (siehe
   Credentials). Fehlerklassen: RESULT=AUTH bzw. 401/403 →
   Queue-Halt bis zur nächsten Settings-Änderung; HTTP 429 (+Retry-After),
   Netz-/Timeout-Fehler, 5xx → Record bleibt pending, Retry-Timer mit
   Backoff (60 s Start, ×2 bis 15 min, Reset bei Erfolg); FAIL mit
   „Internal Error“ im REASON (serverseitig, Live-Repro 26.12.2026:
   „Unable to add QSO to database“) → ebenfalls pending + Backoff
   (28.12.2026 — der Clublog-500-Stance nachempfunden: ein
   Server-Internfehler ist kein Datenurteil); unbekannter
   FAIL → failed. Kein `OPTION=REPLACE` (würde bestätigte QSOs
   überschreiben). Der Broadcast-Beweis (QSO steht im sendenden Logger)
   ist zugleich der Upload-Trigger. **Hub (22.12.2026):** `FanoutEngine`
   legt bei Empfang Upload-States für beide Targets an
   (`txTargets = ["qrz", "clublog"]`) und offeriert pendente Records je
   Target nur bei enabled + ohne Auth-Halt (Gate mit Dedupe-Logzeile);
   `scheduleRetry` offeriert beide. Enable von clublog backfillt fehlende
   States via `FanoutStore.ensureTargets` — die komplette Bridge-History
   wird pending („Clear history…“ leert sie wieder). Seit 24.12.2026
   beobachtet ein zweiter UDP-Eingang (ADIF-Broadcast, Port 2333) das
   RUMlogNG-ADIF-Format — bewusst OHNE Anbindung an Dedupe/Offers
   (Beobachtungsphase, siehe Zielbild „UDP In“); die Routing-
   Entscheidung ist getroffen (Zielbild „UDP-Listener-Rollen“), die
   Implementierung (Phase 2) steht aus.
8. **Edit/Delete-Mirroring (Phase 2b, live bestätigt 14.12.2026):**
   RUMlogNGs Edit-Protokoll ist ein Paar von Datagrammen: ein
   `<contactdelete>` mit den ALTEN Kontaktdaten plus nested
   `<contactreplace>YES</contactreplace>`-Hinweis, dann ein
   `<contactreplace>`-Datagramm mit den NEUEN Kontaktdaten in flacher
   Struktur (Elementnamen wie `<contactinfo>`, kein `oldcall`/
   `oldtimestamp`, QSO-Timestamp unverändert). Das N1MM+-Standardformat
   (nested `<contactinfo>` + `oldcall`/`oldtimestamp`) wird ebenfalls
   geparst; ein nacktes `<contactreplace>YES</contactreplace>` ist ein
   inertes Announcement. Flow: die Deletion geht mit 2 s Debounce an den
   TX-Kanal, das eintreffende Replacement cancelt sie und matcht die
   bekannte Entry (N1MM-GUID zuerst, sonst Call+QSO-Datum+Time) →
   pending → QRZ INSERT ersetzt in place (live: „replaced an existing
   record“). Rufzeichen-Änderung: kein Match → DELETE + NEW (= REPLACE,
   bewusste Entscheidung). Delete-Match (Revision 15.12.2026, Abend):
   RUMlogNG sendet im `<contactdelete>` keine N1MM-GUID (Live-Befund; die
   kurzlebige strikte GUID-Only-Policy aus WP-5/C-01 (b) blockte alle
   realen Deletes) — Match daher wie beim Edit: GUID zuerst, sonst
   Call+QSO-Datum+Time exakt; ohne Store-Treffer wird ignoriert (die
   Bridge löscht nur QSOs, die sie selbst gesehen hat). Echter Delete:
   FETCH (CALL/BETWEEN/
   TYPE:ADIF) → clientseitiger Match (Call prefix-frei, Zeit ±90 s) →
   `DELETE LOGIDS` (transient). FETCH-Paging statt Truncation-Guard
   (C-06 gelöst, 23.12.2026, live bestätigt — Grundpfag: 1 kurze
   Seite, Match per logid, DELETE): FETCH läuft mit AFTERLOGID-Paging
   (QRZ-Doku: MAX 250 pro Seite, Cursor = höchste LOGID + 1, bis zur
   kurzen Seite) — die Sicht ist nachweislich vollständig, „kein
   Match“ ist eine verifizierte Abwesenheit. Rest-Check (Defensiv):
   Server-`COUNT` > gesammelte Records → Sicht doch unvollständig
   (Paging-Cap 20 Seiten oder COUNT-Mismatch) → `deleteFailed`, Store
   behält `uploaded` — keine Erfolgsmeldung ohne Nachweis. QRZ-Besonderheiten
   (Live-Befunde): das FETCH-ADIF ist HTML-escaped (`&lt;call:6&gt;…`) und frisst als Wert
   den Rest des Response-Bodys; QRZ speichert `F/HB9HID` als `HB9HID`.
   „None found“ beim DELETE = idempotenter Erfolg. FETCH-Quirk
   (live 26.12.2026): ein Filter ohne Treffer antwortet
   `RESULT=FAIL&COUNT=0` ohne Reason — leere Sicht, kein Fehler
   (Dry-Run: alles missing; Delete: idempotenter Erfolg); jeder
   andere FAIL bleibt Fehler mit Roh-Sample im Log.
- **UX-Entscheidungen (26.12.2026, aus dem Qualifikationslauf):**
  1. **TCC-Permission-Status in Settings → RUMlogNG** — eine geteilte
     Probe auf dem StatusModel (Launch + 5-s-Raster solange missing,
     self-healing; nur bei laufender RUMlogNG — die `name`-Probe ist
     nur gegen ein laufendes Ziel TCC-gegate). Die drei
     Kanal-Badges/-Buttons (fldigi, UDP-In-Ingest, File-In-Ingest)
     sind entfallen; die Engine-States (`awaitingPermission`) bleiben
     als Failure-Klassifikation. (30.12.2026: der Permission-Status zog
     mit der Autostart-Option auf die Kanalseite „Target: RUMlogNG“ —
     die Settings-Seite verlor die Card „RUMlogNG“.)
  2. **Backfill-Bestätigung beim Target-Enable** —
     `pendingBackfillCount(for:)` zählt die Upload-fähigen Rückstände
     (Deleted-Guard-Kandidaten zählen nicht); der Toggle fragt vor dem
     Schreiben („Backfill N earlier QSOs?“), N == 0 → direkt.
  3. **Retry failed + Forget an der Fan-out-History** — „Retry
     failed“ requeuet die failed Records der aktivierten, nicht
     gehaltenen Targets (der Retry wiederholt den Upload AS STORED);
     „Forget this QSO“ (Kontextmenü) entfernt Entry + Dedupe-Key —
     der korrigierte Re-Import (falscher Log-Stempel im Export)
     kommt frisch rein, QRZ REPLACE macht den Wiederholungsfall
     idempotent. Status `deleted` im
   Store; ein Re-Edit belebt Deleted-Entries wieder (Match ignoriert den
   Status). Die offizielle API-Doku
   (docs.qrz.com/development/logbook-api/, gelesen 23.12.2026) bestätigt
   alle Live-Befunde: RESULT=REPLACE bei Duplikat, DELETE FAIL/PARTIAL-
   Semantik, FETCH-MAX-250 (mit empfohlenem AFTERLOGID-Paging),
   Callsign-Signifikanz inkl. Suffixe (eigene Logbooks pro Call).
9. **UDP-In-Ingest (Rolle Ingest, seit 25.12.2026):** der UDP-In-Listener
   (2333) liefert im Mode Ingest Records an `UdpIngestEngine` — eigener
   Dedupe/History (`udp-ingest.json`, eigene History pro Channel, keine
   Vermischung mit `store.json`/`fanout.json`), dann SaveAdif nach
   RUMlogNG (RumlogNGIngest). Running-Gate: der Import braucht eine
   laufende RUMlogNG, sonst bleiben die QSOs pending (Retry-Timer 15 s —
   26.12.2026, vorher 60 s; gilt für beide UdpIngestEngine-Instanzen
   inkl. File-In-Ingest; manueller Retrigger „Send pending now“). Die
   Bridge startet RUMlogNG auf Opt-in selbst (Settings → Startup, Default
   aus; 25.12.2026) — die alte „Never-Launch-Policy“ ist damit abgelöst. Echo-Regel: QSO bereits im eigenen Store →
   loggen + ignorieren. Auto-Drain: während eines Imports gequeueute
   Ankünfte werden sofort nach dessen Abschluss gesendet (der Store ist
   die Queue). Kein ReadAdif-Verify — der Loop verifiziert: RUMlogNG
   broadcastet den QSO zurück und der Fan-out-Listener routet ihn in
   die Clouds. Reset all… (History-Tab) leert Entries + Dedupe-Memory.

### Cloud-TX: Club Log (REST API v1)

Phase 1 = INSERT-only (22.12.2026) — das gilt für die **Bridge**, nicht
die API (23.12.2026 verifiziert). `ClubLogTX`
(`Sources/Core/Channels/ClubLogTX.swift`), TXChannel-Protokoll bleibt
synchron, Netzwerk läuft im eigenen Task:

- **Clublog API** (verbindliche Verhaltensregeln — „not suggestions“):
  - https://clublog.org/api/docs/index.php (OpenAPI-Referenz, login-gated)
  - https://clublog.org/support/knowledgebase/rest-api/ (Artikel-Index)
  - https://clublog.org/support/knowledgebase/rest-api/for-llms/club-log-api-information-for-llms/ (Regeln + Operations-Tabelle)
- **Endpoint:** `POST https://clublog.org/api/v1/qso`, JSON
  `{"call": <STATION_CALLSIGN>, "adif": "<ein ADIF-Record>"}`,
  `Authorization: Bearer cl_…`. Die Legacy-APIs `realtime.php`/
  `putlogs.php` sind für neue Projekte geschlossen und werden nicht
  genutzt.
- **Antworten:** 201 `created` (+ `qsoid`, optional `warning` →
  Logzeile) · 200 `duplicate`/`updated` (= Erfolg) · 422 = rejected →
  `recordFailed` · 401/403 → Auth-Halt · 429 (+ Retry-After) ·
  sonstige 200 ohne bekannten Status = failed (keine Erfolgsmeldung
  ohne Nachweis). Fehler-Body strukturiert:
  `{"error":{"code","message","details"}}` — bei Fehlern liegt die
  Message in `error.message`, nicht top-level (Parsing-Fix ausstehend,
  Backlog).
- **Edit-Semantik (23.12.2026 verifiziert):** `POST /qso` auf einen
  existierenden Kontakt → 200 `updated` — Club Log bringt den Kontakt
  in place auf den neuesten Stand (gleiche Replace-Semantik wie QRZ).
  Ein separates UPDATE-API existiert nicht; Edits sind über den
  normalen Upload-Pfad abgedeckt, sobald der editierte QSO neu
  gepostet wird.
- **Delete-API (Phase 2):** `DELETE /qso/{qsoid}` (einzel) und
  `POST /qso/deletions` (Batch, 1–100 qsoids, jeder einzeln gemeldet).
  Delete ausschließlich per qsoid — „do not guess“. Lookup-Wege für
  fehlende qsoids existieren (`POST /logs/{call}/qsos/query`,
  `GET /logs/{call}/qsos`, `APP_CLUBLOG_QSOID` im Export) — von der
  Bridge bewusst nicht genutzt (SSOT, siehe Delete-Mirroring).
- **Query-Endpoint (File-In-Compare, implementiert 26.12.2026):**
  `POST /logs/{call}/qsos/query` — 1–100 Filter pro Request, jeder
  Filter braucht `dxcall` (optional `band` in Metern, `mode` als
  ADIF-String, `from`/`to` ISO 8601 UTC); die Antwort liefert pro
  Filter die Treffer mit qsoid, max. 100 pro Filter. Die Bridge
  sendet einen Filter pro Datei-QSO (dxcall+band+mode, ±5-min-Fenster
  um die QSO-Zeit — Band/Mode im Filter halten die Antwort klein, die
  100er-Cap greift praktisch nie; greift sie doch: notVerifiable,
  gleiche Ehrlichkeitsregel wie der QRZ-Seiten-Cap). Response-Shape:
  Decoder akzeptiert Array- und Wrapper-Form (`qsos`/`results` pro
  Filter); eine unverständliche Antwort loggt ein gekürztes Roh-Sample
  in den Bridge-Log und wird notVerifiable — das Shape ist live zu
  verifizieren (OpenAPI-Referenz ist login-gated).
- **Queue:** strikt sequenziell, ein INSERT pro QSO, Pacing 1,2 s,
  Timeout 15 s. Limits (23.12.2026 verifiziert): 60 req/min API-weit
  (aktuelle UTC-Minute), 500 general/day, 10.000 QSO-Upload-Requests/
  day (separat); ein Batch (bis 100 QSOs) zählt als EIN Request.
  Backlogs (z. B. clublog-Enable-Backfill) laufen laut API-Regel über
  `POST /qso/batch` (bis 100 QSOs = 1 Request) — implementiert in
  `ClubLogTX` (Release 0.8.1), nicht als ein Request pro QSO.
- **User-Agent (verbindliche Form):** Produkt/Version + Callsign des
  Token-Owners in Klammern — `PT7MSBridge/1.0 (XX1XXX)`. Der
  Software-Autor-Callsign ist kein Ersatz, wenn eine andere Person das
  Programm nutzt: der aktuell hardcodete `PT7MS`-UA ist nur für Menos
  eigenen Account konform; für die verteilte App muss der UA pro
  Request den Callsign des Token-Owners tragen (Fix ausstehend,
  Backlog).
- **Log-Auswahl:** pro Record via `STATION_CALLSIGN`; ohne Call →
  Queue-Halt wie ein Auth-Problem. Ein Bearer-Token dient allen
  Rufzeichen des Accounts (Club Log → Settings → API). 403 hat zwei
  Bedeutungen — Token-Problem oder Callsign-nicht-auf-dem-Account
  (`error.code`/`message` differenzieren; Halt-Message anpassen).
  Live belegt 23.12.2026: Upload als `PT7MS/M` mit einem Account ohne
  dieses Log → 403 „That callsign is not on this account“ — der
  Error-Body-Fix machte die Ursache sofort sichtbar.
- **Fehlerklassen (23.12.2026 verifiziert):** 401/403/404/409/422 sind
  FINAL („do not send that request again") — die Bridge muss 404/409
  aus dem retryable-Zweig herausnehmen (aktuell noch retryable, Fix
  ausstehend). 429: `Retry-After` vollständig abwarten (implementiert;
  zusätzlich `details.retry_after` im Body). 444 (no body): Limit
  ≥ 20× Allowance — Stop, kein Retry, keine neue Verbindung; die
  Bridge kennt 444 noch nicht (Fix ausstehend). 500 nach Write:
  denselben Write nicht sofort wiederholen. authFailed → Queue-Halt
  bis zur nächsten Settings-Änderung; 429/Netz/5xx → pending, Retry
  mit Backoff (60 s Start, ×2 bis 15 min); rejected → failed.
- **Test-Mode-Token:** prüft Writes, speichert nichts — Reply `qsoid:
  null` + `test_mode: true`. Die null-qsoid wird nie retentiert
  (implementiert). Kein Test-Mode-Schalter in der Bridge (Entscheidung
  23.12.2026): Test-Tokens sind Entwicklungswerkzeug — der prod-Token
  wird in der UI gespeichert; ein Umschalter ließe versehentlich
  produktiv im Test-Mode laufen („uploaded“-Statistik voll, Club Log
  leer).
- **Delete-Mirroring (Phase 2, implementiert 23.12.2026):**
  `UploadState` erhält ein generisches `remoteID`-Feld (Club Log:
  qsoid; QRZ bewusst ohne — FETCH-Lookup statt LOGID-Persistenz);
  jeder Upload-Reply retentiert die ID, Test-Mode-null nie. Delete-Flow:
  ID vorhanden → `DELETE /qso/{qsoid}` (404 = idempotenter Erfolg — die
  eigene retentierte ID ist „already gone“); ID fehlt (Bestand vor
  Phase 2) → `deleteFailed` mit SSOT-Handlungsanleitung (QSO im Source
  Logger neu speichern → Re-Upload retentiert neue ID → erneut
  löschen) — Recovery-Query bewusst verzichtet: RUMlogNG ist SSOT, der
  Verlust ist selbstheilend. Einzel-DELETEs mit Pacing;
  `POST /qso/deletions` (Batch) nur bei Bedarf. Engine-seitig lief die
  Target-Registry generisch vor — clublog ist `supportsDeletes: true`.

### Gemeinsame Cloud-TX-Bausteine (Entscheidung 23.12.2026, implementiert)

Vorgabe für künftige Kanäle (hamqth, hrdlog, eqsl …): modularer Aufbau
mit reusable blocks. `QrzLogbookTX` und `ClubLogTX` duplizierten bis
dahin Queue, Drain-Loop, Pacing, shouldUpload-Gate, Retry-After-Handling
und Session-Aufbau — bei vier weiteren Cloud-TX wäre das Muster 6×
kopiert. **Implementiert und live bestätigt 23.12.2026** (QRZ inkl.
Edit/Delete über den Baustein; Commits f8f195a/ee0d522):
`TXUploadEvent` (gemeinsames Event-Modell), `SequencedTXQueue`
(Baustein, 7 Tests), `CloudTXChannel`/`DeleteMirroringTX` (Protokolle),
`FanoutTarget`-Registry in der Engine (Fake-Target-Test beweist:
Target #3 = ein Registry-Eintrag). Zerlegung:

- **Geteilter Baustein (ein Ort):** sequenzielle TX-Queue — Enqueue mit
  Dedupe-Keys, Drain-Task, Pacing, shouldUpload-Gate pro Record,
  Event-Reporting an die Engine, `reset()`. Kanal-agnostisch.
- **Kanalspezifisch (bleibt pro TX):** Request-Bau (Endpoint, Body,
  Header inkl. User-Agent), Response-Klassifikation als reine testbare
  Funktion (Status + Body → Event), Log-/Credential-Auswahl pro
  Record.
- **Gemeinsames Fehlermodell (alle Cloud-TX):** `transport` (Netzwerk/
  Timeout) → retryable · `httpFinal` (Club Log: 401/403/404/409/422;
  QRZ-Spektrum nachziehen) → authHalt oder recordFailed ·
  `httpRetryable` (429/5xx) → pending + Backoff, Retry-After ehrt ·
  Ban-Zustände (Club Log 444) → Stop ohne Retry. Error-Body-Parsing
  pro API als eigene kleine Dekodier-Einheit (Club Log
  `{"error":{…}}`).
- **Engine-Seite: Target-Registry statt Hand-Paare** — die Engine führ
  heute pro Target handgeschriebene Paare (`offerPendingToQrz`/
  `offerPendingToClublog`, `reportQrzGate`/`reportClublogGate`,
  `handleQrzEvent`/`handleClublogEvent`, `setQrzAuthHalted`/
  `setClublogAuthHalted`); jeder Trigger-Punkt muss an jedes Target
  denken — der Review-Bug vom 23.12.2026 (Offers nur an QRZ) ist
  genau so entstanden. Ziel: Targets als Registry-Liste (Deskriptor:
  ID, TX-Instanz, Enabled-Gate, Auth-Halt-Zustand); Offers, Gates,
  Event-Dispatch und Retry laufen generisch über die Liste — neues
  Target = ein Registry-Eintrag statt N Stellen anfassen. **Umgesetzt**
  als `FanoutTarget`-Registry (ID, displayName, TX, Enabled-Gate,
  supportsDeletes, credentialsLabel, Auth-Halt, Retry-Backoff pro
  Target, Delete-Queues) mit generischem `handleTXEvent` und einem
  gemeinsamen Retry-Timer auf den frühesten Target-Deadline.
- **Ordnung bleibt:** `FanoutEngine` bleibt der Orchestrator (Gates,
  Offers, Retry-Timer, Store-Mutationen) — die Registry generalisiert
  nur deren Form; der Baustein ersetzt nur die TX-interne
  Warteschlange.
- **Kein Message-Broker-Framework (Entscheidung 23.12.2026):** MQTT &
  Co. lösen Verteilungsprobleme, die die In-Process-Bridge nicht hat —
  strikt sequenzielle, gedrosselte Uploads pro Target, Store als
  Wahrheit (ein Broker wäre eine zweite State-Halte), Deployment-
  Realität (Zielgruppe ohne Terminal-Affinität). Der Eigenbaustein
  (~100 Zeilen, getestet) ist kleiner als jede Library-Integration.

### Datenmodell

- `ImportRecord`: hash, callsign, datetime, band, mode, importiertAm, status(imported/pending/error)
- Persistenz: **JSON** (Entscheidung vom 12.12.2026) unter
  `~/Library/Application Support/PT7MS Bridge/store.json`.
  Wechsel zu SQLite bleibt Option, falls der Bestand stark wächst (unwahrscheinlich).
- **Settings** (`settings.json`, gleicher Ordner): archiveIngest
  (fldigi-Batches archivieren), udpArchiveEnabled (UDP-Roh-Datagramme
  archivieren), udpArchivePath (eigener Archiv-Pfad für die UDP-Strecke,
  Default `~/Documents/PT7MSbridge/archive/udp`), verifyImports,
  fldigiLogPath, bridgeLogPath, archivePath, clearSourceAfterImport,
  udpPort, udpEnabled, qrzEnabled, clublogEnabled (Club-Log-TX opt-in,
  Default aus), logTimestampUTC (bridge.log-Zeitstempel:
  UTC mit `Z`-Suffix — Default — oder lokal mit Offset; Toggle in
  General → Diagnostics) — Decoder
  migrations-fähig (`decodeIfPresent` auf Default, alte Dateien ohne neue Keys
  bleiben gültig; `saveQsos` ist ersetzt durch die History/Archiv-Trennung:
  History immer an, Archiv opt-in, für beide Strecken — Entscheidung
  14.12.2026).
- **Fan-out-State** (`fanout.json`, gleicher Ordner): `{knownKeys, entries}` —
  `FanoutEntry` = Record + `receivedAt` + `uploads: [UploadState]` (Status
  pending/uploaded/failed, attempts, lastError, updatedAt; der State ist
  bewusst pro QSO+TX). Phase 2 (Club Log): `UploadState` erhält
  zusätzlich `qsoid` (Retention der Server-Antwort; Test-Mode-null
  wird nie gespeichert). „Clear history“ leert Einträge **und** Dedupe-Memory:
  ein Re-Broadcast fügt den QSO neu hinzu und uploadet ihn wieder (QRZ
  ersetzt seinen eigenen Duplikat-Record per Call/Band/Mode/Datum-Match).
- **Target-States nur für aktivierte Targets (Option B, 26.12.2026):**
  `store.add` legt Upload-States nur für aktivierte Ziele an — ein
  disabled Target trackt nichts (Zähler 0, Spalte „—“), das
  Deaktivieren prünt pending/failed States (`pruneTransientStates`;
  uploaded/deleted und der Compare-`skipped`-Marker überleben). Das
  Aktivieren backfillt über `ensureTargets` (Deleted-Guard) — die
  Nachlieferung passiert sichtbar im Moment des Aktivierens, nicht als
  stille Akkumulation. Der Eintrag selbst (Dedupe-Memory) bleibt immer
  erhalten.
- **UDP-Ingest-State** (`udp-ingest.json`, gleicher Ordner): gleiche
  Struktur wie `store.json` (`{knownKeys, entries}`) — der eigene
  Dedupe/History des UDP-In-Strangs (Rolle Ingest); `ImportEntry` trägt
  optional `sourceFormat` (das gesniffte Drahtformat, History-Spalte).
  „Reset all…“ (History-Tab) leert Entries + Dedupe-Memory — ein
  Re-Send des QSO wird erneut importiert (RUMlogNG dedupet).
- **Credentials:** QRZ-API-Keys ausschließlich im macOS Keychain
  (`KeychainStore`, Security.framework/SecItem, Service „PT7MS Bridge“) —
  nie im Klartext-State. Ein Account pro Rufzeichen:
  `qrz.apikey.<CALL>` (Callsign uppercase, Suffixe wie `PT7MS/M` bleiben
  unverändert — gültige Calls, keine Normalisierung). Der Upload wählt
  den Key pro Record anhand `STATION_CALLSIGN` (= N1MM `<mycall>`);
  fehlender Callsign oder fehlender Key hält die Queue wie ein
  Auth-Problem (Records bleiben pending, Re-Offer nach der nächsten
  Settings-Änderung).
- **Club-Log-Token:** ebenfalls Keychain, Account `clublog.token` —
  ein Bearer-Token für alle Rufzeichen des Accounts (Log-Auswahl pro
  Record via `STATION_CALLSIGN`); save/load/delete via
  `KeychainStore`, Eingabe im clublog-Settings-Tab (SecureField,
  `.settingsChanged` nach Save/Delete).
- **Keine LOGID-Persistenz (Entscheidung 14.12.2026):** die QRZ-LOGID wird
  bewusst nicht gespeichert. Stattdessen nutzt die Bridge die
  Duplikat-Replace-Semantik von QRZ (INSERT eines passenden Records
  aktualisiert den Bestand; belegt u. a. durch DL2RUMs Utility, das ohne
  LOGID auskommt) und — für Edits/Deletes (Phase 2b) — den
  `FETCH`-Lookup (`CALL`/`BETWEEN`/`BAND`-Filter, exakter Zeit-Match
  clientseitig) plus `ACTION=DELETE` (nimmt nur LOGIDS).
- **Bridge-Log + Archiv** konfigurierbar (Entscheidung 13.12.2026), Defaults:
  `~/Documents/PT7MSbridge/bridge.log` (Rotation bridge.log1…5 daneben;
  Zeitstempel UTC — Default — oder lokal mit Offset, `logTimestampUTC`)
  und
  `~/Documents/PT7MSbridge/archive/` (Tagesordner, failed-Batches mit `failed-`-
  Präfix). Bestehende Files alter Orte werden nicht automatisch migriert.
- **Archiv = nur Debug (Entscheidung 14.12.2026, Neufassung 15.12.2026):** das
  Archiv ist ein Debug-Werkzeug, kein Feature: Roh-Input-Mitschnitt der
  RX-Kanäle — fldigi-ADIF-Batches und UDP-Roh-Datagramme — zur Fehleranalyse
  (Protokoll-Befunde wie Edit/Delete-Parsing, mtime-Racen, Feldmapping). Es
  ist kein Backup, keine zweite Datenhaltung und kein Export-Weg: RUMlogNG
  ist der QSO-SSOT, die Bridge besitzt keinen Logbestand; das Archiv ist
  jederzeit löschbar, ohne dass Pipeline oder Dedupe davon abhängen.
  Default OFF (`archiveIngest: false`, `udpArchiveEnabled: false`); Enable
  nur bei Troubleshooting oder Protokoll-Reverse-Engineering. Kein
  Lifecycle: die Bridge rotiert, räumt oder migriert Archivinhalte nicht —
  manuelle Pflege des Nutzers; Clear (History/imported) berührt das Archiv
  nie (Variante b). Kein Konsumenten-Vertrag: Format und Benennung
  (`failed-`-Präfix, Tagesordner) können sich ohne Migrationspflicht
  ändern. Nicht verwechseln mit dem TX-Datei-Export (Roadmap): Export
  produziert kuratierte ADIF-Dateien aus dem Normalisat; das Archiv speichert
  rohen Input unverändert. TX-Kanäle archivieren nie. Pfad pro Strecke:
  `archivePath` (fldigi) und `udpArchivePath` (UDP, Default
  `~/Documents/PT7MSbridge/archive/udp` = der frühere effektive Ort,
  Decoder-Migration auf den Default). Beide Tagesordner `<yyyy-MM-dd>/`:
  fldigi-Batches als `<HHmmss>.adif` (bei Fehlschlag mit `failed-`-Präfix),
  UDP-Datagramme als `<HHmmss-µs>.xml` (nur
  contactinfo/contactdelete/contactreplace).
- **Log-/State-Dateien:** `BridgeLog` liest den Pfad direkt aus settings.json
  (kein Zirkelbezug zum SettingsStore) und wechselt bei Änderung live.
  Unter XCTest (Unit-Tests) zielt `BridgeLog.shared` auf
  `$(TMPDIR)/pt7ms-bridge-tests.log` — Testläufe schreiben nie in die
  Produktions-log-Datei und lesen im Testprozess auch nicht die echte
  settings.json.
  `store.json`/`settings.json` bleiben als interne State-Dateien in
  Application Support.
- **Engine/Settings-Kopplung (Fix 13.12.2026):** `ImportEngine` baute seinen
  Store ursprünglich mit `AppSettings.default` — Nutzer-Settings (z. B.
  verifyImports) erreichten die Pipeline nicht. Jetzt liest der Engine-Store
  `SettingsStore.shared.settings` und wird bei `settingsChanged` neu gebaut.
- **SettingsStore-File-Watcher (29.12.2026):** `SettingsStore` watcht seine
  eigene `settings.json` (FldigiChannel-Re-Arm-Muster: DispatchSource auf
  den Datei-fd, Re-Arm nach jedem Event — atomare Writes ersetzen die
  Datei, der alte fd ist per Definition stale). Ein externer Edit lädt
  live und postet `.settingsChanged` — on-the-fly-Edits von außen sind
  damit äquivalent zur UI (Motivation: autonome Test-Konfiguration ohne
  Stop/Edit/Start-Zyklen, `docs/test-cases.md` Phase 7). Loop-Schutz:
  der Reload vergleicht den dekodierten Stand mit dem In-Memory-Settings
  und applyt nur echte Änderungen — eigene Writes (die bereits applied
  und gepostet haben) bleiben stumm. `apply` ist der gemeinsame Tail von
  `update` und Reload (BridgeLog-Style/Location vor dem Logging
  umschalten, Changed-Keys, Notification). Randfälle: Datei fehlt beim
  Launch (Fresh Install) → kein Watcher, `update` armiert nach der
  ersten eigenen Write; externe Erzeugung vor dem ersten eigenen Write
  bleibt bis dahin unsichtbar (dokumentiert); Dekode-Fehler (Partial-
  Write) → Stand bleibt, Logzeile, nächstes Event liest neu.
  **Bekannte Konsequenz (TC5-Lauf 29.12.2026):** UI-Rückfragen leben in
  den View-Bindings, nicht im Store — das externe `qrzEnabled=true`
  umging die Backfill-Bestätigung („Backfill N earlier QSOs?“) und der
  Rückstand lief sofort als Upload. Akzeptiert für die Test-
  Autonomie; für den Produktivbetrieb gilt: externe Edits mit
  bedachten Folgen schreiben, nicht blind togglen.
  **Check-Queue (29.12.2026, TC5-Befund):** schnelle aufeinanderfolgende
  Drops laufen in die laufende Compare-Check — vorher wurden sie still
  verworfen („already running — ignored“, 3 von 5 in TC5). Jetzt
  queuet die Dry-Run-Engine sie (Arrival-Order, Cap 10 mit
  Oldest-Drop + Logzeile als Flood-Schutz) und startet den nächsten
  nach Abschluss; jeder queued Lauf resolved die Targets **live bei
  seinem Start** (Settings-Änderungen zwischen den Drops werden
  geehrt). Der manuelle Start-Button profitiert mit. Der Picker-Flow
  behält sein „neuester gewinnt“-Verhalten (der Channel-Load wird
  ersetzt, bevor dispatcht wird — davon ist die Queue nicht berührt).
- **verifyImports-Abgleich (Fix 13.12.2026):** drei Ursachen für dauerhaft
  fehlgeschlagene Verifikation, alle per Live-Probe/`adifmt`-Vergleich belegt:
  1. RUMlogNGs `ReadAdif`-Export hat einen Header, der mit `<EOH>` terminiert
     (ADIF 3.1.7: case-insensitive). Der Parser strippt Header+`<EOH>` vor dem
     Record-Splitting; ohne das wurde der erste Record als „malformed"
     verworfen.
  2. Der ReadAdif-Anker (SQL-Datetime) wird jetzt in **UTC** formatiert —
     RUMlogNG vergleicht UTC; ohne Zeitzone wurde lokal (-0300) formatiert —
     plus −60 s Vorlauf (Grenzverhalten `>=`/`>` undokumentiert).
  3. RUMlogNG mappt beim Export unsere **TIME_OFF in `time_on`** (deterministisch
     bei allen Test-Imports belegt). Exakter DedupeKey-Vergleich gegen den
     Export schlägt daher immer fehl; der Verify-Match ist tolerant:
     call/date/band/mode + remote `time_on` innerhalb unseres
     [TIME_ON, TIME_OFF]-Fensters (`AdifRecord.isSameQso(as:)`). Der
     Store-DedupeKey (fldigi-seitig) bleibt unverändert — fldigis TIME_ON ist
     stabil (Minuten-auflösend, Sekunden 00).
- **Referenz-Tool (nur Entwicklung):** `~/DATA/exec/adifmt` (adif-multitool,
  ADIF 3.1.7) als unabhängiger Parser zum Gegenprüfen von fldigi-Log und
  RUMlogNG-Export. Wird **nicht** mit der App ausgeliefert (kein Nutzen zur
  Laufzeit, Binary-Provenienz, Lizenz-Ballast im Bundle).

### Signierung / Distribution

- Xcode-Projekt, Developer-ID Application cert, Notarization via `notarytool`,
  Release-Scripting rein via Shell (`scripts/release.sh`), kein fastlane.
- **Stand 22.12.2026:** Developer ID Application-Zertifikat angelegt
  (Team-ID `J2752PCLNY`, Chain über Developer ID G2-Intermediate),
  Notarytool-Keychain-Profil `PT7MS_NOTARY` eingerichtet (App-spezifisches
  Passwort, Apple-ID meno@atremar.com).
- Keine Sandboxing (App braucht FSEvents + Apple Events) — bewusste Entscheidung,
  dokumentiert im Support.
- **Debug-Builds signieren mit demselben Developer-ID-Zertifikat**
  (25.12.2026, `project.yml`: Manual + Identity + Team): die stabile
  Signatur hält die Keychain-ACL der gespeicherten API-Keys über
  Rebuilds gültig — Ad-hoc-Signatur hat bei jedem neuen Build den
  Keychain-Prompt ausgelöst. Einmal „Always Allow“ genügt; der
  Release-Pfad ist unberührt (`release.sh` baut mit
  `CODE_SIGNING_ALLOWED=NO` und signiert explizit).
- **Apple-Events-Entitlement ist Pflicht zur Hardened Runtime**
  (Fix in v0.9.1, 30.12.2026): Apple Events (SaveAdif/ReadAdif nach
  RUMlogNG) brauchen das Entitlement
  `com.apple.security.automation.apple-events` — ohne es verweigert tccd
  die Zustellung UND den Consent-Prompt („Policy disallows prompt“):
  Frischinstallationen konnten nie importieren, kein Eintrag unter
  System Settings → Automation. v0.9.0 war davon betroffen (Dev-Macs
  nicht — alter TCC-Grant short-circuitet vor der Prompt-Policy).
  Entitlement: `PT7MSBridge/SupportingFiles/PT7MSBridge.entitlements`
  (via `CODE_SIGN_ENTITLEMENTS`), `release.sh` reicht es explizit an
  `codesign --entitlements` weiter.
- **Sparkle-SPM-Framework wird im Release-Pfad neu signiert**
  (30.12.2026): die SPM-Distribution liefert Framework + Helper
  ad-hoc signiert — Notarization verlangt Developer-ID + Timestamp
  für jede verschachtelte Binary. `release.sh` re-signiert
  innermost-first (Autoupdate, Updater.app, XPC-Services, Framework)
  mit der eigenen Identity; ein konstantes `CFBundleVersion` würde
  Sparkle zudem nie ein Update erkennen lassen (Build-Setting fließt
  via `CFBundleVersion: "$(CURRENT_PROJECT_VERSION)"` ins Info.plist).
- **Auto-Update (Sparkle 2, entschieden 30.12.2026, implementiert in
  Release 0.9.2):**
  Sparkle 2.11.1 per SPM (exakt gepinnt) — Framework + XPC-Helfer landen
  im Bundle, der User installiert nichts. Appcast-Hosting: **GitHub
  Pages auf einem eigenen `gh-pages`-Branch** (enthält nur
  `appcast.xml` + Mini-Index; Variante „`releases/latest/download`“
  abgelehnt — Content-Type `octet-stream`, nicht der dokumentierte Weg).
  Feed-URL (`SUFeedURL`) und EdDSA-Public-Key (`SUPublicEDKey`) in der
  Info.plist; das Schlüsselpaar wird einmalig lokal erzeugt, der
  Private Key bleibt im Keychain/lokal und geht nie ins Repo.
  Artefakte pro Release: DMG (wie bisher) **plus notarisiertes ZIP**
  (Appcast-enclosure; `ditto -c -k --keepParent`, eigener notarytool-
  Lauf, App danach gestapelt). Settings-SSOT bleibt `settings.json`:
  `updateCheckEnabled` (Default **aus**, Opt-in wie Autostart), gebripft
  via `.settingsChanged` auf `SPUUpdater.automaticallyChecksForUpdates`;
  Sparkles eigene UserDefaults-Kopie ist nie die Wahrheit. Update-UI
  ausschliesslich in Settings → Updates (Toggle + „Check now“) — das
  Popover trägt keine Aktionen. Updater startet wie die Engines nicht
  unter XCTest. Delta-Updates: bewusst Phase 2. CodeQL/LSP: kein
  eigenes Backend, keine Telemetrie (Sparkle sendet nichts).

**Distribution-Entscheidungen (24.12.2026):**

- **Kanal: GitHub Releases** (primär) — `github.com/atremar/pt7ms-log-bridge`.
  Artefakt: notarized DMG + SHA256, gebaut von `scripts/release.sh`.
- **App Store: abgelehnt** — verlangt Sandbox und kollidiert mit der
  No-Sandbox-Entscheidung (FSEvents + Apple Events); App Review für die
  Apple-Script-Steuerung von RUMlogNG wäre zusätzlich unkalkulierbar.
- **Branching: trunk-based** — nur `main`, Releases per Tag `vX.Y.Z`
  (erster: `v0.5.0`), kein `dev`-Branch (Solo-Entwicklung).
- **Public-Repo-Frischstart:** `main` beginnt mit einem Root-Commit
  (`3e0bca5`, 24.12.2026) — Code, Tests, scripts, design-doc, backlog,
  README, LICENSE (MIT). Die volle Historie liegt als Backup im privaten
  `atremar/pt7ms-log-bridge-archive` (nie veröffentlichen). Persönliche
  Dateien (AGENTS.md, worklog, reviews) sind lokal untracked
  (`.git/info/exclude`) und erscheinen in keinem öffentlichen Repo.
- **Release-Flow:** Tag setzen → `scripts/release.sh` → GitHub Release
  (DMG + SHA256, Release Notes) — operatives Runbook: `docs/release.md`.

## Zielbild: Hub-and-Spoke mit RUMlogNG als QSO-SSOT

Das Master-Logbook wird ausschließlich in RUMlogNG gepflegt; die Bridge
verwaltet selbst keinen Logbestand — sie wartet, dedupliziert und routet.
Architektur: **Hub-and-Spoke** — RUMlogNG ist der zentrale Hub, Kanäle sind
austauschbare Spoke-Bausteine:

```
RX-Channels ──► Normalize ──► Dedupe ──(Ingest: SaveAdif)──► RUMlogNG (SSOT)
  fldigi          (AdifRecord)  (Store)                        │
  ADIF-Datei                                                   │ UDP-Broadcast
  Cabrillo-Datei                                               ▼
  UDP N1MM                                          UDP-Listener (Bridge)
  UDP WSJT-X                                                 │
                                                             ▼ Fan-out
                                        Upload-State (pro QSO+TX, Retry)
                                          │
      qrz.com · clublog.org · hamqth.com · hrdlog.net · eqsl.cc
                                          │
                              ADIF-Datei · Cabrillo-Datei (Export)
```

- **RX-Channels (Input, Spokes):** liefern QSOs *in* den Hub.
  - *fldigi* — File-Watch log.adif (ADIF), implementiert.
  - *ADIF-Datei* — der Kanal „File In“ (**implementiert 25.12.2026,
    Delta-Import 26.12.2026**): Datei wählen (Open-Panel) → parsen →
    Role-Dispatch. Zwei Modes (Mode-Picker, wirksam ohne Neustart):
    *Compare* — feste Dreier-Sequenz (Check → Report → bestätigter
    Delta-Import; siehe Upload-Invariante; nur mit einem
    RUMlogNG-ADIF-Export nutzen, die Caption warnt).
    *RUMlogNG Ingest* — die Datei-QSOs → eigener Store
    (`file-ingest.json`) → SaveAdif nach RUMlogNG (der Rückimport für
    fremde Logs; **der Loop schließt sich wie bei UDP-In über den
    Broadcast: RUMlogNG sendet die importierten QSOs zurück, der
    Fan-out-Listener routet sie in die Clouds — kein Kanal muss dafür
    deaktiviert werden; wer den Upload nicht will, schaltet die
    Cloud-Logbücher aus (die QSOs bleiben dann pending), die
    Dedupe-Schichten (Fan-out-Store, RUMlogNG „No Dupes“, Echo-Regeln
    je Ingest-Store) fangen jedes Echo**; UX vollständig seit
    26.12.2026 — TCC-Badge, RUMlogNG-not-running-Hinweis, Fehleranzeige
    und „Send pending now“ wie UDP In). Drag&Drop und Cabrillo-Parser:
    offen (Backlog).
  - *Cabrillo-Datei* — Contest-Log-Import, Parser wandelt in Records.
  - *UDP N1MM* — ContactInfo (XML), Port konfigurierbar (N1MM-Default
    12060), Quelle: RUMlogNG-Broadcast — **implementiert
    13./14.12.2026** (Phase 1, live getestet).
  - *UDP In* — zweiter UDP-Eingang, Default-Port 2333 (WSJT-X
    „Secondary UDP Server – logged contact ADIF broadcast“; die
    De-facto-Referenz für fldigi/GridTracker/CQRLog/Winlog32 — kein
    ADIF-Standard, die Spec definiert keinen Transport).
    **Beobachtungsphase (Entscheidung 24.12.2026):** der Kanal
    empfängt und loggt (bridge.log: Roh-Datagramm + geparste Felder),
    aber KEIN Routing — kein Dedupe, kein Store, keine Fan-out-Offers,
    bis geklärt ist, was ankommt. **Beobachtet (24.12.2026,
    RUMlogNG 6.6.2, BEIDES):** beide Formate landen im selben Ziel —
    N1MM-`<contactinfo>`-XML UND `QsoLoggedInfoAdif`-Envelope (XML mit
    HTML-escaped ADIF, Felder leerzeichengetrennt, lowercase `<eor>`,
    FREQ in MHz ADIF-konform); Content-Sniffing ist also Pflicht. Der
    Kanal ist daher **universell** (`UdpBroadcastChannel`): sniffed
    alle drei Formate (contactinfo via N1MMContactInfoParser, Envelope
    via Extract+Unescape, rohes ADIF direkt — WSJT-X-Stil bleibt
    kompatibel) und loggt das Format-Etikett mit. Dedupe-Äquivalenz
    über Formate verifiziert (capturiertes Paar HB9HID/M): contactinfo
    und Envelope desselben QSO ergeben denselben `dedupeKey`
    (FREQ-Präzision weicht — „7.13300“ vs „7.133000“ —, fließt aber
    nicht in den Key). Edit/Delete existiert nur im N1MM-Protokoll —
    die Kopplung des Delete-Mirrorings an N1MM wird mit der
    Routing-Entscheidung festgelegt. Der N1MM-Listener („UDP N1MM“,
    12060) läuft seit 24.12.2026 ebenfalls auf der universellen Klasse
    (Phase 2) — Envelopes auf 12060 sind jetzt Records, der Hub-Dedupe
    kollabiert Doppelte (Äquivalenz getestet). **Zielbild:** die
    Bridge als universeller UDP-Hub — mehrere Quellen (WSJT-X, VarAC,
    Contest-Logger, Windows); die Rollen-Policy ist entschieden
    (24.12.2026, siehe Zielbild „UDP-Listener-Rollen“), die
    Implementierung (Phase 2) folgt. Port-Landschaft:
    2333 ADIF-Broadcast, 2237 WSJT-X Primary (binär/Status, nicht
    ADIF), 12060 N1MM (XML; oft auch ADIF von VarAC/Log4OM —
    Sniffing-Thema für später), 2234/2241 Log4OM/JTAlert.
  - *UDP WSJT-X* — Port konfigurierbar (default 2237; Meno: 2222).
    Offen: Quelle RUMlogNG oder WSJT-X direkt — vor Implementierung
    klären. (24.12.2026: der ADIF-UDP-Kanal ist das Vehikel —
    WSJT-X „logged contact ADIF broadcast“ landet auf 2333; die
    Routing-Entscheidung folgt nach der Beobachtungsphase.)
- **TX-Channels (Output, Spokes):** empfangen QSOs *aus* dem Hub.
  - *RUMlogNG* — SaveAdif (implementiert).
  - *qrz.com Logbook* — HTTPS-API, Auth: API-Key allein (der Key
    identifiziert das Logbook); **Achtung Live-Befund 14.12.2026:**
    `STATION_CALLSIGN` im ADIF muss zum Logbook-Callsign passen, sonst
    FAIL „wrong station_callsign for this logbook“. Upload implementiert
    (Phase 2a, 14.12.2026): INSERT-only, keine LOGID-Persistenz (siehe
    Datenmodell); Edit/Delete-Mirroring implementiert und live bestätigt
    (Phase 2b, 14.12.2026 — Protokoll-Fakten siehe Datenfluss 8);
    API-Key-Auswahl pro Rufzeichen (15.12.2026) live bestätigt
    (23.12.2026, Upload/Edit/Delete als PT7MS/M); UA
    `PT7MSBridge/<version>` ohne Callsign (Doku-Format für verteilte
    Apps, 23.12.2026, live bestätigt — Club Log verlangt dagegen den
    Operator-Callsign).
  - *clublog.org* — REST API v1, Auth: Bearer-Token (22.12.2026
    implementiert, Phase 1 = INSERT-only — die Bridge, nicht die API:
    Edits laufen über `updated`, Delete per qsoid (Phase 2 implementiert
    und live bestätigt 23.12.2026 — QSO angelegt und wieder gelöscht);
    live bestätigt 23.12.2026 —
    Test-Mode-Token (Pipeline-Check) und prod-Upload; Details siehe
    „Cloud-TX: Club Log“).
  - *hamqth.com* — HTTPS-API, Auth: Callsign + Password.
  - *hrdlog.net* — HTTPS-Upload, Auth: Callsign + Code.
  - *eqsl.cc* — HTTPS-Upload, Auth: Callsign + Password.
  - *ADIF-Datei* — Datei-Export (Backup/Zweitlogger).
  - *Cabrillo-Datei* — Contest-Report-Export.

**Feste Topologie, erweiterbare Kanäle** (Entscheidung 13.12.2026):

- Zwei Streckenklassen: **Ingest** (RX → RUMlogNG, via SaveAdif) und
  **Fan-out** (RUMlogNG-UDP-Broadcast → Cloud-TX). Der Broadcast-Beleg,
  dass ein QSO im Master-Logbook steht, ist zugleich der Upload-Trigger.
- **Upload-Invariante (25.12.2026, ersetzt „keine direkten RX→Cloud-
  Routen“ vom 13.12.2026):** ein QSO wird hochgeladen, wenn der
  Broadcast ihn **belegt** — die SSOT ist der sendende Logger
  (RUMlogNG oder eine andere UDP-Quelle, je Listener-Rolle). Die
  Loop-Falle (UDP → RUMlogNG → Broadcast → erneut Ingest) ist durch
  die Echo-Regel (QSO bereits im eigenen Store → ignoriert) und
  RUMlogNGs „No Dupes“ abgedeckt. **Der File-In-Compare-Mode
  (26.12.2026 — feste Dreier-Sequenz, der Upload-Picker ist
  entfallen, der Check ist obligatorisch):** 1. **Check** (Read-only
  — kein Upload, keine Dedupe-Writes: der Vergleich gegen den
  Cloud-Ist-Zustand via QRZ `FETCH`, eine Anfrage pro Station/Tag
  (`BETWEEN:<Tag>+<Tag>` ohne CALL-Filter, AFTERLOGID-Paging, die
  Delete-Pfad-Maschinerie), der lokale Exact-Match klassifiziert je
  QSO present/missing/not verifiable; der Lauf ist ein Batch-Step in
  der QRZ-Queue, Key-Auswahl pro Station wie im Upload-Pfad, ein
  Auth-Fehler hält die Upload-Queue nie an — der Report trägt den
  Fehler). 2. **Der Report landet in der Ergebnis-Liste** (History
  wird aktualisiert). 3. **Bestätigter Delta-Import:** der Dialog
  „Import N QSO(s)?“ fragt nach, erst der Klick startet den Import —
  pro Target werden ausschließlich die QSOs angeboten, die dort
  **nachweislich fehlen**; `present` wird als `uploaded` geseedet
  (nachweislich da — nichts senden), `notVerifiable` wird nicht
  gesendet (keine Abwesenheit nachgewiesen), nicht geprüfte Targets
  erhalten nichts (neuer Status `skipped` — blockt Upload und
  Enable-Backfill). Deleted-Entries werden nie wiederbelebt (keine
  Resurrektion gelöschter QSOs). Damit ist das Replace-/Downgrade-
  Risiko konstruktiv ausgeschlossen: gesendet wird nur nachweislich
  Fehlendes. Die Logbuch-Auswahl (Toggle je TX-Provider) schmälert
  die prüfenden Ziele — ein File, viele Provider: ein Durchlauf
  prüft alle ausgewählten gleichzeitig. **Clublog-Check seit
  26.12.2026 live:** `ClubLogTX` implementiert
  `PresenceCheckingTX` über den Query-Endpoint (siehe „Cloud-TX:
  Club Log“), Default-Auswahl ist qrz+clublog; das Response-Shape
  ist live zu verifizieren (Decoder-Log-Fallback ist eingebaut).
- **ADIF-Rollen statt universellem Routing (Entscheidung 23.12.2026):**
  Die Bridge ist strukturell eine Routing Engine (Channel-Protokolle,
  Hub-and-Spoke), aber bewusst KEIN freies n:n-Routing — RUMlogNG
  bleibt der Trennpunkt. Drei feste ADIF-Rollen: **Rückimport**
  (fremdes Log → Ingest → RUMlogNG), **Abgleich** (RUMlogNG-Export →
  Fan-out → aktivierte Cloud-TX: Re-Upload des Bestands, Server-Dedupe
  `duplicate`/`updated` = „schon da“ — die Antworten sind der Report;
  der Export ist der statische Broadcast-Ersatz, SSOT per Konstruktion
  erfüllt) und **Export** (kuratiertes ADIF aus dem Normalisat). Keine
  Route von beliebigen Files direkt in die Clouds — die Bridge kann
  eine Datei-Ursprung nicht verifizieren, ein UDP-Broadcast schon;
  für UDP gilt deshalb seit 25.12.2026 die Routing-Rolle (siehe
  „UDP-Listener-Rollen“), für Dateien bleiben die ADIF-Rollen.
- **Quelle des Broadcasts ist austauschbar** (14.12.2026): der N1MM-UDP-
  Listener akzeptiert jedes N1MM-kompatible Logger-Programm (RUMlogNG,
  N1MM+, MacLoggerDX, …); die SSOT-Policy bleibt beim sendenden Logger —
  die Bridge uploadet nur, was der Broadcast belegt. Die Doku nennt
  RUMlogNG als Primärquelle, nicht als einzige.
- **UDP-Listener-Rollen (Entscheidung 24.12.2026, Routing-Rolle
  25.12.2026):** die Bridge bedient mehrere Logging-Quellen per UDP —
  jeder Listener (Port) hat eine feste **Rolle**, die bestimmt, was mit
  dem Empfangenen passiert. *Fan-out* (12060: der Broadcast **belegt**,
  dass der QSO im sendenden Logger — der SSOT — steht: Empfang →
  Dedupe → Upload zu den aktivierten Cloud-TX; Edit/Delete-Mirroring
  aktiv, nur der contactinfo-Pfad trägt Delete-Semantik). Die UDP-In-
  Modes (2333, je Mode ein eigener Datenfluss): *Beobachtung*
  (Empfang → bridge.log + opt-in Raw-Archive, kein Store, kein
  Routing), *Ingest* (der QSO ist **noch nicht** im SSOT: Empfang →
  eigener Dedupe/History → SaveAdif nach RUMlogNG — der Loop schließt
  sich durch den SSOT) und *Routing* (der QSO soll **direkt in die
  Clouds** — RUMlogNG ausgespart: Empfang → FanoutStore (geteilt mit
  dem Fan-out, der Dedupe kollabiert Doppelte) → Upload zu den
  aktivierten Cloud-TX; die SSOT ist der sendende Logger). Kein
  Format-Toggle in den Settings — die Listener sniffen alle Formate
  selbst (die Zielgruppe kennt die Drahtformate nicht), das Log trägt
  das Format-Etikett.
- **Ingest-Rolle und die Loop-Falle (24.12.2026):** die Ingest-Rolle
  routet UDP bewusst zurück an RUMlogNG — die Rückimport-Rolle, der
  Loop schließt sich durch den SSOT. Loop-Schutz dreistufig: eigener
  Dedupe/History pro Channel (keine Vermischung — jeder Channel hat
  eine eigene History; der Ingest-Strang bekommt `udp-ingest.json`
  neben `store.json` und `fanout.json`), RUMlogNGs „No Dupes“ als
  zweiter Gurt, und die Rollen-Trennung per Port — bedient der
  Ingest-Listener irrtümlich auch RUMlogNGs Broadcast-Port, fängt die
  Echo-Regel es ab: QSO bereits im eigenen Store → loggen + ignorieren
  statt neu verarbeiten.
- **Permission-Hold gehört zum Target, nicht zum RX-Kanal (30.12.2026,
  Befund Hanspeter-Mac):** `channelHealth` mapping `.awaitingPermission`
  machte fldigi rot „permission“, während `rumlogHealth` die
  Permission-Dimension gar nicht kannte (Kopf „RUMlog up“ grün, Seiten-
  Dot grün). Neu: `rumlogHealth` trägt den Hold als
  `attention`/„permission“ (neben „down“) → Menübelt-Icon, Popover-Kopf
  („RUMlog permission“, rot) und RUMlogNG-Seiten-Dot sind rot; fldigi
  bleibt gesund — grün, „watching“ (auch im Routing-Node, der den
  Provider direkt liest, und in der Popover-Zeile; Hauptfenster-Dot
  grün, Statetext „Watching“). Der rote Warn-Button
  im Popover zog von unter der fldigi-Zeile unter den Kopf
  (Target-Kontext, Deep-Link bleibt). Geteilter Massstab: „Green means
  nobody has to do anything — the target state lives in
  `rumlogHealth`“ gilt jetzt auch für den Permission-Hold. Die Probe
  loggt Deny-/Grant-Übergänge einmal ins Bridge-Log (30.12.2026 —
  ein Denial war bisher log-Stumm, solange keine Pendings existieren;
  die 5-s-Cadence spammt nicht, gesunder Start bleibt stumm).
- **„Aus ist Aus“ für die Ingest-Retries (30.12.2026):** die automatischen
  Retries der geteilten Ingest-Engine (`UdpIngestEngine`, Instanzen UDP
  In + File In) pausieren, solange der Kanal nicht aktiv ist — UDP In:
  Listener-Toggle **und** Rolle = Ingest; File In: Rolle = Ingest.
  Pendings warten (nichts geht verloren), der nächste 15-s-Tick nach
  Re-Aktivierung sendet sie; der manuelle „Send pending now“ bleibt
  ungegate (expliziter User-Wille). Gleiche Philosophie wie der
  fldigi-Kanal und die Cloud-TX-Opt-ins. Nebenbefund desselben Laufs:
  der Log-Präfix der Engine ist je Instanz injiziert („UDP In ingest“ /
  „File In ingest“) — der File-In-Pfad loggte vorher unter
  „UDP In ingest“ (Fehlzuordnung im Bridge-Log).
- **Rollen-Konfiguration und Ingest-Infrastruktur (Entscheidung
  24.12.2026):** zwei feste Listener (12060, 2333), je ein Role-Feld in
  den Settings (12060: Fan-out fest; 2333: Beobachtung / Ingest /
  Routing als Mode-Picker) — eine dynamische
  Listener-Liste (Ports hinzufügen/entfernen) ist bewusst vertagt, der
  Bedarf ist mit 2 Ports gedeckt. Role-Wechsel sind wirksam ohne
  Neustart: der Dispatch liest die Rolle je QSO live, die Listener
  laufen weiter. Die Ingest-Rolle braucht vor ihrer Aktivierung die
  Infrastruktur: eigener Store `udp-ingest.json` (Dedupe-Keys +
  History-Einträge — eigene History pro Channel, keine Vermischung),
  SaveAdif-Pfad (RumlogImporter wiederverwendet), Echo-Regel (QSO
  bereits im Store → loggen + ignorieren), TCC-Policy und das
  RUMlogNG-Running-Gate geerbt (Autostart Opt-in, 25.12.2026). Reihenfolge: 1. Ingest-Infrastruktur
  (**implementiert 24.12.2026** — `UdpIngestEngine` + Store-Instanz
  `udp-ingest.json` + Role-Feld `adifUdpRole` mit Live-Dispatch,
  202 Tests grün), 2. Role-Picker in den Settings (**implementiert
  24.12.2026**), 3. Routing-Visualisierung (**implementiert 26.12.2026**
  — der Z-Flow zeigt alle Kanäle und die live konfigurierten Rollen:
  RX-Spalte links (fldigi, File In, N1MM UDP, UDP In — File In direkt
  unter fldigi, grau/„no file“ bis eine Datei geladen ist, dann grün
  mit QSO-Zahl), RUMlogNG als Hub center, Clouds rechts; UDP-In-Kanten
  je Mode (Observe: keine, Ingest: ─▶ RUMlogNG, Routing: ─▶ Clouds),
  File-In-Kanten je Rolle (Ingest: ─▶ RUMlogNG; Compare: ─▶ qrz.com
  allein — Clublog folgt mit dem Query-Endpoint —, als Bogen unter dem
  Hub-Knoten vorbei, der Bypass ist das Design); Kantenfarben aus den
  ChannelHealth-Severities (grau = Endpunkt aus, sonst die schlechtere
  Severity), Knoten klickbar zur Kanalseite, Mode-Badges an UDP In und
  File In).
- **Phase 2 — UDP-Listener universalisieren (implementiert
  24.12.2026):** der bewährte N1MM-Listener (12060) läuft auf der
  universellen Klasse — `UdpBroadcastChannel` ist pro Instanz
  parametrisiert (Log-Präfix, Archive-Settings, id, Fallback-Port),
  `FanoutEngine` führt den Channel-Typ `UdpBroadcastChannel`,
  `UdpContactInfoChannel` ist entfernt (Hygiene). Gate war die
  Dedupe-Äquivalenz über Formate (verifiziert, capturiertes Paar
  HB9HID/M: contactinfo und Envelope → identischer `dedupeKey`;
  FREQ-Präzision weicht — „7.13300“ vs „7.133000“ —, fließt aber
  nicht in den Key). Beobachtet dabei (RUMlogNG 6.6.2, BEIDES): beide
  Formate landen im selben Ziel — Sniffing ist Pflicht. Die Rollen-
  Verdrahtung (Beobachtung/Ingest) ist implementiert; der Routing-Mode
  ist offen (siehe Offene Punkte).
- **Rival-Uploader-Gate (Entscheidung 24.12.2026):** QSO Upload Utility
  (`de.dl2rum.QSO-Upload-Utility`, das Companion-Tool des RUMlogNG-Autors)
  lauscht auf demselben UDP-Broadcast und lädt in dieselben Clouds —
  Parallelbetrieb würde jedes QSO doppelt hochladen. Vier Schichten:
  `QsoUploadUtilityMonitor` (NSWorkspace-Beobachtung, Bundle-ID primär,
  Namens-Fallback; hidden gilt als laufend, nur Quit hebt das Gate),
  Engine-Gate (`conflictGate` vor jedem Offer, Records bleiben pending),
  Arm-Block (Upload-Toggles verweigern das Scharfschalten solange das
  Tool läuft, inkl. Quit-Button) und Auto-Reoffer nach Beenden
  (`conflictCleared`). Der Menu-Bar-Icon zeigt Attention, solange TX
  scharf + Konflikt aktiv.
- **Erweiterbarkeit:** Jeder Kanal implementiert ein schmales
  Channel-Protokoll (RX: `receive → AdifRecord`-artiges Normalisat;
  TX: `send(record)` mit eigenem Status/Retry) — **implementiert 13.12.2026**
  (`RXChannel`/`TXChannel`/`QSOFormatParser`, siehe Komponenten). Neue Kanäle =
  Protokoll implementieren + registrieren — Hub und Pipeline-Kern bleiben
  unangetastet. Konfigurierbar pro Kanal: aktiv/inaktiv, kanalspezifische
  Settings (Pfade, Ports), pro Cloud-TX zusätzlich Credentials.
- **Die zwei Stränge teilen den Record-Typ, aber nicht den State:**
  `AdifRecord` ist das gemeinsame Normalisat (macht Kanäle interoperabel),
  aber Dedupe/Store sind pro Strecke. Lektion vom 13.12.2026 (RUMlogNG
  mappt TIME_OFF in sein exportiertes `time_on`): RUMlogNG-Verifikation
  gehört in die Ingest-Strecke, nie in die Fan-out-Strecke.
- **Credentials:** API-Keys/Passwörter ausschließlich im macOS Keychain —
  nie im Repo, nie im Klartext in store.json/settings.json. Cloud-TX sind
  opt-in (Toggle pro Target). Datei-basierte TX (ADIF/Cabrillo) brauchen
  weder Netz noch Keychain — gute erste Protokoll-Erprobung nach Ingest.
- **UI-Folge:** Sidebar-RX/TX-Gruppierung implementiert 13./14.12.2026
  (RX: fldigi, N1MM UDP; TX: RUMlogNG, qrz.com; clublog 22.12.2026).

## Risiken & Security

- **Apple-Event-Berechtigung:** Beim ersten SaveAdif-Versuch macOS-Prompt; Hinweis über
  awaitingPermission-Badge + System-Settings-Link in Menüleiste und Hauptfenster
  (Setup-Wizard zurückgestellt, Entscheidung 15.12.2026). Ohne Freigabe → Status
  „Warte auf Berechtigung" + Retry-Mechanismus.
- **Privacy:** Keine externen Netzzugriffe in der Import-Pipeline.
  Cloud-TX (QRZ, ClubLog, …) sind opt-in mit Keychain-Credentials und
  ändern das — siehe Zielbild (Hub-and-Spoke). Bridge-Log und Archiv liegen per
  Default in `~/Documents/PT7MSbridge/` (nutzer-konfigurierbar), interne
  State-Dateien in `~/Library/Application Support/PT7MS Bridge/`.
  Klassifizierung (28.12.2026): QSO-Details sind public — der OP funkt
  über Kurzwelle, hält seine Daten auf qrz.com und legt QSOs dort ab;
  alles ist öffentlich einsehbar. Das Bridge-Log führt QSO-Daten deshalb
  unredigiert (Rohinhalte bei Parser-Skips bis ~300 Zeichen, pro
  UDP-Datagram bis 300 Zeichen im Observe, komplette Datagramme in der
  opt-in Raw-Archivierung); Redaktion ist kein Ziel, die
  Diagnosefähigkeit des Live-Loggings hat Vorrang.
- **UDP-Fan-out ohne Absender-Authentifizierung (Protokoll-Gegebenheit,
  akzeptiertes Restrisiko):** Der N1MM-Listener nimmt Broadcasts aus dem
  lokalen Netz an ( Quelle austauschbar, Entscheidung 14.12.2026;
  Absender-IP-Filter verworfen — Heimnetz-Bewertung, C-01 (a)). Möglich
  bleibt: gefälschte `<contactinfo>` schleust QSOs in die QRZ-Spiegelung
  ein (sichtbar, manuell löschbar); gefälschte `<contactdelete>` mit
  geratener Call+QSO-Zeit kann eine Entry entfernen (irreversibel). Die
  strikte GUID-Only-Delete-Policy (C-01 (b), WP-5) ist am Abend des
  15.12.2026 revidiert — RUMlogNG sendet im `<contactdelete>` keine GUID
  (Live-Befund), strikt GUID-only blockte alle realen Deletes. Match
  seither GUID-zuerst, sonst Call+QSO-Datum+Time (= Edit-Semantik).
  Schutzhülle: Store-Match Pflicht (die Bridge löscht nur selbst gesehene
  QSOs, nur mit bekanntem Upload-State), 2-s-Debounce, FETCH ±90 s +
  TYPE:ADIF-Filter, Truncation-Guard (C-06).
- **Nicht-Sandboxed:** Bewusste Entscheidung, da FSEvents+AppleEvents ohne Sandbox
  einfacher; restliches Risiko gering (keine Netzwerk-API, klare Input-Quelle =
  lokale ADIF-Datei).
- **fldigi-Sonderfälle:** fldigi schreibt log.adif teils kontinuierlich, der Watch muss
  Ende-der-Datei-Checks und Pause-/Resume-Situationen aushalten (kein Hard-Fail,
  sondern Graceful-Reschedule).

## Rollout / Migration

- **Interner Rollout (Meno): abgeschlossen** — die alten Agents
  (`com.AutoImport{,1,2}.plist`) waren hier längst manuell entfernt
  (verifiziert 24.12.2026: keine Plists in den LaunchAgents-Verzeichnissen,
  nichts geladen, Handler-Script weg). Das alte Repo `fldigi_rumlog` bleibt
  unangetastet als Archiv (Entscheidung 24.12.2026).
- **Externer Rollout (Upgrader):** Die App erkennt beim Start die alten
  Agents (`com.AutoImport.plist`, `com.AutoImport1.plist`,
  `com.AutoImport2.plist` in `~/Library/LaunchAgents/`) und zeigt solange
  einen Banner im Hauptfenster sowie einen Eintrag in Settings → Startup
  (Entscheidung 24.12.2026). Ein-Klick-Removal: `launchctl bootout
  gui/<uid>/<label>` („nicht geladen“ ist der Normalfall, ignorierbar) +
  Plist in den Papierkorb — reversibel, nichts wird zerstört. Frische
  Installationen: kein Legacy-Konflikt.
- **Testing:** Unit-Tests für Parser (inkomplette Records, Encoding) + Store (Dedupe),
  Integrationstest mit manuell hergestellter log.adif. **Test-Host (24.12.2026):**
  der Test-Target läuft mit TEST_HOST in der App — der App-Lifecycle startet im
  Test-Prozess die echten Engines; unter XCTest (Env-Check) starten sie bewusst
  NICHT, sonst werden die echten Pendings offered und die Keychain mit der
  Ad-hoc-Signatur des Test-Binaries gelesen (ACL-Mismatch → Passwort-Prompt
  bei jedem Testlauf).
- **Rollback:** entfällt — die Bridge ersetzt die Pipeline vollständig;
  Autostart läuft über SMAppService, nicht über launchd. Die alten Plists
  liegen im Archiv-Repo `fldigi_rumlog`.

## Offene Punkte

1. ~~App-Name~~ → **PT7MS Bridge** entschieden (12.12.2026).
2. ~~Store-Format~~ → **JSON** entschieden (12.12.2026).
3. **SaveAdif-Retry-Verhalten bei Dialogblockaden** (z.B. RUMlogNG hat Modal offen,
   SaveAdif failen/hängen möglich): Retry-Mechanismus definieren (2–3 Versuche, dann
   Warten + sichtbarer Fehlerstatus) — **Meno überlegt noch**.
4. ~~Notarization/Enrollment~~ → **Enrollment abgeschlossen** (22.12.2026,
   Membership aktiv, Zahlung erfolgreich) — Notarization nicht mehr blockiert;
   Developer-ID-Zertifikat + Notarytool-Profil stehen (22.12.2026);
   Release-Scripting steht (`scripts/release.sh`); erster Release-Lauf
   (v0.5.0) ausstehend.
5. ~~RUMlogNG automatisch mitstarten~~ → **entschieden und implementiert
   (25.12.2026):** Setting-Toggle „Start RUMlogNG automatically“ in
   Settings → Startup (Default **aus**) — der 5-s-Probe-Hook startet
   RUMlogNG per NSWorkspace, wenn sie down ist (max. ein Launch pro
   Down-Periode, der Loop-Schutz; nie Apple Events).
6. ~~Fan-out Phase 2b (Edit/Delete)~~ → implementiert und live bestätigt
   (14.12.2026, d5f4413); RUMlog-Protokoll und QRZ-Besonderheiten sind in
   Datenfluss 8 dokumentiert. ~~ClubLog-TX~~ → Phase 1 (INSERT-only)
   implementiert (22.12.2026), live bestätigt (23.12.2026, prod-Upload);
   API-Fakten verifiziert, Phase 2 konkretisiert
   (23.12.2026, siehe „Cloud-TX: Club Log“). ~~ClubLog Phase 2~~ →
   implementiert und live bestätigt (23.12.2026: remoteID-Retention +
   Delete-Mirroring, Recovery verzichtet — SSOT; QSO angelegt und
   gelöscht in Club Log und qrz.com). ~~UDP-In-Rollen-Verdrahtung~~ →
   implementiert (25.12.2026: Mode-Picker mit Live-Dispatch, Ingest-
   Store, Echo-Regel; 203 Tests grün, live verifiziert). Weiter: der
   Routing-Mode live testen (QSO auf 2333 im Mode Routing, die Cloud-
   Pending prüfen), Duplikat-REASON-Wording von QRZ im Live-Test
   verifizieren.
7. ~~File-In-Compare-Upload-Picker~~ → implementiert 25.12.2026,
   **26.12.2026 abgelöst:** der Upload-Picker ist entfernt — der
   Check läuft immer (obligatorisch), der bestätigte Delta-Import
   sendet nur nachweislich fehlende QSOs (siehe Upload-Invariante).
   ~~Club-Log-Query-Endpoint~~ → implementiert 26.12.2026
   (`POST /logs/{call}/qsos/query`, siehe „Cloud-TX: Club Log“);
   **Response-Shape live verifiziert (26.12.2026, Roh-Sample im
   bridge.log):** die Antwort trägt die Kontaktzeit unter `qsodate`
   (ISO 8601) und das Band als Meter-Nummer („40“ statt „40m“) — der
   Decoder liest jetzt `qsodate` (`datetime` als Fallback) und der
   Band-Vergleich toleriert die Meter-Nummern-Form (`bandsMatch`,
   „70cm“ matcht bewusst nicht gegen „70“). Diagnose-Logging bleibt:
   Kandidaten je Filter + Roh-Sample.
