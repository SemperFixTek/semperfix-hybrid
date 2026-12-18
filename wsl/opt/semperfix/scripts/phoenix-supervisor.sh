#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite — Supervisor
# Version: Phoenix v2.2
# Component: phoenix-supervisor
# Role: All roles (controller/responder/coordinator)
# Refactor: 2026-12-17 — v2.2 role model upgrade + optional features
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

SUP_FILE="${STATE_DIR}/phoenix-supervisor.json"
LOGFILE="${LOG_DIR}/phoenix-supervisor.log"
LOCKFILE="/run/lock/phoenix-supervisor.lock"
SCRIPT_DIR="/opt/semperfix/scripts"

if [[ ! -e "$LOGFILE" ]]; then
    : > "$LOGFILE"
fi

# shellcheck disable=SC2034
PHOENIX_LOGFILE="$LOGFILE"

log() {
    phoenix_log_file "INFO" "$*"
}

log_error() {
    phoenix_log_file "ERROR" "$*"
}

# ------------------------------------------------------------
# Locking
# ------------------------------------------------------------

exec 200>"$LOCKFILE"

flock -n 200 || {
    log "Supervisor already running"
    exit 0
}

# ------------------------------------------------------------
# Supervisor Workflow Cycle
# ------------------------------------------------------------

SUPERVISOR_CYCLE=$(date +%s)

export SUPERVISOR_CYCLE

log "Supervisor cycle=${SUPERVISOR_CYCLE}"

# ------------------------------------------------------------
# Workers
# ------------------------------------------------------------

run_handshake() {
    $SCRIPT_DIR/mesh-handshake.sh || true
}

run_verify() {
    $SCRIPT_DIR/mesh-verify.sh || true
}

run_activate() {
    $SCRIPT_DIR/mesh-activate.sh || true
}

run_mesh() {
    $SCRIPT_DIR/mesh-status.sh || true
}

run_heartbeat() {
    $SCRIPT_DIR/phoenix-heartbeat.sh || true
}

run_quic() {
    $SCRIPT_DIR/phoenix-quic-client.sh || true
}

run_failover() {
    $SCRIPT_DIR/phoenix-failover.sh || true
}

run_descalate() {
    $SCRIPT_DIR/phoenix-descalate.sh || true
}

run_recovery() {
    $SCRIPT_DIR/phoenix-recover.sh || true
}

run_promote () {
    $SCRIPT_DIR/phoenix-promote.sh || true
}

run_state_mirror() {
    local direction="$1"
    local script="$2"
    local output
    local status

    if output=$("$SCRIPT_DIR/$script" 2>&1); then
        log "State mirror from ${direction} completed"
    else
        status=$?
        log_error "State mirror from ${direction} failed (exit status ${status})"
        if [[ -n "$output" ]]; then
            log_error "State mirror output: ${output}"
        else
            log_error "State mirror produced no diagnostic output"
        fi
    fi
}

run_state_wsl_2_windows() {
    run_state_mirror "wsl to windows" "state-export-windows.sh"
}

run_state_windows_2_wsl() {
    run_state_mirror "windows to wsl" "state-mirror-secondary.sh"
}

# ------------------------------------------------------------
# Helpers
# ------------------------------------------------------------

read_state_value() {

    local file="$1"
    local key="$2"

    jq -r \
        ".${key} // \"unknown\"" "$file" 2>/dev/null || echo "unknown"
}

validate_worker_cycle() {

    local file="$1"
    local worker="$2"

    local cycle

    if [[ ! -f "$file" ]]; then

        log "${worker} output missing"

        return 1

    fi

    cycle=$(
        jq -r '.supervisor_cycle // empty' "$file" 2>/dev/null
    )

    if [[ "$cycle" != "$SUPERVISOR_CYCLE" ]]; then
        log "${worker} cycle mismatch"
        log "Expected=${SUPERVISOR_CYCLE}"
        log "Actual=${cycle:-missing}"

        return 1

    fi

    return 0
}

validate_status_publication() {

        local cycle
        local schema
        local freshness

        [[ -f "${STATE_DIR}/phoenix-status.json" ]] || {
            log "Status file missing"
            return 1
        }

        cycle=$(
            jq -r '.meta.cycle_valid // "false"' \
            "${STATE_DIR}/phoenix-status.json"
        )

        schema=$(
            jq -r '.meta.schema_valid // "false"' \
            "${STATE_DIR}/phoenix-status.json"
        )

        freshness=$(
            jq -r '.meta.freshness_valid // "false"' \
            "${STATE_DIR}/phoenix-status.json"
        )

        if [[ "$schema" != "true" ]]; then
            log "Status schema invalid"
            return 1

        fi

        if [[ "$cycle" != "true" ]]; then
            log "Status cycle invalid"
            return 1

        fi

        if [[ "$freshness" != "true" ]]; then
            log "Status freshness invalid"
        fi

        return 0
}


ROLE="$NODE_ROLE"

log "Phoenix Supervisor starting for role=${ROLE}"

# ------------------------------------------------------------
# Main
# ------------------------------------------------------------
# shellcheck disable=SC2034
main() {

    local heartbeat_status="not_applicable"
    local handshake_status="not_applicable"
    local verify_status="not_applicable"
    local activate_status="not_applicable"
    local quic_status="not_applicable"
    local mesh_status="not_applicable"

    case "$ROLE" in

        MASTERZERO-ACTIVE|MASTERZERO-DEGRADED|MASTERZERO-RECOVER|SECONDARY-ACTIVE|SECONDARY-PASSIVE)

            log "$ROLE performing full supervisor cycle"

            run_heartbeat
            validate_worker_cycle "${STATE_DIR}/phoenix-heartbeat.json" "heartbeat" || true
            
            heartbeat_status=$(
                read_state_value "${STATE_DIR}/phoenix-heartbeat.json" "heartbeat_status"
            )
            
            run_handshake
            validate_worker_cycle "${STATE_DIR}/mesh-handshake.json" "handshake" || true
            handshake_status=$(
                read_state_value "${STATE_DIR}/mesh-handshake.json" "handshake_status"
            )

            run_verify
            validate_worker_cycle "${STATE_DIR}/mesh-verify.json" "verify" || true              
            verify_status=$(
                read_state_value "${STATE_DIR}/mesh-verify.json" "verify_status"
            )

            run_activate
            validate_worker_cycle "${STATE_DIR}/mesh-activate.json" "activate" || true
            activate_status=$(
                read_state_value "${STATE_DIR}/mesh-activate.json" "activate_status"
            )

            run_quic
            validate_worker_cycle "${STATE_DIR}/quic-client-status.json" "quic" || true
            
            quic_status=$(
                read_state_value "${STATE_DIR}/quic-client-status.json" "quic_status"
            )

            run_mesh
            validate_worker_cycle "${STATE_DIR}/mesh-status.json" "mesh" || true
            
            mesh_status=$(
                read_state_value "${STATE_DIR}/mesh-status.json" "overall_status"
            )

            ;;

        
        OFFSITE)

            log "OFFSITE limited supervisor cycle"

            run_handshake

            handshake_status=$(
                read_state_value \
                    "${STATE_DIR}/mesh-handshake.json" "handshake_status"
            )

            verify_status="not_applicable"
            activate_status="not_applicable"

            ;;

        *)

            log "Unknown node role: ${ROLE}"

            handshake_status="invalid_role"
            verify_status="invalid_role"
            activate_status="invalid_role"

            ;;

    esac

    log "cycle=${SUPERVISOR_CYCLE}"
    log "handshake_status=${handshake_status}"
    log "verify_status=${verify_status}"
    log "activate_status=${activate_status}"

    json_init "$SUP_FILE"
    
    phoenix_write_metadata "$SUP_FILE" "supervisor"
    
    json_set "$SUP_FILE" "supervisor_cycle" "$SUPERVISOR_CYCLE"
    json_set "$SUP_FILE" "handshake_status" "$handshake_status"
    json_set "$SUP_FILE" "verify_status" "$verify_status"
    json_set "$SUP_FILE" "activate_status" "$activate_status"

    json_finalize "$SUP_FILE"
    "$JSON_PERMS_SCRIPT" "$SUP_FILE"

    log "Supervisor state written to $SUP_FILE"

    "$SCRIPT_DIR/phoenix-status-write.sh"

    validate_status_publication

    log "phoenix-status-write.sh executed"

    #
    ###  Dashboard State Mirroring from secondary to primary
    #
    case "$ROLE" in

        MASTERZERO-ACTIVE|MASTERZERO-DEGRADED|MASTERZERO-RECOVER)

            #### Pull state from windows syncthing and send it to wsl
            log "Running state mirror from windows to wsl"
            run_state_windows_2_wsl
            ;;

        SECONDARY-PASSIVE|SECONDARY-ACTIVE)

            #### Pull state from wsl and send it to windows syncthing
            log "Running state mirror from wsl to windows"
            run_state_wsl_2_windows
            ;;

            *)

            log "Unknown node role: ${ROLE}"
            exit 1
            ;;

    esac


    #
    # Decision Engines
    #

    case "$ROLE" in

        MASTERZERO-ACTIVE)

            log "Running failover evaluation"
            run_failover

            ;;

        MASTERZERO-DEGRADED)

            log "Running descalate evaluation"
            run_descalate

            ;;

        MASTERZERO-RECOVER)

            log "Running recover evaluation"
            run_recovery

            ;;

        SECONDARY-PASSIVE)
        
            log "Running promote evaluation"
            run_promote

            ;;

    esac

}

main "$@"