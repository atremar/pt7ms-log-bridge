---
title: Backlog — PT7MS Bridge
version: '0.88'
timestamp: '2026-12-29T06:52:00-0300'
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
☐ **Watchfolder-Check-Queue** — bei schnellen aufeinanderfolgenden Drops
  laufen die Auto-Starts in die laufende Compare-Check: „logbook check
  already running — ignored“ (TC5-Befund 29.12.2026: 3 von 5 Checks
  verworfen, nur die erste Datei wurde geprüft; die Records der
  verwerfenen Starts sind verloren, da der Channel-Load vom nächsten
  File überschrieben wird). Fix-Richtung: die Watchfolder-Auto-Starts
  serialisieren (Queue im Watchfolder oder im Dry-Run-Engine), sodass
  je Datei ein Check läuft. Randfall: Datei N+1 ersetzt den Channel-
  Load von N vor dessen Start — dann ist Ns Check obsolet und die
  Queue darf N verwerfen (nur der letzte Stand zählt).
☐ **Entity-dekodierte Calls: RUMlogNG-Parser als Rest-Konsument** —
  XMLParser decodiert Entities in N1MM-Paketen (`<call>&lt;script&gt;</call>` →
  Call mit `<`/`>`); der Wert läuft unangetastet durch ADIF-Rendering
  (längenpräfixiert = valides ADIF). **Teilbefund 29.12.2026 (TC1/TC1b,
  `docs/test-cases.md` Phase 7):** QRZ-Server = **WAF-403** (der Call
  erreicht die Logbook-DB nicht; Discriminator: benigner Upload mit
  demselben Key erfolgreich), Dedupe-Key-Semantik = uppercased/distinkt
  ✔. Offen bleibt nur der RUMlogNG-Parser als dritter Konsument —
  testbar über den Watchfolder mit einer Ingest-Variante des Corpus
  (TC5-Mechanik, `ingest-smoke`-Muster). Befund aus dem adversarialen
  Parser-Corpus (28.12.2026).
