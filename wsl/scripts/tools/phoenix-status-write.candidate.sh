#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite - Status Writer
# Version: Phoenix v2.2
# Component: phoenix-status-write
# Role: Aggregator (role-agnostic)
#
# Purpose:
#   Read worker and Supervisor state.
#   Validate execution, schema, cycle, and freshness.
#   Publish one coherent canonical Status document.
#
# Safety:
#   - Failed workers invalidate cycle trust
#   - Missing/malformed telemetry remains diagnosable
#   - No stale worker observations accepted as trusted
#   - Single-pass JSON construction
#   - Atomic publication on the WSL filesystem
#   - String-valued flags retained for v2.2 compatibility
# =====================================================================

set -euo pipefail

umask 002
export LC_ALL=C.UTF-8
export LANG=C.UTF-8

SCRIPT_DIR="/opt/semperfix/scripts"

# shellcheck disable=SC1091
source "${SCRIPT_DIR}/phoenix-core.sh"

phoenix_init

STATUS_FILE="${STATE_DIR}/phoenix-status.json"
SUP_JSON="${STATE_DIR}/phoenix-supervisor.json"

HB_JSON="${STATE_DIR}/phoenix-heartbeat.json"
HANDSHAKE_JSON="${STATE_DIR}/mesh-handshake.json"
VERIFY_JSON="${STATE_DIR}/mesh-verify.json"
ACTIVATE_JSON="${STATE_DIR}/mesh-activate.json"
QUIC_JSON="${STATE_DIR}/quic-client-status.json"
MESH_JSON="${STATE_DIR}/mesh-status.json"

# shellcheck disable=SC2034
PHOENIX_LOGFILE="${LOG_DIR}/phoenix-status.log"

MAX_AGE_SECONDS=300

# -------------------------------------------------------------
# Logging
# -------------------------------------------------------------

log() {
    phoenix_log_file "INFO" "$*"
}

log_warn() {
    phoenix_log_file "WARN" "$*"
}

log_error() {
    phoenix_log_file "ERROR" "$*"
}

# -------------------------------------------------------------
# Runtime state
# -------------------------------------------------------------

SCHEMA_VALID="true"
CYCLE_VALID="true"
FRESHNESS_VALID="true"
WORKER_EXECUTION_VALID="false"
WORKER_FAILURES="unknown"

EXPECTED_CYCLE=""
TMP_FILE=""

# -------------------------------------------------------------
# Cleanup
# -------------------------------------------------------------

cleanup() {
    if [[ -n "$TMP_FILE" && -f "$TMP_FILE" ]]; then
        rm -f -- "$TMP_FILE"
    fi
}

trap cleanup EXIT

# -------------------------------------------------------------
# Dependencies
# -------------------------------------------------------------

check_dependencies() {

    local cmd

    for cmd in jq stat date mktemp mv; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            log_error "Missing dependency: $cmd"
            return 1
        fi
    done

    return 0
}

# -------------------------------------------------------------
# Safe field reader
# -------------------------------------------------------------

safe_field() {

    local file="$1"
    local expression="$2"
    local value

    if [[ ! -f "$file" || ! -r "$file" ]]; then
        printf 'not_available\n'
        return 0
    fi

    if ! value=$(
        jq -r \
            "${expression} // \"not_available\"" \
            "$file" 2>/dev/null
    ); then
        printf 'not_available\n'
        return 0
    fi

    printf '%s\n' "${value:-not_available}"
}

# -------------------------------------------------------------
# JSON validation
# -------------------------------------------------------------

validate_json_object() {

    local file="$1"

    [[ -f "$file" && -r "$file" && ! -L "$file" ]] ||
        return 1

    jq -s -e '
        length == 1 and
        (.[0] | type == "object")
    ' "$file" >/dev/null 2>&1
}

# -------------------------------------------------------------
# Supervisor validation
# -------------------------------------------------------------

validate_supervisor() {

    if ! validate_json_object "$SUP_JSON"; then
        log_error "Supervisor JSON missing or invalid"
        SCHEMA_VALID="false"
        CYCLE_VALID="false"
        return 0
    fi

    EXPECTED_CYCLE=$(
        safe_field "$SUP_JSON" '.supervisor_cycle'
    )

    if [[ ! "$EXPECTED_CYCLE" =~ ^[0-9]+$ ]]; then
        log_error "Invalid Supervisor cycle identifier"
        SCHEMA_VALID="false"
        CYCLE_VALID="false"
    fi

    # Require Supervisor metadata and execution fields.

    if ! jq -e '
        (.worker == "supervisor") and
        (.timestamp | type == "string" and length > 0) and
        (.worker_execution_valid == "true" or
         .worker_execution_valid == "false" or
         .worker_execution_valid == true or
         .worker_execution_valid == false) and
        (.worker_failures != null)
    ' "$SUP_JSON" >/dev/null 2>&1; then

        log_error "Supervisor schema invalid"
        SCHEMA_VALID="false"
        CYCLE_VALID="false"
    fi

    WORKER_EXECUTION_VALID=$(
        safe_field "$SUP_JSON" '.worker_execution_valid'
    )

    WORKER_FAILURES=$(
        safe_field "$SUP_JSON" '.worker_failures'
    )

    if [[ "$WORKER_EXECUTION_VALID" != "true" ]]; then
        log_warn "Supervisor worker execution invalid"
        CYCLE_VALID="false"
    fi

    if [[ ! "$WORKER_FAILURES" =~ ^[0-9]+$ ]] ||
       [[ "$WORKER_FAILURES" != "0" ]]; then

        log_warn "Supervisor worker failures=${WORKER_FAILURES}"
        CYCLE_VALID="false"
    fi

    # When invoked by Supervisor, the inherited transaction
    # must match the published Supervisor transaction.

    if [[ "${SUPERVISOR_CYCLE:-standalone}" != "standalone" &&
          -n "${SUPERVISOR_CYCLE:-}" &&
          "$SUPERVISOR_CYCLE" != "$EXPECTED_CYCLE" ]]; then

        log_error "Supervisor environment cycle mismatch"
        CYCLE_VALID="false"
    fi

    return 0
}

# -------------------------------------------------------------
# Worker schema and cycle validation
# -------------------------------------------------------------

validate_worker() {

    local name="$1"
    local file="$2"
    local field="$3"

    local actual_cycle
    local observation

    if ! validate_json_object "$file"; then

        log_error "Invalid worker JSON: $name"
        SCHEMA_VALID="false"
        CYCLE_VALID="false"
        return 0
    fi

    if ! jq -e \
        --arg worker "$name" \
        --arg field "$field" '
        (.worker == $worker) and
        (.timestamp | type == "string" and length > 0) and
        (.supervisor_cycle |
            (type == "string" or type == "number")) and
        (.[$field] | type == "string")
    ' "$file" >/dev/null 2>&1; then

        log_error "Worker schema invalid: $name"
        SCHEMA_VALID="false"
        CYCLE_VALID="false"
        return 0
    fi

    actual_cycle=$(
        safe_field "$file" '.supervisor_cycle'
    )

    if [[ "$actual_cycle" != "$EXPECTED_CYCLE" ]]; then

        log_error \
            "Worker cycle mismatch: ${name}, expected=${EXPECTED_CYCLE}, actual=${actual_cycle}"

        CYCLE_VALID="false"
    fi

    observation=$(
        safe_field "$file" ".${field}"
    )

    case "$observation" in
        pass|fail)
            ;;
        *)
            log_error \
                "Invalid worker observation: ${name}=${observation}"

            SCHEMA_VALID="false"
            CYCLE_VALID="false"
            ;;
    esac

    return 0
}

# -------------------------------------------------------------
# Freshness validation
# -------------------------------------------------------------

validate_file_freshness() {

    local file="$1"
    local now
    local modified
    local age

    if [[ ! -f "$file" ]]; then
        FRESHNESS_VALID="false"
        return 0
    fi

    now=$(date +%s)

    if ! modified=$(stat -c %Y "$file"); then
        FRESHNESS_VALID="false"
        return 0
    fi

    age=$((now - modified))

    if (( age < 0 || age > MAX_AGE_SECONDS )); then
        FRESHNESS_VALID="false"
    fi

    return 0
}

# -------------------------------------------------------------
# Validate all inputs
# -------------------------------------------------------------

validate_inputs() {

    local file

    validate_supervisor

    validate_worker \
        "heartbeat" "$HB_JSON" "heartbeat_status"

    validate_worker \
        "handshake" "$HANDSHAKE_JSON" "handshake_status"

    validate_worker \
        "verify" "$VERIFY_JSON" "verify_status"

    validate_worker \
        "activate" "$ACTIVATE_JSON" "activate_status"

    # Actual worker identity is quic_client.
    validate_worker \
        "quic_client" "$QUIC_JSON" "quic_status"

    # mesh-status.json identifies its worker as status.
    validate_worker \
        "status" "$MESH_JSON" "overall_status"

    for file in \
        "$SUP_JSON" \
        "$HB_JSON" \
        "$HANDSHAKE_JSON" \
        "$VERIFY_JSON" \
        "$ACTIVATE_JSON" \
        "$QUIC_JSON" \
        "$MESH_JSON"
    do
        validate_file_freshness "$file"
    done

    if [[ "$FRESHNESS_VALID" != "true" ]]; then
        log_warn "One or more telemetry files are stale"
    fi

    return 0
}

# -------------------------------------------------------------
# Atomic Status publication
# -------------------------------------------------------------

publish_status() {

    local heartbeat
    local handshake
    local verify
    local activate
    local quic
    local quic_reachable
    local quic_latency
    local mesh

    local supervisor_handshake
    local supervisor_verify
    local supervisor_activate

    heartbeat=$(safe_field "$HB_JSON" '.heartbeat_status')
    handshake=$(safe_field "$HANDSHAKE_JSON" '.handshake_status')
    verify=$(safe_field "$VERIFY_JSON" '.verify_status')
    activate=$(safe_field "$ACTIVATE_JSON" '.activate_status')
    quic=$(safe_field "$QUIC_JSON" '.quic_status')

    quic_reachable=$(safe_field "$QUIC_JSON" '.quic_reachable')
    quic_latency=$(safe_field "$QUIC_JSON" '.latency_ms')

    mesh=$(safe_field "$MESH_JSON" '.overall_status')

    supervisor_handshake=$(safe_field "$SUP_JSON" '.handshake_status')
    supervisor_verify=$(safe_field "$SUP_JSON" '.verify_status')
    supervisor_activate=$(safe_field "$SUP_JSON" '.activate_status')

    # Fail closed: when the worker execution or cycle is
    # untrusted, do not publish observations as trustworthy
    # current health values.

    if [[ "$CYCLE_VALID" != "true" ||
          "$SCHEMA_VALID" != "true" ]]; then

        heartbeat="unknown"
        handshake="unknown"
        verify="unknown"
        activate="unknown"
        quic="unknown"
        quic_reachable="unknown"
        quic_latency="unknown"
        mesh="unknown"
    fi

    TMP_FILE=$(
        mktemp "${STATUS_FILE}.XXXXXX"
    ) || {
        log_error "Unable to create Status staging file"
        return 1
    }

    # Build the complete canonical document in one jq pass.

    if ! jq -n \
        --arg version "2.2" \
        --arg cycle "$EXPECTED_CYCLE" \
        --arg role "$NODE_ROLE" \
        --arg timestamp "$(date -Iseconds)" \
        --arg freshness "$FRESHNESS_VALID" \
        --arg schema "$SCHEMA_VALID" \
        --arg cycle_valid "$CYCLE_VALID" \
        --arg execution "$WORKER_EXECUTION_VALID" \
        --arg failures "$WORKER_FAILURES" \
        --arg heartbeat "$heartbeat" \
        --arg handshake "$handshake" \
        --arg verify "$verify" \
        --arg activate "$activate" \
        --arg quic "$quic" \
        --arg reachable "$quic_reachable" \
        --arg latency "$quic_latency" \
        --arg mesh "$mesh" \
        --arg supervisor_handshake "$supervisor_handshake" \
        --arg supervisor_verify "$supervisor_verify" \
        --arg supervisor_activate "$supervisor_activate" \
        '{
            timestamp: $timestamp,
            supervisor_cycle: $cycle,
            worker: "status",
            node_role: $role,

            node: {
                role: $role
            },

            meta: {
                version: $version,
                supervisor_cycle: $cycle,
                freshness_valid: $freshness,
                schema_valid: $schema,
                cycle_valid: $cycle_valid,
                worker_execution_valid: $execution,
                worker_failures: $failures
            },

            heartbeat: {
                status: $heartbeat
            },

            handshake: {
                status: $handshake
            },

            verify: {
                status: $verify
            },

            activate: {
                status: $activate
            },

            quic: {
                reachable: $reachable,
                latency_ms: $latency,
                status: $quic
            },

            supervisor: {
                handshake_status: $supervisor_handshake,
                verify_status: $supervisor_verify,
                activate_status: $supervisor_activate,
                worker_execution_valid: $execution,
                worker_failures: $failures
            },

            mesh: {
                status: $mesh
            }
        }' > "$TMP_FILE"; then

        log_error "Failed to construct canonical Status JSON"
        return 1
    fi

    # Verify the complete document before publication.

    if ! jq -s -e '
        length == 1 and
        (.[0] | type == "object")
    ' "$TMP_FILE" >/dev/null 2>&1; then

        log_error "Generated Status JSON invalid"
        return 1
    fi

    # Apply the intended file permissions to the staged file
    # before making it visible to consumers.

    if [[ -n "${JSON_PERMS_SCRIPT:-}" ]]; then

        if ! "$JSON_PERMS_SCRIPT" "$TMP_FILE"; then
            log_error "Status staging permissions failed"
            return 1
        fi
    fi

    # Atomic replacement on the same filesystem.

    if ! mv -f -- "$TMP_FILE" "$STATUS_FILE"; then

        log_error "Atomic Status publication failed"
        return 1
    fi

    TMP_FILE=""

    log \
        "Status published: cycle=${EXPECTED_CYCLE}, schema=${SCHEMA_VALID}, cycle_valid=${CYCLE_VALID}, execution=${WORKER_EXECUTION_VALID}, failures=${WORKER_FAILURES}"

    return 0
}

# -------------------------------------------------------------
# Main
# -------------------------------------------------------------

main() {

    check_dependencies || return 1

    validate_inputs

    publish_status || return 1

    return 0
}

main "$@"