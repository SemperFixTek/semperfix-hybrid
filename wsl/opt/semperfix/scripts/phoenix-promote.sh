#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite — Promote
# Version: Phoenix v2.2alpha
# Component: phoenix-promote
# Role: Controller / Responder / Observer (role-aware)
# Refactor: 2026-12-10 — v2.1.1 → v2.2 phoenix-status data upgrade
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

STATUS_JSON="${STATE_DIR}/phoenix-status.json"
PROMOTE_JSON="${STATE_DIR}/phoenix-promote.json"

LOGFILE="${LOG_DIR}/phoenix-promote.log"
LOCKFILE="/run/lock/phoenix-promote.lock"

# shellcheck disable=SC2034
PHOENIX_LOGFILE="$LOGFILE"

log() {
    phoenix_log_file "INFO" "$*"
}

exec 200>"$LOCKFILE"

flock -n 200 || {
    log "Promote already running"
    exit 0
}

safe_status_field() {

    local expression="$1"

    jq -r "${expression} // \"unknown\"" "$STATUS_JSON" 2>/dev/null || echo "unknown"
}

# ---------------------------------------------------------
# Status Validation
# ---------------------------------------------------------

is_schema_invalid() {

    [[ "$(safe_status_field '.meta.schema_valid')" != "true" ]] &&
        echo "true" ||
        echo "false"
}

is_cycle_invalid() {

    [[ "$(safe_status_field '.meta.cycle_valid')" != "true" ]] &&
        echo "true" ||
        echo "false"
}

is_freshness_invalid() {

    [[ "$(safe_status_field '.meta.freshness_valid')" != "true" ]] &&
        echo "true" ||
        echo "false"
}

# ---------------------------------------------------------
# Primary Reachability
# ---------------------------------------------------------

is_handshake_failed() {

    [[ "$(safe_status_field '.handshake.status')" != "pass" ]] &&
        echo "true" ||
        echo "false"
}

is_verify_failed() {

    [[ "$(safe_status_field '.verify.status')" != "pass" ]] &&
        echo "true" ||
        echo "false"
}

is_quic_failed() {

    [[ "$(safe_status_field '.quic.status')" != "pass" ]] &&
        echo "true" ||
        echo "false"
}

# ---------------------------------------------------------
# Strike Tracking
# ---------------------------------------------------------

load_promote_state() {

    if [[ -f "$PROMOTE_JSON" ]]; then

        jq -r '.promotion_strikes // 0' "$PROMOTE_JSON" 2>/dev/null || echo 0

    else

        echo 0

    fi
}

save_promote_state() {

    local strikes="$1"

    json_init "$PROMOTE_JSON"
    json_set "$PROMOTE_JSON" "timestamp" "$(date -Iseconds)"
    json_set "$PROMOTE_JSON" "node_role" "$NODE_ROLE"
    json_set "$PROMOTE_JSON" "promotion_needed" "$promotion_needed"
    json_set "$PROMOTE_JSON" "reason" "$reason"
    json_set "$PROMOTE_JSON" "promotion_strikes" "$strikes"
    json_finalize "$PROMOTE_JSON"

    "$JSON_PERMS_SCRIPT" "$PROMOTE_JSON"
}

# ---------------------------------------------------------
# Promotion Action
# ---------------------------------------------------------

trigger_promotion() {

    log "Promotion triggered"

    "${ROLE_SWITCH_SCRIPT}" "SECONDARY-ACTIVE"
}

# ---------------------------------------------------------
# Main
# ---------------------------------------------------------

main() {

    [[ "$NODE_ROLE" == "SECONDARY-PASSIVE" ]] || {
        log "Promotion disabled for role=${NODE_ROLE}"
        exit 0
    }

    local schema_bad
    local cycle_bad
    local freshness_bad

    local handshake_bad
    local verify_bad
    local quic_bad

    local strikes

    promotion_needed="false"
    reason="none"

    schema_bad=$(is_schema_invalid)
    cycle_bad=$(is_cycle_invalid)
    freshness_bad=$(is_freshness_invalid)

    handshake_bad=$(is_handshake_failed)
    verify_bad=$(is_verify_failed)
    quic_bad=$(is_quic_failed)

    if [[ "$freshness_bad" == "true" ]]; then
        log "[WARN] Status freshness invalid"
    fi

    if [[ "$schema_bad" == "true" ]]; then

        promotion_needed="false"
        reason="schema_invalid"

    elif [[ "$cycle_bad" == "true" ]]; then

        promotion_needed="false"
        reason="cycle_invalid"

    elif [[ "$handshake_bad" == "true" &&
            "$verify_bad" == "true" &&
            "$quic_bad" == "true" ]]; then

        promotion_needed="true"
        reason="primary_unreachable"

    fi

    strikes=$(load_promote_state)

    if [[ "$promotion_needed" == "true" ]]; then

        strikes=$((strikes + 1))

    else

        strikes=0

    fi

    save_promote_state "$strikes"

    log "promotion_needed=${promotion_needed}"
    log "reason=${reason}"
    log "strikes=${strikes}"

    if (( strikes >= 2 )); then
        strikes=0
        save_promote_state "$strikes"
        log "Promotion strike count cleared"
        trigger_promotion

    else

        log "Promotion not triggered"

    fi
}

main "$@"