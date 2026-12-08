#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite — Mesh Activate
# Version: Phoenix v2.2
# Component: mesh-activate
# Role: Responder / Observer (role‑agnostic)
# Refactor: 2026-12-07 — v2.1 → v2.2 role agnostic
# Maintainer: SemperFix Automation (Bruce)     
# Audit 2026-11-07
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

LOGFILE="${LOG_DIR}/mesh-activate.log"
JSON_OUT="${STATE_DIR}/mesh-activate.json"
LOCKFILE="/run/lock/mesh-activate.lock"

# shellcheck disable=SC2034
PHOENIX_LOGFILE="$LOGFILE"

mkdir -p "$(dirname "$LOCKFILE")"

exec 200>"$LOCKFILE"

flock -n 200 || {
    echo "[WARN] Another mesh-activate is already running"
    exit 0
}

log() {
    phoenix_log_file "INFO" "$*"
}

error() {
    phoenix_log_file "FAIL" "$*"
}

# ------------------------------------------------------------
# Helpers
# ------------------------------------------------------------

api_available() {

    curl -s --connect-timeout 2 \
        --max-time 5 -H "X-API-Key: ${API_KEY}" \
        "${API_URL}/system/ping" | grep -i pong >/dev/null
}

send_activation_probe() {

    echo "phoenix-activate" | socat -u - \
        UDP-SENDTO:"${PEER_IP}:${PHOENIX_QUIC_PORT}" >/dev/null 2>&1
}

# ------------------------------------------------------------
# Controller Activation
# ------------------------------------------------------------

activate_controller() {

    log "Controller activation for role=${NODE_ROLE}"

    json_set "$JSON_OUT" "activation_role" "$NODE_ROLE"

    json_set "$JSON_OUT" "peer_target" "${PEER_IP}:${PEER_PORT}"

    if ! api_available; then

        error "Syncthing API unavailable"

        json_set "$JSON_OUT" "activate_status" "fail"

        json_set "$JSON_OUT" "quic_activation_sent" "false"

        return 1
    fi

    if ! send_activation_probe; then

        error "Activation probe failed"

        json_set "$JSON_OUT" "activate_status" "fail"

        json_set "$JSON_OUT" "quic_activation_sent" "false"

        return 1
    fi

    json_set "$JSON_OUT" "quic_activation_sent" "true"

    json_set "$JSON_OUT" "activate_status" "pass"

    return 0
}

# ------------------------------------------------------------
# Passive Activation
# ------------------------------------------------------------

activate_passive() {

    log "Passive activation role"

    json_set "$JSON_OUT" "activation_role" "SECONDARY-PASSIVE"

    json_set "$JSON_OUT" "activate_status" "not_applicable"

    json_set "$JSON_OUT" "quic_activation_sent" "not_applicable"
}

# ------------------------------------------------------------
# Offsite
# ------------------------------------------------------------

activate_offsite() {

    log "OFFSITE activation not applicable"

    json_set "$JSON_OUT" "activation_role" "OFFSITE"

    json_set "$JSON_OUT" "activate_status" "not_applicable"

    json_set "$JSON_OUT" "quic_activation_sent" "not_applicable"
}

# ------------------------------------------------------------
# Main
# ------------------------------------------------------------

main() {

    log "Starting activation for role=${NODE_ROLE}"

    json_init "$JSON_OUT"

    phoenix_write_metadata "$JSON_OUT" "activate"

    json_set "$JSON_OUT" "api_url" "$API_URL"

    json_set "$JSON_OUT" "peer_target" "${PEER_IP}:${PEER_PORT}"

    case "$NODE_ROLE" in

        MASTERZERO-ACTIVE|MASTERZERO-DEGRADED|MASTERZERO-RECOVER)
            activate_controller
            ;;

        SECONDARY-ACTIVE)
            activate_controller
            ;;

        SECONDARY-PASSIVE)
            activate_passive
            ;;

        OFFSITE)
            activate_offsite
            ;;

        *)
            error "Unknown role=${NODE_ROLE}"

            json_set "$JSON_OUT" "activate_status" "fail"
            ;;
    esac

    json_finalize "$JSON_OUT"

    /opt/semperfix/scripts/json-perms.sh "$JSON_OUT"

    log "Activation state written to ${JSON_OUT}"
}

main "$@"