#!/bin/sh
# reset-state.sh — dev-only state reset for PT7MS Bridge.
#
# Deliberate replacement for ad-hoc `rm` during development: resets the
# bridge's persisted pipeline state with resolved paths, an app-running
# guard and a confirmation prompt. settings.json, the Keychain and the
# bridge.log contents are never touched; the script only APPENDS one
# INFO line to bridge.log documenting the reset.
#
# Usage:
#   reset-state.sh [--store] [--fanout] [--archive] | [--all]
#                  [--dry-run] [--yes] [--settings <path>]
#
# Targets:
#   --store    store.json  (ingest dedupe memory + history)
#   --fanout   fanout.json (fan-out dedupe memory + upload states)
#   --archive  contents of the fldigi and UDP archive directories
#              (parent directories are kept)
#
# Without target flags the script asks interactively. --all selects all.
#
# Notes:
#   - The app must not be running: the stores keep in-memory state and
#     would rewrite deleted files on their next debounced flush.
#   - The state folder is the settings.json folder (the app keeps
#     settings.json, store.json and fanout.json together), so archive
#     paths honour user configuration. --settings points at a different
#     settings.json (tests/sandboxes); state files are then expected in
#     that folder, too.
#   - After a reset: content still present in fldigi's log.adif is
#     re-imported into RUMlogNG (duplicates possible); a re-broadcast
#     re-adds and re-uploads fan-out QSOs (qrz.com replaces its own
#     duplicates by call/band/mode/date). Archive deletion is irreversible.
set -u

APP_PROCESS="PT7MSBridge"
DEFAULT_SETTINGS="$HOME/Library/Application Support/PT7MS Bridge/settings.json"

die() {
    printf 'error: %s\n' "$1" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: reset-state.sh [--store] [--fanout] [--archive] | [--all]
                      [--dry-run] [--yes] [--settings <path>]

Targets:
  --store    store.json  (ingest dedupe memory + history)
  --fanout   fanout.json (fan-out dedupe memory + upload states)
  --archive  contents of the fldigi and UDP archive directories
             (parent directories are kept)
  --all      all of the above

Options:
  --dry-run        print what would be removed, modify nothing
  --yes            skip the confirmation prompt
  --settings <p>   read this settings.json instead of the default;
                   state files are expected in its folder, too
EOF
    exit 0
}

expand_tilde() {
    # NOTE: the tilde in the removal pattern must be quoted — an unquoted
    # `~` inside ${var#pattern} would itself expand to $HOME and strip
    # nothing.
    case "$1" in
        "~"*) printf '%s' "$HOME${1#"~"}" ;;
        *) printf '%s' "$1" ;;
    esac
}

is_safe_path() {
    # Refuse pathological targets: empty, "/" or the home directory.
    check=$1
    check=${check%/}
    [ -n "$check" ] || return 1
    [ "$check" = "/" ] && return 1
    [ "$check" = "$HOME" ] && return 1
    return 0
}

# Reads the settings.json fields the script needs and prints them as
# "key<TAB>value" lines. A missing file is the normal fresh-install case
# (defaults apply silently); an unreadable one is warned about, mirroring
# the app's behaviour.
read_settings() {
    python3 - "$settings_file" <<'PYEOF'
import json, sys

path = sys.argv[1]
defaults = {
    "archivePath": "~/Documents/PT7MSbridge/archive",
    "udpArchivePath": "~/Documents/PT7MSbridge/archive/udp",
    "bridgeLogPath": "~/Documents/PT7MSbridge/bridge.log",
}
settings = {}
try:
    with open(path) as handle:
        settings = json.load(handle)
    if not isinstance(settings, dict):
        raise ValueError("not a JSON object")
except FileNotFoundError:
    pass
except (OSError, ValueError) as error:
    print(f"warning: settings.json unreadable ({error}); using defaults",
          file=sys.stderr)
for key, default in defaults.items():
    value = settings.get(key)
    if not isinstance(value, str) or not value:
        value = default
    sys.stdout.write(f"{key}\t{value}\n")
utc = settings.get("logTimestampUTC")
if not isinstance(utc, bool):
    utc = True
sys.stdout.write("logTimestampUTC\t%s\n" % ("true" if utc else "false"))
PYEOF
}

store_flag=0
fanout_flag=0
archive_flag=0
dry_run=0
assume_yes=0
settings_file=$DEFAULT_SETTINGS

while [ $# -gt 0 ]; do
    case "$1" in
        --store)      store_flag=1 ;;
        --fanout)     fanout_flag=1 ;;
        --archive)    archive_flag=1 ;;
        --all)        store_flag=1; fanout_flag=1; archive_flag=1 ;;
        --dry-run|-n) dry_run=1 ;;
        --yes|-y)     assume_yes=1 ;;
        --settings)
            shift
            [ $# -gt 0 ] || die "--settings requires a path"
            settings_file=$1
            ;;
        --help|-h)    usage ;;
        *)            die "unknown option: $1 (see --help)" ;;
    esac
    shift
done

# The app must not run while its state files are deleted.
if pgrep -x "$APP_PROCESS" >/dev/null 2>&1; then
    die "$APP_PROCESS is running — quit it first; running stores would rewrite the deleted state on their next flush."
fi
command -v python3 >/dev/null 2>&1 || die "python3 not found (required to read settings.json)."

# The app keeps settings.json, store.json and fanout.json in one folder,
# so the state folder is derived from the settings file location.
state_dir=$(dirname "$settings_file")
store_file=$state_dir/store.json
fanout_file=$state_dir/fanout.json

archive_path=""
udp_archive_path=""
bridge_log_path=""
stamp_utc="true"
TAB=$(printf '\t')
while IFS=$TAB read -r key value; do
    case "$key" in
        archivePath)     archive_path=$value ;;
        udpArchivePath)  udp_archive_path=$value ;;
        bridgeLogPath)   bridge_log_path=$value ;;
        logTimestampUTC) stamp_utc=$value ;;
    esac
done <<EOF
$(read_settings)
EOF

# Interactive target selection when no flags were given.
if [ "$store_flag" -eq 0 ] && [ "$fanout_flag" -eq 0 ] && [ "$archive_flag" -eq 0 ]; then
    printf 'Targets:\n  1) store.json   (ingest dedupe memory + history)\n  2) fanout.json  (fan-out dedupe memory + upload states)\n  3) archives     (fldigi + UDP, contents only)\n  a) all of the above\n  q) quit\n'
    printf 'Choice: '
    read -r answer
    case "$answer" in
        1)   store_flag=1 ;;
        2)   fanout_flag=1 ;;
        3)   archive_flag=1 ;;
        a|A) store_flag=1; fanout_flag=1; archive_flag=1 ;;
        *)   echo "nothing selected; exiting."
             exit 0
             ;;
    esac
fi

if [ "$archive_flag" -eq 1 ]; then
    fldigi_archive=$(expand_tilde "$archive_path")
    udp_archive=$(expand_tilde "$udp_archive_path")
    is_safe_path "$fldigi_archive" || die "unsafe archive path in settings.json: '$archive_path' — refusing."
    is_safe_path "$udp_archive" || die "unsafe UDP archive path in settings.json: '$udp_archive_path' — refusing."
fi

show_plan() {
    echo "Plan (settings: $settings_file):"
    if [ "$store_flag" -eq 1 ]; then
        echo "  store:   $store_file"
        echo "           -> ingest dedupe memory + history removed;"
        echo "              content still in fldigi's log.adif will be re-imported into RUMlogNG (duplicates possible)."
    fi
    if [ "$fanout_flag" -eq 1 ]; then
        echo "  fanout:  $fanout_file"
        echo "           -> fan-out dedupe memory + upload states removed;"
        echo "              a re-broadcast re-adds and re-uploads QSOs (qrz.com replaces its own duplicates)."
    fi
    if [ "$archive_flag" -eq 1 ]; then
        echo "  archive: $fldigi_archive"
        echo "           $udp_archive"
        echo "           -> raw debug evidence deleted (irreversible); parent directories kept."
    fi
}

show_plan
if [ "$dry_run" -eq 0 ] && [ "$assume_yes" -eq 0 ]; then
    printf 'Type "reset" to continue: '
    read -r answer
    [ "$answer" = "reset" ] || die "aborted — nothing was modified."
fi

removed_count=0
done_targets=""

reset_file() {
    target=$2
    if [ ! -f "$target" ]; then
        printf 'not present: %s (skipped)\n' "$target"
        return 0
    fi
    if [ "$dry_run" -eq 1 ]; then
        printf 'would remove: %s\n' "$target"
        return 0
    fi
    rm -f "$target"
    removed_count=$((removed_count + 1))
    printf 'removed: %s\n' "$target"
    done_targets="$done_targets $1"
}

# Deletes the directory's children (day folders etc.) and keeps the
# parent directory itself. The optional third argument excludes one
# child path — needed because the default UDP archive (…/archive/udp)
# is nested inside the fldigi archive; without the exclusion the fldigi
# sweep would swallow it, misattribute its items and drop its parent.
reset_archive_dir() {
    target=$2
    exclude=${3-}
    if [ ! -d "$target" ]; then
        printf 'not present: %s (skipped)\n' "$target"
        return 0
    fi
    count=$(find "$target" -mindepth 1 -maxdepth 1 ! -path "$exclude" | wc -l | tr -d ' ')
    if [ "$count" -eq 0 ]; then
        printf 'empty: %s (skipped)\n' "$target"
        return 0
    fi
    if [ "$dry_run" -eq 1 ]; then
        find "$target" -mindepth 1 -maxdepth 1 ! -path "$exclude" -print | sed 's/^/  would remove: /'
        printf 'would remove %d item(s) in %s\n' "$count" "$target"
        return 0
    fi
    find "$target" -mindepth 1 -maxdepth 1 ! -path "$exclude" -exec rm -rf {} +
    removed_count=$((removed_count + count))
    printf 'removed %d item(s) in %s (parent kept)\n' "$count" "$target"
    done_targets="$done_targets $1"
}

[ "$store_flag" -eq 1 ] && reset_file store "$store_file"
[ "$fanout_flag" -eq 1 ] && reset_file fanout "$fanout_file"
if [ "$archive_flag" -eq 1 ]; then
    reset_archive_dir fldigi-archive "$fldigi_archive" "$udp_archive"
    reset_archive_dir udp-archive "$udp_archive" ""
fi

done_targets=${done_targets# }
if [ "$dry_run" -eq 0 ] && [ "$removed_count" -gt 0 ] && [ -n "$done_targets" ]; then
    # Traceability: one INFO line in the configured bridge.log, matching
    # the app's line format and timestamp style (logTimestampUTC).
    log_file=$(expand_tilde "$bridge_log_path")
    log_dir=$(dirname "$log_file")
    mkdir -p "$log_dir" || die "cannot create log directory: $log_dir"
    if [ "$stamp_utc" = "true" ]; then
        stamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    else
        stamp=$(date +"%Y-%m-%dT%H:%M:%S%z")
    fi
    printf '%s [INFO ] bridge state reset by reset-state.sh: %s (%d item(s) removed)\n' \
        "$stamp" "$done_targets" "$removed_count" >> "$log_file" \
        || die "cannot append to bridge.log: $log_file"
    printf 'logged: %s\n' "$log_file"
fi

if [ "$dry_run" -eq 1 ]; then
    echo "dry run — nothing was modified."
else
    echo "done."
fi
exit 0
