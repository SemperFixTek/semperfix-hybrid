#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite — Supervisor
# Version: Phoenix v2.2
# Component: phoenix-supervisor
# Role: All roles (controller/responder/coordinator)
# Refactor: 2026-12-17 — v2.2 role model upgrade + optional features
# Maintainer: SemperFix Automation (Bruce)
#
# Purpose:
#   Coordinate Phoenix workers, publish Supervisor and Status
#   telemetry, manage transport, and invoke role decision engines.
#
# Safety:
#   - Non-overlapping execution
#   - Worker exit-code validation
#   - JSON syntax validation
#   - Supervisor cycle validation
#   - Separate execution and observation results
#   - Fail-closed decision gating
#   - Transport error propagation
#   - Role-aware orchestration
# =====================================================================

set -euo pipefail

umask 002

export LC_ALL=C.UTF-8
export LANG=C.UTF-8

# ---------------------------------------------------------------------
# Shared Phoenix libraries
# ---------------------------------------------------------------------

SCRIPT_DIR="/opt/semperfix/scripts"

# shellcheck disable=SC1091
source "${SCRIPT_DIR}/phoenix-core.sh"

# shellcheck disable=SC1091
source "${SCRIPT_DIR}/phoenix-json.sh"

phoenix_init

# ---------------------------------------------------------------------
# Configuration
# ---------------------------------------------------------------------

SUP_FILE="${STATE_DIR}/phoenix-supervisor.json"
STATUS_FILE="${STATE_DIR}/phoenix-status.json"

LOGFILE="${LOG_DIR}/phoenix-supervisor.log"
LOCKFILE="/run/lock/phoenix-supervisor.lock"

# shellcheck disable=SC2034
PHOENIX_LOGFILE="$LOGFILE"

ROLE="$NODE_ROLE"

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

# ---------------------------------------------------------------------
# Locking
# ---------------------------------------------------------------------

exec 200>"$LOCKFILE"

if ! flock -n 200; then
    log_warn "Supervisor already running"
    exit 0
fi

# ---------------------------------------------------------------------
# Supervisor cycle
# ---------------------------------------------------------------------

SUPERVISOR_CYCLE=$(date +%s)

export SUPERVISOR_CYCLE

log "Supervisor cycle=${SUPERVISOR_CYCLE}"
log "Supervisor role=${ROLE}"

# ---------------------------------------------------------------------
# Worker execution tracking
# ---------------------------------------------------------------------

WORKER_FAILURES=0
WORKER_RESULTS=()

WORKER_OBSERVATION="unknown"

WORKER_EXECUTION_VALID="true"

# ---------------------------------------------------------------------
# Validated Worker Runner
# ---------------------------------------------------------------------

run_validated_worker() {

    local worker="$1"
    local script="$2"
    local output_file="$3"
    local status_key="$4"

    local exit_code=0
    local cycle=""
    local observation="unknown"

    WORKER_OBSERVATION="unknown"

    # Execute the worker and preserve its exit code.

    if "$SCRIPT_DIR/$script"; then
        exit_code=0
    else
        exit_code=$?
    fi

    if (( exit_code != 0 )); then

        log_error \
            "Worker execution failed: ${worker}, exit=${exit_code}"

        WORKER_FAILURES=$((WORKER_FAILURES + 1))
        WORKER_RESULTS+=("${worker}:execution_failed")

        return 1
    fi

    # Require a readable regular file.

    if [[ ! -f "$output_file" ||
          ! -r "$output_file" ||
          -L "$output_file" ]]; then

        log_error "Worker output unavailable: ${worker}"

        WORKER_FAILURES=$((WORKER_FAILURES + 1))
        WORKER_RESULTS+=("${worker}:output_missing")

        return 1
    fi

    # Validate exactly one JSON object.

    if ! jq -s -e '
        length == 1 and
        (.[0] | type == "object")
    ' "$output_file" >/dev/null 2>&1; then

        log_error "Worker JSON invalid: ${worker}"

        WORKER_FAILURES=$((WORKER_FAILURES + 1))
        WORKER_RESULTS+=("${worker}:json_invalid")

        return 1
    fi

    # Validate Supervisor cycle.

    if ! cycle=$(
        jq -r '.supervisor_cycle // empty' "$output_file"
    ); then

        log_error "Worker cycle unreadable: ${worker}"

        WORKER_FAILURES=$((WORKER_FAILURES + 1))
        WORKER_RESULTS+=("${worker}:cycle_unreadable")

        return 1
    fi

    if [[ "$cycle" != "$SUPERVISOR_CYCLE" ]]; then

        log_error \
            "Worker cycle mismatch: ${worker}, expected=${SUPERVISOR_CYCLE}, actual=${cycle:-missing}"

        WORKER_FAILURES=$((WORKER_FAILURES + 1))
        WORKER_RESULTS+=("${worker}:cycle_invalid")

        return 1
    fi

    # Read observation only after execution and cycle validation.

    if ! observation=$(
        jq -r --arg key "$status_key" \
            '.[$key] // "unknown"' "$output_file"
    ); then

        log_error "Worker observation unreadable: ${worker}"

        WORKER_FAILURES=$((WORKER_FAILURES + 1))
        WORKER_RESULTS+=("${worker}:observation_unreadable")

        return 1
    fi

    case "$observation" in

        pass|fail)

            WORKER_OBSERVATION="$observation"

            WORKER_RESULTS+=("${worker}:${observation}")

            return 0
            ;;

        *)

            log_error \
                "Worker observation invalid: ${worker}, value=${observation}"

            WORKER_FAILURES=$((WORKER_FAILURES + 1))
            WORKER_RESULTS+=("${worker}:observation_invalid")

            return 1
            ;;

    esac
}

# ---------------------------------------------------------------------
# Transport
# ---------------------------------------------------------------------

run_state_mirror() {

    local direction="$1"
    local script="$2"
    local output=""
    local status=0

    if output=$("$SCRIPT_DIR/$script" 2>&1); then

        log "State mirror completed: ${direction}"

        return 0

    else

        status=$?

        log_error \
            "State mirror failed: ${direction}, exit=${status}"

        if [[ -n "$output" ]]; then
            log_error "Transport diagnostics: ${output}"
        fi

        return "$status"

    fi
}

run_state_wsl_2_windows() {

    run_state_mirror "wsl to windows" "state-export-windows.sh"
}

run_state_windows_2_wsl() {

    run_state_mirror "windows to wsl" "state-mirror-secondary.sh"
}

# ---------------------------------------------------------------------
# Decision engines
# ---------------------------------------------------------------------

run_decision_engine() {

    local name="$1"
    local script="$2"
    local status=0

    if "$SCRIPT_DIR/$script"; then

        log "Decision engine completed: ${name}"

        return 0

    else

        status=$?

        log_error \
            "Decision engine failed: ${name}, exit=${status}"

        return "$status"

    fi
}

# ---------------------------------------------------------------------
# Canonical Status validation
# ---------------------------------------------------------------------

validate_status_publication() {

    local schema
    local cycle
    local freshness
    local published_cycle

    if [[ ! -f "$STATUS_FILE" ]]; then

        log_error "Canonical Status file missing"
        return 1

    fi

    if ! jq -s -e '
        length == 1 and
        (.[0] | type == "object")
    ' "$STATUS_FILE" >/dev/null 2>&1; then

        log_error "Canonical Status JSON invalid"
        return 1

    fi

    schema=$(
        jq -r '.meta.schema_valid // "false"' "$STATUS_FILE"
    )

    cycle=$(
        jq -r '.meta.cycle_valid // "false"' "$STATUS_FILE"
    )

    freshness=$(
        jq -r '.meta.freshness_valid // "false"' "$STATUS_FILE"
    )

    published_cycle=$(
        jq -r '.meta.supervisor_cycle // empty' "$STATUS_FILE"
    )

    if [[ "$schema" != "true" ]]; then

        log_error "Canonical Status schema invalid"
        return 1

    fi

    if [[ "$cycle" != "true" ]]; then

        log_error "Canonical Status cycle invalid"
        return 1

    fi

    if [[ "$published_cycle" != "$SUPERVISOR_CYCLE" ]]; then

        log_error \
            "Canonical Status cycle mismatch: expected=${SUPERVISOR_CYCLE}, actual=${published_cycle:-missing}"

        return 1

    fi

    if [[ "$freshness" != "true" ]]; then

        log_warn "Canonical Status freshness invalid"

    fi

    return 0
}

# ---------------------------------------------------------------------
# Supervisor state publication
# ---------------------------------------------------------------------

publish_supervisor_state() {

    if (( WORKER_FAILURES > 0 )); then
        WORKER_EXECUTION_VALID="false"
    else
        WORKER_EXECUTION_VALID="true"
    fi

    json_init "$SUP_FILE"

    phoenix_write_metadata "$SUP_FILE" "supervisor"

    json_set "$SUP_FILE" "supervisor_cycle" "$SUPERVISOR_CYCLE"
    json_set "$SUP_FILE" "node_role" "$ROLE"
    json_set "$SUP_FILE" "heartbeat_status" "$heartbeat_status"
    json_set "$SUP_FILE" "handshake_status" "$handshake_status"
    json_set "$SUP_FILE" "verify_status" "$verify_status"
    json_set "$SUP_FILE" "activate_status" "$activate_status"
    json_set "$SUP_FILE" "quic_status" "$quic_status"
    json_set "$SUP_FILE" "mesh_status" "$mesh_status"
    json_set "$SUP_FILE" "worker_execution_valid" "$WORKER_EXECUTION_VALID"
    json_set "$SUP_FILE" "worker_failures" "$WORKER_FAILURES"
    json_finalize "$SUP_FILE"

    "$JSON_PERMS_SCRIPT" "$SUP_FILE"

    log "Supervisor state published: cycle=${SUPERVISOR_CYCLE}, worker_failures=${WORKER_FAILURES}"
}

# ---------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------

main() {

    local heartbeat_status="not_applicable"
    local handshake_status="not_applicable"
    local verify_status="not_applicable"
    local activate_status="not_applicable"
    local quic_status="not_applicable"
    local mesh_status="not_applicable"

    local status_valid="false"

    # -------------------------------------------------------------
    # Worker execution
    # -------------------------------------------------------------

    case "$ROLE" in

        MASTERZERO-ACTIVE|MASTERZERO-DEGRADED|MASTERZERO-RECOVER|SECONDARY-ACTIVE|SECONDARY-PASSIVE)

            log "$ROLE performing validated supervisor cycle"

            if run_validated_worker \
                "heartbeat" \
                "phoenix-heartbeat.sh" \
                "${STATE_DIR}/phoenix-heartbeat.json" \
                "heartbeat_status"; then

                heartbeat_status="$WORKER_OBSERVATION"
            else
                heartbeat_status="unknown"
            fi

            if run_validated_worker \
                "handshake" \
                "mesh-handshake.sh" \
                "${STATE_DIR}/mesh-handshake.json" \
                "handshake_status"; then

                handshake_status="$WORKER_OBSERVATION"
            else
                handshake_status="unknown"
            fi

            if run_validated_worker \
                "verify" \
                "mesh-verify.sh" \
                "${STATE_DIR}/mesh-verify.json" \
                "verify_status"; then

                verify_status="$WORKER_OBSERVATION"
            else
                verify_status="unknown"
            fi

            if run_validated_worker \
                "activate" \
                "mesh-activate.sh" \
                "${STATE_DIR}/mesh-activate.json" \
                "activate_status"; then

                activate_status="$WORKER_OBSERVATION"
            else
                activate_status="unknown"
            fi

            if run_validated_worker \
                "quic" \
                "phoenix-quic-client.sh" \
                "${STATE_DIR}/quic-client-status.json" \
                "quic_status"; then

                quic_status="$WORKER_OBSERVATION"
            else
                quic_status="unknown"
            fi

            if run_validated_worker \
                "mesh" \
                "mesh-status.sh" \
                "${STATE_DIR}/mesh-status.json" \
                "overall_status"; then

                mesh_status="$WORKER_OBSERVATION"
            else
                mesh_status="unknown"
            fi

            ;;

        OFFSITE)

            log "OFFSITE limited supervisor cycle"

            if run_validated_worker \
                "handshake" \
                "mesh-handshake.sh" \
                "${STATE_DIR}/mesh-handshake.json" \
                "handshake_status"; then

                handshake_status="$WORKER_OBSERVATION"
            else
                handshake_status="unknown"
            fi

            ;;

        *)

            log_error "Unknown node role: ${ROLE}"
            return 1
            ;;

    esac

    # -------------------------------------------------------------
    # Publish Supervisor state
    # -------------------------------------------------------------

    publish_supervisor_state || return 1

    # -------------------------------------------------------------
    # Publish canonical Status
    # -------------------------------------------------------------

    if "$SCRIPT_DIR/phoenix-status-write.sh"; then

        log "Canonical Status writer completed"

    else

        log_error "Canonical Status writer failed"

        return 1

    fi

    # -------------------------------------------------------------
    # Validate canonical Status
    # -------------------------------------------------------------

    if validate_status_publication; then

        status_valid="true"

    else

        status_valid="false"

    fi

    # -------------------------------------------------------------
    # Worker integrity gate
    # -------------------------------------------------------------

    if (( WORKER_FAILURES > 0 )); then

        log_error \
            "Supervisor cycle incomplete: ${WORKER_FAILURES} worker failure(s)"

        log_error \
            "Transport and automatic role decisions suppressed"

        return 1

    fi

    # -------------------------------------------------------------
    # Canonical Status integrity gate
    # -------------------------------------------------------------

    if [[ "$status_valid" != "true" ]]; then

        log_error \
            "Canonical Status invalid; transport and decisions suppressed"

        return 1

    fi

    # -------------------------------------------------------------
    # Transport
    # -------------------------------------------------------------

    case "$ROLE" in

        MASTERZERO-ACTIVE|MASTERZERO-DEGRADED|MASTERZERO-RECOVER)

            if ! run_state_windows_2_wsl; then

                log_error "Secondary state import failed"

                # Transport failure is observable but does not
                # automatically mean local workers are unhealthy.

            fi

            ;;

        SECONDARY-PASSIVE|SECONDARY-ACTIVE)

            if ! run_state_wsl_2_windows; then

                log_error "Secondary state export failed"

                # Continue to the decision gate. Local Status
                # remains independently validated.

            fi

            ;;

        OFFSITE)

            log "OFFSITE transport not configured; skipping"

            ;;

    esac

    # -------------------------------------------------------------
    # Role-specific decision engines
    # -------------------------------------------------------------

    case "$ROLE" in

        MASTERZERO-ACTIVE)

            run_decision_engine \
                "failover" \
                "phoenix-failover.sh" || return 1

            ;;

        MASTERZERO-DEGRADED)

            run_decision_engine \
                "descalate" \
                "phoenix-descalate.sh" || return 1

            ;;

        MASTERZERO-RECOVER)

            run_decision_engine \
                "recover" \
                "phoenix-recover.sh" || return 1

            ;;

        SECONDARY-PASSIVE)

        #    run_decision_engine \
        #        "promote" \
        #        "phoenix-promote.sh" || return 1

            ;;

        SECONDARY-ACTIVE|OFFSITE)

            # No automatic role decision in this cycle.
            ;;

    esac

    log \
        "Supervisor cycle completed: cycle=${SUPERVISOR_CYCLE}, role=${ROLE}"

    return 0
}

main "$@"