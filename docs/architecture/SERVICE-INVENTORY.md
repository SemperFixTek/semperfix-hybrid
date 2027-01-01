# Phoenix v2.2 — Service and File Inventory

> Source: repo files as of December 2026. Live enablement state on the VMs
> was not collected. Check each item on the running node with `systemctl` and
> then update this file.

## 1. systemd units in the repo (`wsl/units/`)

| Unit | Type / trigger | ExecStart | Producer (writes) | Consumer (reads) | Role applicability |
| --- | --- | --- | --- | --- | --- |
| `semperfix-network-normalizer.service` | oneshot, `Before=semperfix-phoenix-supervisor.service`, `RemainAfterExit=yes` | `/opt/semperfix/scripts/linux-normalizer.sh` | `/opt/semperfix/logs/linux-normalizer.log` | host network config | All roles (started by role switch) |
| `semperfix-phoenix-supervisor.service` | oneshot, started by timer | `/opt/semperfix/scripts/phoenix-supervisor.sh` | supervisor, status and worker JSON | `phoenix.json`, worker JSON | All roles (timer) |
| `semperfix-phoenix-supervisor.timer` | `OnBootSec=30s`, `OnUnitActiveSec=60s` | triggers supervisor service | - | - | All roles |
| `semperfix-quic-responder.service` | simple, `Restart=always` | `/opt/semperfix/scripts/phoenix-quic-responder.sh` | `/opt/semperfix/logs/phoenix-quic-responder.log` | UDP `${PHOENIX_QUIC_PORT}` | Unit description says "Passive Node". Started as a common unit by role switch. |
| `semperfix-dashboard.service` | simple, `Restart=always` | `/usr/bin/python3 /opt/semperfix/dashboard/server.py` | `/opt/semperfix/logs/dashboard.log` | state JSON files | Started for MASTERZERO-* and SECONDARY-ACTIVE. Stopped for SECONDARY-PASSIVE and OFFSITE. |

## 2. Units referenced by the role switch but not in the repo

`wsl/scripts/phoenix-role-switch.sh` stops or starts these names. Their unit
files and live state were not found in the repo:

- `semperfix-phoenix-promote.timer` (stopped for OFFSITE)
- `semperfix-quic-client.timer` (stopped for OFFSITE)
- `semperfix-state-mirror-secondary.timer` (stopped for OFFSITE)
- `semperfix-state-export-windows.timer` (started for OFFSITE)

The role switch treats a missing unit as fatal when it stops a unit
(`validate_unit_exists`). Check the live nodes before you trust a role switch.
A live service inventory must record: unit name, enabled state, active state,
trigger, ExecStart, producer, consumer and role applicability.

## 3. Role switch unit actions (from `phoenix-role-switch.sh`)

| New role | Stops | Starts |
| --- | --- | --- |
| MASTERZERO-ACTIVE, MASTERZERO-DEGRADED, MASTERZERO-RECOVER, SECONDARY-ACTIVE | - | common units, `semperfix-dashboard.service` |
| SECONDARY-PASSIVE | `semperfix-dashboard.service` | common units |
| OFFSITE | `semperfix-dashboard.service`, promote/quic-client/mirror timers, `semperfix-quic-responder.service` | `semperfix-network-normalizer.service`, `semperfix-state-export-windows.timer`, `semperfix-phoenix-supervisor.timer` |

Common units: `semperfix-network-normalizer.service`,
`semperfix-quic-responder.service`, `semperfix-phoenix-supervisor.timer`.

Telemetry vacuum (delete old state in `.../state/secondary`) is commented out
in the role switch.

## 4. Windows scheduled tasks

| Task | Interval | Command |
| --- | --- | --- |
| `\SemperFix\Network Normalizer` | PT30M | `pwsh.exe -File "C:\semperfix\tools\network-normalizer.ps1"` |
| `\SemperFix\Windows Heartbeat` | PT1M | `pwsh.exe -File "C:\semperfix\tools\windows-heartbeat.ps1"` |
| `\SemperFix\Windows Phoenix Supervisor` | PT1M | `pwsh.exe -File "C:\semperfix\tools\windows-supervisor.ps1"` |

`restore-semperfix-tasks.ps1` expects `phoenix-heartbeat.xml`,
`phoenix-status-write.xml`, `phoenix-supervisor.xml` and `phoenix-failover.xml`
in `C:\SemperFix\scheduled-tasks`. Those files are not in this repo.

## 5. WSL scripts (`wsl/scripts/`)

| Script | Version header | Role / guard | Writes |
| --- | --- | --- | --- |
| `phoenix-core.sh` | v2.2 | library, all roles | - |
| `phoenix-json.sh` | - | library | JSON helpers |
| `json-perms.sh` | - | helper | JSON ownership and mode |
| `phoenix-supervisor.sh` | v2.2 | all roles, role-aware | `phoenix-supervisor.json` |
| `phoenix-status-write.sh` | v2.2 | aggregator | `phoenix-status.json` |
| `phoenix-heartbeat.sh` | v2.2 | all roles | `phoenix-heartbeat.json` |
| `mesh-handshake.sh` | v2.2 | all roles | `mesh-handshake.json` |
| `mesh-verify.sh` | v2.2.1 | all roles | `mesh-verify.json` |
| `mesh-activate.sh` | v2.2 | all roles | `mesh-activate.json` |
| `mesh-status.sh` | v2.1 | role-aware | `mesh-status.json` |
| `phoenix-quic-client.sh` | v2.1 | all except OFFSITE | `quic-client-status.json` |
| `phoenix-quic-probe.py` | - | helper | probe output |
| `phoenix-quic-responder.sh` | v2.1 | passive responder | `phoenix-quic-responder.log` |
| `phoenix-quic-handler.sh` | v2.1.1 | responder handler | `quic-handler.log` |
| `phoenix-promote.sh` | v2.2alpha | SECONDARY-PASSIVE guard | `phoenix-promote.json`, calls role switch |
| `phoenix-failover.sh` | v2.2 | MASTERZERO-ACTIVE guard | `phoenix-failover.json`, calls role switch |
| `phoenix-descalate.sh` | v2.1 | role-aware | `phoenix-descalate.log`, calls role switch |
| `phoenix-recover.sh` | v2.2 | MASTERZERO-RECOVER guard | `phoenix-recover.json`, calls role switch |
| `phoenix-role-switch.sh` | v2.1.1 | operator action | edits `phoenix.json`, controls units |
| `state-export-windows.sh` | v2.2 | SECONDARY roles | `/mnt/c/semperfix/secondary/` + manifest |
| `state-mirror-secondary.sh` | v2.2 | MASTERZERO receiver | `/var/lib/semperfix/state/secondary/` |
| `cluster-view.sh` | - | view builder | `cluster-view.json` |
| `linux-normalizer.sh` | v2.1 | all roles | `linux-normalizer.log` |

Tools are in `wsl/scripts/tools/`. Old scripts are in `wsl/scripts/inactive/`
and must not be deployed.

## 6. State files: producer and consumer

WSL state directory: `/var/lib/semperfix/state/`.

| File | Producer | Consumers |
| --- | --- | --- |
| `phoenix-heartbeat.json` | `phoenix-heartbeat.sh` | supervisor, status writer, exporter, dashboard, Windows supervisor | 
| `mesh-handshake.json` | `mesh-handshake.sh` | supervisor, status writer, exporter, dashboard |
| `mesh-verify.json` | `mesh-verify.sh` | supervisor, status writer, exporter, dashboard |
| `mesh-activate.json` | `mesh-activate.sh` | supervisor, status writer, exporter, dashboard |
| `mesh-status.json` | `mesh-status.sh` | supervisor, status writer, exporter, dashboard |
| `quic-client-status.json` | `phoenix-quic-client.sh` | supervisor, status writer, exporter, dashboard |
| `phoenix-supervisor.json` | `phoenix-supervisor.sh` | status writer, exporter, dashboard |
| `phoenix-status.json` | `phoenix-status-write.sh` | supervisor validation, decision engines, exporter, dashboard, role checks |
| `phoenix-promote.json` | `phoenix-promote.sh` | optional export, dashboard |
| `phoenix-failover.json` | `phoenix-failover.sh` | optional export, dashboard |
| `phoenix-recover.json` | `phoenix-recover.sh` | dashboard |
| `cluster-view.json` | `cluster-view.sh` | dashboard |

Windows state directory: `C:\SemperFix\state\`.

| File | Producer | Consumers |
| --- | --- | --- |
| `windows-heartbeat.json` | `windows-heartbeat.ps1` | `windows-supervisor.ps1`, WSL exporter (snapshot) |
| `windows-supervisor.json` | `windows-supervisor.ps1` | Windows operator view (not used by WSL scripts) |

Export staging path: `C:\semperfix\secondary\` (`/mnt/c/semperfix/secondary/`
in WSL). Imported secondary copy:
`/var/lib/semperfix/state/secondary/`.

## 7. Logs

| Log | Producer |
| --- | --- |
| `/opt/semperfix/logs/phoenix-supervisor.log` | supervisor |
| `/opt/semperfix/logs/phoenix-heartbeat.log` | heartbeat |
| `/opt/semperfix/logs/phoenix-status.log` | status writer |
| `/opt/semperfix/logs/phoenix-failover.log` | failover |
| `/opt/semperfix/logs/phoenix-promote.log` | promote |
| `/opt/semperfix/logs/phoenix-recover.log` | recover |
| `/opt/semperfix/logs/phoenix-descalate.log` | descalate |
| `/opt/semperfix/logs/export-state.log` | state export |
| `/opt/semperfix/logs/state-mirror-secondary.log` | state mirror |
| `/opt/semperfix/logs/role-switch.log` | role switch |
| `/opt/semperfix/logs/dashboard.log` | dashboard service |
| `/opt/semperfix/logs/quic-client.log` | QUIC client |
| `/opt/semperfix/logs/phoenix-quic-responder.log` | QUIC responder |
| `/opt/semperfix/logs/linux-normalizer.log` | Linux normalizer |
| `C:\SemperFix\logs\windows-heartbeat.log` | Windows heartbeat |
| `C:\SemperFix\logs\windows-supervisor.log` | Windows supervisor |
