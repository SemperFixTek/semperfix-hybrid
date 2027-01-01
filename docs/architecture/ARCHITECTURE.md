# Phoenix v2.2 — Current-State Architecture

> Baseline: December 2026 technical handoff, checked against the scripts and
> units in this repo. This is a working baseline, not a final production
> audit. Where the repo cannot confirm a claim, the claim is marked.

## 1. Evidence labels

| Label | Meaning |
| --- | --- |
| Verified active | Confirmed by a reported test or by current code plus a live check. |
| Implemented, unverified | Code exists in the repo. No live test result is on record. |
| Experimental | Trial behavior. Not safe for production. |
| Planned | Design only. No code. |
| Retired | Old design or script. Kept only in `docs/archive/legacy/` or `wsl/scripts/inactive/`. |

## 2. Architectural direction

Phoenix is a domainless, role-aware, symmetrical-worker mesh.

- **Symmetrical execution.** MASTERZERO and SECONDARY run the same local
  monitoring, status generation and supervisor functions.
- **Asymmetrical responsibilities.** Nodes have different roles for QUIC,
  promotion and controlled distribution.
- **Local authority.** Each node owns its own operational state and telemetry.
- **Resource-scoped publishing authority.** MASTERZERO is the preferred
  publisher of selected shared distribution resources. It is not a global
  controller of every node.

Symmetry does not mean every node runs every service in the same role.

## 3. Physical nodes

| Node | Platform | Status |
| --- | --- | --- |
| MASTERZERO | Hyper-V VM on Dell G5 | Active development and testing. |
| SECONDARY | Hyper-V VM on the same Dell G5 | Active development and testing. |
| OFFSITE | Hyper-V VM on Dell Inspiron 15-7569 | Provisioning in progress. Ubuntu install not confirmed. |

The Dell G5 (16 GB RAM) shows memory pressure and periods of 100% disk active
time. Keep the supervisor timer at 60 seconds or slower until storage and
scheduling are reviewed. A 20-second cadence was linked to heavy disk load.

OFFSITE is a Generation 2 Hyper-V VM: 2 vCPU, 2 GB startup RAM, dynamic
memory, external Wi-Fi virtual switch. Host: i5-6200U, 16 GB RAM, 256 GB SSD.

## 4. Network

| Network | MASTERZERO | SECONDARY |
| --- | --- | --- |
| sfx-INT | 10.10.10.120 | 10.10.10.130 |
| sfx-EXT | 192.168.1.120 | 192.168.1.130 |
| SemperFix-Lab-Authority | 172.29.50.10 | 172.29.50.20 |

- The Dell G5 host uses 192.168.1.100 on the LAN-facing virtual adapter.
- TCP port 22000 from the host to both VM LAN addresses was tested and passed.
- WSL uses mirrored networking. That is separate from Hyper-V virtual switch
  networking.
- The authority network is a lab experiment. No production witness service is
  active.

## 5. Node roles

Roles are set in `node.role` in `/opt/semperfix/config/phoenix.json`.
Valid values (from `phoenix-core.sh` and `phoenix-role-switch.sh`):

`MASTERZERO-ACTIVE`, `MASTERZERO-DEGRADED`, `MASTERZERO-RECOVER`,
`SECONDARY-ACTIVE`, `SECONDARY-PASSIVE`, `OFFSITE`.

| Role | Workers run in each supervisor cycle | Transport | Decision engine |
| --- | --- | --- | --- |
| MASTERZERO-ACTIVE | heartbeat, handshake, verify, activate, quic client, mesh status | import from Windows (`state-mirror-secondary.sh`) | `phoenix-failover.sh` |
| MASTERZERO-DEGRADED | same as above | import | `phoenix-descalate.sh` |
| MASTERZERO-RECOVER | same as above | import | `phoenix-recover.sh` |
| SECONDARY-ACTIVE | same as above | export to Windows (`state-export-windows.sh`) | none |
| SECONDARY-PASSIVE | same as above | export to Windows | `phoenix-promote.sh` call is commented out on purpose |
| OFFSITE | handshake only | skipped | none |

Notes from the code and handoff:

- A role label in telemetry does not move Syncthing publishing ownership.
  Changing the role is not the same as a safe handover.
- **Promotion** (`phoenix-promote.sh`): implemented for SECONDARY-PASSIVE. It
  reads canonical status, counts strikes, and after 2 strikes calls
  `phoenix-role-switch.sh SECONDARY-ACTIVE`. The supervisor does not call it
  today. The project has not yet decided the trigger for promotion.
- **Failback** (SECONDARY-ACTIVE to SECONDARY-PASSIVE when MASTERZERO returns):
  planned. No trigger code exists. `phoenix-descalate.sh` can demote
  SECONDARY-ACTIVE, but the supervisor only runs descalate for
  MASTERZERO-DEGRADED. SECONDARY-ACTIVE runs no decision engine.
- **Automatic failover** has not been demonstrated with safe fencing.
- `phoenix-failover.sh` (MASTERZERO-ACTIVE) moves the role to
  MASTERZERO-DEGRADED after 2 strikes. It does not promote SECONDARY.
- `phoenix-recover.sh` (MASTERZERO-RECOVER) moves the role back to
  MASTERZERO-ACTIVE after 2 healthy cycles.

## 6. Supervisor cycle

Files: `wsl/scripts/phoenix-supervisor.sh`. Unit:
`semperfix-phoenix-supervisor.service` + `.timer` (OnBootSec=30s,
OnUnitActiveSec=60s).

Flow:

1. Take a non-blocking lock (`/run/lock/phoenix-supervisor.lock`). Exit 0 if
   another cycle runs.
2. Create a cycle ID (`date +%s`) and export `SUPERVISOR_CYCLE`.
3. Run each worker for the role through `run_validated_worker`:
   - worker must exit 0;
   - output must be a regular, readable JSON object;
   - `supervisor_cycle` must match the current cycle;
   - the status field must be `pass` or `fail`.
4. Publish `phoenix-supervisor.json`.
5. Run `phoenix-status-write.sh` to publish `phoenix-status.json`.
6. Validate canonical status: schema, cycle, and freshness.
7. Gate: if any worker failed, or status is invalid, stop before transport and
   decisions (exit 1).
8. Run transport for the role.
9. Run the role decision engine.

## 7. Canonical status contract

File: `/var/lib/semperfix/state/phoenix-status.json`. Writer:
`phoenix-status-write.sh` (v2.2). Freshness limit: 300 seconds.

```json
{
  "timestamp": "...",
  "supervisor_cycle": "...",
  "worker": "status",
  "node_role": "SECONDARY-PASSIVE",
  "node": { "role": "SECONDARY-PASSIVE" },
  "meta": {
    "version": "2.2",
    "supervisor_cycle": "...",
    "freshness_valid": "true",
    "schema_valid": "true",
    "cycle_valid": "true",
    "worker_execution_valid": "true",
    "worker_failures": "0"
  },
  "heartbeat": { "status": "pass" },
  "handshake": { "status": "pass" },
  "verify": { "status": "pass" },
  "activate": { "status": "pass" },
  "quic": { "reachable": "true", "latency_ms": "...", "status": "pass" },
  "supervisor": {
    "handshake_status": "pass",
    "verify_status": "pass",
    "activate_status": "pass",
    "worker_execution_valid": "true",
    "worker_failures": "0"
  },
  "mesh": { "status": "pass" }
}
```

When schema or cycle is invalid, the writer sets observation fields to
`unknown`. Flags are strings (for example `"true"`), not booleans.

## 8. Telemetry files and flow

State directory on each WSL node: `/var/lib/semperfix/state/`.
See [SERVICE-INVENTORY.md](SERVICE-INVENTORY.md) for the full producer and
consumer table.

```text
Node-local workers -> JSON files in /var/lib/semperfix/state/
        |
        v
phoenix-supervisor.sh -> phoenix-supervisor.json
        |
        v
phoenix-status-write.sh -> phoenix-status.json (canonical)
        |
        v
SECONDARY: state-export-windows.sh -> /mnt/c/semperfix/secondary/
        |                          + phoenix-export-manifest.json (schema 2.2)
        v
Syncthing transport
        |
        v
MASTERZERO: state-mirror-secondary.sh -> /var/lib/semperfix/state/secondary/
        (checks manifest schema, role, SHA-256, cycle, anti-rollback)
```

Observed failure mode: one export cycle rejected a source file that changed
during preparation. This is a known race, not proven fixed. Keep it in mind
when reading export logs.

Important: the telemetry export manifest (`phoenix-export-manifest.json`) is a
different contract from the distribution-package manifest (`manifest.json`).

## 9. State export and mirror contract

`state-export-windows.sh` (SECONDARY-ACTIVE / SECONDARY-PASSIVE):

- Source: `/var/lib/semperfix/state/`
- Destination: `/mnt/c/semperfix/secondary/`
- Log: `/opt/semperfix/logs/export-state.log`
- Manifest: `phoenix-export-manifest.json` (schema version 2.2, cycle ID,
  file inventory, SHA-256 hashes)
- Required files: `phoenix-heartbeat.json`, `mesh-status.json`,
  `mesh-activate.json`, `mesh-verify.json`, `mesh-handshake.json`,
  `quic-client-status.json`, `phoenix-supervisor.json`, `phoenix-status.json`
- Optional files: `phoenix-failover.json`, `phoenix-promote.json`,
  `windows-heartbeat.json`
- Does not delete optional files automatically.

`state-mirror-secondary.sh` (MASTERZERO receiver):

- Source: `/mnt/c/semperfix/secondary/`
- Destination: `/var/lib/semperfix/state/secondary/`
- Checks manifest schema and role, SHA-256 hashes, required files, supervisor
  cycle, and anti-rollback.

## 10. QUIC

| Component | File | Role in code |
| --- | --- | --- |
| QUIC client | `phoenix-quic-client.sh` | Runs in supervisor for all roles except OFFSITE. Writes `quic-client-status.json` (`quic_reachable`, `latency_ms`, `quic_status`). Uses `phoenix-quic-probe.py` to probe `${PEER_IP}:${PHOENIX_QUIC_PORT}`. |
| QUIC responder | `phoenix-quic-responder.sh` + `phoenix-quic-handler.sh` | Listens with `socat` on `${PHOENIX_QUIC_PORT}`. Handler logs the payload and sends `ack`. Unit `semperfix-quic-responder.service` is described as "Passive Node". |

The presence of a QUIC status file does not prove a healthy connection or an
active responder. Verify the status fields and responder logs. Exact ownership
and retry behavior need a live check.

## 11. Syncthing transport

Three shared folders:

| Folder | MASTERZERO | SECONDARY / OFFSITE |
| --- | --- | --- |
| MasterZero | Send Only | Receive Only |
| ConfigBackup | Send Only | Receive Only |
| Assets | Send & Receive | Send & Receive |

- Verified: one-way publication and deletion in MasterZero and ConfigBackup,
  two-way sync in Assets, matching SHA-256 hashes between MASTERZERO and
  SECONDARY.
- OFFSITE transport is not verified.
- The design follows the SemperFix Syncthing Package v0.1.3-alpha manual.

## 12. Distribution Contract v2.2

MASTERZERO publishes immutable releases. Syncthing transports them. Receiving
nodes verify them. Receiving nodes do not apply config automatically.

```text
C:\semperfix\MasterZero\
├── channels\
│   └── stable.json
└── releases\
    └── phoenix-shared\
        └── 000001\
            ├── manifest.json
            ├── templates\
            │   ├── mesh-policy.json
            │   └── distribution-policy.json
            └── docs\
                └── README.md
```

| Validator test | Result |
| --- | --- |
| Valid baseline package | Passed |
| Missing payload rejection | Passed |
| Size-changing corruption rejection | Passed |
| Same-size SHA-256 corruption rejection | Passed |

Generation 000001 was verified on SECONDARY. The package is unsigned. Hash
checks prove consistency with the received manifest, not publisher identity.

## 13. Dashboard

Files: `wsl/dashboard/server.py`, `wsl/dashboard/templates/index.html`.
Unit: `semperfix-dashboard.service` (port 8383).

- `/` serves `index.html`.
- `/cluster` returns local state (`/var/lib/semperfix/state`) for MASTERZERO
  and imported secondary state (`.../state/secondary`) for SECONDARY.
- `/logs` returns `{"status": "not_implemented"}`. The template fetches it
  and shows the JSON.
- Reads canonical status, heartbeat, supervisor, handshake, verify, activate,
  failover/recover or promote, windows heartbeat, quic and mesh files.
- The role comes from `.node.role` in `phoenix-status.json`.
- `server.py` runs Flask with `debug=True` in `__main__`. Do not expose it
  outside the lab.
- Status: implemented, not production-verified. Do not describe planned
  views as done.

## 14. Windows layer

Scripts in `windows/tools/`:

- `windows-heartbeat.ps1`: writes `C:\SemperFix\state\windows-heartbeat.json`
  (Syncthing process and API, QUIC UDP 22000 endpoint, IPs, firewall, peer
  info). Publishes atomically with temp file, validation and replace.
- `windows-supervisor.ps1`: reads Windows heartbeat, WSL heartbeat and
  `phoenix.json` through WSL, then writes
  `C:\SemperFix\state\windows-supervisor.json`.
- `network-normalizer.ps1`: sets adapters to Private and adds firewall rules
  for Syncthing TCP/UDP 22000, Phoenix QUIC UDP 22001, dashboard TCP 8383.
- `sfx-NAT-provisioner.ps1`: network provisioning helper.
- `Publisher/`: distribution package builder and negative-case tests.

Scheduled tasks in `windows/Scheduled-Tasks/`:

| Task | Interval | Command |
| --- | --- | --- |
| \SemperFix\Network Normalizer | 30 min | `pwsh.exe -File "C:\semperfix\tools\network-normalizer.ps1"` |
| \SemperFix\Windows Heartbeat | 1 min | `pwsh.exe -File "C:\semperfix\tools\windows-heartbeat.ps1"` |
| \SemperFix\Windows Phoenix Supervisor | 1 min | `pwsh.exe -File "C:\semperfix\tools\windows-supervisor.ps1"` |

`restore-semperfix-tasks.ps1` lists four older task XML names that are not in
the repo. Check the live host before running it.

Windows reports host health. It does not decide failover or run mesh logic.

## 15. Outstanding work

- **Verified:** MASTERZERO to SECONDARY Syncthing transport. Distribution
  package generation 000001 integrity on the receiver.
- **In progress:** OFFSITE VM provisioning, Ubuntu install, network setup.
- **Pending:** OFFSITE package verification, signed manifests, persistent
  acceptance state.
- **Needs investigation:** NVMe I/O saturation, memory pressure, concurrent
  supervisor and exporter activity, paging.
- **Not production-verified:** automatic publisher handover, witness fencing,
  complete self-healing failover.
- **Open design questions:** what triggers promotion on SECONDARY-PASSIVE,
  and what causes failback from SECONDARY-ACTIVE to SECONDARY-PASSIVE.
- **Missing evidence:** exact active systemd inventory and enabled state from
  the live VMs. See [SERVICE-INVENTORY.md](SERVICE-INVENTORY.md).

## 16. Documentation rules

1. Ground new text in the repo code or in a named test result. Otherwise mark
   it as planned or unverified.
2. Do not mix retired designs (v2.0/v2.1, `wsl-` script names, PowerShell
   watchdog/dry-run tools) with current v2.2 behavior.
3. Mark each component with one evidence label from section 1.
4. Keep old docs in `docs/archive/legacy/`. Do not revive retired scripts.
