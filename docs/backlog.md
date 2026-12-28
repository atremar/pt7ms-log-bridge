---
title: Backlog — PT7MS Bridge
version: '0.78'
timestamp: '2026-12-28T20:33:10-0300'
type: backlog
created: '2026-12-12'
author: meno
project: pt7ms-log-bridge
status: active
---

# Backlog — PT7MS Bridge

> Arbeitsliste, priorisiert. Erledigtes wandert in die Git-Historie (Hygiene-Regel: Abgelöstes wird gelöscht).
> Status: ☐ offen / ◐ in Arbeit / ✔ erledigt (dann löschen im nächsten Commit)

## Distribution

☐ **Globaler Hotkey ⌃⌥B — Bridge öffnen** — systemweiter Hotkey
  (Control-Option-B) öffnet das Bridge-Fenster aus jedem Programm;
  konfigurierbar in den Settings. Umsetzung: Carbon
  RegisterEventHotKey (~50 Zeilen, keine Dependency — das HotKey-SPM-
  Paket wäre die erste fremde Dependency, Carbon kann es nativ).
  Dokumentiert in README + Popover.
☐ **Homebrew Tap** — optional, eigener Tap (Cask auf die Release-DMG), erst
  bei Nachfrage (Entscheidung 24.12.2026, design-doc)

## UI Polish

Katalog aus der UI-Review 28.12.2026 (Vorschlag steht, Umsetzung Stück für
Stück nach GO). Bewusst nicht angetastet: die design-doc-Entscheidungen
(Dreisprache der Dots, Sidebar ohne Gruppen-Header, Popover ohne Settings).

☐ **Popover: „Open Bridge…“ als primäre Aktion** — `MenuBarView.swift`:
`.buttonStyle(.borderedProminent)` für Open Bridge…, Quit bleibt plain.
☐ **Popover: Last-Import-Stamp ohne Kontext** — `MenuBarView.swift`: die
schwebende Zeit unter der fldigi-Zeile ist ohne Label mehrdeutig; Präfix
„last import“ oder Integration in die Statistikzeile.
☐ **History: Status-Dot ohne Erklärung** — `MainWindow.swift` `HistoryList`:
Dot in Spalte 1 ohne Tooltip; `.help()` mit imported/pending/error je Zeile.
☐ **Routing: Node-Karten ohne Hover-Feedback** — `RoutingView.swift`
`RoutingNode`: Cursor wird zur Hand, die Karte reagiert nicht; subtile
Border-/Hintergrund-Aufhellung beim Hover (Karten sind die Navigation).
☐ **„clublog.org“ vs. „Clublog“** — `MainWindow.swift` AboutView: überall
sonst „Clublog“; About vereinheitlichen.
☐ **File In: Start-Button nicht als primäre Aktion erkennbar** —
`MainWindow.swift` `FileInStatusSection`: „Check logbooks for missing
QSOs“ / „Import into RUMlogNG“ optisch gleichwertig mit „Import ADIF
file…“; Start-Button `.borderedProminent`, File-Picker `.bordered`.

## Zielbild (siehe design-doc „Hub-and-Spoke“)

☐ **qrz „Internal Error“ — Retryability prüfen** — **Repro
  (26.12.2026):** RUMlogNG-Export mit falschem Log-Stempel (PT7MS/M
  aktiv, QSOs gehören zu PT7MS) via File In importieren → der INSERT
  antwortet RESULT=FAIL REASON=„QRZ Internal Error: Unable to add QSO
  to database“ → klassifiziert als rejected → terminal `failed`. Ein
  Server-seitiger Internfehler sollte vermutlich retryable sein
  (pending + Backoff, wie Clublogs „500 nach Write: denselben Write
  nicht sofort wiederholen“) — die Klassifikation dieses
  REASON-Musters prüfen. (Der Metadaten-Fall selbst ist mit „Forget +
  korrigierter Re-Import“ ab 26.12.2026 abgedeckt.)
☐ **Weitere Cloud-TX-Ziele** — hamqth.com, hrdlog.net, eqsl.cc als
  Kandidaten; Muster steht (QRZ Phase 2a/2b live, Club Log REST v1
  Phase 1 live, 23.12.2026)
☐ **ClubLog-Backfill über Batch** — Enable-Backfill läuft als 1 Request
  pro QSO; API-Regel verlangt `POST /qso/batch` (bis 100 QSOs = 1
  Request) für Backlogs.
☐ **ADIF-Abgleich: RUMlogNG-Bestand → Cloud-Reconciliation** —
  RUMlogNG-ADIF-Export als Fan-out-Quelle (statischer Broadcast-Ersatz,
  SSOT per Konstruktion): Re-Upload des Bestands an die aktivierten
  Cloud-TX; Server-Dedupe macht es idempotent — die Antworten sind
  der Report (created = fehlte, duplicate/updated = schon da). Club
  Log via `POST /qso/batch` (siehe Backfill-Item), QRZ via
  INSERT-Schleife (kein Batch-API). Dedupe doppelt: Fanout-Store +
  Server. UI-Ort offen (RX „ADIF-Datei“ mit Rollenwahl vs. eigener
  Abgleich-Eingang). Kein freies RX→Cloud-Routing (Entscheidung
  23.12.2026, design-doc „ADIF-Rollen").
☐ **Datei-RX/TX: ADIF + Cabrillo** — Cabrillo-Parser (Contest-Log-Import)
  und ADIF-Export (TX); gute Protokoll-Erprobung ohne Netz-/Keychain-
  Bedarf. ADIF-Import (Rückimport + Compare) ist mit File In live
  (25./26.12.2026).
☐ **Entity-dekodierte Calls: End-to-End-Verhalten prüfen** — XMLParser
  decodiert Entities in N1MM-Paketen (`<call>&lt;script&gt;</call>` →
  Call mit `<`/`>`); der Wert läuft unangetastet durch ADIF-Rendering
  (längenpräfixiert = valides ADIF) in RUMlogNG-SaveAdif und QRZ-INSERT.
  Prüfen: Konsumenten-Verhalten (RUMlogNG-Parser, QRZ-Server,
  Dedupe-Key-Semantik). Befund aus dem adversarialen Parser-Corpus
  (28.12.2026).
