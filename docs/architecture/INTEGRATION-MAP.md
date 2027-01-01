# SemperFix-Hybrid — Integration Map

| Field | Value |
| --- | --- |
| Project | SemperFix-Hybrid |
| Version | v2.2 (repo v2.2.0, Windows v2.2.1, WSL v2.9.2) |
| Type | Integration map |
| Updated | 2027-01-01 |
| Author | Bruce Bergdahl |

This map lists the files and paths that exist in the repo. For the detailed
behavior and evidence labels, see [ARCHITECTURE.md](ARCHITECTURE.md) and
[SERVICE-INVENTORY.md](SERVICE-INVENTORY.md).

## 1. Three-layer model

```text
+------------------------+     +-------------------------+     +-------------------------+
| Windows host           |     | WSL2 (Ubuntu)           |     | Syncthing / mesh        |
| GUI, PowerShell, tasks |<--->| Scripts, telemetry,     |<--->| File transport between  |
| Host health reporting  |     | supervisor, dashboard   |     | nodes                   |
+------------------------+     +-------------------------+     +-------------------------+
```

- Windows reports host health. It does not decide failover.
- WSL owns role logic, telemetry and state generation.
- Syncthing moves files between nodes.
- MASTERZERO publishes shared distribution resources. All nodes keep local
  authority over their own state.

## 2. Windows files (`windows/`)

| File | Purpose |
| --- | --- |
| `tools/windows-heartbeat.ps1` | Writes `windows-heartbeat.json` to `C:\SemperFix\state\`. |
| `tools/windows-supervisor.ps1` | Combines Windows and WSL health into `windows-supervisor.json`. |
| `tools/network-normalizer.ps1` | Sets adapters to Private, adds firewall rules (TCP/UDP 22000, UDP 22001, TCP 8383). |
| `tools/sfx-NAT-provisioner.ps1` | Network provisioning helper. |
| `tools/Publisher/New-PhoenixDistributionPackage.ps1` | Builds the distribution package. |
| `tools/Publisher/Test-PhoenixDistributionPackage.ps1` | Positive package tests. |
| `tools/Publisher/Test-PhoenixDistributionNegativeCases.ps1` | Negative package tests. |
| `Scheduled-Tasks/*.xml` | Task definitions for normalizer, heartbeat and Windows supervisor. |
| `Scheduled-Tasks/restore-semperfix-tasks.ps1` | Restores task XML files. It names four older files not in the repo. |
| `tools/backup/` | Old Windows heartbeat backup. Not deployed. |
| `tools/mesh-phoenix-prev2.zip` | Old v2 archive. Not deployed. |

Windows runtime paths: `C:\SemperFix\state\`, `C:\SemperFix\logs\`,
`C:\semperfix\tools\`, `C:\semperfix\MasterZero\` (distribution root),
`C:\semperfix\secondary\` (telemetry export staging).

## 3. WSL files (`wsl/`)

| Path | Purpose |
| --- | --- |
| `scripts/phoenix-*.sh` | Core, supervisor, status writer, heartbeat, decision engines, QUIC. |
| `scripts/mesh-*.sh` | Handshake, verify, activate, status. |
| `scripts/state-export-windows.sh` | Export telemetry to Windows staging with a manifest. |
| `scripts/state-mirror-secondary.sh` | Import and verify exported telemetry on MASTERZERO. |
| `scripts/phoenix-role-switch.sh` | Change node role and control units. |
| `scripts/linux-normalizer.sh` | WSL network normalization. |
| `scripts/cluster-view.sh` | Builds a cluster summary JSON. |
| `scripts/tools/` | Validators, tests, deployment and permission tools. |
| `scripts/inactive/` | Old and backup scripts. Do not deploy. |
| `units/*.service`, `units/*.timer` | systemd units in the repo. |
| `dashboard/server.py` | Flask dashboard on port 8383 (`/`, `/cluster`, `/logs`). |
| `dashboard/templates/index.html` | Dashboard page. |
| `opt/semperfix/config/` | Config location. `phoenix.json` is not committed. |

WSL runtime paths: `/opt/semperfix/scripts/`, `/opt/semperfix/config/`,
`/opt/semperfix/logs/`, `/var/lib/semperfix/state/`,
`/var/lib/semperfix/state/secondary/`, `/mnt/c/semperfix/state/`,
`/mnt/c/semperfix/secondary/`.

## 4. Syncthing folders

| Folder | MASTERZERO | SECONDARY / OFFSITE | Verified |
| --- | --- | --- | --- |
| MasterZero | Send Only | Receive Only | MASTERZERO to SECONDARY: yes |
| ConfigBackup | Send Only | Receive Only | MASTERZERO to SECONDARY: yes |
| Assets | Send & Receive | Send & Receive | MASTERZERO to SECONDARY: yes |
| OFFSITE | - | - | Pending |

## 5. Data flow

```text
WSL workers
  -> /var/lib/semperfix/state/*.json
  -> phoenix-supervisor.sh -> phoenix-supervisor.json
  -> phoenix-status-write.sh -> phoenix-status.json (canonical)
  -> state-export-windows.sh -> /mnt/c/semperfix/secondary/ + phoenix-export-manifest.json
  -> Syncthing
  -> state-mirror-secondary.sh -> /var/lib/semperfix/state/secondary/

Windows host
  -> windows-heartbeat.ps1 -> C:\SemperFix\state\windows-heartbeat.json
  -> windows-supervisor.ps1 -> windows-supervisor.json
  -> snapshot into export (windows-heartbeat.json)
```

## 6. Distribution package flow

```text
MASTERZERO publisher
  -> C:\semperfix\MasterZero\channels\stable.json
  -> C:\semperfix\MasterZero\releases\phoenix-shared\<generation>\manifest.json
     + templates\ + docs\
  -> Syncthing (MasterZero folder)
  -> receiver verifies manifest and SHA-256. No automatic apply.
```

Generation 000001 was verified on SECONDARY. The package is unsigned.

## 7. Conventions

1. One canonical home per file. See `docs/file-placement-matrix.md`.
2. Secrets stay out of the repo. `phoenix.json` is ignored.
3. Scripts stay the same on each node except for config.
4. `node.role` is the machine-specific role field.
5. Telemetry export manifest and distribution package manifest are separate
   contracts. Keep them separate.
6. Old v2.0/v2.1 docs are in `docs/archive/legacy/`. Do not mix them with
   current behavior.
