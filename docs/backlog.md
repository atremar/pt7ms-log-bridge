---
title: Backlog — PT7MS Bridge
version: '1.06'
timestamp: '2026-12-31T18:34:47-0300'
type: backlog
created: '2026-12-12'
author: meno
project: pt7ms-log-bridge
status: active
---

# Backlog — PT7MS Bridge

> Arbeitsliste, priorisiert — **11 offene Items**. Erledigtes wandert in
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
  INSERT-Schleife.   *Offen:* UI-Ort (File-In-Rolle vs. eigener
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

☐ **README: Installationsanweisung**
  Download Link, App in Programme kopieren — für Laien.

☐ **README: RUMlogNG-Konfiguration**
  UDP-Screenshots; farbige QSOs möglich? 

  **README: STATION_CALLSIGN-Pflicht**:
  taucht „NO STATION_CALLSIGN“ auf, ist „My callsign“ in RL
  (Preferences → General) nicht konfiguriert — eintragen + **RL-
  Neustart**, dann tragen neue Broadcasts das Feld; README-Abschnitt
  mit Screenshot der RL-Preferences (im UDP-In-Kapitel).

☐ **Colorcode: Swatch-Picker zeigt Farben falsch** — ◐-Stand: die
  Funktionalität ist fertig und getestet (Settings-Feld
  `rumlogColorcode`, SaveAdif-Injektion vor jedem `<EOR>`,
  Round-Trip live bestätigt, 2 Tests; Picker „Off/Color 1–9“ auf der
  Target: RUMlogNG-Seite). **Offen: die farbigen Rechtecke im Menü
  rendern abgedunkelt** („kackbraun bis schwarz, Nuancen sichtbar“) —
  drei Versuche ohne Erfolg: NSColor(Color)-Brücke (linear/sRGB-
  Missverständnis), isTemplate=false (Menü-Tint), explizites sRGB-
  CGImage. Vermutung: die macOS-Menü-Renderpipeline tintet Menü-Icons
  selbst. Auswege: Text-only-Picker mit Hex im Label, oder Swatches
  außerhalb des Menüs (Farbfeld-Reihe in der Settings-Row). Der
  Colorcode selbst funktioniert — nur die Picker-Darstellung hakt.

☐ **UI: Bridge-Icon zur Geltung bringen** — (Klärung: App-Icon oder
  Menübelt-Icon?)

☐ **File In: Compare gegen RUMlogNG** — RUMlogNG als presence-checkable
  Target (analog qrz/clublog, Transport = ReadAdif/SaveAdif statt
  HTTP). Research fertig: research/file-in-compare-rumlogng.md —
  Blocker gelöst (ReadAdif ist qso_date-anchored, offenes Fenster →
  Anker = frühestes Datei-qso_date), offen: Seed-Semantik + UI.

☐ **About-Seite: Sponsor-Link**
  GitHub-Sponsorship neben dem GitHub-Link (Sponsors-Profil ist
  aktiv, FUNDING.yml liegt auf main).

◐ **Design-Doc aufräumen** — Straffung in 4 Pässen (je GO):
  ~~1. UI-Architektur 271→~130~~ → **Pass 1 erledigt (31.12.):
  271→215** — die IST-Dichte ist höher als geschätzt, Gesamtziel
  realistisch ~1000–1050 (vorher 1351). **Nächster Pass: 2 (Zielbild
  308→~180)**, dann 3 (Datenfluss + Datenmodell) und 4 (Offene Punkte
  + Rest). Prinzip: IST-Zustand + datierte Entscheidungen bleiben;
  Akkretions-Ketten, Historie und Cross-Section-Duplikate fliegen
  (Git/Worklog tragen sie); Research-Details → docs/research/. Review
  per git diff (uncommitted bis GO commit).

## Pflege

- Neue Testfälle → `test-cases.md` Phase 7; neue Features → hier.
- Nach jedem Fix: betroffene Cases erneut fahren (kein Full Wipe
  nötig, außer nach Store-Format-Änderungen).
- ✘-Befunde wandern ins Backlog (Fix-Item), die Ergebnis-Zeile in
  `test-cases.md` verweist darauf.
