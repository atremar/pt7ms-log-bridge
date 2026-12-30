---
title: Backlog — PT7MS Bridge
version: '0.93'
timestamp: '2026-12-30T11:44:07-0300'
type: backlog
created: '2026-12-12'
author: meno
project: pt7ms-log-bridge
status: active
---

# Backlog — PT7MS Bridge

> Arbeitsliste, priorisiert — **8 offene Items**. Erledigtes wandert in
> die Git-Historie (Hygiene: Abgelöstes wird gelöscht, nicht abgehakt).
> Status: ☐ offen · ◐ in Arbeit · ✔ erledigt (dann löschen)
>
> Details und Entscheidungen leben in `design-doc.md` und
> `test-cases.md` — hier steht der Fahrplan, nicht die Begründung.

## Zielbild (Hub-and-Spoke — siehe design-doc)

☐ **Weitere Cloud-TX-Ziele**
  hamqth.com, hrdlog.net, eqsl.cc. *Muster steht:* QRZ Phase 2a/2b
  live, Club Log REST v1 live (23.12.2026).

☐ **ADIF-Abgleich: RUMlogNG-Bestand → Cloud-Reconciliation**
  RUMlogNG-ADIF-Export als Fan-out-Quelle: Re-Upload des Bestands an
  die aktivierten Cloud-TX — Server-Dedupe macht es idempotent, die
  Antworten sind der Report. Club Log via Batch (live), QRZ via
  INSERT-Schleife. *Offen:* UI-Ort (File-In-Rolle vs. eigener
  Abgleich-Eingang). Kein freies RX→Cloud-Routing (design-doc
  „ADIF-Rollen“).

☐ **Datei-RX/TX: ADIF + Cabrillo**
  Cabrillo-Parser (Contest-Log-Import) + ADIF-Export (TX) — gute
  Protokoll-Erprobung ohne Netz-/Keychain-Bedarf. *Live schon:*
  ADIF-Import (Rückimport + Compare) via File In.

☐ **Entity-Calls: RUMlogNG-Parser als Rest-Konsument**
  Der letzte offene Konsument für Calls mit `<`/`>`. *Teilbefund
  (TC1, 29.12.2026):* QRZ-Server = WAF-403 ✔, Dedupe-Key ✔ — Details
  in `test-cases.md` Phase 7. *Testweg:* Watchfolder + Ingest-Variante
  des Corpus (`ingest-smoke`-Muster).

## Sonstiges

◐ **Sparkle Autoupdate**
  Framework via SPM, EdDSA-Keys, Appcast auf GitHub Pages (gh-pages),
  ZIP als Release-Asset. Research erledigt (29.12.2026); Entscheidungen
  30.12.2026 (design-doc „Auto-Update (Sparkle 2)“); Umsetzung in
  Arbeit — offen: EdDSA-Keys erzeugen, Pages aktivieren, Erstrainbau.

☐ **README: Installationsanweisung**
  Download Link, App in Programme kopieren — für Laien.

☐ **README: RUMlogNG-Konfiguration**
  UDP-Screenshots; farbige QSOs möglich?

☐ **Design-Doc aufräumen**
  Zu viel Text, unleserlich — straffen/strukturieren.

## Pflege

- Neue Testfälle → `test-cases.md` Phase 7; neue Features → hier.
- Nach jedem Fix: betroffene Cases erneut fahren (kein Full Wipe
  nötig, außer nach Store-Format-Änderungen).
- ✘-Befunde wandern ins Backlog (Fix-Item), die Ergebnis-Zeile in
  `test-cases.md` verweist darauf.
