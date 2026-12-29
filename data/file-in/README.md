---
title: File-In Test Corpus
version: '0.1'
timestamp: '2026-12-29T04:25:00-0300'
type: note
created: '2026-12-29'
author: meno
project: pt7ms-log-bridge
status: active
---

# File-In Test Corpus (`data/file-in/`)

Handgebaute ADIF-Dateien für Live-Tests durch **File In** (Hauptfenster →
RX → File In). Zweck: End-to-End-Verhalten, das die In-Memory-Corpus-Tests
(`ParserAdversarialTests`) nicht abdecken können — Datei-Level-Fälle
(BOM, CRLF, EOR) und das Verbraucherverhalten von RUMlogNG und qrz.com
bei Sonderaufrufen. Alle Calls synthetisch (`TEST…`, `HB9HID` als
bekannter Live-Quirk-Fall), keine echten QSO-Daten.

Alle Records tragen `STATION_CALLSIGN: PT7MS/M` — der Compare-Check
wählt den API-Key per Station-Call, und für PT7MS/M ist ein Key im
Keychain verifiziert (erfolgreiche Fan-out-Uploads 27.12.2026).

## Modus-Disziplin (wichtig)

- **Compare only** für alle feindlichen/Format-Fälle — Compare ist
  read-only (kein Upload, keine Dedupe-Writes). Ein versehentlicher
  Ingest würde Müll-Calls ins echte RUMlogNG-Log schreiben und an die
  aktivierten Cloud-Logbücher fan-outen.
- **Ingest** nur mit `ingest-smoke.adif` (benigner TEST-Call) und nur
  mit eigenem GO.

## Ablauf pro Datei

1. Bridge-Hauptfenster → RX → File In, Mode **Compare**
2. „Import ADIF file…" → Datei wählen (nur Parsen, „N QSOs detected")
3. „Check logbooks for missing QSOs" → Report lesen
4. Befund hier im README ergänzen (Datum + Beobachtung)

## Dateien

| Datei | Fall | Erwartung (Parse) | Mode |
|---|---|---|---|
| `entity-call.adif` | Call wörtlich `<script>` (7) + escaped `&lt;script&gt;` (13) — Backlog-Findung 28.12.2026 | 2 Records erkannt; Call unverändert | Compare only |
| `portable-prefix.adif` | `F/HB9HID`, `HB9HID/P`, `EA8/TEST1` — QRZ speichert Basis-Rufzeichen (Live-Quirk) | 3 Records erkannt | Compare only |
| `malformed-mixed.adif` | fehlende BAND, QSO_DATE=20261399, unbekannte Felder, Record ohne EOR | 4 Records (oder fewer — Skip-Verhalten ist Teil des Tests) | Compare only |
| `encoding-bom-crlf.adif` | UTF-8-BOM, CRLF, Umlaut im NAME | 2 Records, NAME „Müller" intakt | Compare only |
| `no-eor.adif` | Record ohne abschließendes EOR | 1 Record oder Skip — Verhalten dokumentieren | Compare only |
| `empty.adif` | 0 Bytes | 0 Records, kein Fehler | Compare only |
| `ingest-smoke.adif` | benigner TEST9-Record | 1 Record; Ingest → RUMlogNG + Fan-out | Ingest ok (mit GO) |

## Befunde

(noch keine — werden bei den Testläufen ergänzt)