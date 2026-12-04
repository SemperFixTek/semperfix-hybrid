#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite — Recover
# Version: Phoenix v2.2
# Component: phoenix-recover
# Role: Controller / Responder / Observer (role-aware)
# Refactor: 2026-11-09 — v2.1 → v2.2 role model upgrade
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

RECOVER_JSON="${STATE_DIR}/phoenix-recover.json"
STATUS_JSON="${STATE_DIR}/phoenix-status.json"

LOGFILE="${LOG_DIR}/phoenix-recover.log"
LOCKFILE="/run/lock/phoenix-recover.lock"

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
    log "Recovery already running"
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


is_cycle_valid() {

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

load_recovery_state() {

    if [[ -f "$RECOVER_JSON" ]]; then

        jq -r '.recovery_strikes // 0' "$RECOVER_JSON" 2>/dev/null || echo 0
    else
        echo 0
    fi
#    log "loaded recovery state"
}

save_recovery_state() {

    local strikes="$1"

    json_init "$RECOVER_JSON"

    json_set "$RECOVER_JSON" "timestamp" "$(date -Iseconds)"
    json_set "$RECOVER_JSON" "node_role" "$NODE_ROLE"
    json_set "$RECOVER_JSON" "recovery_needed" "$recovery_needed"
    json_set "$RECOVER_JSON" "reason" "$reason"
    json_set "$RECOVER_JSON" "recovery_strikes" "$strikes"

    json_finalize "$RECOVER_JSON"

    /opt/semperfix/scripts/json-perms.sh "$RECOVER_JSON"
#    log "Recovery state saved"
}

clear_recovery_state() {

    json_init "$RECOVER_JSON"

    json_set "$RECOVER_JSON" "timestamp" "$(date -Iseconds)"
    json_set "$RECOVER_JSON" "node_role" "$NODE_ROLE"
    json_set "$RECOVER_JSON" "recovery_needed" "false"
    json_set "$RECOVER_JSON" "reason" "none"
    json_set "$RECOVER_JSON" "recovery_strikes" "0"

    json_finalize "$RECOVER_JSON"

    /opt/semperfix/scripts/json-perms.sh "$RECOVER_JSON"
}

trigger_recovery() {

    echo ' /opt/semperfix/scripts/phoenix-role-switch.sh "MASTERZERO-DEGRADED" '

    log "Recovery triggered: role switched to MASTERZERO-DEGRADED"
}

# ---------------------------------------------------------
# Main
# ---------------------------------------------------------

main() {

    case "$NODE_ROLE" in

        MASTERZERO-ACTIVE)

            log "MASTERZERO-ACTIVE evaluating recovery"
            ;;

        *)

            log "Recovery disabled for role=${NODE_ROLE}"
            exit 0
            ;;

    esac

    local mesh_bad
    local quic_bad
    local cycle_bad
    local schema_bad
    local strikes

    recovery_needed="false"
    reason="none"


    freshness_bad=$(is_freshness_invalid)
    schema_bad=$(is_schema_invalid)
    cycle_bad=$(is_cycle_valid)
    mesh_bad=$(is_mesh_unhealthy)
    quic_bad=$(is_quic_unreachable)
    
    log "schema_bad=${schema_bad}"
    log "cycle_bad=${cycle_bad}"
    log "mesh_bad=${mesh_bad}"
    log "quic_bad=${quic_bad}"

    if [[ "$freshness_bad" == "true" ]]; then

        log "[WARN] status_stale"
    fi

    if [[ "$schema_bad" == "true" ]]; then

        recovery_needed="false"
        reason="schema_invalid"

    elif [[ "$cycle_bad" == "true" ]]; then

        recovery_needed="false"
        reason="cycle_invalid"

    elif [[ "$mesh_bad" == "true" ]]; then

        recovery_needed="false"
        reason="mesh_degraded"

    elif [[ "$quic_bad" == "true" ]]; then

        recovery_needed="false"
        reason="quic_unreachable"

    fi

    if [[ "$schema_bad" != "true" &&
            "$cycle_bad"  != "true" &&
            "$mesh_bad"   != "true" &&
            "$quic_bad"   != "true" ]]; then

        recovery_needed="true"

    else

        recovery_needed="false"

    fi

    strikes=$(load_recovery_state)

    if [[ "$recovery_needed" == "true" ]]; then

        strikes=$((strikes + 1))

        log "Recovery strike recorded (count=${strikes})"

    else

        strikes=0

    fi

    save_recovery_state "$strikes"

    log "recovery_needed=${recovery_needed}"
    log "reason=${reason}"
    log "strikes=${strikes}"

    if (( strikes >= 2 )); then

        clear_recovery_state

        trigger_recovery

    else

        log "Recovery not triggered (strikes < 2)"

    fi
}

main "$@"
