#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite — heartbeat
# Version: Phoenix v2.2
# Component: phoenix-heartbeat
# Role: Consumer (role-agnostic)
# Refactor: 2026-12-08 — v2.1 → v2.2 compliance update
# Maintainer: SemperFix Automation (Bruce)
# Audit Refactor: 2026-12-02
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

HEARTBEAT_FILE="${STATE_DIR}/phoenix-heartbeat.json"
LOGFILE="${LOG_DIR}/phoenix-heartbeat.log"
LOCKFILE="/run/lock/phoenix-heartbeat.lock"

# shellcheck disable=SC2034
PHOENIX_LOGFILE="$LOGFILE"

log() {
    phoenix_log_file "INFO" "$*"
}

# ------------------------------------------------------------
# Locking
# ------------------------------------------------------------

exec 200>"$LOCKFILE"

flock -n 200 || {
    log "Heartbeat already running"
    exit 0
}

# ------------------------------------------------------------
# Syncthing Status Cache
# ------------------------------------------------------------

fetch_status() {

    curl -s --connect-timeout 2 --max-time 5 \
        -H "X-API-Key: ${API_KEY}" "${API_URL}/system/status" || echo "{}"
}

STATUS_JSON_CACHE="$(fetch_status)"

# ------------------------------------------------------------
# Heartbeat Check
# ------------------------------------------------------------

check_heartbeat_ok() {

    if jq -e '.myID != null' <<< "$STATUS_JSON_CACHE" >/dev/null 2>&1
    then

        echo "pass"

    else

        echo "fail"

    fi
}

# ------------------------------------------------------------
# Main
# ------------------------------------------------------------

main() {

    log "Phoenix Heartbeat for role=${NODE_ROLE}"

    local heartbeat_status

    heartbeat_status="$(
        check_heartbeat_ok
    )"

    json_init "$HEARTBEAT_FILE"

    phoenix_write_metadata "$HEARTBEAT_FILE" "heartbeat"

    json_set \
        "$HEARTBEAT_FILE" "heartbeat_status" "$heartbeat_status"

    json_finalize "$HEARTBEAT_FILE"

    /opt/semperfix/scripts/json-perms.sh "$HEARTBEAT_FILE"

    log "heartbeat_status=${heartbeat_status}"

    log "Heartbeat written to ${HEARTBEAT_FILE}"
}

main "$@"