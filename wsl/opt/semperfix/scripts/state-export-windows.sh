#!/usr/bin/env bash

# =====================================================================
# Phoenix Automation Suite — State Export (Windows)
# Version: Phoenix v2.2
# Component: wsl-state-export-windows
# Role: Responder / Observer (role-agnostic)
# Refactor: 2026-12-12 — v2.1.1 → v2.2 role model upgrade
# Maintainer: SemperFix Automation (Bruce)
# =====================================================================

set -euo pipefail

umask 002
export LC_ALL=C.UTF-8
export LANG=C.UTF-8

# shellcheck disable=SC1091
if [[ -f /opt/semperfix/scripts/phoenix-core.sh ]]; then
    # shellcheck disable=SC1091
    source /opt/semperfix/scripts/phoenix-core.sh
    phoenix_init
else
    log "ERROR: /opt/semperfix/scripts/phoenix-core.sh not found."
    exit 1
fi

LOGFILE="${LOG_DIR}/export-state.log"
# shellcheck disable=SC2034
PHOENIX_LOGFILE="$LOGFILE"

log() { phoenix_log_file INFO "$*"; }

STATUS_JSON="${STATE_DIR}/phoenix-status.json"
SRC_DIR="${STATE_DIR}"
DEST_DIR="/mnt/c/semperfix/secondary"
WIN_STATE="/mnt/c/semperfix/state"

mkdir -p "$DEST_DIR"

get_role() {
    if [[ -f "$STATUS_JSON" ]]; then
        jq -r '.node.role // "UNKNOWN"' "$STATUS_JSON" 2>/dev/null || echo "UNKNOWN"
    else
        echo "UNKNOWN"
    fi
}


ROLE="$(get_role)"
log "Export starting. Detected node role: $ROLE"
log "Source: $SRC_DIR  Destination: $DEST_DIR"

export_passive() {
    log "Role SECONDARY-PASSIVE: exporting passive telemetry only"

    cp "$SRC_DIR"/phoenix-heartbeat.json      "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/mesh-status.json            "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/mesh-activate.json          "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/mesh-verify.json            "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/mesh-handshake.json         "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/phoenix-status.json         "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/quic-client-status.json     "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/phoenix-supervisor.json     "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/phoenix-failover.json       "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/phoenix-promote.json        "$DEST_DIR"/ 2>/dev/null || true
    cp "$WIN_STATE"/windows-heartbeat.json    "$DEST_DIR"/ 2>/dev/null || true
    
}

export_active() {
    log "Role SECONDARY-ACTIVE: exporting full controller telemetry"

    cp "$SRC_DIR"/phoenix-heartbeat.json      "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/mesh-status.json            "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/mesh-activate.json          "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/mesh-verify.json            "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/mesh-handshake.json         "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/phoenix-status.json         "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/quic-client-status.json     "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/phoenix-supervisor.json     "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/phoenix-failover.json       "$DEST_DIR"/ 2>/dev/null || true
    cp "$SRC_DIR"/phoenix-promote.json        "$DEST_DIR"/ 2>/dev/null || true
    cp "$WIN_STATE"/windows-heartbeat.json    "$DEST_DIR"/ 2>/dev/null || true
    
}

case "$ROLE" in
    SECONDARY-PASSIVE)
        log "Detected role SECONDARY-PASSIVE: exporting passive symmetric telemetry"
        export_passive
        ;;

    SECONDARY-ACTIVE)
        log "Detected role SECONDARY-ACTIVE: exporting active symmetric telemetry"
        export_active
        ;;

    *)
        log "Unknown or non-secondary role ($ROLE). Exporting passive baseline only."
        export_passive
        ;;
esac

chmod 664 "$DEST_DIR"/*.json 2>/dev/null || true
if id "sfx" &>/dev/null && getent group "semperfix" &>/dev/null; then
    chown sfx:semperfix "$DEST_DIR"/*.json 2>/dev/null || true
fi

log "Export completed. Files now in Windows NTFS:"
ls -l "$DEST_DIR"/*.json 2>/dev/null || true
