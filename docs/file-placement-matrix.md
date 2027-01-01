# File Placement Matrix

This matrix is the authority for where each file type belongs. It matches
[docs/HYBRID-DEV-ENVIRONMENT.md](HYBRID-DEV-ENVIRONMENT.md).

| File type | Canonical home | Git tracked | Notes |
| --- | --- | --- | --- |
| Source code (`.sh`, `.py`, `.ps1`) | Git repo | Yes | Deploy from repo to WSL/Windows. |
| systemd units and timers | Git repo (`wsl/units/`) | Yes | Install to `/etc/systemd/system/`. |
| Scheduled task XML | Git repo (`windows/Scheduled-Tasks/`) | Yes | Import on the Windows host. |
| Config templates (`.example`, `.json` templates) | Git repo | Yes | No real secrets. |
| Node config `phoenix.json` | WSL local (`/opt/semperfix/config/`) | No | Contains `syncthing.api_key`. Ignored by `.gitignore`. |
| Runtime state JSON | WSL local (`/var/lib/semperfix/state/`) | No | Generated. |
| Exported state and telemetry manifest | Windows local (`C:\semperfix\secondary\`) | No | Generated and synced by Syncthing. |
| Distribution packages | Windows local (`C:\semperfix\MasterZero\`) | No | Published by MASTERZERO, moved by Syncthing. |
| Logs | WSL local (`/opt/semperfix/logs/`) and Windows local (`C:\SemperFix\logs\`) | No | Ignored by `*.log`. |
| SSH keys, `.env`, tokens | WSL local (`~/.ssh/`, `~/.env*`) | No | Never commit. |
| Personal notes and drafts | Obsidian Vault | No | Vault only. |
| Committed docs (architecture, runbooks) | Git repo (`docs/`) | Yes | Graduate from Vault after review. |
| Old design docs | Git repo (`docs/archive/legacy/`) | Yes | Historical reference only. |
| Backups and archives | Windows local or Vault | No | Keep out of repo. |

## Rules

1. If a file contains a secret, it does not go in the repo.
2. If it is generated at runtime, it does not go in the repo.
3. If it must be shared or versioned, it goes in the repo.
4. When you add a new file type, update this matrix in the same change.
