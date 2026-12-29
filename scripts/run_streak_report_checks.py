#!/usr/bin/env python3
"""Compare the streaks sent to Game Center with a full read of history, on this Mac and on each supported iOS version."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

from persistence_controller_shim import write_shim

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--ios', nargs='*', default=['26.0', '26.5', '27.0'], help='iOS versions to run; none for macOS only')
parser.add_argument('--source', type=Path, default=ROOT / 'WorkingOut/Services/StreakService.swift',
                    help='StreakService.swift to test, for trying a deliberate mistake')
parser.add_argument('--output', type=Path)
args = parser.parse_args()
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')


def simctl(*command, **options):
    return subprocess.run(['xcrun', 'simctl', *command], env=env, capture_output=True, text=True, **options)


if args.ios:
    runtimes = {r['version']: r['identifier'] for r in json.loads(simctl('list', 'runtimes', '-j', check=True).stdout)['runtimes']
                if r['isAvailable'] and r['platform'] == 'iOS'}
    missing = [version for version in args.ios if version not in runtimes]
    if missing:
        parser.error(f'iOS {", ".join(missing)} is not installed. Add it in Xcode > Settings > Components.')

out = (args.output or Path(tempfile.mkdtemp(prefix='streak-report-'))).resolve()
out.mkdir(parents=True, exist_ok=True)
sources = sorted(p for p in (ROOT / 'WorkingOut/Models').glob('*.swift') if '@Model' in p.read_text())
sources.append(ROOT / 'SharedWatch/WatchSyncPayload.swift')
sources += [ROOT / 'WorkingOut' / path for path in [
    'Data/CoachPersistence.swift', 'Models/ScheduledRunTarget.swift', 'Features/Coach/Execution/CoachExecutionState.swift',
    'Features/Coach/Domain/CoachProgramDocument.swift', 'Services/UnitConverter.swift', 'Services/WorkoutStatistics.swift']]

# The app's own file, bound to the stand-ins for Game Center and the main context.
service = args.source.read_text()
for old, new in [('import GameKit\n', ''), ('private extension StreakService {', 'extension StreakService {')]:
    if service.count(old) != 1:
        raise SystemExit(f'{args.source}: expected one "{old.strip()}"')
    service = service.replace(old, new)
streaks = out / 'AppStreakService.swift'
streaks.write_text(re.sub(r'\bModelContext\b', 'CheckedContext', service))
stub = out / 'LocalHistoryContinuationFixture.swift'
stub.write_text('import Foundation\nenum LocalHistoryContinuation { static var activeDirectory: URL? { nil } }\n')
sources += [write_shim(ROOT, out), stub, streaks, ROOT / 'scripts/streak_report_checks.swift']


def compile_checks(sdk, target):
    binary = out / sdk
    log = out / f'{sdk}-compile.log'
    with log.open('w') as output:
        result = subprocess.run(['xcrun', '--sdk', sdk, 'swiftc', '-swift-version', '5', '-D', 'DEBUG', '-target', target,
                                 '-module-cache-path', str(out / f'{sdk}-modules'), *map(str, sources), '-o', str(binary)],
                                env=env, stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        raise SystemExit(f'The {sdk} build failed. See {log}')
    return binary


PARTS = ['lengths-0', 'lengths-1', 'lengths-2', 'random-0', 'random-1', 'random-2', 'dates', 'edges', 'rest']


def run_checks(name, *command):
    def run(part):
        return subprocess.run([*command, part, '-com.apple.CoreData.Logging.stderr', '0'], env=env, capture_output=True, text=True)

    total = 0
    with ThreadPoolExecutor(max_workers=4) as parts:
        for part, result in zip(PARTS, parts.map(run, PARTS)):
            log = out / f'{name} {part}.log'
            log.write_text(result.stdout + result.stderr)
            count = re.search(r'Streak report: (\d+) checks passed', result.stdout)
            if result.returncode or not count:
                raise SystemExit(f'{name} failed. See {log}\n{result.stderr[-3000:]}')
            total += int(count.group(1))
    print(f'{name}: {total} checks passed', flush=True)


with ThreadPoolExecutor() as pool:
    mac = pool.submit(compile_checks, 'macosx', 'arm64-apple-macos26.0')
    simulator = pool.submit(compile_checks, 'iphonesimulator', 'arm64-apple-ios26.0-simulator') if args.ios else None
run_checks('macOS', str(mac.result()))
for version in args.ios:
    # A new simulator each time, so nobody's data or running tests are touched.
    device = simctl('create', f'10WH-gamestreaks {version}', 'com.apple.CoreSimulator.SimDeviceType.iPhone-17', runtimes[version],
                    check=True).stdout.strip()
    try:
        simctl('bootstatus', device, '-b', check=True)
        run_checks(f'iOS {version}', 'xcrun', 'simctl', 'spawn', device, str(simulator.result()))
    finally:
        simctl('shutdown', device)
        simctl('delete', device, check=True)
