---
title: Backlog — PT7MS Bridge
version: '0.86'
timestamp: '2026-12-29T06:18:33-0300'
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

## Zielbild (siehe design-doc „Hub-and-Spoke“)

☐ **Weitere Cloud-TX-Ziele** — hamqth.com, hrdlog.net, eqsl.cc als
  Kandidaten; Muster steht (QRZ Phase 2a/2b live, Club Log REST v1
  Phase 1 live, 23.12.2026)
☐ **ADIF-Abgleich: RUMlogNG-Bestand → Cloud-Reconciliation** —
  RUMlogNG-ADIF-Export als Fan-out-Quelle (statischer Broadcast-Ersatz,
  SSOT per Konstruktion): Re-Upload des Bestands an die aktivierten
  Cloud-TX; Server-Dedupe macht es idempotent — die Antworten sind
  der Report (created = fehlte, duplicate/updated = schon da). Club
  Log via `POST /qso/batch` (bis 100 QSOs = 1 Request, live), QRZ via
  INSERT-Schleife (kein Batch-API). Dedupe doppelt: Fanout-Store +
  Server. UI-Ort offen (RX „ADIF-Datei“ mit Rollenwahl vs. eigener
  Abgleich-Eingang). Kein freies RX→Cloud-Routing (Entscheidung
  23.12.2026, design-doc „ADIF-Rollen“).
☐ **Datei-RX/TX: ADIF + Cabrillo** — Cabrillo-Parser (Contest-Log-Import)
  und ADIF-Export (TX); gute Protokoll-Erprobung ohne Netz-/Keychain-
  Bedarf. ADIF-Import (Rückimport + Compare) ist mit File In live
  (25./26.12.2026).
☐ **SettingsStore-File-Watcher** — `settings.json` watchen (gleiches
  DispatchSource-Muster wie der File-In-Watchfolder): bei externer
  Änderung neu laden und `.settingsChanged` posten — dann sind
  on-the-fly-Edits von außen wirklich äquivalent zur UI (die Engines
  ziehen live nach). Motivation: autonome Test-Konfiguration ohne
  Stop/Edit/Start-Zyklen (Phase 7, `docs/test-cases.md`). Randfälle
  klären: Eigenes Schreiben der Datei (Update-Loop vermeiden —
  Reload nur bei geändertem Inhalt), Race mit UI-Edits. Entscheidung
  29.12.2026.
☐ **Entity-dekodierte Calls: End-to-End-Verhalten prüfen** — XMLParser
  decodiert Entities in N1MM-Paketen (`<call>&lt;script&gt;</call>` →
  Call mit `<`/`>`); der Wert läuft unangetastet durch ADIF-Rendering
  (längenpräfixiert = valides ADIF) in RUMlogNG-SaveAdif und QRZ-INSERT.
  Prüfen: Konsumenten-Verhalten (RUMlogNG-Parser, QRZ-Server,
  Dedupe-Key-Semantik). Befund aus dem adversarialen Parser-Corpus
  (28.12.2026).
