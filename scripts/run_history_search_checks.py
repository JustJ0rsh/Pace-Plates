#!/usr/bin/env python3
"""Run the workout history search checks on macOS or, with --ios, on every installed iOS runtime.

SwiftData accepts different queries on macOS and on each iOS version, so a change
to those queries needs --ios. It uses temporary simulators that are never booted.
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MINIMUM_IOS = (26, 0)
parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
parser.add_argument('--ios', action='store_true', help='check every installed iOS runtime from 26.0')
parser.add_argument('--output', type=Path)
args = parser.parse_args()
out = (args.output or Path(tempfile.mkdtemp(prefix='history-search-'))).resolve()
out.mkdir(parents=True, exist_ok=True)
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')

view = (ROOT / 'WorkingOut/Features/Workouts/WorkoutLogView.swift').read_text()
for trigger in ['.onAppear(perform: refreshActiveHistorySearch)',
                'publisher(for: ModelContext.didSave).receive(on: RunLoop.main)) { _ in refreshActiveHistorySearch() }',
                'publisher(for: .NSPersistentStoreRemoteChange).receive(on: RunLoop.main)) { _ in refreshActiveHistorySearch() }']:
    assert trigger in view, f'The Workouts screen no longer reruns an active search: {trigger}'

sources = sorted(p for p in (ROOT / 'WorkingOut/Models').glob('*.swift') if '@Model' in p.read_text())
sources += [ROOT / path for path in [
    'WorkingOut/Models/ScheduledRunTarget.swift', 'WorkingOut/Features/Coach/Execution/CoachExecutionState.swift',
    'WorkingOut/Features/Coach/Domain/CoachProgramDocument.swift',
    'WorkingOut/Services/WorkoutHistorySearch.swift', 'WorkingOut/Services/WorkoutHistorySearchRegressionChecks.swift',
    'scripts/history_search_checks.swift']]
binary = out / 'history-search-checks'
target = ['--sdk', 'iphonesimulator', 'swiftc', '-target', f'{os.uname().machine}-apple-ios{MINIMUM_IOS[0]}.{MINIMUM_IOS[1]}-simulator'] \
    if args.ios else ['--sdk', 'macosx', 'swiftc']
with (out / 'compile.log').open('w') as log:
    subprocess.run(['xcrun', *target, '-swift-version', '5', '-D', 'DEBUG', '-module-cache-path', str(out / 'module-cache'),
                    *map(str, sources), '-o', str(binary)], env=env, stdout=log, stderr=subprocess.STDOUT, check=True)


def check(name, command):
    result = subprocess.run([*command, str(binary)], env=env, capture_output=True, text=True, errors='replace', timeout=300)
    (out / f'{name}.log').write_text(result.stdout + result.stderr)
    passed = re.search(r'History search: (\d+) checks passed', result.stdout)
    if result.returncode or not passed:
        raise SystemExit(f'{name} failed, see {out / name}.log\n{(result.stdout + result.stderr)[-1500:]}')
    print(f'{name}: {passed.group(1)} checks passed')


def simctl(*arguments):
    return subprocess.run(['xcrun', 'simctl', *arguments], env=env, capture_output=True, text=True, check=True).stdout.strip()


if not args.ios:
    check('macOS', [])
else:
    runtimes = [r for r in json.loads(simctl('list', '-j', 'runtimes'))['runtimes'] if r['isAvailable']
                and r.get('platform') == 'iOS' and tuple(map(int, r['version'].split('.')[:2])) >= MINIMUM_IOS]
    if not runtimes:
        raise SystemExit('No iOS runtime from 26.0 is installed')
    for runtime in runtimes:
        phone = next(d for d in runtime['supportedDeviceTypes'] if d['productFamily'] == 'iPhone')
        device = simctl('create', 'History search checks', phone['identifier'], runtime['identifier'])
        try:
            check(f"iOS {runtime['version']}", ['xcrun', 'simctl', 'spawn', '--standalone', device])
        finally:
            simctl('delete', device)
