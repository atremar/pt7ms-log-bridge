#!/bin/sh
# release.sh — build, sign, package and notarize PT7MS Bridge.
#
# Pipeline:
#   1. Release build, unsigned (signing is one explicit, deterministic step)
#   2. codesign the .app: Developer ID Application + Hardened Runtime
#      + secure timestamp + Apple Events entitlement (required by
#      Hardened Runtime — without it tccd denies the TCC consent prompt
#      and every SaveAdif/ReadAdif send on fresh installs)
#   3. zip the app, notarize the ZIP, staple the .app (stapler's online
#      lookup covers the app because the notarized ZIP contained it),
#      re-zip — the stapled app is what the DMG and the final ZIP carry
#   4. assemble the DMG (app + /Applications symlink), sign it
#   5. notarytool submit --wait, then stapler staple the DMG
#   6. staple validation + Gatekeeper check + summary
#   7. appcast (full release path only): generate_appcast over the
#      final ZIP → build/dist/appcast.xml, published separately by
#      scripts/publish-appcast.sh to the gh-pages branch
#
# Notes:
#   - The app is not sandboxed (design decision, docs/design-doc.md).
#     Apple Events are TCC-managed AND require the Apple Events
#     entitlement under Hardened Runtime (shipped via the entitlements
#     file, see step 2). Hardened Runtime comes from --options runtime
#     here — the build-time ENABLE_HARDENED_RUNTIME setting only
#     affects Xcode's own signing, which this pipeline replaces.
#   - The DMG is stapled; the app inside is covered by the notary scan
#     (Gatekeeper does an online check on the app's first launch).
#     Stapling the .app itself is a possible later refinement.
#   - Notarization and the secure timestamp need network access;
#     --adhoc / --skip-notarize run fully offline.
#
# Usage:
#   release.sh [--adhoc] [--skip-notarize] [--out <dir>] [--help]
#
#   --adhoc            sign ad-hoc ("-") and skip notarization — for
#                      testing the packaging mechanics only; the result
#                      is NOT distributable (Gatekeeper rejects it).
#   --skip-notarize    real Developer ID signature, but no notarytool
#                      run (fast/offline iteration; not Gatekeeper-clean).
#   --out <dir>        output directory for the DMG (default build/dist).
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

PROJECT="PT7MSBridge/PT7MSBridge.xcodeproj"
SCHEME="PT7MSBridge"
APP_NAME="PT7MSBridge"
BUILD_DIR="PT7MSBridge/.build/release"
DEFAULT_OUT="build/dist"
SIGN_IDENTITY="Developer ID Application: Meno Schnapauff (J2752PCLNY)"
ENTITLEMENTS="PT7MSBridge/SupportingFiles/PT7MSBridge.entitlements"
SPARKLE_TOOL_DIR="$HOME/DATA/exec"
RELEASE_URL_BASE="https://github.com/atremar/pt7ms-log-bridge/releases/download"
NOTARY_PROFILE="PT7MS_NOTARY"
VOLNAME="PT7MS Bridge"

die() {
    printf 'error: %s\n' "$1" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: release.sh [--adhoc] [--skip-notarize] [--out <dir>] [--help]

  --adhoc            sign ad-hoc ("-"), skip notarization — packaging
                     test only, NOT distributable.
  --skip-notarize    Developer ID signature without notarytool run.
  --out <dir>        output directory for the DMG (default build/dist).
EOF
    exit 0
}

adhoc=0
skip_notarize=0
out_dir=$DEFAULT_OUT
generate_appcast_bin=""

while [ $# -gt 0 ]; do
    case "$1" in
        --adhoc)         adhoc=1 ;;
        --skip-notarize) skip_notarize=1 ;;
        --out)
            shift
            [ $# -gt 0 ] || die "--out requires a directory"
            out_dir=$1
            ;;
        --help|-h) usage ;;
        *) die "unknown option: $1 (see --help)" ;;
    esac
    shift
done

[ -n "$out_dir" ] && [ "$out_dir" != "/" ] || die "unsafe output directory: '$out_dir'"

[ -d "$PROJECT" ] || die "$PROJECT not found — run: xcodegen generate --spec PT7MSBridge/project.yml"
command -v xcodebuild >/dev/null 2>&1 || die "xcodebuild not found."
command -v hdiutil >/dev/null 2>&1 || die "hdiutil not found."

if [ "$adhoc" -eq 1 ]; then
    identity="-"
    skip_notarize=1
else
    identity=$SIGN_IDENTITY
    security find-identity -v -p codesigning | grep -qF "$SIGN_IDENTITY" \
        || die "signing identity not found: $SIGN_IDENTITY
        check: security find-identity -v -p codesigning"
fi

# Sparkle tooling is only needed on the full release path (--adhoc and
# --skip-notarize skip the appcast step entirely).
if [ "$skip_notarize" -eq 0 ]; then
    if command -v generate_appcast >/dev/null 2>&1; then
        generate_appcast_bin=$(command -v generate_appcast)
    elif [ -x "$SPARKLE_TOOL_DIR/generate_appcast" ]; then
        generate_appcast_bin="$SPARKLE_TOOL_DIR/generate_appcast"
    else
        die "generate_appcast not found (PATH or $SPARKLE_TOOL_DIR) — install the Sparkle tools, see docs/release.md."
    fi
fi

echo "== build (Release, unsigned) =="
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -derivedDataPath "$BUILD_DIR" -quiet CODE_SIGNING_ALLOWED=NO build
echo "build ok."

app="$BUILD_DIR/Build/Products/Release/$APP_NAME.app"
[ -d "$app" ] || die "build produced no app bundle: $app"

version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" \
    "$app/Contents/Info.plist") || die "cannot read CFBundleShortVersionString."
[ -n "$version" ] || die "empty CFBundleShortVersionString."

sign_path() {
    if [ "$adhoc" -eq 1 ]; then
        codesign --force --sign - "$1"
    elif [ "$2" = "app" ]; then
        codesign --force --options runtime --timestamp \
            --entitlements "$ROOT/$ENTITLEMENTS" --sign "$identity" "$1"
    else
        codesign --force --timestamp --sign "$identity" "$1"
    fi
}

# Sparkle's SPM distribution ships the framework ad-hoc signed (dev
# use); notarization requires every nested binary to carry a Developer
# ID signature with a secure timestamp. Re-sign innermost-first
# (helpers, then the framework itself) — Sparkle's documented step for
# SPM integrators. Guarded: a bundle without Sparkle stays untouched.
sparkle_fw="$app/Contents/Frameworks/Sparkle.framework"
if [ -d "$sparkle_fw" ]; then
    echo "== re-sign sparkle framework (developer id, required for notarization) =="
    codesign --force --options runtime --timestamp --sign "$identity" \
        "$sparkle_fw/Versions/Current/Autoupdate" \
        "$sparkle_fw/Versions/Current/Updater.app" \
        "$sparkle_fw/Versions/Current/XPCServices/Downloader.xpc" \
        "$sparkle_fw/Versions/Current/XPCServices/Installer.xpc"
    codesign --force --options runtime --timestamp --sign "$identity" "$sparkle_fw"
    codesign --verify --strict "$sparkle_fw" || die "sparkle framework signature verification failed."
fi

echo "== sign app =="
sign_path "$app" app
codesign --verify --strict "$app" || die "app signature verification failed."

zip_path="$out_dir/$APP_NAME-$version.zip"
mkdir -p "$out_dir"
echo "== zip app =="
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip_path"

if [ "$skip_notarize" -eq 0 ]; then
    echo "== notarize zip (profile: $NOTARY_PROFILE) =="
    if ! xcrun notarytool submit "$zip_path" --keychain-profile "$NOTARY_PROFILE" --wait; then
        die "zip notarization failed — details: xcrun notarytool history --keychain-profile $NOTARY_PROFILE"
    fi
    echo "== staple app (ticket from the notarized zip) =="
    xcrun stapler staple "$app" || die "app stapling failed."
    echo "== re-zip app (stapled) =="
    rm -f "$zip_path"
    ditto -c -k --sequesterRsrc --keepParent "$app" "$zip_path"
fi

echo "== assemble dmg =="
mkdir -p "$out_dir"
staging="$out_dir/staging"
rm -rf "$staging"
mkdir -p "$staging"
cp -R "$app" "$staging/"
ln -s /Applications "$staging/Applications"
dmg="$out_dir/$APP_NAME-$version.dmg"
rm -f "$dmg"
hdiutil create -volname "$VOLNAME" -srcfolder "$staging" -ov -format UDZO "$dmg"
rm -rf "$staging"

echo "== sign dmg =="
sign_path "$dmg" dmg

if [ "$skip_notarize" -eq 0 ]; then
    echo "== notarize (profile: $NOTARY_PROFILE) =="
    if ! xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait; then
        die "notarization failed — details: xcrun notarytool history --keychain-profile $NOTARY_PROFILE"
    fi
    echo "== staple =="
    xcrun stapler staple "$dmg" || die "stapling failed."
fi

echo "== verify =="
if [ "$adhoc" -eq 0 ] && [ "$skip_notarize" -eq 0 ]; then
    # spctl --type open is unreliable on DMGs ("Insufficient Context");
    # stapler validate is the authoritative staple check.
    xcrun stapler validate "$dmg" || die "staple validation failed."
    spctl --assess --type execute -vv "$app" || die "Gatekeeper rejected the app."
fi

if [ "$skip_notarize" -eq 0 ]; then
    echo "== appcast =="
    appcast_work="$out_dir/appcast-work"
    rm -rf "$appcast_work"
    mkdir -p "$appcast_work"
    cp "$zip_path" "$appcast_work/"
    # The prefix carries the tag AND a trailing slash: generate_appcast
    # resolves the enclosure against it with URL(string:relativeTo:),
    # where a base without the slash would replace the tag component.
    "$generate_appcast_bin" "$appcast_work" \
        --download-url-prefix "$RELEASE_URL_BASE/v$version/"
    mv "$appcast_work/appcast.xml" "$out_dir/appcast.xml"
    rm -rf "$appcast_work"
fi

cfbundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")
printf '\nrelease ready:\n  version: %s (CFBundleVersion %s)\n  app: %s\n  dmg: %s\n  zip: %s\n' "$version" "$cfbundle" "$app" "$dmg" "$zip_path"
if [ -f "$out_dir/appcast.xml" ]; then
    printf '  appcast: %s\n' "$out_dir/appcast.xml"
fi
