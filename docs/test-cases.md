---
title: Test Cases — PT7MS Bridge
version: '2.9'
timestamp: '2026-12-29T06:57:49-0300'
type: test-plan
created: '2026-12-26'
author: meno
project: pt7ms-log-bridge
status: active
---

# Test Cases — PT7MS Bridge

> Systematische End-to-End-Szenarien für einen Qualifikationslauf ab
> leerem Bestand (Full Wipe). Reihenfolge so gebaut, dass spätere Phasen
> auf früheren aufbauen — Abkürzen nur nach vorne, nie mitten durch.
>
> **Ergebnis-Protokoll:** je Testfall eine Ergebnis-Zeile
> (`☐ offen · ✔ bestanden (Datum) · ✘ fehlgeschlagen — Befund`).
> Die technischen Beweise liegen im `bridge.log`
> (`~/Documents/PT7MSbridge/bridge.log`) — das Urteil hier referenziert
> die Logzeile. Beobachtungsflächen: Bridge-Kanalseiten (Status, History,
> Dots), Menü-Bar-Icon, RUMlogNG-Logfenster, qrz.com/Club-Log-Web-UI.
>
> App-Bezeichnungen stehen auf Englisch, wie sie in der UI erscheinen.

## Testlauf 1 — 26.12.2026

Build: `5b9ca25` · v0.7.0-Debug (Developer-ID-signiert) · 235 Unit-Tests grün
Vorbedingung: Full Wipe (Phase 0) ausgeführt
Fix während des Laufs (26.12. ~12:50): fldigi Re-Arm-Catch-up — die
Recovery liest die frisch erzeugte log.adif jetzt sofort (T1.1); lokale
Builds ab diesem Fix haben 236 Unit-Tests grün.
Bekannt: bestehende `settings.json` trägt `fileInCompareTargets: ["qrz"]` — das
Clublog-Toggle einmal anklicken (T0.3), sonst prüft Compare nur qrz.
Erwartet: beim ersten Keychain-Zugriff **ein** Passwort-Prompt (alte ACL der
Ad-hoc-Binary) → „Always Allow" → danach dauerhaft ruhig.

---

## Phase 0 — Reset & Baseline

### T0.1 Full Wipe

**Ziel:** definierter Nullzustand über alle Systeme.

**Schritte:**
1. qrz.com: Web-UI → Logbook → alle QSOs löschen.
2. Club Log: Web-UI → Logbook → alle QSOs löschen.
3. RUMlogNG: Log leeren (alle QSOs entfernen).
4. Bridge: je Kanalseite die History leeren — fldigi (Reset all…), UDP In
   (Reset all…), N1MM UDP (Reset all…), File In Ingest (Reset all…) und
   Clear report…; Routing-Seite: Fan-out-History leeren (geteilter Store).
   Dazu `~/.fldigi/temp/log.adif` leeren — der Watcher pollt beim Arm
   sofort, alte Reste würden sonst beim ersten Start als Import
   reinlaufen und T1.1 verfälschen.
5. Bridge beenden und neu starten (clean runtime state).
6. Position im `bridge.log` notieren (oder Datei umbenennen/archivieren),
   damit neue Beweise eindeutig sind.

**Erwartet:** alle Zähler 0, alle Histories leer, keine Fehlermeldungen beim
Start; qrz/Clublog/RUMlogNG Web-UI zeigen leere Logbücher.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T0.2 Baseline: alles aus

**Ziel:** die Ruhe-Zustände stimmen.

**Schritte:** alle RX-Toggles aus (fldigi, UDP In, N1MM UDP), beide Cloud-TX
aus, RUMlogNG nicht laufen lassen.

**Erwartet:** Menü-Bar-Icon grau/neutral; jede Kanalseite zeigt „Off“ bzw.
den Disabled-Zustand (grau), keine roten Dots, keine Fehler im bridge.log.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T0.3 Settings-Übernahme prüfen

**Ziel:** die bestehende settings.json trägt die neuen Felder sauber.

**Schritte:** File In → Settings öffnen; bei Compare die Target-Toggles
ansehen (qrz an, Clublog aus — Legacy-Bestand), Clublog-Toggle einmal
an- und stehen lassen (qrz + clublog ausgewählt).

**Erwartet:** Toggle-Zustand bleibt über Bridge-Restart erhalten
(neu: `fileInCompareTargets: ["qrz","clublog"]` in der settings.json).

**Ergebnis:** ✔ bestanden (26.12.2026)

---

## Phase 1 — fldigi → RUMlogNG (Klassiker)

### T1.1 Erster Import

**Ziel:** der Grundpfad fldigi → Bridge → RUMlogNG.

**Schritte:** fldigi-Toggle an; in fldigi 1 QSO loggen (log.adif schreiben).

**Erwartet:** bridge.log „parsed/imported“; RUMlogNG-Logfenster zeigt den
QSO; fldigi-History: 1 imported; Menü-Bar fldigi-Status grün (receiving);
`log.adif` wird nach dem Import geleert (`clearSourceAfterImport`,
Default an) — fldigis Logbook-Datei bleibt unberührt.

**Ergebnis:** ✔ bestanden (26.12.2026, nach Re-Arm-Fix) — Bridge-Neustart:
QSO wird per Start-Catch-up geholt; RUMlogNG down → pending, nach dem
Start importiert (der 5-s-Probe-/Retry-Timer, der „Augenblick“ ist
normal); und der Fix-Pfad: Bridge down, log.adif gelöscht, Bridge up,
QSO geloggt → sofort importiert. Erstdurchlauf ✘ siehe oben.

### T1.2 Duplikat

**Ziel:** Dedupe über den Store-Key.

**Schritte:** denselben QSO in fldigi erneut loggen (gleiche Zeit, gleicher
Call — z. B. Log-Zeile duplizieren).

**Erwartet:** bridge.log meldet Duplikat/skipped; RUMlogNG bekommt keinen
zweiten Eintrag; History-Zähler unverändert.

**Semantik (Entscheidung 26.12.2026, strict Key bleibt):** der Dedupe-Key
ist `CALL|QSO_DATE|TIME_ON|BAND|MODE` (spiegelt RUMlog „No Dupes“) —
gleicher Zeitstempel = Duplikat, anderer Zeitstempel = neuer QSO. Die
Bridge rät nicht (SSOT: der sendende Logger entscheidet); ein Re-Log nach
einem fldigi-Restart erzeugt einen Zweitrecord in RUMlogNG, der über den
Delete-Mirror selbstheilt (T2.6). Keine Toleranz, keine Konfiguration.

**Ergebnis:** ✔ bestanden (26.12.2026, nach Logzeilen-Fix) — gleicher
Zeitstempel: Duplikat erkannt, Logzeile „fldigi: 1 duplicate(s) ignored
(already imported).“ erschien. Erstdurchlauf ✘ (stummes Dedupe) siehe oben.

### T1.3 RUMlogNG down → pending → Retry

**Ziel:** die Warteschlange und der Retry-Timer.

**Schritte:** RUMlogNG beenden; 1 QSO in fldigi loggen; warten (15-s-Raster);
RUMlogNG starten.

**Erwartet:** QSO bleibt pending (History + Status), Hinweis „RUMlogNG is not
running"; nach dem Start wird er innerhalb der Retry-Frist importiert — ohne
manuelles Zutun.

**Ergebnis:** ✔ bestanden (26.12.2026) — pending, nach dem RUMlogNG-Start
importiert. Befund: 60 s Retry „nichts für Ungeduldige" → Retry-Intervall
der Ingest-Engines auf 15 s gesetzt (26.12.2026; gilt für fldigi, UDP-In-
Ingest und File-In-RUMlogNG-Ingest; Fan-out-Backoff zu den Clouds bleibt).

### T1.4 TCC-Automation-Permission fehlt

**Ziel:** die Automation-Permission (Bridge → RUMlogNG) und ihre
Wiederherstellung sichtbar machen.

**Schritte:** System Settings → Privacy & Security → Automation →
PT7MS Bridge → den RUMlogNG-Schalter **aus** (alternativ
`tccutil reset AppleEvents com.atremar.pt7ms.bridge`); beobachten;
Schalter wieder **an**.

**Erwartet:** sichtbarer Hinweis an der Kanalseite (automation error),
QSOs bleiben pending; nach Erteilung der Permission läuft der Import.

**Ergebnis:** ✔ bestanden (26.12.2026) — Deaktiviert: „fldigi automation
error" sichtbar, QSO pending; Aktiviert: Import erfolgreich. UX-Befund:
die Warnung gehört nicht auf die Kanalseite — die Permission ist global
(Bridge → RUMlogNG) und betrifft alle Ingest-Channels; der Umzug nach
General steht im Backlog (26.12.2026).

---

## Phase 2 — RUMlogNG-Broadcast → Fan-out → Clouds (SSOT-Pfad)

**Vorbereitung:** N1MM-UDP-Toggle an (Port 12060); RUMlogNG UDP-Broadcast
aktivieren (N1MM-Format → 12060); qrz.com-Toggle an (API-Key in der
Keychain), Clublog-Toggle an (Token in der Keychain).

### T2.1 Erster Cloud-Upload (qrz)

**Ziel:** Broadcast-Beleg → Upload-Trigger.

**Schritte:** 1 QSO direkt in RUMlogNG loggen (oder T1.1er QSO nutzen).

**Erwartet:** N1MM-UDP-History: 1 received; Fan-out (Routing-Seite): qrz
pending → uploaded ( paced ~1/s); qrz.com-Web-UI zeigt den QSO; TX-Seite
qrz.com: grün, Zähler hoch.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T2.2 Clublog-Upload

**Ziel:** derselbe Pfad zum zweiten Target.

**Schritte:** weiteren QSO in RUMlogNG loggen.

**Erwartet:** Clublog-Web-UI zeigt den QSO; Fan-out-History: clublog
uploaded; keine Vermischung mit dem qrz-Zähler.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T2.3 Beide Targets gleichzeitig

**Ziel:** per-Target-Status eines QSOs.

**Schritte:** 1 QSO loggen, beide Targets enabled.

**Erwartet:** derselbe QSO erscheint in beiden Cloud-Logbüchern; die
Fan-out-Zeile zeigt qrz und clublog je uploaded; ein Target-Ausfall blockiert
das andere nicht.

**Ergebnis:** ✔ bestanden (26.12.2026) — UX-Befund: clublog aus zeigte
trotzdem pendings (das alte Enable-Backfill-Gedächtnis) → Option B
umgesetzt (26.12.2026): aus = nichts gequeued, an = sichtbare Nachlieferung.

### T2.4 Target aus → nichts gequeued → Enable-Backfill

**Ziel:** die Warteschlange pro Target (Option B, 26.12.2026: aus = ruhig).

**Schritte:** Clublog-Toggle aus; 1 QSO loggen (qrz lädt hoch, clublog
zeigt „—“ — nichts gequeued); Clublog-Toggle wieder an.

**Erwartet:** während clublog aus ist: keine Queue-Einträge, Zähler 0,
Spalte „—“; nach dem Enable springt der Backfill an — der QSO erscheint
als pending und wird hochgeladen, ohne manuelles Zutun.

**Ergebnis:** ✔ bestanden (26.12.2026, nach Option-B-Umbau) — aus = „—“,
Zähler 0; Enable → Backfill sichtbar, Upload läuft.

### T2.5 Auth-Hold (falscher Key)

**Ziel:** die Halt-Semantik.

**Schritte:** qrz-API-Key in der Keychain durch einen ungültigen ersetzen;
1 QSO loggen; danach den korrekten Key zurücklegen.

**Erwartet:** TX-Seite qrz.com zeigt „auth hold“ (rot/attention), Queue
stoppt, QSOs bleiben pending; nach der Korrektur (Settings-Änderung) werden
sie re-offered und hochgeladen. Clublog läuft unbeeinflusst weiter.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T2.6 Delete-Mirroring

**Ziel:** Löschungen im SSOT wandern in die Clouds.

**Schritte:** 1 der hochgeladenen QSOs in RUMlogNG löschen.

**Erwartet:** Bridge loggt FETCH → DELETE (qrz, per LOGID) bzw. DELETE
qsoid (Clublog); beide Web-UIs zeigen den QSO nicht mehr; Fan-out-History:
deleted; der Store-Eintrag bleibt als deleted markiert (Deleted-Guard für
T4.4).

**Ergebnis:** ✔ bestanden (26.12.2026)

### T2.7 Edit → Replace

**Ziel:** Änderungen ersetzen statt duplizieren.

**Schritte:** 1 QSO in RUMlogNG editieren (z. B. RST ändern).

**Erwartet:** qrz: INSERT mit RESULT=REPLACE (kein Zweitrecord); Clublog:
erneuter POST → Status `updated` (Clublog matcht den Kontakt in place —
kein Update-by-qsoid, die retained qsoid dient nur dem DELETE); kein
orphaned Delete in der Queue (superseded delete wird gecancelt).

**Ergebnis:** ✔ bestanden (26.12.2026)

### T2.8 Echo-Regel (Loop-Schutz)

**Ziel:** Bridge-importierte QSOs kommen per Broadcast zurück — kein
Re-Ingest, aber Cloud-Routing.

**Schritte:** den T1.1er QSO (via fldigi importiert) beobachten: RUMlogNG
broadcastet ihn auf 12060.

**Erwartet:** der Fan-out-Listener routet ihn in die Clouds (Upload-Trigger,
gewollt); RUMlogNG behält genau einen Eintrag; keine Duplikat-Warnung im
bridge.log außer der erwarteten Echo-Zeile.

**Ergebnis:** ✔ bestanden (26.12.2026)

---

## Phase 3 — UDP In (2333): 3 Formate × 3 Modes

**Vorbereitung:** UDP-In-Toggle an (Port 2333); Sender: RUMlogNG (BEIDES:
N1MM → 12060, ADIF → 2333) oder ein Test-Sender; Raw-Archive an
(`archive/udp-in`).

### T3.1–T3.3 Mode Observe (N1MM / ADIF / Envelope)

**Ziel:** Beobachtung routet nichts.

**Schritte:** Mode „Observe"; je einen Broadcast in N1MM-contactinfo-XML,
rohem ADIF und QsoLoggedInfoAdif-Envelope auf 2333 senden.

**Erwartet:** je Format: die Observe-History listet das Datagramm (Zeit,
Größe, Format, Call bzw. Counts); kein Ingest, kein Upload, keine
RUMlogNG-Änderung; bridge.log + Raw-Archiv dokumentieren es byte-genau.

**Ergebnis (N1MM):** ✔ bestanden (26.12.2026, Beleg via bridge.log +
Archiv; die Observe-History-Liste kam mit dem Umbau vom selben Tag)
**Ergebnis (ADIF):** ✔ bestanden (26.12.2026)
**Ergebnis (Envelope):** ✔ bestanden (26.12.2026, wie N1MM)

### T3.4–T3.6 Mode Ingest (N1MM / ADIF / Envelope)

**Ziel:** Ingest → RUMlogNG, Loop schließt über den Broadcast.

**Schritte:** Mode „Ingest"; je Format 1 QSO auf 2333 senden; danach die
RUMlogNG-Broadcasts beobachten (12060 und — bei BEIDES — 2333).

**Erwartet:** QSO landet in RUMlogNG (SaveAdif); UDP-In-Ingest-History:
imported; der zurückkommende Broadcast wird vom Echo (QSO bereits im
eigenen Store) ignoriert — kein Zweitimport; der Fan-out-Listener (12060)
routet ihn in die Clouds.

**Ergebnis (N1MM):** ✔ bestanden (26.12.2026)
**Ergebnis (ADIF):** ✔ bestanden (26.12.2026)
**Ergebnis (Envelope):** ✔ bestanden (26.12.2026)

### T3.7–T3.9 Mode Routing (N1MM / ADIF / Envelope)

**Ziel:** direkter Weg in die Clouds, Hub umgangen.

**Schritte:** Mode „Routing"; je Format 1 QSO auf 2333 senden.

**Erwartet:** QSO geht direkt an die aktivierten Cloud-Targets (Fan-out-
History, Format-Spalte zeigt N1MM/ADIF/Envelope); RUMlogNG erhält nichts
(kein Duplicate-Risiko); die Routing-Visualisierung zeigt die Routing-Kanten
am UDP-In-Knoten.

**Ergebnis (N1MM):** ✔ bestanden (26.12.2026)
**Ergebnis (ADIF):** ✔ bestanden (26.12.2026, Envelope-ADIF-Payload)
**Ergebnis (Envelope):** ✔ bestanden (26.12.2026)

### T3.10 Mode-Wechsel live

**Ziel:** wirksam ohne Neustart.

**Schritte:** während UDP In läuft den Mode wechseln (Observe → Ingest →
Routing) und je Stufe 1 Datagramm senden.

**Erwartet:** der nächste Datagramm folgt dem neuen Mode sofort; kein
Neustart nötig; der Mode-Badge am UDP-In-Knoten (Routing-Visualisierung)
folgt.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T3.11 Raw-Archive

**Ziel:** die Rohdaten sind debug-fähig.

**Schritte:** nach T3.1–T3.9 einen Blick in `archive/udp-in` werfen.

**Erwartet:** je Datagramm eine Rohdatei; Inhalte byte-genau wie empfangen
(`&lt;`/`&gt;`-Entities bleiben, wie sie via UDP kamen); keine
Nachbearbeitung.

**Ergebnis:** ✔ bestanden (26.12.2026)

---

## Phase 4 — File In Compare (Dreier-Sequenz)

**Vorbereitung:** RUMlogNG-ADIF-Export erzeugen (File → Export ADIF) —
der Compare-Mode erwartet einen RUMlogNG-Export. Datei mit einer Mischung:
QSOs, die sicher in den Clouds sind (aus Phase 2), und neuen QSOs.

### T4.1 Leere Clouds → all missing → Delta-Import

**Ziel:** der Komplett-Durchlauf der Dreier-Sequenz.

**Schritte:** (nur sinnvoll, wenn die Clouds noch leer sind — sonst T4.2)
Datei wählen → „N QSOs detected“ → „Check logbooks for missing QSOs“ →
Report lesen → **Import-Button im Report** → Import.

**Erwartet:** Check read-only (kein Upload, keine Dedupe-Writes — bridge.log
zeigt nur FETCH/Query); Report: alle QSOs missing (rote Dots); nach dem
Import: genau die fehlenden QSOs in qrz UND clublog; die Ergebnis-Dots
morphen zu den Live-Sendezuständen (uploaded); `present`-QSOs werden nicht
angerührt.

**Ergebnis:** ✔ bestanden (26.12.2026) — Check read-only, Report alle
missing, Delta-Import in beide Logbücher. UX-Befund: der auto-präsente
Bestätigungsdialog kam nur 1x, war bei Fokusverlust leer und hing nicht am
Report → durch den persistenten Import-Button im Report ersetzt
(26.12.2026).

### T4.2 Teilbestand → korrektes Delta

**Ziel:** present/missing wird zuverlässig getrennt.

**Schritte:** Datei mit alten (bereits in den Clouds vorhandenen) und neuen
QSOs wählen; Check laufen lassen; Report prüfen; Import bestätigen.

**Erwartet:** Report: alte QSOs present (grün), neue missing (rot); der
Import sendet ausschließlich die missing; die Cloud-Bestände enthalten
danach keine Duplikate; `notVerifiable` (falls vorhanden) wird nicht
gesendet.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T4.3 Target aus vor dem Check → skipped blockt Backfill

**Ziel:** nicht geprüfte Targets erhalten nichts — auch später nicht
automatisch.

**Schritte:** Clublog-Toggle aus; Datei wählen; Check (qrz prüft,
Clublog-Spalte grau); Import bestätigen; danach Clublog-Toggle an.

**Erwartet:** Report: clublog-Spalte grau (nicht geprüft); die clublog-
Zustände der importierten QSOs sind `skipped` und blocken Upload UND
Enable-Backfill — nach dem Enable wird NICHT automatisch nachgeliefert;
der Weg: Datei bleibt geladen → erneuter Check mit Clublog → Delta-Import
für die Clublog-Fehlenden.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T4.4 Deleted-Guard

**Ziel:** gelöschte QSOs werden nicht wiederbelebt.

**Schritte:** den T2.6er gelöschten QSO in die Testdatei aufnehmen; Check +
Report prüfen.

**Erwartet:** der QSO fehlt in den Clouds (wurde ja gelöscht), wird aber
nicht als missing/importierend behandelt — der Deleted-Zustand im
Fan-out-Store verhindert die Resurrektion; der Report kennzeichnet ihn
(erwartet: skipped/kein Import-Angebot — Befund hier dokumentieren, wie die
UI es genau zeigt). **Beobachten:** der Report kann ihn als missing zählen
und der Bestätigungsdialog dadurch eine höhere Zahl anbieten als
tatsächlich gesendet wird (der Guard wirft ihn beim Import raus) —
Dialog-Zahl vs. tatsächlich gesendete QSOs protokollieren; eine solche
Diskrepanz ist ein Fix-Kandidat.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T4.5 Target-Auswahl

**Ziel:** `fileInCompareTargets` schmälert die prüfenden Ziele.

**Schritte:** nur qrz auswählen (Clublog-Toggle aus in den File-In-Settings);
Check; danach beide auswählen; Check.

**Erwartet:** nur-qrz-Lauf: clublog-Spalte grau, clublog erhält nichts;
beide-Lauf: beide Spalten geprüft; ein Durchlauf prüft alle ausgewählten
gleichzeitig (kein sequenzieller Doppel-Check).

**Ergebnis:** ✔ bestanden (26.12.2026)

### T4.6 Re-Run nach Import

**Ziel:** Idempotenz der Sequenz.

**Schritte:** dieselbe Datei direkt erneut checken (Records bleiben
geladen — Start-Button erneut drücken).

**Erwartet:** Report: alle QSOs present; der Import-Button erscheint nicht
(keine Fehlenden — `missingKeys` leer blendet ihn aus); keine Uploads.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T4.7 Clublog-Query live verifizieren (design-doc Offener Punkt 7)

**Ziel:** der Decoder für `POST /logs/{call}/qsos/query` ist gegen die
echte Response verifiziert.

**Schritte:** T4.2 mit Clublog-Toggle laufen lassen; bridge.log beobachten:
Query-Batches (à 100, dxcall+band+mode+±5min-Fenster), ggf. das Roh-Sample
bei Decoder-Miss.

**Erwartet:** die Clublog-Spalte zeigt belastbare present/missing; wenn der
Decoder das Response-Shape missversteht: das Roh-Sample aus dem bridge.log
sichern und den Decoder fixen (1–2 Zeilen). **Nach Verifikation:** die
Clublog-Kante in der Routing-Visualisierung ergänzen (fehlt bewusst).

**Ergebnis:** ✔ bestanden (26.12.2026) — der erste Live-Lauf entlarvte
die Bugs: die Antwort trägt `qsodate` (der Decoder las `datetime` →
Kandidaten ohne Zeit) und das Band als Meter-Nummer „40“ (Match gegen
„40m“ scheiterte). Beides gefixt (Decoder + `bandsMatch`), Diagnose-Logs
(Kandidaten je Filter + Roh-Sample) bleiben. Retest: Clublog-Spalte
zeigt present für die hochgeladenen QSOs.

---

## Phase 5 — File In RUMlogNG Ingest

### T5.1 Fremdes Log → RUMlogNG

**Ziel:** der Rückimport für Logs anderer Programme.

**Schritte:** Mode „RUMlogNG Ingest"; fremde ADIF-Datei wählen; Start.

**Erwartet:** QSOs landen in RUMlogNG; file-ingest-History: imported;
RUMlogNG broadcastet sie zurück → Fan-out routet in die Clouds (der Loop
schließt sich ohne extra Kanal); Duplikate gegen den eigenen Store werden
skipped.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T5.2 Duplikat-Datei

**Ziel:** erneuter Import derselben Datei.

**Schritte:** dieselbe Datei erneut starten.

**Erwartet:** alle QSOs skipped (Echo/Dedupe); RUMlogNG bleibt duplikatfrei
(„No Dupes“ als zweite Linie).

**Semantik:** das gilt, solange das Dedupe-Memory steht. **Reset all…**
(auf der Results-History) löscht es bewusst — der Bestätigungsdialog
warnt genau dafür: derselbe Import erzeugt dann Duplikate in RUMlogNG
(RUMlogNGs „No Dupes“ bleibt die zweite Linie). **Clear history**
(Entries raus, Dedupe bleibt) verhält sich duplikatfrei.

**Ergebnis:** ✔ bestanden (26.12.2026) — ohne Reset: skipped,
duplikatfrei; nach Reset all…: Duplikate wie im Dialog gewarnt
(as designed).

---

## Phase 6 — Cross-Channel & Robustheit

### T6.1 Drei RX gleichzeitig

**Ziel:** keine Vermischung, Dedupe übergreifend.

**Schritte:** fldigi, UDP In (Ingest), File In aktiv; nacheinander
denselben QSO über jeden Kanal einspeisen.

**Erwartet:** genau ein RUMlogNG-Eintrag; jede Kanal-History zeigt nur ihre
eigenen QSOs; der Fan-out-Store führt den QSO einmal (per dedupeKey).

**Ergebnis:** ✔ bestanden (26.12.2026)

### T6.2 Bridge-Restart mit Pendings

**Ziel:** Pendings überleben den Neustart.

**Schritte:** Cloud-Toggle aus; 2 QSOs einspeisen (pending); Bridge neu
starten; Toggle an.

**Erwartet:** Pendings sind nach dem Restart noch da (Stores auf der
Platte); nach dem Enable werden sie hochgeladen; keine doppelten Uploads.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T6.3 RUMlogNG-Autostart

**Ziel:** der opt-in Launch-on-down.

**Schritte:** General → Startup → „Start RUMlogNG automatically" an;
RUMlogNG beenden; ~5 s warten.

**Erwartet:** der Probe-Hook startet RUMlogNG per NSWorkspace; max. ein
Launch pro Down-Periode (kein Loop); Toggle aus → kein Startversuch.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T6.4 Settings-Persistence

**Ziel:** alles Überlebenswichtige sitzt in der settings.json.

**Schritte:** Modes/Toggles/Ports/Pfade divers setzen; Bridge neu starten.

**Erwartet:** alle Werte wie gesetzt; keine Defaults-Rückfälle; unbekannte
Zukunfts-Werte würden lenient auf Default fallen (Decode-Vertrag).

**Ergebnis:** ✔ bestanden (26.12.2026)

### T6.5 Keychain-Ruhe

**Ziel:** nach der Developer-ID-Umstellung kein Prompt mehr.

**Schritte:** über alle Phasen hinweg beobachten, wann die Bridge die
Keychain liest (Uploads, Checks).

**Erwartet:** genau EIN Prompt beim allerersten Zugriff (alte ACL) — nach
„Always Allow" kein weiterer Prompt, auch nicht nach Rebuilds.

**Ergebnis:** ✔ bestanden (26.12.2026)

### T6.6 Routing-Visualisierung

**Ziel:** die Karte lügt nicht — Knoten, Badges und Kanten folgen dem
Live-Zustand und den Rollen.

**Schritte:** mit geladener Datei und laufendem UDP In die Routing-Seite
offen halten; nacheinander: File-In-Mode wechseln (Compare ↔ RUMlogNG
Ingest), UDP-In-Mode wechseln (Observe/Ingest/Routing), Targets an/aus,
RUMlogNG beenden/starten.

**Erwartet:** File-In-Knoten grau „no file" ohne Datei, grün mit QSO-Zahl;
Mode-Badges an beiden Knoten folgen dem Picker live; Compare-Kante läuft
als Bogen am Hub vorbei nur zu qrz (Clublog-Kante fehlt bewusst bis
T4.7 verifiziert ist); Ingest-Kanten beider Knoten nach RUMlogNG; Routing-
Kanten des UDP-In-Knotens direkt zu den Clouds; Kanten grau bei
Target-aus, rot bei RUMlogNG-down; Klick auf jeden Knoten öffnet die
Kanalseite.

**Ergebnis:** ✔ bestanden (26.12.2026)

---

## Nachtrag 27.12.2026 — die neuen Features (Smoke-getestet)

- **History-Seite** (die Sidebar): die Fan-out-Tabelle — Date / UTC, Call,
  Band·Mode, Format, RX Channel, qrz.com, Clublog + Retry failed /
  Reset all… ✔
- **RX-Channel-Spalte** — der Empfangsweg je QSO (N1MM UDP / UDP In /
  File In); das Format allein war mehrdeutig ✔
- **UDP-In-Seite aufgelöst** — Status, der Mode-Inhalt (live über den
  Mode-Picker), Settings; keine Tab-Leiste ✔
- **Settings umbenannt** (war General) + die Captions auf
  Operatoren-Ton ✔
- **Backfill-Bestätigung** — „Backfill N earlier QSOs?“ beim
  Target-Enable mit Rückstand ✔
- **Retry failed / Forget** — die Fan-out-History: failed requeuet,
  Forget per Kontextmenü ✔

## Phase 7 — Adversarial & Robustheit (TC1–TC5, geplant 29.12.2026)

> Andere Zweckklasse als die Phasen 0–6: nicht „funktioniert die Kette“
> (das hat der Qualifikationslauf belegt), sondern „was passiert mit
> feindlichem/kaputtem Input“. TC1–TC4 führt der Agent **eigenständig**
> aus (Konfiguration über `settings.json` bei gestoppter App, Testreize
> per Terminal an die UDP-Listener, Auswertung aus `bridge.log` /
> `fanout.json` / `store.json`); TC5 läuft über den File-In-Watchfolder
> (Dateien aus `data/file-in/` in den Inbox-Ordner legen).
>
> **GO-Disziplin:** Config-Edits + App-Neustart je Case mit GO;
> Upload-Schritte (echte Writes in qrz.com/Clublog) mit eigenem GO.
> **Modus-Disziplin:** feindliche Payloads nur mit deaktivierten Targets
> oder Compare; alle Calls synthetisch.

| TC | Szenario | Pfad | Setup | Erwartung | Cleanup | GO-Bedarf | Ausführungsdatum | Ergebnis |
|----|----------|------|-------|-----------|---------|-----------|------------------|----------|
| TC1 | Entity-Call `<script>` via N1MM-Paket | UDP 12060 | Targets aus → Parse/Dedupe; dann qrz an | Call dekodiert im Store; QRZ-Antwort auf INSERT = Befund | QRZ-Record löschen | GO Config+Start; GO Upload | 29.12.2026 | ✔ A: beide Ketten dekodieren · B: **HTTP 403 (WAF)** — s. Protokoll |
| TC1b | Entity-Call via Envelope (ADIF-Payload) | UDP 2333 | Targets aus, `adifUdpRole=routing`; eigener `time_on` (sonst Dedupe gegen TC1) | Call `<script>` im Store (unescape → ADIF-Parse); QRZ-Antwort = Befund | QRZ-Record löschen | GO Config+Start; GO Upload | 29.12.2026 | ✔ A: Envelope-Kette dekodiert · B: nicht erreicht (Queue-Halt nach TC1) — s. Protokoll |
| TC2 | Portable-Prefix (`F/HB9HID`) | UDP 12060 | qrz an, Clublog aus | QRZ speichert Basis-Call (Live-Quirk)? | evtl. QRZ-Record löschen | GO Config+Start; GO Upload | — | — |
| TC3 | Malformed N1MM-Pakete | UDP 12060 | Targets aus | Skip-Counter, kein Crash, Logzeilen je Skip | keiner | GO Config+Start | 29.12.2026 | ✔ — empty via Framework verworfen, Rest geloggt — s. Protokoll |
| TC4 | Dedupe/Replacement via UDP | UDP 12060 | Targets aus | 2× identisch → 1 Entry; Edit-Variante → Replacement-Match (vgl. T1.2/T2.7) | Reset all… | GO Config+Start | 29.12.2026 | ✔ Dedupe + Replacement (Sender `--replace`) — s. Protokoll |
| TC5 | File-In-Corpus (`data/file-in/`) | Watchfolder | fileInRole=compare; Watchfolder-Toggle an | je Datei: Parse-Ergebnis + Check-Report (Corpus-README) | keiner (Compare read-only) | GO App-Start | 29.12.2026 | ✔ nach Corpus-Fixes — s. Protokoll + Corpus-README |

### TC1 — Entity-dekodierter Call (Backlog-Findung 28.12.2026)

- **Setup:** App stoppen → `settings.json`: `qrzEnabled=false`,
  `clublogEnabled=false` → App starten (GO). N1MM-Paket mit
  `<call>&lt;script&gt;</call>` im ADIF-Payload (HTML-escaped, wie
  RUMlogNG sendet) an 127.0.0.1:12060 senden.
- **Phase A (read-only):** XMLParser dekodiert → Store-Call ist
  `<script>` (7 Zeichen); Dedupe-Key prüfen; Fan-out-Entry pending.
- **Phase B (GO):** `qrzEnabled=true` + Neustart → INSERT mit
  `<call:7><script>` an qrz.com. **Befund ist die Server-Antwort**
  (OK / REPLACE / FAIL+REASON / Internal Error).
- **Cleanup (GO):** Delete-Mirroring oder manuell im QRZ-Logbuch.

### TC1b — Entity-Call über die Envelope-Kette

- **Setup:** wie TC1 (Targets aus); Sender:
  `--format envelope --call '<script>' --time-on <abweichend>` an 2333 —
  **kein `--escape`**: der ADIF-Payload trägt den Call roh
  längenpräfixiert (`<call:8><script>`), das HTML-Escaping passiert beim
  Verpacken automatisch (wie RUMlogNG im BEIDES-Setup auf 2333).
  `adifUdpRole=routing` (steht so) — der Weg geht direkt in den
  Fan-out-Store; im Observe-Mode würde nichts ankommen (nur Log).
- **Erwartung:** `unescapeEntities` → ADIF-Parse → Call `<script>` im
  Store — gleicher Endzustand wie TC1, über die zweite Kette. Eigener
  `time_on` zwingend: gleicher Key würde gegen TC1 deduplizieren.
- **Phase B/Cleanup:** wie TC1 (gemeinsamer Upload-Lauf möglich — beide
  Records pending, ein Enable, zwei INSERTs, zwei Deletes).

### Ergebnis-Protokoll TC1/TC1b (29.12.2026, Build `bda78aa` + Sender `3b3a321`)

**Phase A ✔:** beide Ketten dekodieren den Entity-Call — N1MM: XMLParser
(`&lt;script&gt;` → `<script>` im Store, Dedupe-Key `<SCRIPT>|20261229|090500|20M|SSB`);
Envelope: `unescapeEntities` → ADIF-Parse (`parsed call=<script>`, Key
`…|090600|…`). Eigener `time_on` verhinderte die Dedupe-Kollision wie
geplant. Targets aus → beide Entries pending, nichts gequeued.

**Phase B — Befund: HTTP 403.** Der INSERT mit `<call:8><script>` im
Body wurde von qrz.com mit **HTTP 403** abgewiesen (nicht RESULT=FAIL
mit „Internal Error“ wie im 26.12.-Repro via File In) — der Call
erreicht die Logbook-Datenbank gar nicht. Die Engine klassifizierte den
403 als Auth-Halt („check the API key“); der zweite Record (TC1b) wurde
nicht mehr versucht.

**Discriminator:** benigner Upload (`TEST9`) mit **demselben Key**
(PT7MS/M) Sekunden später erfolgreich → der Key ist fein, der 403 ist
**payload-getriggert** (WAF/Security-Layer erkennt `<script>` im
POST-Body). TEST9 wurde im qrz.com-Web-UI gelöscht (Cleanup), der
Fan-out-Store geräumt.

**Folgerungen:** (1) QRZ will Calls mit `<`/`>` nicht in der Datenbank —
der 26.12.-„Internal Error“ und der 403 sind zwei Manifestationen
(unterschiedliche Eingangspfade/Request-Formen). (2) Die Entitäts-Kette
selbst ist auf Bridge-Seite sauber (Decode, Store, Dedupe) — der
Verlust passiert beim Server. (3) Klassifikations-Hinweis: ein 403 ist
auf HTTP-Ebene nicht als Auth vs. WAF unterscheidbar → Backlog-Item
(Logzeile ergänzen).

### TC2 — Portable-Prefix

- **Setup:** wie TC1, Paket mit `<call>F/HB9HID</call>`.
- **Erwartung (offen):** QRZ speichert `HB9HID` (Basis-Call, Live-Quirk
  23.12.2026) oder den vollen Call? Store vs. Server-Antwort vergleichen.

### TC3 — Malformed-Pakete

- **Setup:** Targets aus; Serie kaputter Pakete (fehlende Pflichtfelder,
  kaputte Längenpräfixe, truncierter Payload, leeres Datagramm).
- **Erwartung:** Parser skippt mit Logzeilen je Fall
  (`skippedSuffix`), Zähler in `FormatParseResult`, kein Crash, keine
  halben Entries im Store.

### TC4 — Dedupe/Replacement

- **Setup:** Targets aus; dasselbe Paket 2× senden; dann Edit-Variante
  (geändertes QTH) desselben QSOs.
- **Erwartung:** 2. Sendung → Echo-Regel (geloggt + ignoriert, 1 Entry);
  Edit-Variante → Replacement-Match (N1MM-GUID sonst
  Call+QSO-Datum+Time), Entry aktualisiert. Semantik wie T1.2/T2.7.

### Ergebnis-Protokoll TC3/TC4 (29.12.2026, Build `f03ebeb` + Sender `3b3a321`)

**TC3 ✔ mit Befund.** Targets aus, Store vorher leer. Kein Crash, keine
Store-Einträge. Log-Sichtbarkeit je Variante:
- `missing-fields` (n1mm): ✔ geloggt — „0 record(s), 0 deletion(s), 0
  replacement(s)“.
- `bad-length` (envelope, `<call:99>` bei 6 Zeichen): ✔ geloggt —
  „Skipped malformed ADIF record (missing required fields)“ + „1
  malformed record(s) skipped“.
- `truncated` (n1mm, halber XML-Body): ✔ geloggt — „0 record(s)“ (der
  Parser findet keinen vollständigen Block; Korrektur 29.12. zum
  Erstbefund — die Zeile war da, der erste Grep hatte sie verschluckt).
- `empty` (0 Bytes): **vom Framework verworfen** — NWListener liefert
  0-Byte-Datagramme nicht an `receiveMessage` aus (empirisch 29.12.:
  kein Callback, auch der Stop-Flush blieb leer). Auf App-Ebene nicht
  beobachtbar, kein Fix möglich; ein Anomaly-Counter
  (`emptyDatagrams`, coalesced) ist als Defense-in-Depth eingebaut,
  falls ein Framework-Version sie doch ausliefert.

**TC4 — Dedupe ✔, Replacement ✔ nach Sender-Erweiterung.**
- Dedupe: identisches Paket 2× → genau 1 Entry, 1 Key; die 2. Sendung
  wurde korrekt ignoriert — **stumm** (keine Echo-Logzeile auf dem
  Fan-out-Pfad; bewusst: RUMlogNG echoed jeden importierten QSO zurück,
  per-Duplicate-Logging würde die Logdoppelung). Die TC4-Erwartung
  „geloggt + ignoriert“ war zu streng.
- Replacement: der Erstversuch (Edit als **plain `<contactinfo>`**)
  wurde dedupliziert, NICHT als Replacement klassifiziert — korrekt,
  denn das N1MM-Protokoll markiert Edits per Drahtformat. Der Sender
  wurde um `--replace` erweitert (contactdelete +
  `<contactreplace>YES</contactreplace>` + flat Replacement-Datagram —
  der RUMlogNG-Edit-Drahtzug): **Restest ✔** — der Engine matcht den
  Replacement gegen den bekannten Entry, cancelt den debounceten
  Delete und aktualisiert den Entry (QTH → EditTown), 1 Entry/1 Key,
  Targets aus → nichts gequeued. Die Replacement-Semantik ist damit
  sender-seitig unabhängig von RUMlogNG belegt (ergänzt T2.7).
- Store nach dem Lauf geräumt (Reset all…-Äquivalent).

### TC5 — File-In-Corpus

- **Setup:** `fileInRole=compare` (steht so), Watchfolder-Toggle an;
  Corpus `data/file-in/` (committed — siehe dessen README:
  Modus-Regeln, Ablauf, Befunde-Tabelle je Datei).
- **Ausführung:** Dateien in den Inbox-Ordner legen; Agent liest
  `bridge.log` und interpretiert; Befunde wandern ins Corpus-README.

### Ergebnis-Protokoll TC5 (29.12.2026, Build `f03ebeb` + Watchfolder)

**Setup-Nebenbefund (File-Watcher × Backfill):** das externe
`qrzEnabled=true` (per settings.json-Edit, live durch den File-Watcher)
umging die UI-Rückfrage „Backfill N earlier QSOs?“ — der pendente
TEST4-Entry aus dem TC4-Restest lief sofort als Upload. Die
Bestätigung lebt im View-Binding, nicht im Store; externe Edits
umgehen sie (design-doc „SettingsStore-File-Watcher“, bekannte
Konsequenz). Cleanup: TEST4 manuell im qrz.com-Web-UI gelöscht.

**Watchfolder-Mechanik ✔:** 6/6 Dateien verarbeitet und mit Zeitstempel-
Präfix nach `processed/` verschoben; der Stability-Guard (zwei Scans)
hält halb kopierte Dateien draußen.

**Parse-Ergebnisse nach Corpus-Fixes ✔:** entity-call 2 Records
(`<script>` + `&lt;script&gt;` — CALL:8/CALL:14) · portable-prefix 3 ·
malformed-mixed 2 parsed + 1 skipped (TEST2 ohne BAND — korrekt) +
Trailing-Fragment (TEST5 ohne EOR — korrekt gemeldet) · encoding 2
(BOM/CRLF/NAME:7/MODE-Fix; NAME „Müller“ intakt) · no-eor 0 Records +
Fragment-Meldung · empty 0 Records.

**Corpus-Bug-Familie (29.12.2026, alles Hand-written-Längen):**
ADIF-Längen zählen **Bytes** — das Corpus deklarierte Zeichen: MODE:4
für FT8 (3), MODE:3 für CW (2), CALL:13 für `&lt;script&gt;` (14),
NAME:6 für Müller (7 Bytes), CALL:7 für `<script>` (8) — jeder Lügen-
Präfix frisst das `<` des nächsten Tags oder trunciert den Wert; dazu
`%%`-Kommentarzeilen, die den ersten Record-Block vergiften (ADIF hat
keine Kommentare). **Der Parser war in jedem Fall faithful:** exakt die
deklarierten Bytes gelesen, Guards haben korrekt skippt, kein Crash,
kein Müll-Upload. Die Corpus-Regressionstests (`FileInCorpusTests`,
parst die echten Repo-Dateien) sichern das ab.

**Check-Kollisionen (→ Backlog „Watchfolder-Check-Queue“):** bei
schnellen aufeinanderfolgenden Drops wurden 3 von 5 Auto-Starts mit
„logbook check already running — ignored“ verworfen; nur die erste
Datei wurde geprüft (encoding: 2 QSOs on 20261226 — 0 fetched → 2
missing, sauber). Die Queue ist das Backlog-Item; bis dahin gilt:
Corpus-Dateien einzeln mit Abstand einwerfen.

## Pflege

- Neue Testfälle ergänzen, sobald ein Feature dazukommt — die Phasen sind
  die Landkarte, nicht die Grenze.
- Nach jedem Fix: neuer Testlauf-Block oben, betroffene Testfälle erneut
  fahren (nur die — kein Full Wipe nötig, außer nach Store-Format-Änderungen).
- ✘-Befunde wandern ins Backlog (Fix-Item), die Ergebnis-Zeile verweist
  darauf.
