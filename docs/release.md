---
title: Release-Runbook — PT7MS Bridge
version: '1.1'
timestamp: '2026-12-24T09:48:39-0300'
type: runbook
created: '2026-12-24'
author: meno
project: pt7ms-log-bridge
status: active
---

# Release-Runbook — PT7MS Bridge

Operativer Ablauf pro Release. Die Entscheidungen (Kanal GitHub Releases,
trunk-based, Lizenz MIT) stehen im design-doc, Abschnitt „Signierung /
Distribution" — hier steht nur das Wie.

## Voraussetzungen (einmalig eingerichtet, stehen)

- Developer-ID-Zertifikat `Developer ID Application: Meno Schnapauff
  (J2752PCLNY)` im Schlüsselbund
- Notarytool-Keychain-Profil `PT7MS_NOTARY`
- `gh` eingeloggt (Account `atremar`); Remote `origin` =
  `github.com/atremar/pt7ms-log-bridge`

## Ablauf

1. **Version:** `MARKETING_VERSION` in `PT7MSBridge/project.yml` auf die
   Release-Version setzen; danach `xcodegen generate --spec
   PT7MSBridge/project.yml` und das regenerierte `project.pbxproj`
   mitcommitten.
2. **Tag:** `git tag -a vX.Y.Z -m "PT7MS Bridge X.Y.Z"` auf dem Stand, der
   veröffentlicht wird; pushen mit `git push origin main vX.Y.Z`.
3. **Notes:** `docs/releases/vX.Y.Z.md` schreiben/pflegen. Ohne Frontmatter —
   die Datei wird 1:1 als GitHub-Release-Body verwendet
   (`--notes-file`).
4. **Bauen, signieren, notarisieren:** `scripts/release.sh` — liefert
   `build/dist/PT7MSBridge-X.Y.Z.dmg` (Developer-ID-signiert, notarized,
   gestapelt). Offline-Varianten: `--skip-notarize` (echte Signatur, kein
   Notary-Lauf, nicht Gatekeeper-clean), `--adhoc` (nur Packaging-Mechanik
   testen, nicht distributabel).
5. **Checksum:** `shasum -a 256 build/dist/PT7MSBridge-X.Y.Z.dmg >
   build/dist/PT7MSBridge-X.Y.Z.dmg.sha256`
6. **GitHub Release:**

   ```
   gh release create vX.Y.Z \
     --repo atremar/pt7ms-log-bridge \
     build/dist/PT7MSBridge-X.Y.Z.dmg \
     build/dist/PT7MSBridge-X.Y.Z.dmg.sha256 \
     --title "PT7MS Bridge X.Y.Z" \
     --notes-file docs/releases/vX.Y.Z.md
   ```

7. **Verifizieren:** Release-Seite prüfen (beide Assets vorhanden, Notes
   korrekt); optional: DMG frisch herunterladen, `xcrun stapler validate`
   und `shasum -a 256 -c` gegen die `.sha256`-Datei.

## Stolperfallen

- Das lokale Repo hat zwei Remotes: `origin` (public:
  `atremar/pt7ms-log-bridge`) und `archive` (privates Historie-Backup:
  `atremar/pt7ms-log-bridge-archive`). Nie nach `archive` pushen; alle
  `gh`-Befehle laufen gegen `origin` (explizit per `--repo`).
- `release.sh` braucht Netzwerk (Notarization + Secure Timestamp); der
  Notary-Lauf dauert mit `--wait` typischerweise einige Minuten.
- Nach `project.yml`-Änderungen immer `xcodegen generate`, sonst
  BUILD FAILED mit fehlenden Symbolen.
- Neue/entfernte Swift-Dateien: `xcodegen generate` (folder-based Sources);
  das regenerierte `project.pbxproj` wird mitgecommittet.
- Live-Test der gebauten App: vorher die alte Instanz beenden (sonst zwei
  Menu-Bar-Items).
