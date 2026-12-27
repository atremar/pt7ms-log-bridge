---
title: Backlog — PT7MS Bridge
version: '0.71'
timestamp: '2026-12-26T21:21:43-0300'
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
☐ **Homebrew Tap** — optional, eigener Tap (Cask auf die Release-DMG), erst
  bei Nachfrage (Entscheidung 24.12.2026, design-doc)

## Zielbild (siehe design-doc „Hub-and-Spoke“)

☐ **TCC-Permission-Status nach General** — die Automation-Permission
  (Bridge → RUMlogNG) ist eine globale Tatsache, wird aber auf drei
  Kanalseiten einzeln angezeigt (fldigi, UDP-In-Ingest, File-In-Ingest,
  je Engine eine eigene Probe). Vorschlag 26.12.2026: General →
  Abschnitt „RUMlogNG“ mit granted/missing + System-Settings-Hinweis,
  eine geteilte Probe (Start, RUMlogNG down→up, nach Import-Fehlern),
  Kanalseiten ohne Automation-Fehleranzeige (pending/not-running
  bleiben). Befund aus T1.4 (26.12.2026).
☐ **Backfill-Bestätigung beim Target-Enable** — wenn das Aktivieren
  eines Cloud-Targets einen Rückstand nachliefert (ensureTargets-
  Backfill, Option B 26.12.2026), den Nutzer vorher fragen: „Backfill
  N earlier QSOs?“ — Kontrolle ohne das SSOT-Konvergenz-Feature zu
  opfern.
☐ **Retry failed uploads (Fan-out)** — failed Records sind terminal:
  kein Neu-Anbieten möglich, und ein korrigierter Re-Import läuft ins
  Dedupe (der Key enthält keine STATION_CALLSIGN). **Repro
  (26.12.2026):** 1. In RUMlogNG ein Log aktiv haben, das nicht dem
  Log der QSOs entspricht (z. B. PT7MS/M aktiv, die QSOs gehören zu
  PT7MS). 2. ADIF-Export ziehen — RUMlogNG stempelt die
  STATION_CALLSIGN des aktiven Logs. 3. File In → Compare → Check →
  Import-Button. 4. Der Upload resolvpt den Key des gestempelten Logs
  → qrz lehnt ab („QRZ Internal Error: Unable to add QSO to
  database“) → terminal `failed`. 5. Korrigierten Export (richtiges
  Log aktiv) neu importieren → der Dedupe überspringt (gleicher Key)
  → die failed States bleiben. **Fix-Richtung:** „Retry failed“ an
  der Fan-out-History/Routing-Seite; offen: wie die Metadaten
  (STATION_CALLSIGN) korrigiert werden können — Neuimport nach
  Dedupe-Reset oder per-Entry-Korrektur.
☐ **qrz „Internal Error“ — Retryability prüfen** — **Repro:** wie
  oben (Retry-failed-Item); qrz antwortet auf den INSERT mit
  RESULT=FAIL REASON=„QRZ Internal Error: Unable to add QSO to
  database“ → klassifiziert als rejected → terminal `failed`. Ein
  Server-seitiger Internfehler sollte vermutlich retryable sein
  (pending + Backoff, wie Clublogs „500 nach Write: denselben Write
  nicht sofort wiederholen“) — die Klassifikation dieses
  REASON-Musters prüfen.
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
