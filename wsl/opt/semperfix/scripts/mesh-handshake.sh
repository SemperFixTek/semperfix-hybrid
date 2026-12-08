#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite — Mesh Handshake
# Version: Phoenix v2.2
# Component: wsl-mesh-handshake
# Role: Responder / Observer (role‑agnostic)
# Refactor: 2026-12-07 — v2.1 → v2.2 role agnostic upgrade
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

LOGFILE="${LOG_DIR}/mesh-handshake.log"
JSON_OUT="${STATE_DIR}/mesh-handshake.json"
LOCKFILE="/run/lock/mesh-handshake.lock"

# shellcheck disable=SC2034
PHOENIX_LOGFILE="$LOGFILE"

exec 200>"$LOCKFILE"

flock -n 200 || {
    echo "[WARN] Another mesh-handshake is already running"
    exit 0
}

log() {
    phoenix_log_file "INFO" "$*"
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
# Peer Connectivity
# ------------------------------------------------------------

check_transport() {

    local connected

    connected=$(
        api_get "system/connections" |
        jq -r ".connections.\"${PEER_DEVICE_ID}\".connected // false"
    )

    if [[ "$connected" == "true" ]]
    then

        json_set "$JSON_OUT" "peer_status" "connected"

        return 0

    fi

    json_set "$JSON_OUT" "peer_status" "disconnected"

    return 1
}

# ------------------------------------------------------------
# Peer Diagnostics
# ------------------------------------------------------------

dump_peers() {

    local peers

    peers=$(
        api_get "system/connections" || echo "{}"
    )

    if jq -e . >/dev/null <<< "$peers"
    then

        json_set_raw "$JSON_OUT" "peer_dump" "$peers"

    else

        json_set_raw "$JSON_OUT" "peer_dump" "null"

    fi
}

# ------------------------------------------------------------
# Main
# ------------------------------------------------------------

main() {

    log "Starting Phoenix Mesh Handshake"

    json_init "$JSON_OUT"

    phoenix_write_metadata "$JSON_OUT" "handshake"

    json_set "$JSON_OUT" "peer_target" "${PEER_IP}:${PEER_PORT}"

    local handshake_status="fail"

    if check_transport
    then

        handshake_status="pass"

    else

        handshake_status="fail"

    fi

    dump_peers

    json_set "$JSON_OUT" "handshake_status" "$handshake_status"

    json_finalize "$JSON_OUT"

    /opt/semperfix/scripts/json-perms.sh "$JSON_OUT"

    log "handshake_status=${handshake_status}"

    log "Handshake written to ${JSON_OUT}"
}

main "$@"