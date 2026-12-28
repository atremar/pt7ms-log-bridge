#!/bin/sh
# analyze.sh — Xcode static analyzer pass for PT7MS Bridge.
#
# Deterministic complement to the Three-Pass security review (Pass 1):
# runs the built-in clang/Swift analyzer over the current tree. Meant to
# run ad hoc between reviews — deliberately NOT part of release.sh, which
# is a packaging pipeline (build → sign → DMG → notarize).
#
# Findings appear as "warning:" lines in the xcodebuild output; the exit
# status only reflects build failures. Filter with:
#   scripts/analyze.sh 2>&1 | grep -E "warning:|error:"
#
# Usage: scripts/analyze.sh
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

PROJECT="PT7MSBridge/PT7MSBridge.xcodeproj"
SCHEME="PT7MSBridge"

[ -d "$PROJECT" ] || {
    printf 'error: %s not found — run: xcodegen generate --spec PT7MSBridge/project.yml\n' "$PROJECT" >&2
    exit 1
}
command -v xcodebuild >/dev/null 2>&1 || {
    printf 'error: xcodebuild not found.\n' >&2
    exit 1
}

exec xcodebuild -project "$PROJECT" -scheme "$SCHEME" analyze
