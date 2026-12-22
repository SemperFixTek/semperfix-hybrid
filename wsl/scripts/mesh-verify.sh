#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite — Mesh Verify
# Version: Phoenix v2.2.1
# Component: phoenix-mesh-verify
# Role: Responder / Observer (role-agnostic)
# Refactor: 2026-12-10 — v2.2 → v2.2.1 removed connection check
# Maintainer: SemperFix Automation (Bruce)
# Audit 2026-11-05
# =====================================================================

set -euo pipefail

umask 002
export LC_ALL=C.UTF-8
export LANG=C.UTF-8

# shellcheck disable=SC1091
source /opt/semperfix/scripts/phoenix-core.sh
# shellcheck disable=SC1091
source /opt/semperfix/scripts/phoenix-json.sh

phoenix_init

LOGFILE="${LOG_DIR}/mesh-verify.log"
JSON_OUT="${STATE_DIR}/mesh-verify.json"
LOCKFILE="/run/lock/mesh-verify.lock"

# shellcheck disable=SC2034
PHOENIX_LOGFILE="$LOGFILE"

mkdir -p "$(dirname "$LOCKFILE")"

log() {
    phoenix_log_file "INFO" "$*"
}

exec 200>"$LOCKFILE"

flock -n 200 || {
    log "Verify already running"
    exit 0
}

# ------------------------------------------------------------
# API Helper
# ------------------------------------------------------------

api_get() {

    local endpoint="$1"

    curl -s --connect-timeout 2 --max-time 5 \
        -H "X-API-Key: ${API_KEY}" "${API_URL}/${endpoint}"
}

# ------------------------------------------------------------
# Device Validation
# ------------------------------------------------------------

verify_device_ids() {

    log "Checking local device identity"

    local status

    status=$(
        api_get "system/status"
    )

    printf "%s\n" "$status" >> "$LOGFILE"

    if jq -e '.myID != null' >/dev/null 2>&1 <<< "$status"
    then

        json_set "$JSON_OUT" "device_id_present" "true"

        return 0

    fi

    json_set "$JSON_OUT" "device_id_present" "false"

    return 1
}

# ------------------------------------------------------------
# Folder Validation
# ------------------------------------------------------------

verify_folders() {

    log "Checking folder health"

    local folders

    folders=$(
        api_get "stats/folder" || echo "{}"
    )

    printf "%s\n" "$folders" >> "$LOGFILE"

    if ! jq -e 'type == "object"' >/dev/null 2>&1 <<< "$folders"
    then

        json_set "$JSON_OUT" "folder_health" "unhealthy"

        return 1

    fi

    if [[ "$(jq 'length' <<< "$folders")" -eq 0 ]]
    then

        json_set "$JSON_OUT" "folder_health" "unhealthy"

        return 1

    fi

    json_set "$JSON_OUT" "folder_health" "healthy"

    return 0
}

# ------------------------------------------------------------
# Main
# ------------------------------------------------------------

main() {

    log "Starting Phoenix Mesh Verify"

    json_init "$JSON_OUT"

    phoenix_write_metadata "$JSON_OUT" "verify"

    json_set "$JSON_OUT" "api_url" "$API_URL"

    local device_status="fail"
    local folder_status="unhealthy"


    verify_device_ids &&
        device_status="pass"

    verify_folders &&
        folder_status="healthy"

    local verify_status="fail"

    if [[ "$device_status" == "pass" &&
          "$folder_status" == "healthy"
    ]]
    then

        verify_status="pass"

    fi

    json_set "$JSON_OUT" "verify_status" "$verify_status"

    json_finalize "$JSON_OUT"

    "$JSON_PERMS_SCRIPT" "$JSON_OUT"

    log "verify_status=${verify_status}"

    log "Verify written to ${JSON_OUT}"
}

main "$@"