---
title: Backlog — PT7MS Bridge
version: '0.64'
timestamp: '2026-12-25T18:10:27-0300'
type: backlog
created: '2026-12-12'
author: meno
project: pt7ms-log-bridge
status: active
---

# Backlog — PT7MS Bridge

> Arbeitsliste, priorisiert. Erledigtes wandert in die Git-Historie (Hygiene-Regel: Abgelöstes wird gelöscht).
> Status: ☐ offen / ◐ in Arbeit / ✔ erledigt (dann löschen im nächsten Commit)

## Review-Tooling

☐ **Swift Three-Pass Review Prompts.md** — Review-Prompt-Vorlage für
  Swift (Three-Pass, Muster: `docs/reviews/2026-12-15-review-consolidation-GLM.md`)
  als Datei anlegen, wenn der nächste Review ansteht (angekündigt
  23.12.2026).

## Distribution

☐ **App-Icon + Assets.xcassets** — eigenes Icon statt Systemsymbol
☐ **File-In-Compare Dry run** — kein Upload: der FETCH-Vergleich gegen
  den Cloud-Ist-Zustand (qrz.com zuerst — die Delete-Pfad-Maschinerie;
  Club Log mit dem Query-Endpoint, siehe nächstes Item)
☐ **Club-Log-Query-Endpoint** — `POST /logs/{call}/qsos/query`
  implementieren (bisher „bewusst nicht genutzt — SSOT“); der legitime
  erste Einsatz: der File-In-Compare-Dry-Run
☐ **Homebrew Tap** — optional, eigener Tap (Cask auf die Release-DMG), erst
  bei Nachfrage (Entscheidung 24.12.2026, design-doc)

## Zielbild (siehe design-doc „Hub-and-Spoke“)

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
  23.12.2026, design-doc „ADIF-Rollen“).
☐ **Datei-RX/TX: ADIF + Cabrillo** — Import (RX; Rolle: Rückimport →
  Ingest nach RUMlogNG — der Cloud-Abgleich ist das eigene
  ADIF-Abgleich-Item) und Export (TX); gute Protokoll-Erprobung ohne
  Netz-/Keychain-Bedarf
☐ **Dedupe-Semantik fortgesetzte QSOs** — Erkenntnisse 13.12.2026: fldigis TIME_ON ist stabil (Minuten-auflösend, Sekunden 00, ADIF-legal), kein Rewrite-Risiko; RUMlogNG mappt unsere TIME_OFF in sein exportiertes `time_on`. Offen: zwei Records mit identischem TIME_ON, aber verschiedener TIME_OFF (Doppel-Start nach Restart) werden vom Store-Key als Duplikat behandelt — Entscheidung: TIME_OFF in Key? Toleranz? Operator-Verhalten dokumentieren?
