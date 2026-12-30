#!/usr/bin/env python3
"""Compare the duplicate exercise merge with the one it replaced, on this Mac and on each supported iOS version."""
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
parser.add_argument('--source', type=Path, default=ROOT / 'WorkingOut/Data/PersistenceController.swift',
                    help='PersistenceController.swift to test, for trying a deliberate mistake')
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

out = (args.output or Path(tempfile.mkdtemp(prefix='exercise-merge-'))).resolve()
out.mkdir(parents=True, exist_ok=True)
sources = sorted(p for p in (ROOT / 'WorkingOut/Models').glob('*.swift') if '@Model' in p.read_text())
sources += [ROOT / 'WorkingOut' / path for path in [
    'Data/CoachPersistence.swift', 'Models/ScheduledRunTarget.swift', 'Features/Coach/Execution/CoachExecutionState.swift',
    'Features/Coach/Domain/CoachProgramDocument.swift', 'Services/UnitConverter.swift', 'Services/WorkoutStatistics.swift']]


def app_function(signature):
    """The app's own function, so the check cannot drift from what ships."""
    source = args.source.read_text()
    if source.count(signature) != 1:
        raise SystemExit(f'{args.source}: expected one "{signature.strip()}"')
    start = source.index(signature)
    end = source.find('\n    }\n', start)
    return source[start:end] + '\n    }\n'


merge = out / 'AppMerge.swift'
# The upkeep around the merge is the app's own for both, so only the merges differ.
upkeep = ('    typealias UserDefaults = Upkeep.UserDefaults\n    typealias ExerciseLibrary = Upkeep.ExerciseLibrary\n'
          + app_function('    func reconcileExerciseLibraryIfNeeded(force: Bool = false) {'))
merge.write_text('import CryptoKit\nimport Foundation\nimport SwiftData\n\n// Copied from PersistenceController.swift.\n'
                 '@MainActor struct AppMerge {\n    let container: CheckedStore\n'
                 + app_function('    func deduplicateExerciseDefinitions() -> Int {') + '}\n'
                 + ''.join(f'@MainActor extension {name} {{\n{upkeep}}}\n' for name in ['AppMerge', 'OldMerge'])
                 + 'enum LocalHistoryContinuation { static var activeDirectory: URL? { nil } }\n')
sources += [write_shim(ROOT, out), merge, ROOT / 'scripts/exercise_merge_checks.swift']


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


PARTS = ['one-phone', 'complete', 'exercises-first', 'sets-first', 'halves', 'random']


def report(name, run):
    """Runs the parts side by side. `run` starts one of them."""
    with ThreadPoolExecutor() as pool:
        results = list(pool.map(run, PARTS))
    (out / f'{name}.log').write_text(''.join(f'== {part}\n{result.stdout}{result.stderr}' for part, result in zip(PARTS, results)))
    counts = [re.search(r'Exercise merge: (\d+) checks passed', result.stdout) for result in results]
    if any(result.returncode for result in results) or not all(counts):
        raise SystemExit(f'{name} failed. See {out / name}.log\n' + ''.join(
            result.stdout + result.stderr for result, count in zip(results, counts) if result.returncode or not count))
    print(f'{name}: {sum(int(count.group(1)) for count in counts)} checks passed', flush=True)


quiet = ['-com.apple.CoreData.Logging.stderr', '0']
with ThreadPoolExecutor() as pool:
    mac = pool.submit(compile_checks, 'macosx', 'arm64-apple-macos26.0')
    simulator = pool.submit(compile_checks, 'iphonesimulator', 'arm64-apple-ios26.0-simulator') if args.ios else None
report('macOS', lambda part: subprocess.run([str(mac.result()), part, *quiet], capture_output=True, text=True))
for version in args.ios:
    # A new simulator each time, so nobody's data or running tests are touched.
    device = simctl('create', f'10WH-merge-{version}', 'com.apple.CoreSimulator.SimDeviceType.iPhone-17', runtimes[version],
                    check=True).stdout.strip()
    try:
        simctl('bootstatus', device, '-b', check=True)
        report(f'iOS {version}', lambda part: simctl('spawn', device, str(simulator.result()), part, *quiet))
    finally:
        simctl('shutdown', device)
        simctl('delete', device, check=True)
