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
# Safety:
#   - Strict JSON validation
#   - Canonical Status integrity checks
#   - Supervisor cycle verification
#   - Required and optional file manifests
#   - Change-aware copying
#   - Staged file publication
#   - Source and destination verification
#   - Export commit manifest with SHA-256 hashes
#   - No automatic optional-file deletion
#   - Concurrent execution protection
#   - Explicit nonzero exit status on failure
#
# IMPORTANT:
#   Receiving mirror must validate the export manifest.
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

MANIFEST_NAME="phoenix-export-manifest.json"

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
# Dependencies
# ---------------------------------------------------------------------

check_dependencies() {

    local command_name

    for command_name in \
        jq cmp cp mv stat date \
        sha256sum mktemp flock rm
    do

        if ! command -v "$command_name" >/dev/null 2>&1; then
            fail "Required command missing: $command_name"
            return 1
        fi

    done

    return 0
}

# ---------------------------------------------------------------------
# Locking
# ---------------------------------------------------------------------

acquire_lock() {

    exec 200<>"$LOCKFILE" || {
        fail "Cannot open export lock"
        return 1
    }

    if ! flock -n 200; then

        fail "State export already running"
        return 1

    fi

    return 0
}

# ---------------------------------------------------------------------
# Runtime State
# ---------------------------------------------------------------------

STAGE_DIR=""

COPIED=0
UNCHANGED=0

ACTIVE_FILES=()
ACTIVE_SOURCES=()

CHANGED_FILES=()

EXPORT_CYCLE=""

# ---------------------------------------------------------------------
# Cleanup
# ---------------------------------------------------------------------

cleanup() {

    if [[ -n "$STAGE_DIR" && -d "$STAGE_DIR" ]]; then
        rm -rf -- "$STAGE_DIR" || true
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

    [[ -f "$file" && -r "$file" && ! -L "$file" ]] || {
        fail "Missing, unreadable, or unsafe JSON: $file"
        return 1
    }

    if ! jq -s -e '
        length == 1 and
        (.[0] | type == "object")
    ' "$file" >/dev/null 2>&1; then

        fail "Invalid JSON object: $file"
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
    (.meta.schema_valid == true or
     .meta.schema_valid == "true")
    and
    (.meta.cycle_valid == true or
     .meta.cycle_valid == "true")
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

        fail "Configured role differs from Status role"
        return 1

    fi

    freshness=$(
        jq -r '.meta.freshness_valid // "unknown"' \
            "$STATUS_JSON"
    )

    if [[ "$freshness" != "true" ]]; then
        log_warn "Status freshness_valid=${freshness}"
    fi

    return 0
}

# ---------------------------------------------------------------------
# Source Freshness
# ---------------------------------------------------------------------

validate_source_age() {

    local file="$1"
    local now
    local modified
    local age

    now=$(date +%s)

    modified=$(stat -c %Y "$file") || {
        fail "Cannot stat source: $file"
        return 1
    }

    age=$((now - modified))

    if (( age < 0 || age > MAX_SOURCE_AGE_SECONDS )); then

        fail "Source age invalid: $file age=${age}s"
        return 1

    fi

    return 0
}

# ---------------------------------------------------------------------
# Cycle Validation
# ---------------------------------------------------------------------

validate_cycle() {

    local file="$1"
    local filename="$2"
    local cycle

    cycle=$(
        jq -r '.supervisor_cycle // empty' "$file"
    ) || return 1

    if [[ "$cycle" != "$EXPORT_CYCLE" ]]; then

        fail "Cycle mismatch: ${filename}, expected=${EXPORT_CYCLE}, actual=${cycle:-missing}"
        return 1

    fi

    return 0
}

# ---------------------------------------------------------------------
# Required Source Validation
# ---------------------------------------------------------------------

validate_sources() {

    local file
    local source

    for file in "${REQUIRED_FILES[@]}"; do

        source="${SRC_DIR}/${file}"

        validate_json "$source" || return 1

        if [[ "$file" != "phoenix-status.json" ]]; then
            validate_cycle "$source" "$file" || return 1
        fi

    done

    validate_source_age "$STATUS_JSON" || return 1
    validate_source_age "$SUP_JSON" || return 1

    return 0
}

# ---------------------------------------------------------------------
# Destination Validation
# ---------------------------------------------------------------------

validate_destination() {

    [[ -d "$DEST_DIR" && ! -L "$DEST_DIR" ]] || {
        fail "Windows destination unavailable"
        return 1
    }

    [[ -w "$DEST_DIR" ]] || {
        fail "Windows destination not writable"
        return 1
    }

    return 0
}

# ---------------------------------------------------------------------
# Create Staging Directory
# ---------------------------------------------------------------------

create_stage_directory() {

    [[ -n "$STAGE_DIR" ]] && return 0

    STAGE_DIR=$(
        mktemp -d "${DEST_DIR}/.phoenix-export.XXXXXXXX"
    ) || {

        fail "Unable to create NTFS staging directory"
        return 1

    }

    return 0
}

# ---------------------------------------------------------------------
# Change-Aware Preparation
# ---------------------------------------------------------------------

prepare_file() {

    local source="$1"
    local filename="$2"

    local destination="${DEST_DIR}/${filename}"
    local staged

    validate_json "$source" || return 1

    ACTIVE_FILES+=("$filename")
    ACTIVE_SOURCES+=("$source")

    # Reject unsafe destination entries.

    if [[ -L "$destination" ||
          ( -e "$destination" && ! -f "$destination" ) ]]; then

        fail "Unsafe destination entry: $destination"
        return 1

    fi

    # Skip unchanged contents.

    if [[ -f "$destination" ]] &&
       cmp -s -- "$source" "$destination"; then

        UNCHANGED=$((UNCHANGED + 1))
        return 0

    fi

    # Stage changed files only.

    create_stage_directory || return 1

    staged="${STAGE_DIR}/${filename}"

    if ! cp -- "$source" "$staged"; then

        fail "Staging failed: $filename"
        return 1

    fi

    if ! cmp -s -- "$source" "$staged"; then

        fail "Staging verification failed: $filename"
        return 1

    fi

    CHANGED_FILES+=("$filename")

    return 0
}

# ---------------------------------------------------------------------
# Prepare Required Files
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
# Prepare Optional Files
# ---------------------------------------------------------------------

prepare_optional() {

    local file
    local source

    for file in "${OPTIONAL_WSL_FILES[@]}"; do

        source="${SRC_DIR}/${file}"

        if [[ -e "$source" || -L "$source" ]]; then
            prepare_file "$source" "$file" || return 1
        fi

    done

    for file in "${OPTIONAL_WINDOWS_FILES[@]}"; do

        source="${WIN_STATE}/${file}"

        if [[ -e "$source" || -L "$source" ]]; then
            prepare_file "$source" "$file" || return 1
        fi

    done

    return 0
}

# ---------------------------------------------------------------------
# Verify Prepared Sources
# ---------------------------------------------------------------------

verify_prepared_sources() {

    local index
    local filename
    local source
    local comparison

    for index in "${!ACTIVE_FILES[@]}"; do

        filename="${ACTIVE_FILES[$index]}"
        source="${ACTIVE_SOURCES[$index]}"

        comparison="${DEST_DIR}/${filename}"

        if [[ -n "$STAGE_DIR" &&
              -f "${STAGE_DIR}/${filename}" ]]; then

            comparison="${STAGE_DIR}/${filename}"

        fi

        if ! cmp -s -- "$source" "$comparison"; then

            fail "Source changed during preparation: $filename"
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

            fail "Publication failed: $filename"
            return 1

        fi

        COPIED=$((COPIED + 1))

    done

    return 0
}

# ---------------------------------------------------------------------
# Verify Published Files
# ---------------------------------------------------------------------

verify_published() {

    local index
    local filename
    local source
    local destination

    for index in "${!ACTIVE_FILES[@]}"; do

        filename="${ACTIVE_FILES[$index]}"
        source="${ACTIVE_SOURCES[$index]}"
        destination="${DEST_DIR}/${filename}"

        validate_json "$destination" || return 1

        if ! cmp -s -- "$source" "$destination"; then

            fail "Published file mismatch: $filename"
            return 1

        fi

    done

    return 0
}

# ---------------------------------------------------------------------
# Build Export Manifest
# ---------------------------------------------------------------------

build_manifest() {

    local index
    local filename
    local source
    local hash

    local files_json="{}"
    local manifest

    create_stage_directory || return 1

    manifest="${STAGE_DIR}/${MANIFEST_NAME}"

    for index in "${!ACTIVE_FILES[@]}"; do

        filename="${ACTIVE_FILES[$index]}"
        source="${ACTIVE_SOURCES[$index]}"

        hash=$(sha256sum "$source") || {
            fail "Unable to hash: $filename"
            return 1
        }

        hash="${hash%% *}"

        files_json=$(
            jq -c \
                --arg name "$filename" \
                --arg digest "$hash" \
                '. + {($name): $digest}' \
                <<< "$files_json"
        ) || return 1

    done

    if ! jq -n \
        --arg cycle "$EXPORT_CYCLE" \
        --arg role "$NODE_ROLE" \
        --arg timestamp "$(date -Iseconds)" \
        --argjson files "$files_json" \
        '{
            schema_version: "2.2",
            supervisor_cycle: $cycle,
            node_role: $role,
            timestamp: $timestamp,
            files: $files
        }' > "$manifest"; then

        fail "Unable to build export manifest"
        return 1

    fi

    validate_json "$manifest" || return 1

    return 0
}

# ---------------------------------------------------------------------
# Commit Export Manifest
# ---------------------------------------------------------------------

commit_manifest() {

    local staged="${STAGE_DIR}/${MANIFEST_NAME}"
    local destination="${DEST_DIR}/${MANIFEST_NAME}"

    if [[ -L "$destination" ||
          ( -e "$destination" && ! -f "$destination" ) ]]; then

        fail "Unsafe manifest destination"
        return 1

    fi

    # Avoid rewriting an identical manifest.

    if [[ -f "$destination" ]] &&
       cmp -s -- "$staged" "$destination"; then

        return 0

    fi

    if ! mv -f -- "$staged" "$destination"; then

        fail "Unable to commit export manifest"
        return 1

    fi

    return 0
}

# ---------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------

main() {

    local supervisor_cycle

    check_dependencies || return 1

    acquire_lock || return 1

    validate_status || return 1

    validate_destination || return 1

    # Capture the current Supervisor cycle.

    supervisor_cycle=$(
        jq -r '.supervisor_cycle // empty' "$SUP_JSON"
    ) || return 1

    if [[ ! "$supervisor_cycle" =~ ^[0-9]+$ ]]; then

        fail "Invalid Supervisor cycle"
        return 1

    fi

    EXPORT_CYCLE="$supervisor_cycle"

# -------------------------------------------------------------
# Supervisor execution context validation
# -------------------------------------------------------------

case "${SUPERVISOR_CYCLE:-standalone}" in

    standalone|"")
        # Phoenix core uses "standalone" for manual execution.
        # The published Supervisor cycle remains authoritative.
        log "Standalone export: using published cycle=${EXPORT_CYCLE}"
        ;;

    *)
        # When Supervisor invokes us, its exported cycle must
        # match the cycle recorded in phoenix-supervisor.json.
        if [[ "$SUPERVISOR_CYCLE" != "$EXPORT_CYCLE" ]]; then
            fail "Supervisor cycle environment mismatch: environment=${SUPERVISOR_CYCLE}, published=${EXPORT_CYCLE}"
            return 1
        fi
        ;;

esac

    validate_sources || return 1

    prepare_required || return 1

    prepare_optional || return 1

    verify_prepared_sources || return 1

    # Recheck validity before publication.

    validate_sources || return 1

    publish_changed || return 1

    verify_published || return 1

    # Build a manifest describing the published contents.

    build_manifest || return 1

    # Commit the complete generation last.

    commit_manifest || return 1

    log \
        "Export committed: cycle=${EXPORT_CYCLE}, copied=${COPIED}, unchanged=${UNCHANGED}"

    return 0
}

main "$@"