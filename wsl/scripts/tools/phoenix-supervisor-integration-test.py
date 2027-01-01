#!/usr/bin/env python3
"""Isolated Phoenix Supervisor integration test. No production commands executed."""
import argparse
import pathlib
import re
import subprocess
import tempfile
import sys

WORKERS = {
 'phoenix-heartbeat.sh': ('phoenix-heartbeat.json','heartbeat_status'),
 'mesh-handshake.sh': ('mesh-handshake.json','handshake_status'),
 'mesh-verify.sh': ('mesh-verify.json','verify_status'),
 'mesh-activate.sh': ('mesh-activate.json','activate_status'),
 'phoenix-quic-client.sh': ('quic-client-status.json','quic_status'),
 'mesh-status.sh': ('mesh-status.json','overall_status'),
}

def write(path, content):
    path.write_text(content)
    path.chmod(0o700)

def run_case(original, label, failed):
    with tempfile.TemporaryDirectory(prefix='phoenix-supervisor-isolated-') as td:
        root = pathlib.Path(td)
        scripts = root/'scripts'; state = root/'state'; logs = root/'logs'; locks = root/'locks'
        for d in (scripts,state,logs,locks): d.mkdir()
        # Require exact, reviewed source structure before transforming.
        source = original
        changes = [
            ('SCRIPT_DIR="/opt/semperfix/scripts"', f'SCRIPT_DIR="{scripts}"'),
            ('source "${SCRIPT_DIR}/phoenix-core.sh"', f'source "{scripts}/phoenix-core.sh"'),
            ('source "${SCRIPT_DIR}/phoenix-json.sh"', f'source "{scripts}/phoenix-json.sh"'),
            ('LOCKFILE="/run/lock/phoenix-supervisor.lock"', f'LOCKFILE="{locks}/phoenix-supervisor.lock"'),
        ]
        for old,new in changes:
            if source.count(old)!=1:
                raise RuntimeError(f'Unsafe source layout: expected exactly one {old!r}, found {source.count(old)}')
            source=source.replace(old,new)
        # Prevent accidental references to production filesystem in transformed source.
        for forbidden in ('/opt/semperfix/', '/var/lib/semperfix/', '/run/lock/'):
            if forbidden in source:
                raise RuntimeError(f'Unredirected production path in Supervisor: {forbidden}')
        write(scripts/'phoenix-supervisor.sh', source)
        write(scripts/'phoenix-core.sh', f'''#!/usr/bin/env bash
STATE_DIR="{state}"
LOG_DIR="{logs}"
NODE_ROLE="SECONDARY-PASSIVE"
JSON_PERMS_SCRIPT="{scripts}/json-perms.sh"
phoenix_init() {{ :; }}
phoenix_log_file() {{ printf '[%s] %s\\n' "$1" "$2" >> "$LOG_DIR/phoenix-supervisor.log"; }}
phoenix_write_metadata() {{ json_set "$1" supervisor_cycle "$SUPERVISOR_CYCLE"; }}
''')
        write(scripts/'phoenix-json.sh', '''#!/usr/bin/env bash
json_init() { printf '{}\\n' > "$1"; }
json_set() { local tmp; tmp=$(mktemp "${1}.XXXX"); jq --arg k "$2" --arg v "$3" '.[$k]=$v' "$1" > "$tmp" && mv "$tmp" "$1"; }
json_finalize() { jq -e . "$1" >/dev/null; }
''')
        write(scripts/'json-perms.sh', '#!/usr/bin/env bash\nexit 0\n')
        for name,(filename,key) in WORKERS.items():
            if name == failed:
                body='exit 42'
            else:
                body=f'''jq -n --arg c "$SUPERVISOR_CYCLE" '{{supervisor_cycle:$c,{key}:"pass"}}' > "{state}/{filename}"'''
            write(scripts/name, '#!/usr/bin/env bash\nset -eu\n'+body+'\n')
        write(scripts/'phoenix-status-write.sh', f'''#!/usr/bin/env bash
printf 'called\\n' >> "{root}/status-called"
jq -n --arg c "$SUPERVISOR_CYCLE" '{{meta:{{schema_valid:"true",cycle_valid:"true",freshness_valid:"true",supervisor_cycle:$c}}}}' > "{state}/phoenix-status.json"
''')
        for name in ('state-export-windows.sh','state-mirror-secondary.sh','phoenix-promote.sh','phoenix-failover.sh','phoenix-descalate.sh','phoenix-recover.sh'):
            write(scripts/name, f'#!/usr/bin/env bash\nprintf "%s\\n" "{name}" >> "{root}/side-effects"\nexit 0\n')
        syntax=subprocess.run(['bash','-n',str(scripts/'phoenix-supervisor.sh')],capture_output=True,text=True)
        if syntax.returncode: raise RuntimeError('Syntax failed: '+syntax.stderr)
        p=subprocess.run(['bash',str(scripts/'phoenix-supervisor.sh')],capture_output=True,text=True,timeout=20)
        import json
        sup=json.loads((state/'phoenix-supervisor.json').read_text())
        side=(root/'side-effects').read_text().splitlines() if (root/'side-effects').exists() else []
        status_called=(root/'status-called').exists()
        expected_failure=failed is not None
        checks={
          'exit_status': (p.returncode != 0) if expected_failure else (p.returncode == 0),
          'worker_failures': sup.get('worker_failures') == ('1' if expected_failure else '0'),
          'worker_execution_valid': sup.get('worker_execution_valid') == ('false' if expected_failure else 'true'),
          'status_writer_called': status_called,
          'transport_and_no_promote': not side if expected_failure else ('state-export-windows.sh' in side and 'phoenix-promote.sh' not in side),
        }
        print(f'\n{label}: Supervisor exit={p.returncode}, side-effects={side}')
        for key,ok in checks.items(): print(('PASS' if ok else 'FAIL')+' '+key)
        if not all(checks.values()):
            print('Supervisor log:\n'+(logs/'phoenix-supervisor.log').read_text())
            print('stderr:\n'+p.stderr)
        return all(checks.values())

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--supervisor',default='/opt/semperfix/scripts/phoenix-supervisor.sh')
    args=parser.parse_args()
    path=pathlib.Path(args.supervisor)
    source=path.read_text()
    if not all(s in source for s in ('run_validated_worker','WORKER_FAILURES','publish_supervisor_state','validate_status_publication')):
        raise RuntimeError('Installed Supervisor does not match validated-runner architecture; refusing test')
    results=[run_case(source,'HEALTHY CONTROL',None),run_case(source,'FAILED HANDSHAKE','mesh-handshake.sh')]
    print('\n'+('ALL ISOLATED INTEGRATION TESTS PASSED' if all(results) else 'INTEGRATION TEST FAILURE'))
    return 0 if all(results) else 1
if __name__=='__main__':
    try: sys.exit(main())
    except Exception as exc:
        print(f'SAFE ABORT: {exc}',file=sys.stderr)
        sys.exit(2)
