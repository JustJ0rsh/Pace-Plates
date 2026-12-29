#!/usr/bin/env python3
"""Run the set hint and exercise history lookup checks on this Mac and on each supported iOS version."""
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
parser.add_argument('--output', type=Path)
args = parser.parse_args()
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')


def simctl(*command, **options):
    return subprocess.run(['xcrun', 'simctl', *command], env=env, capture_output=True, text=True, **options)


runtimes = {r['version']: r['identifier'] for r in json.loads(simctl('list', 'runtimes', '-j', check=True).stdout)['runtimes']
            if r['isAvailable'] and r['platform'] == 'iOS'}
missing = [version for version in args.ios if version not in runtimes]
if missing:
    parser.error(f'iOS {", ".join(missing)} is not installed. Add it in Xcode > Settings > Components.')

out = (args.output or Path(tempfile.mkdtemp(prefix='exercise-lookup-'))).resolve()
out.mkdir(parents=True, exist_ok=True)
sources = sorted(p for p in (ROOT / 'WorkingOut/Models').glob('*.swift') if '@Model' in p.read_text())
sources.append(ROOT / 'SharedWatch/WatchSyncPayload.swift')
sources += [ROOT / 'WorkingOut' / path for path in [
    'Data/CoachPersistence.swift', 'Models/ScheduledRunTarget.swift', 'Features/Coach/Execution/CoachExecutionState.swift',
    'Features/Coach/Domain/CoachProgramDocument.swift', 'Services/UnitConverter.swift', 'Services/WorkoutStatistics.swift',
    'Services/ExerciseLookupRegressionChecks.swift']]
main = out / 'Main.swift'
main.write_text('''import Foundation
enum LocalHistoryContinuation { static var activeDirectory: URL? { nil } }
@main struct Checks {
    @MainActor static func main() {
        do { print("Exercise lookup: \\(try ExerciseLookupRegressionChecks.run()) checks passed") }
        catch { print(error); exit(1) }
    }
}
''')
sources += [write_shim(ROOT, out), main]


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


def report(name, result):
    (out / f'{name}.log').write_text(result.stdout + result.stderr)
    count = re.search(r'Exercise lookup: (\d+) checks passed', result.stdout)
    if result.returncode or not count:
        raise SystemExit(f'{name} failed. See {out / name}.log\n{result.stdout}{result.stderr}')
    print(f'{name}: {count.group(1)} checks passed', flush=True)


quiet = ['-com.apple.CoreData.Logging.stderr', '0']
with ThreadPoolExecutor() as pool:
    mac = pool.submit(compile_checks, 'macosx', 'arm64-apple-macos26.0')
    simulator = pool.submit(compile_checks, 'iphonesimulator', 'arm64-apple-ios26.0-simulator') if args.ios else None
report('macOS', subprocess.run([str(mac.result()), *quiet], capture_output=True, text=True))
for version in args.ios:
    # A new simulator each time, so nobody's data or running tests are touched.
    device = simctl('create', f'10WH-hint {version}', 'com.apple.CoreSimulator.SimDeviceType.iPhone-17', runtimes[version],
                    check=True).stdout.strip()
    try:
        simctl('bootstatus', device, '-b', check=True)
        report(f'iOS {version}', simctl('spawn', device, str(simulator.result()), *quiet))
    finally:
        simctl('shutdown', device)
        simctl('delete', device, check=True)
