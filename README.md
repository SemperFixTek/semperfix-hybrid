# SemperFix Phoenix

Phoenix is the SemperFix failover, mesh and telemetry automation suite. It
runs across Windows hosts and WSL2 (Ubuntu) nodes. WSL owns the cluster
logic and telemetry. Windows reports host health.

> Current state as of December 2026. This is a working baseline, not a
> production audit. See [docs/architecture/ARCHITECTURE.md](docs/architecture/ARCHITECTURE.md)
> for the evidence labels used in the docs.

## Layer versions

| Layer | Version | File |
| --- | --- | --- |
| Repo | v2.2.0 | `VERSION-repo` |
| Windows | v2.2.1 | `VERSION-Windows` |
| WSL | v2.9.2 | `VERSION-wsl` |

The versions are tracked per layer. They do not have to match.

## Current state

| Area | Status |
| --- | --- |
| MASTERZERO to SECONDARY Syncthing transport | Verified. One-way MasterZero and ConfigBackup, two-way Assets. |
| Distribution package generation 000001 | Verified on SECONDARY. Hash checks pass. Package is unsigned. |
| Automatic promotion (SECONDARY-PASSIVE to SECONDARY-ACTIVE) | Implemented in code, but disabled on purpose in the supervisor cycle. |
| Failback (SECONDARY-ACTIVE to SECONDARY-PASSIVE when MASTERZERO returns) | Planned. No trigger code exists. |
| Automatic failover | Not demonstrated. Role labels exist, safe fencing does not. |
| OFFSITE node | Provisioning in progress. Ubuntu install not confirmed. |
| Dashboard | Implemented. `/logs` is a stub. Not production-verified. |

## Repository map

```text
windows/                  Windows host scripts, scheduled tasks, publisher tools
  tools/                  windows-supervisor.ps1, windows-heartbeat.ps1,
                          network-normalizer.ps1, sfx-NAT-provisioner.ps1
  Scheduled-Tasks/        Task XML files and restore script
wsl/                      WSL side
  scripts/                Core Phoenix, mesh, QUIC, state export and role switch scripts
  scripts/tools/          Diagnostics, validators, integration tests
  scripts/inactive/       Old and backup scripts. Do not deploy.
  units/                  systemd unit and timer files
  dashboard/              Flask dashboard (port 8383)
  state/                  Sample/state directory (runtime state lives in /var/lib/semperfix/state)
  opt/semperfix/config/   Deployment config location (phoenix.json not committed)
docs/                     Current architecture and operations docs
docs/archive/legacy/      Old v2.0 and v2.1 design docs. Historical only.
```

## Documentation

| Document | Purpose |
| --- | --- |
| [docs/architecture/ARCHITECTURE.md](docs/architecture/ARCHITECTURE.md) | Current-state technical architecture (v2.2 handoff plus code review). |
| [docs/architecture/SERVICE-INVENTORY.md](docs/architecture/SERVICE-INVENTORY.md) | systemd units, Windows tasks, scripts, JSON producers and consumers. |
| [docs/architecture/INTEGRATION-MAP.md](docs/architecture/INTEGRATION-MAP.md) | How the layers, transport and files fit together. |
| [docs/HYBRID-DEV-ENVIRONMENT.md](docs/HYBRID-DEV-ENVIRONMENT.md) | Windows, WSL and Vault layer rules. |
| [docs/file-placement-matrix.md](docs/file-placement-matrix.md) | Where each kind of file belongs. |
| [docs/archive/legacy/](docs/archive/legacy/) | Retired v2.0/v2.1 docs. Do not treat as current. |

## Rules

1. Secrets stay out of the repo. `/opt/semperfix/config/phoenix.json` holds
   `syncthing.api_key` and is ignored by `.gitignore`.
2. Each file lives in one canonical layer. See `docs/file-placement-matrix.md`.
3. Do not document planned behavior as implemented. Use the evidence labels.
4. Old docs in `docs/archive/legacy/` describe retired scripts. Do not
   revive retired scripts from them.
