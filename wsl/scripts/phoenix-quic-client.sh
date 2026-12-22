#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite — Quic Client
# Version: Phoenix v2.1
# Component: phoenix-quic-client
# Role: Controller-only (MASTERZERO-* and SECONDARY-ACTIVE)
# Refactor: 2026-10-21 — v2.0 → v2.1 role model upgrade
# Maintainer: SemperFix Automation (Bruce)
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

LOGFILE="${LOG_DIR}/quic-client.log"
STATUS_JSON="${STATE_DIR}/quic-client-status.json"

# shellcheck disable=SC2034
PHOENIX_LOGFILE="$LOGFILE"

log() {
    phoenix_log_file "INFO" "$*"
}
#Todo: Fix fact that in failover json log doesn't update, turns stale 
# ------------------------------------------------------------
# Role Guard
# ------------------------------------------------------------

case "$NODE_ROLE" in
    MASTERZERO-ACTIVE|MASTERZERO-DEGRADED|MASTERZERO-RECOVER|SECONDARY-ACTIVE|SECONDARY-PASSIVE)

        log "QUIC client enabled for role: ${NODE_ROLE}"
        ;;

    *)

        log "QUIC client disabled for role: ${NODE_ROLE}"
        exit 0
        ;;
esac

# ------------------------------------------------------------
# Configuration
# ------------------------------------------------------------

QUIC_IP="${PEER_IP}"
QUIC_PORT="${PHOENIX_QUIC_PORT}"

# ------------------------------------------------------------
# Probe
# ------------------------------------------------------------

probe_quic() {

    /opt/semperfix/scripts/phoenix-quic-probe.py "$QUIC_IP" "$QUIC_PORT"
}

# ------------------------------------------------------------
# State Writer
# ------------------------------------------------------------

write_state() {

    local reachable="$1"
    local latency="$2"
    local status="$3"

    json_init "$STATUS_JSON"

    phoenix_write_metadata "$STATUS_JSON" "quic_client"

    json_set "$STATUS_JSON" "quic_reachable" "$reachable"
    json_set "$STATUS_JSON" "latency_ms" "$latency"
    json_set "$STATUS_JSON" "quic_status" "$status"
    json_finalize "$STATUS_JSON"

    /opt/semperfix/scripts/json-perms.sh "$STATUS_JSON"
}


# ------------------------------------------------------------
# Main
# ------------------------------------------------------------

log "Phoenix QUIC Client running once (${NODE_ROLE})"
log "Target: ${QUIC_IP}:${QUIC_PORT}"

result="$(probe_quic || echo "false:-1")"

quic_ok="${result%%:*}"
latency="${result##*:}"

if [[ "$quic_ok" == "true" ]]; then
    status="pass"
else
    status="fail"
fi

log "QUIC=${quic_ok} Latency=${latency}ms"
log "QUIC status: ${status}"

write_state "$quic_ok" "$latency" "$status"
log "state written to ${STATUS_JSON}"
exit 0