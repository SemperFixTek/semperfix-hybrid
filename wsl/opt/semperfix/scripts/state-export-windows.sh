#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite - State Export (Windows)
# Version: Phoenix v2.2
# Component: state-export-windows
# Role: SECONDARY-PASSIVE / SECONDARY-ACTIVE
#
# Purpose:
#   Export validated Phoenix telemetry from WSL to Windows NTFS
#   for Syncthing distribution.
#
# Features:
#   - Role validation
#   - Required/optional file manifests
#   - Strict JSON syntax validation
#   - Canonical Status validation
#   - Source freshness validation
#   - Supervisor cycle validation
#   - Change-aware copying
#   - Temporary-file publication
#   - Copy verification
#   - Removal of obsolete optional payloads
#   - Concurrent execution protection
#   - Reduced NTFS writes
#   - Nonzero exit on failure
# =====================================================================

set -euo pipefail

umask 002

export LC_ALL=C.UTF-8
export LANG=C.UTF-8

# ---------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------

SCRIPT_DIR="/opt/semperfix/scripts"
CORE_SCRIPT="${SCRIPT_DIR}/phoenix-core.sh"

DEST_DIR="/mnt/c/semperfix/secondary"
WIN_STATE="/mnt/c/semperfix/state"

MAX_SOURCE_AGE_SECONDS=120

# ---------------------------------------------------------------------
# Initialize Phoenix
# ---------------------------------------------------------------------

if [[ ! -f "$CORE_SCRIPT" ]]; then
    printf 'ERROR: Phoenix core missing: %s\n' \
        "$CORE_SCRIPT" >&2
    exit 1
fi

# shellcheck disable=SC1090
source "$CORE_SCRIPT"

phoenix_init

LOGFILE="${LOG_DIR}/export-state.log"
PHOENIX_LOGFILE="$LOGFILE"

SRC_DIR="$STATE_DIR"

STATUS_JSON="${SRC_DIR}/phoenix-status.json"
SUP_JSON="${SRC_DIR}/phoenix-supervisor.json"

LOCKFILE="${STATE_DIR}/.state-export-windows.lock"

# ---------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------

log() {
    phoenix_log_file "INFO" "$*"
}

log_warn() {
    phoenix_log_file "WARN" "$*"
}

log_error() {
    phoenix_log_file "ERROR" "$*"
}

fail() {
    log_error "$*"
    return 1
}

# ---------------------------------------------------------------------
# Locking
# ---------------------------------------------------------------------

exec 200>"$LOCKFILE"

if ! flock -n 200; then
    fail "State export already running"
    exit 1
fi

# ---------------------------------------------------------------------
# Runtime Variables
# ---------------------------------------------------------------------

STAGE_DIR=""

COPIED=0
UNCHANGED=0
REMOVED=0

declare -a CHANGED_FILES=()
declare -a CHANGED_SOURCES=()

# ---------------------------------------------------------------------
# Cleanup
# ---------------------------------------------------------------------

cleanup() {

    if [[ -n "$STAGE_DIR" && -d "$STAGE_DIR" ]]; then

        rm -rf -- "$STAGE_DIR" ||
            log_error "Unable to remove staging directory"

    fi
}

trap cleanup EXIT

# ---------------------------------------------------------------------
# File Manifests
# ---------------------------------------------------------------------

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

OPTIONAL_WSL_FILES=(
    "phoenix-failover.json"
    "phoenix-promote.json"
)

OPTIONAL_WINDOWS_FILES=(
    "windows-heartbeat.json"
)

# ---------------------------------------------------------------------
# JSON Validation
# ---------------------------------------------------------------------

validate_json() {

    local file="$1"

    if [[ ! -f "$file" ]]; then
        fail "Missing JSON: $file"
        return 1
    fi

    if [[ ! -r "$file" ]]; then
        fail "Unreadable JSON: $file"
        return 1
    fi

    # Require exactly one valid JSON object.

    if ! jq -s -e '
        length == 1 and
        (.[0] | type == "object")
    ' "$file" >/dev/null 2>&1; then

        fail "Invalid JSON: $file"
        return 1
    fi

    return 0
}

# ---------------------------------------------------------------------
# Canonical Status Validation
# ---------------------------------------------------------------------

validate_status() {

    local role
    local freshness

    validate_json "$STATUS_JSON" || return 1

    if ! jq -e '
        .meta.schema_valid == true and
        .meta.cycle_valid == true
    ' "$STATUS_JSON" >/dev/null 2>&1; then

        fail "Canonical Status integrity invalid"
        return 1
    fi

    role=$(
        jq -r '.node.role // "UNKNOWN"' "$STATUS_JSON"
    )

    case "$role" in

        SECONDARY-PASSIVE|SECONDARY-ACTIVE)
            ;;

        *)
            fail "Unsupported export role: $role"
            return 1
            ;;

    esac

    if [[ -n "${NODE_ROLE:-}" &&
          "$NODE_ROLE" != "$role" ]]; then

        fail "Role mismatch: configured=${NODE_ROLE}, status=${role}"
        return 1
    fi

    freshness=$(
        jq -r '.meta.freshness_valid // "unknown"' \
            "$STATUS_JSON"
    )

    if [[ "$freshness" != "true" ]]; then

        log_warn \
            "Status freshness validation: ${freshness}"

    fi

    return 0
}

# ---------------------------------------------------------------------
# Source Age Validation
# ---------------------------------------------------------------------

validate_source_age() {

    local file="$1"

    local now
    local modified
    local age

    now=$(date +%s)

    modified=$(stat -c %Y "$file") || {
        fail "Unable to read source timestamp: $file"
        return 1
    }

    age=$((now - modified))

    if (( age < 0 )); then

        fail "Future source timestamp: $file"
        return 1

    fi

    if (( age > MAX_SOURCE_AGE_SECONDS )); then

        fail "Expired source: $file age=${age}s"
        return 1

    fi

    return 0
}

# ---------------------------------------------------------------------
# Validate Required Sources
# ---------------------------------------------------------------------

validate_sources() {

    local file
    local expected_cycle

    for file in "${REQUIRED_FILES[@]}"; do

        validate_json "${SRC_DIR}/${file}" ||
            return 1

    done

    validate_source_age "$STATUS_JSON" || return 1
    validate_source_age "$SUP_JSON" || return 1

    expected_cycle=$(
        jq -r '.supervisor_cycle // empty' "$SUP_JSON"
    )

    if [[ ! "$expected_cycle" =~ ^[0-9]+$ ]]; then

        fail "Invalid Supervisor cycle identifier"
        return 1

    fi

    if [[ -n "${SUPERVISOR_CYCLE:-}" ]]; then

        if [[ "$expected_cycle" != "$SUPERVISOR_CYCLE" ]]; then

            fail \
                "Supervisor cycle mismatch: expected=${SUPERVISOR_CYCLE}, actual=${expected_cycle}"

            return 1

        fi

    fi

    return 0
}

# ---------------------------------------------------------------------
# Destination Validation
# ---------------------------------------------------------------------

validate_destination() {

    if [[ ! -d "$DEST_DIR" ]]; then

        fail "Windows export directory missing: $DEST_DIR"
        return 1

    fi

    return 0
}

# ---------------------------------------------------------------------
# Stage Directory
# ---------------------------------------------------------------------

create_stage_directory() {

    [[ -n "$STAGE_DIR" ]] && return 0

    STAGE_DIR=$(
        mktemp -d "${DEST_DIR}/.phoenix-export.XXXXXXXX"
    ) || {

        fail "Unable to create Windows staging directory"
        return 1

    }

    return 0
}

# ---------------------------------------------------------------------
# Change-Aware File Preparation
# ---------------------------------------------------------------------

prepare_file() {

    local source="$1"
    local filename="$2"

    local destination="${DEST_DIR}/${filename}"
    local staged

    validate_json "$source" || return 1

    # -------------------------------------------------------------
    # Skip unchanged content.
    # -------------------------------------------------------------

    if [[ -f "$destination" ]]; then

        if cmp -s -- "$source" "$destination"; then

            UNCHANGED=$((UNCHANGED + 1))

            return 0

        fi

    fi

    # -------------------------------------------------------------
    # Content has changed or destination is missing.
    # -------------------------------------------------------------

    create_stage_directory || return 1

    staged="${STAGE_DIR}/${filename}"

    if ! cp -- "$source" "$staged"; then

        fail "Unable to stage: $filename"
        return 1

    fi

    if ! cmp -s -- "$source" "$staged"; then

        fail "Staging verification failed: $filename"
        return 1

    fi

    CHANGED_FILES+=("$filename")
    CHANGED_SOURCES+=("$source")

    return 0
}

# ---------------------------------------------------------------------
# Prepare Required Payload
# ---------------------------------------------------------------------

prepare_required() {

    local file

    for file in "${REQUIRED_FILES[@]}"; do

        prepare_file \
            "${SRC_DIR}/${file}" \
            "$file" || return 1

    done

    return 0
}

# ---------------------------------------------------------------------
# Prepare Optional Payload
# ---------------------------------------------------------------------

prepare_optional() {

    local file
    local source

    for file in "${OPTIONAL_WSL_FILES[@]}"; do

        source="${SRC_DIR}/${file}"

        if [[ -f "$source" ]]; then

            prepare_file "$source" "$file" ||
                return 1

        fi

    done

    for file in "${OPTIONAL_WINDOWS_FILES[@]}"; do

        source="${WIN_STATE}/${file}"

        if [[ -f "$source" ]]; then

            prepare_file "$source" "$file" ||
                return 1

        fi

    done

    return 0
}

# ---------------------------------------------------------------------
# Validate Staged Payload
# ---------------------------------------------------------------------

validate_staged_payload() {

    local index
    local filename
    local source
    local staged

    for index in "${!CHANGED_FILES[@]}"; do

        filename="${CHANGED_FILES[$index]}"
        source="${CHANGED_SOURCES[$index]}"
        staged="${STAGE_DIR}/${filename}"

        validate_json "$staged" || return 1

        if ! cmp -s -- "$source" "$staged"; then

            fail "Source changed during staging: $filename"
            return 1

        fi

    done

    return 0
}

# ---------------------------------------------------------------------
# Publish Changed Files
# ---------------------------------------------------------------------

publish_changed() {

    local filename
    local staged
    local destination

    for filename in "${CHANGED_FILES[@]}"; do

        staged="${STAGE_DIR}/${filename}"
        destination="${DEST_DIR}/${filename}"

        if ! mv -f -- "$staged" "$destination"; then

            fail "Unable to publish: $filename"
            return 1

        fi

        COPIED=$((COPIED + 1))

    done

    return 0
}

# ---------------------------------------------------------------------
# Remove Obsolete Optional Files
# ---------------------------------------------------------------------

remove_obsolete_optional() {

    local file
    local source
    local destination

    for file in "${OPTIONAL_WSL_FILES[@]}"; do

        source="${SRC_DIR}/${file}"
        destination="${DEST_DIR}/${file}"

        if [[ ! -e "$source" && -e "$destination" ]]; then

            if ! rm -f -- "$destination"; then

                fail "Unable to remove obsolete optional file: $file"
                return 1

            fi

            REMOVED=$((REMOVED + 1))

        fi

    done

    for file in "${OPTIONAL_WINDOWS_FILES[@]}"; do

        source="${WIN_STATE}/${file}"
        destination="${DEST_DIR}/${file}"

        if [[ ! -e "$source" && -e "$destination" ]]; then

            if ! rm -f -- "$destination"; then

                fail "Unable to remove obsolete optional file: $file"
                return 1

            fi

            REMOVED=$((REMOVED + 1))

        fi

    done

    return 0
}

# ---------------------------------------------------------------------
# Final Verification
# ---------------------------------------------------------------------

verify_export() {

    local file
    local source
    local destination

    # Required files must always be present and identical.

    for file in "${REQUIRED_FILES[@]}"; do

        source="${SRC_DIR}/${file}"
        destination="${DEST_DIR}/${file}"

        validate_json "$destination" || return 1

        if ! cmp -s -- "$source" "$destination"; then

            fail "Required export verification failed: $file"
            return 1

        fi

    done

    # Optional WSL files must match when present.

    for file in "${OPTIONAL_WSL_FILES[@]}"; do

        source="${SRC_DIR}/${file}"
        destination="${DEST_DIR}/${file}"

        if [[ -f "$source" ]]; then

            validate_json "$destination" || return 1

            if ! cmp -s -- "$source" "$destination"; then

                fail "Optional export verification failed: $file"
                return 1

            fi

        elif [[ -e "$destination" ]]; then

            fail "Obsolete optional file remains: $file"
            return 1

        fi

    done

    # Optional Windows telemetry must also match.

    for file in "${OPTIONAL_WINDOWS_FILES[@]}"; do

        source="${WIN_STATE}/${file}"
        destination="${DEST_DIR}/${file}"

        if [[ -f "$source" ]]; then

            validate_json "$destination" || return 1

            if ! cmp -s -- "$source" "$destination"; then

                fail "Windows telemetry verification failed: $file"
                return 1

            fi

        elif [[ -e "$destination" ]]; then

            fail "Obsolete Windows telemetry remains: $file"
            return 1

        fi

    done

    return 0
}

# ---------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------

main() {

    validate_status || return 1

    validate_sources || return 1

    validate_destination || return 1

    prepare_required || return 1

    prepare_optional || return 1

    validate_staged_payload || return 1

    publish_changed || return 1

    remove_obsolete_optional || return 1

    verify_export || return 1

    # Keep routine logging compact.

    log \
        "Export successful: copied=${COPIED}, unchanged=${UNCHANGED}, removed=${REMOVED}"

    return 0
}

main "$@"