#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite — State Export (Windows)
# Version: Phoenix v2.2
# Component: state-export-windows
# Role: SECONDARY-PASSIVE / SECONDARY-ACTIVE
#
# Purpose:
#   Export validated Phoenix telemetry from WSL to Windows NTFS
#   for Syncthing distribution.
#
# Safety:
#   - Role validation
#   - Required/optional file manifest
#   - JSON validation
#   - Canonical Status validation
#   - Source freshness checking
#   - Preflight destination testing
#   - Temporary-file publication
#   - Copy verification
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
    printf 'ERROR: Phoenix core missing: %s\n' "$CORE_SCRIPT" >&2
    exit 1
fi

# shellcheck disable=SC1090
source "$CORE_SCRIPT"

phoenix_init

LOGFILE="${LOG_DIR}/export-state.log"
# shellcheck disable=SC2034
PHOENIX_LOGFILE="$LOGFILE"

# shellcheck disable=SC2153
SRC_DIR="$STATE_DIR"
STATUS_JSON="${SRC_DIR}/phoenix-status.json"
SUP_JSON="${SRC_DIR}/phoenix-supervisor.json"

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
# Cleanup
# ---------------------------------------------------------------------

STAGE_DIR=""

cleanup() {

    if [[ -n "$STAGE_DIR" && -d "$STAGE_DIR" ]]; then
        rm -rf -- "$STAGE_DIR"
    fi
}

trap cleanup EXIT

# ---------------------------------------------------------------------
# File Manifest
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

    [[ -f "$file" ]] || {
        fail "Missing JSON file: $file"
        return 1
    }

    [[ -r "$file" ]] || {
        fail "Unreadable JSON file: $file"
        return 1
    }

    if ! jq -e 'type == "object"' "$file" >/dev/null 2>&1; then
        fail "Invalid JSON object: $file"
        return 1
    fi

    return 0
}

# ---------------------------------------------------------------------
# Canonical Status Validation
# ---------------------------------------------------------------------

validate_status() {

    log "Validating canonical Phoenix Status"

    validate_json "$STATUS_JSON" || return 1

    if ! jq -e '
        .meta.schema_valid == true and
        .meta.cycle_valid == true
    ' "$STATUS_JSON" >/dev/null 2>&1; then

        fail "Canonical Status schema/cycle validation failed"
        return 1
    fi

    local role
    role=$(jq -r '.node.role // "UNKNOWN"' "$STATUS_JSON")

    case "$role" in

        SECONDARY-PASSIVE|SECONDARY-ACTIVE)
            log "Validated secondary role: $role"
            ;;

        *)
            fail "Unsupported or unknown node role: $role"
            return 1
            ;;

    esac

    if [[ -n "${NODE_ROLE:-}" && "$NODE_ROLE" != "$role" ]]; then

        fail "Configured role (${NODE_ROLE}) differs from Status role (${role})"
        return 1

    fi

    local freshness
    freshness=$(jq -r '.meta.freshness_valid // "unknown"' "$STATUS_JSON")

    if [[ "$freshness" != "true" ]]; then
        log_warn "Canonical Status reports freshness_valid=${freshness}"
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
        fail "Cannot read modification time: $file"
        return 1
    }

    age=$((now - modified))

    if (( age < 0 )); then
        fail "Source timestamp is in the future: $file"
        return 1
    fi

    if (( age > MAX_SOURCE_AGE_SECONDS )); then

        fail "Source too old: $file (${age}s)"
        return 1

    fi

    return 0
}

# ---------------------------------------------------------------------
# Source Manifest Validation
# ---------------------------------------------------------------------

validate_sources() {

    local file
    local source

    log "Validating required export files"

    for file in "${REQUIRED_FILES[@]}"; do

        source="${SRC_DIR}/${file}"

        validate_json "$source" || return 1
    done

    validate_source_age "$STATUS_JSON" || return 1
    validate_source_age "$SUP_JSON" || return 1

    local expected_cycle
    # shellcheck disable=SC2034
    local actual_cycle

    expected_cycle=$(jq -r '.supervisor_cycle // empty' "$SUP_JSON")

    [[ "$expected_cycle" =~ ^[0-9]+$ ]] || {
        fail "Invalid supervisor cycle identifier"
        return 1
    }

    if [[ -n "${SUPERVISOR_CYCLE:-}" ]]; then

        if [[ "$expected_cycle" != "$SUPERVISOR_CYCLE" ]]; then

            fail "Supervisor cycle mismatch: expected=${SUPERVISOR_CYCLE}, actual=${expected_cycle}"
            return 1

        fi
    fi

    log "Required source validation passed"

    return 0
}

# ---------------------------------------------------------------------
# Destination Preflight
# ---------------------------------------------------------------------

validate_destination() {

    log "Checking Windows export directory"

    [[ -d "$DEST_DIR" ]] || {
        fail "Windows export directory missing: $DEST_DIR"
        return 1
    }

    [[ -w "$DEST_DIR" ]] || {
        fail "Windows export directory not writable: $DEST_DIR"
        return 1
    }

    local testfile="${DEST_DIR}/.phoenix-write-test-$$"

    if ! printf 'test\n' > "$testfile"; then

        fail "Windows NTFS write test failed"
        return 1

    fi

    if ! rm -f -- "$testfile"; then

        fail "Cannot remove Windows NTFS test file"
        return 1

    fi

    return 0
}

# ---------------------------------------------------------------------
# Staging Helpers
# ---------------------------------------------------------------------

stage_file() {

    local source="$1"
    local filename="$2"
    local staged="${STAGE_DIR}/${filename}"

    validate_json "$source" || return 1

    if ! cp -- "$source" "$staged"; then
        fail "Staging failed: $filename"
        return 1
    fi

    if ! cmp -s -- "$source" "$staged"; then
        fail "Staged file verification failed: $filename"
        return 1
    fi

    return 0
}

# ---------------------------------------------------------------------
# Prepare Export
# ---------------------------------------------------------------------

prepare_export() {

    local file
    local source

    STAGE_DIR=$(mktemp -d "${DEST_DIR}/.phoenix-export.XXXXXXXX") || {
        fail "Unable to create NTFS staging directory"
        return 1
    }

    log "Preparing export payload"

    for file in "${REQUIRED_FILES[@]}"; do

        stage_file "${SRC_DIR}/${file}" "$file" || return 1

    done

    for file in "${OPTIONAL_WSL_FILES[@]}"; do

        source="${SRC_DIR}/${file}"

        if [[ -f "$source" ]]; then
            stage_file "$source" "$file" || return 1
        fi

    done

    for file in "${OPTIONAL_WINDOWS_FILES[@]}"; do

        source="${WIN_STATE}/${file}"

        if [[ -f "$source" ]]; then
            stage_file "$source" "$file" || return 1
        fi

    done

    return 0
}

# ---------------------------------------------------------------------
# Publish Export
# ---------------------------------------------------------------------

publish_export() {

    local file
    local staged
    local destination

    log "Publishing validated export payload"

    for staged in "$STAGE_DIR"/*.json; do

        [[ -f "$staged" ]] || {
            fail "Staging directory contains no JSON files"
            return 1
        }

        file="${staged##*/}"
        destination="${DEST_DIR}/${file}"

        if ! mv -f -- "$staged" "$destination"; then

            fail "Publication failed: $file"
            return 1

        fi

        if ! validate_json "$destination"; then
            fail "Published JSON validation failed: $file"
            return 1
        fi

    done

    return 0
}

# ---------------------------------------------------------------------
# Final Verification
# ---------------------------------------------------------------------

verify_export() {

    local file

    for file in "${REQUIRED_FILES[@]}"; do

        validate_json "${DEST_DIR}/${file}" || return 1

        if ! cmp -s \
            "${SRC_DIR}/${file}" \
            "${DEST_DIR}/${file}"; then

            fail "Export verification mismatch: $file"
            return 1

        fi

    done

    log "Required export files verified"

    return 0
}

# ---------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------

main() {

    log "========================================"
    log "Phoenix State Export v2.2 starting"
    log "Source=${SRC_DIR}"
    log "Destination=${DEST_DIR}"

    validate_status || return 1

    validate_sources || return 1

    validate_destination || return 1

    prepare_export || return 1

    publish_export || return 1

    verify_export || return 1

    log "Phoenix State Export completed successfully"

    return 0
}

main "$@"