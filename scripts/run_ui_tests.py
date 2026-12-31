#!/usr/bin/env python3
"""Run the UI tests spread over temporary simulators, which are deleted afterwards."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--only', default='', metavar='TEXT', help='run only the tests whose Class/method contains this')
parser.add_argument('--simulators', type=int, default=2, help='how many to use at once; more than 2 can overload a busy Mac')
parser.add_argument('--ios', help='iOS version; the newest installed one by default')
parser.add_argument('--device', default='iPhone-17', help='simulator type, such as iPhone-17 or iPad-A16')
parser.add_argument('--output', type=Path, help='where to put the directory of logs')
args = parser.parse_args()
if args.simulators < 1:
    parser.error('--simulators must be at least 1')
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')
if args.output:
    args.output.mkdir(parents=True, exist_ok=True)
# A new directory each time, so results from an earlier run are never counted.
out = Path(tempfile.mkdtemp(prefix='pace-ui-tests-', dir=args.output)).resolve()
build = ROOT / '.tmp/ui-tests-build'
devices, running, stopping = [], set(), threading.Event()


def simctl(*command):
    return subprocess.run(['xcrun', 'simctl', *command], env=env, capture_output=True, text=True, check=True).stdout.strip()


def xcodebuild(log, *command):
    with log.open('w') as output:
        process = subprocess.Popen(['xcodebuild', *map(str, command)], cwd=ROOT, env=env, stdout=output, stderr=subprocess.STDOUT)
        running.add(process)
        code = process.wait()
        running.discard(process)
    return code


def run_tests(device, batches):
    while batches and not stopping.is_set():
        number, tests = batches.pop()
        xcodebuild(out / f'tests-{number}.log', 'test-without-building', '-xctestrun', products, '-destination', f'id={device}',
                   '-parallel-testing-enabled', 'NO', *[f'-only-testing:{test}' for test in tests])


def end_processes():
    stopping.set()
    for process in list(running):
        process.terminate()


# Exit normally when stopped, so the simulators are still deleted.
signal.signal(signal.SIGTERM, lambda *_: sys.exit('Stopped'))
started = time.time()
try:
    runtimes = {r['version']: r['identifier'] for r in json.loads(simctl('list', 'runtimes', '-j'))['runtimes']
                if r['isAvailable'] and r['platform'] == 'iOS'}
    version = args.ios or max(runtimes, key=lambda v: [int(n) for n in v.split('.')], default=None)
    if version not in runtimes:
        sys.exit(f'iOS {version} is not installed. Add it in Xcode > Settings > Components.')
    photos = subprocess.run([sys.executable, '-B', ROOT / 'scripts/make_coach_photo_fixtures.py', out / 'photos'],
                            capture_output=True, text=True, check=True).stdout.split('\n')[:-1]
    # The Keychain tests need a signed app. An ad hoc signature is enough.
    builder = ThreadPoolExecutor(1)
    built = builder.submit(xcodebuild, out / 'build.log', 'build-for-testing', '-project', 'Pace & Plates.xcodeproj', '-scheme', 'WorkingOut',
                           '-destination', 'generic/platform=iOS Simulator', '-derivedDataPath', build, 'CODE_SIGN_IDENTITY=-', 'DEVELOPMENT_TEAM=')
    # One at a time: a first boot is the hardest work a simulator gives the Mac.
    for number in range(args.simulators):
        device = simctl('create', f'Pace UI tests {number + 1}', f'com.apple.CoreSimulator.SimDeviceType.{args.device}', runtimes[version])
        devices.append(device)
        simctl('bootstatus', device, '-b')
        # The Coach photo test picks these two newest images.
        simctl('addmedia', device, *photos)

    if built.result():
        sys.exit(f'The build failed. See {out}/build.log')
    products = max((build / 'Build/Products').glob('*.xctestrun'), key=lambda p: p.stat().st_mtime)
    if xcodebuild(out / 'list.log', 'test-without-building', '-xctestrun', products, '-destination', f'id={devices[0]}', '-enumerate-tests',
                  '-test-enumeration-style', 'flat', '-test-enumeration-format', 'json', '-test-enumeration-output-path', out / 'tests.json'):
        sys.exit(f'The tests could not be listed. See {out}/list.log')
    names = [test['identifier'].removesuffix('()') for plan in json.loads((out / 'tests.json').read_text())['values']
             for test in plan['enabledTests']]
    names = [name for name in names if args.only in name.split('/', 1)[1]]
    if not names:
        sys.exit(f'No UI test matches {args.only}')

    # Several batches each, so a simulator that finishes early takes more.
    count = min(len(names), args.simulators * 3)
    batches = [(number, names[number::count]) for number in range(count)]
    print(f'Running {len(names)} tests on {args.simulators} × {args.device}, iOS {version}. Logs: {out}', flush=True)
    with ThreadPoolExecutor() as pool:
        try:
            list(pool.map(run_tests, devices, [batches] * len(devices)))
        finally:
            end_processes()
finally:
    end_processes()
    for device in devices:
        subprocess.run(['xcrun', 'simctl', 'shutdown', device], env=env, capture_output=True)
        subprocess.run(['xcrun', 'simctl', 'delete', device], env=env, capture_output=True)

results = {}
for log in out.glob('tests-*.log'):
    for name, result in re.findall(r"Test Case '-\[(\S+ \w+)\]' (passed|failed|skipped)", log.read_text(errors='replace')):
        results[name.replace('.', '/').replace(' ', '/')] = (result, log)
# A test with no result crashed or never ran, so it counts as a failure.
outcome = {name: results.get(name, ('no result', out)) for name in names}
for name, (result, log) in outcome.items():
    if result != 'passed':
        print(f'{result}: {name.split("/", 1)[1]}  {log}')
passed, skipped = (sum(result == kind for result, _ in outcome.values()) for kind in ('passed', 'skipped'))
failed = len(names) - passed - skipped
print(f'{passed} passed, {failed} failed, {skipped} skipped in {(time.time() - started) / 60:.0f} minutes')
sys.exit(bool(failed))
