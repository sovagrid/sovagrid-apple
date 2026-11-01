#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
# Copyright (C) 2026 Jigokuraku01
# Additional author attribution terms: see ATTRIBUTION.md.
"""Execute compiled Apple/Android capability guards using local command and os-release fixtures.

Filesystem paths and UID/kernel/Python/systemd executables are redirected into a
private temporary directory. No remote host, package install, systemd or Docker
operation runs. Export the native commands before invoking this check.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile


def tokens(script):
    lexer = shlex.shlex(script, posix=True, punctuation_chars=True)
    lexer.whitespace_split = True
    return list(lexer)


def job_script(command):
    outer = tokens(command)
    assert outer[:4] == ['set', '--', '/bin/sh', '-c']
    inner = tokens(outer[4])
    index = inner.index('/bin/bash', inner.index('systemd-run'))
    assert inner[index + 1] == '-c'
    return inner[index + 2]


def probe_script(command):
    parts = tokens(command)
    index = parts.index('/bin/sh')
    assert parts[index + 1] == '-c'
    return parts[index + 2]


def fixture_script(script, root):
    # No namespace/identity guard is dropped: the probe checks the empty fixture.
    for prefix in ('/opt/', '/etc/', '/var/lib/', '/run/', '/usr/local/lib/'):
        script = script.replace(prefix, str(root) + prefix)
    return script.replace('/usr/bin/id', str(root / 'id')).replace('/usr/bin/sudo', str(root / 'sudo')).replace('/usr/bin/python3', str(root / 'bin/python3'))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--commands-dir', type=Path, action='append', required=True)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    defaults = {'TEST_KERNEL': 'Linux', 'TEST_PYTHON': '3.10', 'TEST_SYSTEMD': '247',
                'TEST_MANAGER': 'running', 'TEST_MANAGER_DIRECTORY': '1'}
    cases = [(name, raw, {}, True) for name, raw in [
        ('ubuntu', 'ID=ubuntu\nVERSION_ID=24.04\n'),
        ('debian', 'ID=debian\nVERSION_ID=13\n'),
        ('arch-rolling', 'ID=arch\n'),
        ('derivative', 'ID=linuxmint\nID_LIKE=ubuntu\nVERSION_ID=22\n'),
        ('new-version', 'ID=ubuntu\nVERSION_ID=40.04\n'),
        ('missing-metadata', None), ('malformed-metadata', 'not a shell release file\n'),
    ]]
    cases += [
        ('degraded-manager', None, {'TEST_MANAGER': 'degraded'}, True),
        ('recent-runtime', None, {'TEST_PYTHON': '4.0', 'TEST_SYSTEMD': '257.5'}, True),
        ('wrong-kernel', None, {'TEST_KERNEL': 'Darwin'}, False),
        ('old-python', None, {'TEST_PYTHON': '3.9'}, False),
        ('unavailable-python', None, {'TEST_PYTHON': 'missing'}, False),
        ('old-manager', None, {'TEST_SYSTEMD': '246.9'}, False),
        ('unparseable-manager', None, {'TEST_SYSTEMD': 'unknown'}, False),
        ('unavailable-manager', None, {'TEST_MANAGER': 'offline'}, False),
        ('manager-starting', None, {'TEST_MANAGER': 'starting'}, False),
        ('manager-directory-missing', None, {'TEST_MANAGER_DIRECTORY': '0'}, False),
    ]
    report = {'protocol': 1, 'remote_connections': 0, 'installs': 0, 'clients': []}
    exports = []
    with tempfile.TemporaryDirectory(prefix='sovagrid-native-platform-') as temporary:
        root = Path(temporary)
        release = root / 'etc/os-release'
        release.parent.mkdir()
        identity = root / 'id'
        identity.write_text('#!/bin/sh\nprintf "0\\n"\n')
        identity.chmod(0o700)
        binary = root / 'bin'
        binary.mkdir()
        manager = root / 'run/systemd/system'
        manager.mkdir(parents=True)
        (binary / 'uname').write_text('#!/bin/sh\nprintf "%s\\n" "$TEST_KERNEL"\n')
        (binary / 'systemctl').write_text('#!/bin/sh\ncase "$1" in\n'
            'show) printf "%s\\n" "$TEST_SYSTEMD" ;;\n'
            'is-system-running) printf "%s\\n" "$TEST_MANAGER"; [ "$TEST_MANAGER" = running ] ;;\n'
            '*) exit 2 ;;\nesac\n')
        (binary / 'python3').write_text('#!' + sys.executable + '\n' +
            'import os,sys\n'
            'value=os.environ["TEST_PYTHON"]\n'
            'if value == "missing": raise SystemExit(127)\n'
            'code=sys.argv[sys.argv.index("-c")+1]\n'
            'sys.argv=sys.argv[sys.argv.index("-c")+1:]\n'
            'sys.version_info=tuple(map(int,value.split(".")))\n'
            'exec(compile(code,"<actual-native-python-check>","exec"))\n')
        for path in binary.iterdir():
            path.chmod(0o700)
        # Docker is deliberately absent; the read-only inventory remains inactive.
        environment = {**os.environ, **defaults, 'PATH': str(binary)}
        for directory in args.commands_dir:
            commands = {name: (directory / f'{name}.command').read_text()
                        for name in ('probe', 'start', 'status')}
            exports.append(commands)
            job = job_script(commands['start'])
            start = job.index('check_empty() {')
            end = job.index('\n}\n[[ ! -L /run/sovagrid-first-install.lock', start) + 2
            check = 'set -eu\nrefuse() { printf "REFUSED:%s\\n" "$1"; exit 30; }\n' + job[start:end] + '\ncheck_empty\nprintf "ALLOWED\\n"\n'
            probe = probe_script(commands['probe'])
            client = {'client': directory.name, 'cases': 0,
                      'probe_sha256': hashlib.sha256(commands['probe'].encode()).hexdigest()}
            for name, raw, capabilities, supported in cases:
                environment.update(defaults)
                environment.update(capabilities)
                if environment['TEST_MANAGER_DIRECTORY'] == '1':
                    manager.mkdir(exist_ok=True)
                else:
                    manager.rmdir()
                if raw is None:
                    release.unlink(missing_ok=True)
                else:
                    release.write_text(raw)
                for kind, shell, script in [('probe', '/bin/sh', probe), ('check_empty', '/bin/bash', check)]:
                    result = subprocess.run([shell, '-c', fixture_script(script, root)],
                                            capture_output=True, text=True, env=environment, timeout=5)
                    expected = ('SG_STATUS_V1:missing\n' if supported else 'SG_STATUS_V1:unsupported\n') if kind == 'probe' else ('ALLOWED\n' if supported else 'REFUSED:UBUNTU\n')
                    assert result.stdout == expected, (directory.name, name, kind, result.returncode, result.stdout, result.stderr)
                    assert result.returncode == (30 if kind == 'check_empty' and not supported else 0)
                    client['cases'] += 1
            environment.update(defaults)
            manager.mkdir(exist_ok=True)
            release.write_text('ID=arch\n')
            conflict = root / 'opt/sovagrid-src'
            conflict.parent.mkdir(exist_ok=True)
            conflict.symlink_to(root / 'absent-target')
            for shell, script, expected in [('/bin/sh', probe, 'SG_STATUS_V1:conflict\n'),
                                             ('/bin/bash', check, 'REFUSED:EXISTING\n')]:
                result = subprocess.run([shell, '-c', fixture_script(script, root)],
                                        capture_output=True, text=True, env=environment, timeout=5)
                assert result.stdout == expected, (directory.name, 'reserved-symlink', result.stdout, result.stderr)
                client['cases'] += 1
            conflict.unlink()
            identity.write_text('#!/bin/sh\nprintf "1\\n"\n')
            denied = root / 'sudo'
            denied.write_text('#!/bin/sh\nexit 1\n')
            denied.chmod(0o700)
            for shell, script, expected in [('/bin/sh', commands['probe'], 'SG_STATUS_V1:unknown\n'),
                                             ('/bin/bash', check, 'REFUSED:ROOT\n')]:
                result = subprocess.run([shell, '-c', fixture_script(script, root)],
                                        capture_output=True, text=True, env=environment, timeout=5)
                assert result.stdout == expected, (directory.name, 'authority-denied', result.stdout, result.stderr)
                client['cases'] += 1
            identity.write_text('#!/bin/sh\nprintf "0\\n"\n')
            report['clients'].append(client)
    assert all(value == exports[0] for value in exports), 'Compiled native command strings diverged'
    report['compiled_commands_identical'] = True
    report['pass'] = True
    encoded = json.dumps(report, indent=2) + '\n'
    if args.report:
        args.report.write_text(encoded)
    print(encoded, end='')


if __name__ == '__main__':
    main()
