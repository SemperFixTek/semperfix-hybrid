#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite — Failover
# Version: Phoenix v2.1
# Component: phoenix-failover
# Role: Controller / Responder / Observer (role-aware)
# Refactor: 2026-11-09 — v2.1 → v2.1.1 role model upgrade
# Maintainer: SemperFix Automation (Bruce)
# Audit 2026-11-09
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

FAILOVER_JSON="${STATE_DIR}/phoenix-failover.json"
STATUS_JSON="${STATE_DIR}/phoenix-status.json"

LOGFILE="${LOG_DIR}/phoenix-failover.log"
LOCKFILE="/run/lock/phoenix-failover.lock"

# shellcheck disable=SC2034
PHOENIX_LOGFILE="$LOGFILE"

log() {
    phoenix_log_file "INFO" "$*"
}

# ---------------------------------------------------------
# Locking
# ---------------------------------------------------------

exec 200>"$LOCKFILE"

flock -n 200 || {
    log "Failover already running"
    exit 0
}

# ---------------------------------------------------------
# Helpers
# ---------------------------------------------------------

safe_status_field() {

    local expression="$1"

    jq -r "${expression} // \"unknown\"" "$STATUS_JSON" 2>/dev/null || echo "unknown"
}

# ---------------------------------------------------------
# Status Freshness
# ---------------------------------------------------------

is_freshness_invalid() {

    if [[ "$(safe_status_field '.meta.freshness_valid')" != "true" ]]
    then
        echo "true"
    else
        echo "false"
    fi
}

# ---------------------------------------------------------
# Aggregated Health Checks
# ---------------------------------------------------------

is_mesh_unhealthy() {


    local handshake
    local verify
    local activate

    handshake=$(safe_status_field '.handshake.status')
    verify=$(safe_status_field '.verify.status')
    activate=$(safe_status_field '.activate.status')

#    log "handshake=${handshake}"
#    log "verify=${verify}"
#    log "activate=${activate}"

    if [[ "$handshake" != "pass" ||
          "$verify"    != "pass" ||
          "$activate"  != "pass"
    ]]
    then
        echo "true"
    else
        echo "false"
    fi
}


is_cycle_invalid() {

#    log "Evaluating cycle validity"

    if [[ "$(safe_status_field '.meta.cycle_valid')" != "true" ]]
    then
        echo "true"
    else
        echo "false"
    fi
}

is_schema_invalid() {

#    log "Evaluating schema validity"

    if [[ "$(safe_status_field '.meta.schema_valid')" != "true" ]]
    then
        echo "true"
    else
        echo "false"
    fi
}

is_quic_unreachable() {

#    log "Evaluating QUIC reachability"

    local value

    value=$(safe_status_field '.quic.reachable')

    case "$value" in

        true)
            echo "false"
            ;;

        false)
            echo "true"
            ;;

        *)
            echo "unknown"
            ;;

    esac
}



# ---------------------------------------------------------
# Strike Tracking
# ---------------------------------------------------------

load_failover_state() {

    if [[ -f "$FAILOVER_JSON" ]]; then

        jq -r '.failover_strikes // 0' "$FAILOVER_JSON" 2>/dev/null || echo 0
    else
        echo 0
    fi
#    log "loaded failover state"
}

save_failover_state() {

    local strikes="$1"

    json_init "$FAILOVER_JSON"

    json_set "$FAILOVER_JSON" "timestamp" "$(date -Iseconds)"
    json_set "$FAILOVER_JSON" "node_role" "$NODE_ROLE"
    json_set "$FAILOVER_JSON" "failover_needed" "$failover_needed"
    json_set "$FAILOVER_JSON" "reason" "$reason"
    json_set "$FAILOVER_JSON" "failover_strikes" "$strikes"

    json_finalize "$FAILOVER_JSON"

    /opt/semperfix/scripts/json-perms.sh "$FAILOVER_JSON"
#    log "Failover state saved"
}

clear_failover_state() {

    json_init "$FAILOVER_JSON"

    json_set "$FAILOVER_JSON" "timestamp" "$(date -Iseconds)"
    json_set "$FAILOVER_JSON" "node_role" "$NODE_ROLE"
    json_set "$FAILOVER_JSON" "failover_needed" "false"
    json_set "$FAILOVER_JSON" "reason" "none"
    json_set "$FAILOVER_JSON" "failover_strikes" "0"

    json_finalize "$FAILOVER_JSON"

    /opt/semperfix/scripts/json-perms.sh "$FAILOVER_JSON"
}

trigger_failover() {

    /opt/semperfix/scripts/phoenix-role-switch.sh "MASTERZERO-DEGRADED"

    log "Failover triggered: role switched to MASTERZERO-DEGRADED"
}

# ---------------------------------------------------------
# Main
# ---------------------------------------------------------

main() {

    case "$NODE_ROLE" in

        MASTERZERO-ACTIVE)

            log "MASTERZERO-ACTIVE evaluating failover"
            ;;

        *)

            log "Failover disabled for role=${NODE_ROLE}"
            exit 0
            ;;

    esac

    local mesh_bad
    local quic_bad
    local cycle_bad
    local schema_bad
    local strikes

    failover_needed="false"
    reason="none"

    freshness_bad=$(is_freshness_invalid)
    mesh_bad=$(is_mesh_unhealthy)
    quic_bad=$(is_quic_unreachable)
    cycle_bad=$(is_cycle_invalid)
    schema_bad=$(is_schema_invalid)

    log "mesh_bad=${mesh_bad}"
    log "quic_bad=${quic_bad}"
    log "cycle_bad=${cycle_bad}"
    log "schema_bad=${schema_bad}"

    if [[ "$freshness_bad" == "true" ]]; then

        log "[WARN] status_stale"
    fi

    if [[ "$schema_bad" == "true" ]]; then

        failover_needed="true"
        reason="schema_invalid"

    elif [[ "$cycle_bad" == "true" ]]; then

        failover_needed="true"
        reason="cycle_invalid"

    elif [[ "$mesh_bad" == "true" ]]; then

        failover_needed="true"
        reason="mesh_degraded"

    elif [[ "$quic_bad" == "true" ]]; then

        failover_needed="true"
        reason="quic_unreachable"

    fi

    strikes=$(load_failover_state)

    if [[ "$failover_needed" == "true" ]]; then

        strikes=$((strikes + 1))

        log "Failover strike recorded (count=${strikes})"

    else

        strikes=0

    fi

    save_failover_state "$strikes"

    log "failover_needed=${failover_needed}"
    log "reason=${reason}"
    log "strikes=${strikes}"

    if (( strikes >= 2 )); then

        clear_failover_state

        trigger_failover

    else

        log "Failover not triggered (strikes < 2)"

    fi
}

main "$@"