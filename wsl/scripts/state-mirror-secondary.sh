#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite - State Mirror (Secondary)
# Version: Phoenix v2.2
# Component: state-mirror-secondary
# Role: MASTERZERO receiver
# Refactor: 2026-12-19 — v2.1 -> v2.2 rewrite and upgrade
# Maintainer: SemperFix Automation (Bruce)-
#
# Purpose:
#   Import SECONDARY telemetry from Windows Syncthing staging
#   into MASTERZERO's WSL state directory.
#
# Safety:
#   - Manifest schema and role validation
#   - SHA-256 verification
#   - Required file verification
#   - Supervisor cycle consistency
#   - Anti-rollback cycle check
#   - Change-aware copying
#   - WSL-local staging
#   - Manifest committed last
#   - No automatic optional-file deletion
#   - Nonzero exit on failure
# =====================================================================

set -euo pipefail

umask 002

export LC_ALL=C.UTF-8
export LANG=C.UTF-8

# -------------------------------------------------------------
# Configuration
# -------------------------------------------------------------

SCRIPT_DIR="/opt/semperfix/scripts"
CORE_SCRIPT="${SCRIPT_DIR}/phoenix-core.sh"

SRC="/mnt/c/semperfix/secondary"
DST="/var/lib/semperfix/state/secondary"

MANIFEST_NAME="phoenix-export-manifest.json"

LOCKFILE="/run/lock/phoenix-state-mirror-secondary.lock"

# -------------------------------------------------------------
# Phoenix initialization
# -------------------------------------------------------------

if [[ ! -f "$CORE_SCRIPT" ]]; then
    printf 'ERROR: Missing Phoenix core: %s\n' \
        "$CORE_SCRIPT" >&2
    exit 1
fi

# shellcheck disable=SC1090
source "$CORE_SCRIPT"

phoenix_init

LOGFILE="${LOG_DIR}/state-mirror-secondary.log"
# shellcheck disable=SC2034
PHOENIX_LOGFILE="$LOGFILE"

# -------------------------------------------------------------
# Logging
# -------------------------------------------------------------

log() {
    phoenix_log_file "INFO" "$*"
}

log_error() {
    phoenix_log_file "ERROR" "$*"
}

fail() {
    log_error "$*"
    return 1
}

# -------------------------------------------------------------
# Runtime
# -------------------------------------------------------------

STAGE_DIR=""

SOURCE_CYCLE=""
SOURCE_ROLE=""

COPIED=0
UNCHANGED=0

FILES=()
HASHES=()
CHANGED_FILES=()

REQUIRED_FILES=(
    "phoenix-heartbeat.json"
    "mesh-status.json"
    "mesh-activate.json"
    "mesh-verify.json"
    "mesh-handshake.json"
    "quic-client-status.json"
    "phoenix-supervisor.json"
    "phoenix-status.json"
)

# -------------------------------------------------------------
# Cleanup
# -------------------------------------------------------------

cleanup() {

    if [[ -n "$STAGE_DIR" && -d "$STAGE_DIR" ]]; then
        rm -rf -- "$STAGE_DIR" ||
            log_error "Failed to remove staging directory"
    fi
}

trap cleanup EXIT

# -------------------------------------------------------------
# Dependencies and lock
# -------------------------------------------------------------

check_dependencies() {

    local cmd

    for cmd in jq sha256sum cmp cp mv mktemp flock rm; do

        command -v "$cmd" >/dev/null 2>&1 || {
            fail "Missing command: $cmd"
            return 1
        }

    done
}

acquire_lock() {

    exec 200>"$LOCKFILE" || {
        fail "Cannot open mirror lock"
        return 1
    }

    flock -n 200 || {
        fail "State mirror already running"
        return 1
    }
}

# -------------------------------------------------------------
# JSON validation
# -------------------------------------------------------------

validate_json() {

    local file="$1"

    [[ -f "$file" && -r "$file" && ! -L "$file" ]] || {
        fail "Missing or unsafe JSON: $file"
        return 1
    }

    jq -s -e '
        length == 1 and
        (.[0] | type == "object")
    ' "$file" >/dev/null 2>&1 || {
        fail "Invalid JSON: $file"
        return 1
    }
}

# -------------------------------------------------------------
# Filename allowlist
# -------------------------------------------------------------

allowed_file() {

    case "$1" in
        phoenix-heartbeat.json|\
        mesh-status.json|\
        mesh-activate.json|\
        mesh-verify.json|\
        mesh-handshake.json|\
        quic-client-status.json|\
        phoenix-supervisor.json|\
        phoenix-status.json|\
        phoenix-failover.json|\
        phoenix-promote.json|\
        windows-heartbeat.json)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

# -------------------------------------------------------------
# Read and validate manifest
# -------------------------------------------------------------

load_manifest() {

    local manifest="${SRC}/${MANIFEST_NAME}"
    local file
    local hash
    local entry

    validate_json "$manifest" || return 1

    if ! jq -e '
        .schema_version == "2.2" and
        (.node_role == "SECONDARY-PASSIVE" or
         .node_role == "SECONDARY-ACTIVE") and
        (.supervisor_cycle | type == "string" and
         test("^[0-9]+$")) and
        (.files | type == "object" and length > 0) and
        all(.files[]; type == "string" and
            test("^[0-9a-f]{64}$"))
    ' "$manifest" >/dev/null 2>&1; then

        fail "Invalid export manifest structure"
        return 1
    fi

    SOURCE_CYCLE=$(
        jq -r '.supervisor_cycle' "$manifest"
    )

    SOURCE_ROLE=$(
        jq -r '.node_role' "$manifest"
    )

    # Read the exact filename/hash pairs in the manifest.

    while IFS= read -r entry; do

        file="${entry%%$'\t'*}"
        hash="${entry#*$'\t'}"

        allowed_file "$file" || {
            fail "Unexpected manifest filename: $file"
            return 1
        }

        FILES+=("$file")
        HASHES+=("$hash")

    done < <(
        jq -r '.files | to_entries[] |
            [.key, .value] | @tsv' "$manifest"
    )

    # Every required file must be represented.

    for file in "${REQUIRED_FILES[@]}"; do

        if ! jq -e --arg name "$file" \
            '.files | has($name)' \
            "$manifest" >/dev/null; then

            fail "Required file absent from manifest: $file"
            return 1
        fi

    done

    return 0
}

# -------------------------------------------------------------
# SHA-256 verification
# -------------------------------------------------------------

verify_hash() {

    local file="$1"
    local expected="$2"
    local actual

    [[ -f "$file" && ! -L "$file" ]] || {
        fail "Missing or unsafe payload: $file"
        return 1
    }

    actual=$(sha256sum "$file") || {
        fail "Cannot hash: $file"
        return 1
    }

    actual="${actual%% *}"

    [[ "$actual" == "$expected" ]] || {
        fail "SHA-256 mismatch: $file"
        return 1
    }
}

# -------------------------------------------------------------
# Validate source generation
# -------------------------------------------------------------

validate_source_payload() {

    local i
    local file

    for i in "${!FILES[@]}"; do

        file="${FILES[$i]}"

        validate_json "${SRC}/${file}" || return 1

        verify_hash \
            "${SRC}/${file}" \
            "${HASHES[$i]}" || return 1

    done

    # Verify the Supervisor cycle within the payload.

    local payload_cycle

    payload_cycle=$(
        jq -r '.supervisor_cycle // empty' \
            "${SRC}/phoenix-supervisor.json"
    )

    [[ "$payload_cycle" == "$SOURCE_CYCLE" ]] || {
        fail "Supervisor cycle does not match manifest"
        return 1
    }

    payload_cycle=$(
        jq -r '.meta.supervisor_cycle // empty' \
            "${SRC}/phoenix-status.json"
    )

    [[ "$payload_cycle" == "$SOURCE_CYCLE" ]] || {
        fail "Status cycle does not match manifest"
        return 1
    }

    return 0
}

# -------------------------------------------------------------
# Prevent generation rollback
# -------------------------------------------------------------

check_generation() {

    local previous="${DST}/${MANIFEST_NAME}"
    local previous_cycle

    [[ -f "$previous" ]] || return 0

    validate_json "$previous" || return 1

    previous_cycle=$(
        jq -r '.supervisor_cycle // empty' "$previous"
    )

    [[ "$previous_cycle" =~ ^[0-9]+$ ]] || {
        fail "Invalid previous generation"
        return 1
    }

    # Compare normalized decimal strings without arithmetic
    # overflow or interpreting leading zeroes as octal.

    local old="${previous_cycle#"${previous_cycle%%[!0]*}"}"
    local current="${SOURCE_CYCLE#"${SOURCE_CYCLE%%[!0]*}"}"

    old="${old:-0}"
    current="${current:-0}"

    if (( ${#current} < ${#old} )); then
        fail "Refusing older export generation"
        return 1
    fi

    if (( ${#current} == ${#old} )) &&
       [[ "$current" < "$old" ]]; then

        fail "Refusing older export generation"
        return 1
    fi

    return 0
}

# -------------------------------------------------------------
# Prepare changed files
# -------------------------------------------------------------

prepare_payload() {

    local i
    local file
    local source
    local destination
    local staged

    STAGE_DIR=$(
        mktemp -d "${DST}/.phoenix-mirror.XXXXXXXX"
    ) || {
        fail "Cannot create WSL staging directory"
        return 1
    }

    for i in "${!FILES[@]}"; do

        file="${FILES[$i]}"
        source="${SRC}/${file}"
        destination="${DST}/${file}"

        if [[ -L "$destination" ||
              ( -e "$destination" && ! -f "$destination" ) ]]; then
            fail "Unsafe destination: $destination"
            return 1
        fi

        if [[ -f "$destination" ]] &&
           cmp -s -- "$source" "$destination"; then

            UNCHANGED=$((UNCHANGED + 1))
            continue

        fi

        staged="${STAGE_DIR}/${file}"

        if ! cp -- "$source" "$staged"; then
            fail "Copy failed: $file"
            return 1
        fi

        verify_hash "$staged" "${HASHES[$i]}" ||
            return 1

        CHANGED_FILES+=("$file")

    done

    return 0
}

# -------------------------------------------------------------
# Recheck manifest before publication
# -------------------------------------------------------------

verify_manifest_unchanged() {

    local source="${SRC}/${MANIFEST_NAME}"

    validate_json "$source" || return 1

    local cycle
    cycle=$(jq -r '.supervisor_cycle // empty' "$source")

    [[ "$cycle" == "$SOURCE_CYCLE" ]] || {
        fail "Manifest changed during transfer"
        return 1
    }

    # Hash validation catches changed payload contents.
    validate_source_payload || return 1

    return 0
}

# -------------------------------------------------------------
# Publish payload
# -------------------------------------------------------------

publish_payload() {

    local file

    for file in "${CHANGED_FILES[@]}"; do

        if ! mv -f -- \
            "${STAGE_DIR}/${file}" \
            "${DST}/${file}"; then

            fail "Failed to publish: $file"
            return 1

        fi

        COPIED=$((COPIED + 1))

    done

    return 0
}

# -------------------------------------------------------------
# Final verification
# -------------------------------------------------------------

verify_destination() {

    local i

    for i in "${!FILES[@]}"; do

        verify_hash \
            "${DST}/${FILES[$i]}" \
            "${HASHES[$i]}" || return 1

    done

    return 0
}

# -------------------------------------------------------------
# Commit manifest last
# -------------------------------------------------------------

commit_manifest() {

    local source="${SRC}/${MANIFEST_NAME}"
    local destination="${DST}/${MANIFEST_NAME}"
    local staged="${STAGE_DIR}/${MANIFEST_NAME}"

    if [[ -L "$destination" ||
          ( -e "$destination" && ! -f "$destination" ) ]]; then

        fail "Unsafe destination manifest"
        return 1
    fi

    if ! cp -- "$source" "$staged"; then
        fail "Cannot stage manifest"
        return 1
    fi

    validate_json "$staged" || return 1

    # Ensure the staged manifest is still the generation
    # whose payload we verified.

    if ! cmp -s -- "$source" "$staged"; then
        fail "Manifest changed during commit"
        return 1
    fi

    if [[ -f "$destination" ]] &&
       cmp -s -- "$staged" "$destination"; then

        return 0
    fi

    if ! mv -f -- "$staged" "$destination"; then
        fail "Manifest commit failed"
        return 1
    fi

    return 0
}

# -------------------------------------------------------------
# Main
# -------------------------------------------------------------

main() {

    check_dependencies || return 1

    acquire_lock || return 1

    [[ -d "$SRC" ]] || {
        fail "Syncthing source directory missing"
        return 1
    }

    [[ -d "$DST" && -w "$DST" ]] || {
        fail "WSL destination missing or not writable"
        return 1
    }

    load_manifest || return 1

    check_generation || return 1

    validate_source_payload || return 1

    prepare_payload || return 1

    verify_manifest_unchanged || return 1

    publish_payload || return 1

    verify_destination || return 1

    commit_manifest || return 1

    log "Mirror committed: cycle=${SOURCE_CYCLE}, role=${SOURCE_ROLE}, copied=${COPIED}, unchanged=${UNCHANGED}"

    return 0
}

main "$@"