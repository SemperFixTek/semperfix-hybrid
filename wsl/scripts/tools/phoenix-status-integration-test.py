
#!/usr/bin/env python3
"""
Phoenix v2.2 - Isolated Status Writer Integration Test

Tests a candidate Status writer using mocked Phoenix core,
synthetic worker JSON, and temporary state directories.

Does not modify production Phoenix files.
"""

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

WORKERS = {
    "phoenix-heartbeat.json": ("heartbeat", "heartbeat_status"),
    "mesh-handshake.json": ("handshake", "handshake_status"),
    "mesh-verify.json": ("verify", "verify_status"),
    "mesh-activate.json": ("activate", "activate_status"),
    "quic-client-status.json": ("quic_client", "quic_status"),
    "mesh-status.json": ("status", "overall_status"),
}

CYCLE = "1797971024"


def write_file(path, content):
    path.write_text(content, encoding="utf-8")
    path.chmod(0o700)


def create_fixture(state, scenario):
    for filename, (worker, status_key) in WORKERS.items():
        cycle = CYCLE

        if scenario == "stale_cycle" and filename == "mesh-handshake.json":
            cycle = "1797970000"

        data = {
            "worker": worker,
            "supervisor_cycle": cycle,
            "timestamp": "2026-12-22T12:23:44-08:00",
            status_key: "pass",
        }

        if filename == "quic-client-status.json":
            data["quic_reachable"] = "true"
            data["latency_ms"] = "37"

        path = state / filename

        if scenario == "malformed_json" and filename == "mesh-verify.json":
            path.write_text('{"broken":\n', encoding="utf-8")
        else:
            path.write_text(json.dumps(data), encoding="utf-8")

    failed = scenario == "worker_failure"

    supervisor = {
        "worker": "supervisor",
        "supervisor_cycle": CYCLE,
        "timestamp": "2026-12-22T12:23:46-08:00",
        "worker_execution_valid": "false" if failed else "true",
        "worker_failures": "1" if failed else "0",
        "handshake_status": "unknown" if failed else "pass",
        "verify_status": "pass",
        "activate_status": "pass",
    }

    (state / "phoenix-supervisor.json").write_text(
        json.dumps(supervisor), encoding="utf-8"
    )


def create_mock_core(scripts, state, logs):
    core = f'''#!/usr/bin/env bash
STATE_DIR="{state}"
LOG_DIR="{logs}"
NODE_ROLE="SECONDARY-PASSIVE"
JSON_PERMS_SCRIPT="{scripts}/json-perms.sh"
SUPERVISOR_CYCLE="{CYCLE}"
export STATE_DIR LOG_DIR NODE_ROLE SUPERVISOR_CYCLE JSON_PERMS_SCRIPT

phoenix_init() {{ :; }}

phoenix_log_file() {{
    printf '[%s] %s\\n' "$1" "$2" >> "$LOG_DIR/phoenix-status.log"
}}
'''

    write_file(scripts / "phoenix-core.sh", core)

    write_file(
        scripts / "json-perms.sh",
        "#!/usr/bin/env bash\nchmod 664 \"$1\"\n"
    )


def prepare_candidate(source, scripts):
    original = source.read_text(encoding="utf-8")

    old = 'SCRIPT_DIR="/opt/semperfix/scripts"'
    new = f'SCRIPT_DIR="{scripts}"'

    if original.count(old) != 1:
        raise RuntimeError(
            "Candidate does not contain the expected SCRIPT_DIR assignment"
        )

    modified = original.replace(old, new)

    # The replacement must not retain production references.
    forbidden = (
        "/opt/semperfix/",
        "/var/lib/semperfix/",
        "/run/lock/",
    )

    for path in forbidden:
        if path in modified:
            raise RuntimeError(
                f"Unredirected production path: {path}"
            )

    if "validate_worker" not in modified:
        raise RuntimeError("Candidate lacks worker validation")

    if "publish_status" not in modified:
        raise RuntimeError("Candidate lacks Status publication")

    candidate = scripts / "phoenix-status-write.sh"
    write_file(candidate, modified)

    check = subprocess.run(
        ["bash", "-n", str(candidate)],
        capture_output=True,
        text=True,
    )

    if check.returncode != 0:
        raise RuntimeError(
            f"Candidate syntax invalid: {check.stderr}"
        )

    return candidate


def run_scenario(source, scenario):
    with tempfile.TemporaryDirectory(
        prefix="phoenix-status-isolated-"
    ) as temp:

        root = Path(temp)
        scripts = root / "scripts"
        state = root / "state"
        logs = root / "logs"

        for directory in (scripts, state, logs):
            directory.mkdir()

        create_mock_core(scripts, state, logs)
        create_fixture(state, scenario)

        candidate = prepare_candidate(source, scripts)

        result = subprocess.run(
            ["bash", str(candidate)],
            capture_output=True,
            text=True,
            timeout=20,
            env={
                **os.environ,
                "SUPERVISOR_CYCLE": CYCLE,
            },
        )

        status_path = state / "phoenix-status.json"

        checks = {}

        checks["writer_exit"] = result.returncode == 0
        checks["status_published"] = status_path.is_file()

        status = {}

        if status_path.is_file():
            try:
                status = json.loads(
                    status_path.read_text(encoding="utf-8")
                )
                checks["valid_json"] = isinstance(status, dict)
            except json.JSONDecodeError:
                checks["valid_json"] = False
        else:
            checks["valid_json"] = False

        meta = status.get("meta", {})

        healthy = scenario == "healthy"

        checks["cycle_valid"] = (
            meta.get("cycle_valid")
            == ("true" if healthy else "false")
        )

        checks["execution_valid"] = (
            meta.get("worker_execution_valid")
            == ("false" if scenario == "worker_failure" else "true")
        )

        if healthy:
            checks["schema_valid"] = meta.get("schema_valid") == "true"
            checks["handshake"] = (
                status.get("handshake", {}).get("status") == "pass"
            )
        else:
            checks["observations_suppressed"] = (
                status.get("handshake", {}).get("status") == "unknown"
            )

        print(f"\nSCENARIO: {scenario}")
        print(f"Writer exit: {result.returncode}")

        for name, passed in checks.items():
            print(f"{'PASS' if passed else 'FAIL'} {name}")

        if not all(checks.values()):
            print("\nWriter stdout:")
            print(result.stdout)
            print("Writer stderr:")
            print(result.stderr)
            print("Published meta:")
            print(json.dumps(meta, indent=2))

        return all(checks.values())


def main():
    parser = argparse.ArgumentParser()

    parser.add_argument(
        "--candidate",
        required=True,
        help="Path to corrected replacement Status writer",
    )

    args = parser.parse_args()
    source = Path(args.candidate)

    if not source.is_file():
        raise RuntimeError(f"Candidate not found: {source}")

    scenarios = [
        "healthy",
        "worker_failure",
        "stale_cycle",
        "malformed_json",
    ]

    results = [
        run_scenario(source, scenario)
        for scenario in scenarios
    ]

    if all(results):
        print("\nALL ISOLATED STATUS TESTS PASSED")
        return 0

    print("\nSTATUS INTEGRATION TEST FAILED")
    return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        print(f"SAFE ABORT: {exc}", file=sys.stderr)
        sys.exit(2)