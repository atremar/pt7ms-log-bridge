---
  		title: Backlog — PT7MS Bridge
version: '0.57'
timestamp: '2026-12-24T09:23:47-0300'
type: backlog
created: '2026-12-12'
author: meno
project: pt7ms-log-bridge
status: active
---

# Backlog — PT7MS Bridge

> Arbeitsliste, priorisiert. Erledigtes wandert in die Git-Historie (Hygiene-Regel: Abgelöstes wird gelöscht).
> Status: ☐ offen / ◐ in Arbeit / ✔ erledigt (dann löschen im nächsten Commit)

## Review-Fixes (Three-Pass 2026-12-15, `docs/reviews/2026-12-15-review-consolidation-GLM.md`)

Priorität nach Konsolidierung Abschnitt 4; Entscheidungen vom 15.12.2026 eingearbeitet.
✔ Alle Working Packages umgesetzt (WP-1 bis WP-8, 15.12.2026) — 9/9 FIX-PLANNED
  erledigt; offen bleibt nur C-21 (WON'T-FIX bis zum exakten Live-Wording, an
  DesignDoc-Offenpunkt 6 verankert).

## Archiv (Entscheidung 14.12.2026)

✔ **Archiv-Zweck geklärt** — das Archiv ist reines Roh-Input-Backup der
  RX-Kanäle (fldigi-Batches, UDP-Datagramme), opt-in pro Strecke; TX
  archiviert nie; Clear berührt das Archiv nicht (Variante b, = aktuelles
  Verhalten, verifiziert). Details: design-doc „Archiv-Zweck“.

## Review-Tooling

☐ **Swift Three-Pass Review Prompts.md** — Review-Prompt-Vorlage für
  Swift (Three-Pass, Muster: `docs/reviews/2026-12-15-review-consolidation-GLM.md`)
  als Datei anlegen, wenn der nächste Review ansteht (angekündigt
  23.12.2026).

## Distribution

☐ **GitHub Release v0.5.0** — `scripts/release.sh` laufen lassen, DMG +
  SHA256 als Release-Assets an Tag `v0.5.0` hängen, Release Notes schreiben
  (Tag steht schon, 24.12.2026)
☐ **App-Icon + Assets.xcassets** — eigenes Icon statt Systemsymbol
☐ **Login-Item / Autostart** — SMAppService; Platzhalter-Toggle (disabled)
  steht in General → Startup; installierbare Release steht jetzt (v0.5.0) —
  Implementierung umsetzbar
☐ **About: echten GitHub-Link einsetzen** — Repo existiert: Link im Code auf
  `github.com/atremar/pt7ms-log-bridge` korrigieren (stand vorher auf
  `github.com/meno/…`)
☐ **docs/release.md** — Runbook für den Release-Ablauf (Tag → release.sh →
  gh release create); Entscheidungen stehen im design-doc
  „Distribution-Entscheidungen“
☐ **CONTRIBUTING.md** — zurückgestellt bis zum ersten externen Contributor
  (Entscheidung 24.12.2026; README + design-doc decken Build/Architektur ab)
☐ **Homebrew Tap** — optional, eigener Tap (Cask auf die Release-DMG), erst
  bei Nachfrage (Entscheidung 24.12.2026, design-doc)

## Zielbild (siehe design-doc „Hub-and-Spoke“)

☐ **ADIF-Abgleich: RUMlogNG-Bestand → Cloud-Reconciliation** —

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
☐ **WSJT-X-UDP-Quelle klären** — RUMlogNG vs. WSJT-X direkt; Port default 2237,
  Meno: 2222
☐ **Datei-RX/TX: ADIF + Cabrillo** — Import (RX; Rolle: Rückimport →
  Ingest nach RUMlogNG — der Cloud-Abgleich ist das eigene
  ADIF-Abgleich-Item) und Export (TX); gute Protokoll-Erprobung ohne
  Netz-/Keychain-Bedarf
☐ **Dedupe-Semantik fortgesetzte QSOs** — Erkenntnisse 13.12.2026: fldigis TIME_ON ist stabil (Minuten-auflösend, Sekunden 00, ADIF-legal), kein Rewrite-Risiko; RUMlogNG mappt unsere TIME_OFF in sein exportiertes `time_on`. Offen: zwei Records mit identischem TIME_ON, aber verschiedener TIME_OFF (Doppel-Start nach Restart) werden vom Store-Key als Duplikat behandelt — Entscheidung: TIME_OFF in Key? Toleranz? Operator-Verhalten dokumentieren?
