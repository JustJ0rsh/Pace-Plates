#!/usr/bin/env python3
"""Compare what an AI plan reads with the reads it replaced, on this Mac and on each supported iOS version."""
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
parser.add_argument('--app', type=Path, default=ROOT, help='checkout whose WorkingOut folder to test, for trying a deliberate mistake')
parser.add_argument('--output', type=Path)
args = parser.parse_args()
app = args.app.resolve()
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')


def simctl(*command, **options):
    return subprocess.run(['xcrun', 'simctl', *command], env=env, capture_output=True, text=True, **options)


runtimes = {r['version']: r['identifier'] for r in json.loads(simctl('list', 'runtimes', '-j', check=True).stdout)['runtimes']
            if r['isAvailable'] and r['platform'] == 'iOS'} if args.ios else {}
missing = [version for version in args.ios if version not in runtimes]
if missing:
    parser.error(f'iOS {", ".join(missing)} is not installed. Add it in Xcode > Settings > Components.')

out = (args.output or Path(tempfile.mkdtemp(prefix='ai-plan-'))).resolve()
out.mkdir(parents=True, exist_ok=True)
sources = sorted(p for p in (app / 'WorkingOut/Models').glob('*.swift') if '@Model' in p.read_text())
sources.append(app / 'SharedWatch/WatchSyncPayload.swift')
sources += [app / 'WorkingOut' / path for path in [
    'Data/CoachPersistence.swift', 'Models/ScheduledRunTarget.swift', 'Features/Coach/Execution/CoachExecutionState.swift',
    'Features/Coach/Domain/CoachProgramDocument.swift', 'Services/UnitConverter.swift', 'Services/WorkoutStatistics.swift',
    'Services/ExerciseCatalogStrength.swift', 'Services/ExerciseRecommendationService.swift',
    'Services/AIPromptBuilder.swift']]


def app_code(path, start, end, **replacements):
    """The app's own code between two markers, so the check cannot drift from what ships."""
    source = (app / path).read_text()
    for marker in (start, end):
        if source.count(marker) != 1:
            raise SystemExit(f'{path}: expected one "{marker.strip()}"')
    code = source[source.index(start):source.index(end)]
    for old, new in replacements.values():
        if old not in code:
            raise SystemExit(f'{path}: "{old}" is gone from the copied code; update {Path(__file__).name}')
        code = code.replace(old, new)
    return code


generator = 'WorkingOut/Services/WorkoutPlanGenerator.swift'
sheet = 'WorkingOut/Features/AI/AIConversationSheet.swift'
copy = out / 'AppPlan.swift'
copy.write_text('import Foundation\nimport SwiftData\n\n// Copied from WorkoutPlanGenerator.swift and AIConversationSheet.swift.\n'
                + app_code(generator, 'struct WorkoutPlanRequest {', '// NOTE: To enable on')
                + 'final class WorkoutPlanGenerator {\n    enum Mode { case plan, ask }\n'
                + app_code(generator, '    // MARK: - Stats Aggregation', '    // MARK: - Structured plan generation helpers',
                           visible=('private static func collectRecentStats', 'static func collectRecentStats'),
                           now=('Date()', 'Moment.now'), calendar=('Calendar.current', 'Moment.calendar'),
                           health=('HKHealthStore.', 'HealthKitManager.')) + '}\n'
                'struct AppConversationText {\n    let mode: WorkoutPlanGenerator.Mode\n    let request: WorkoutPlanRequest\n'
                '    var cachedBaselinePaceMinPerUnit: Double?\n'
                + app_code(sheet, '    private func fillPlaceholdersIfNeeded(in full: String) -> String {', '    private func makeConversation() -> AIConversation {',
                           fill=('private func fillPlaceholdersIfNeeded', 'func fillPlaceholdersIfNeeded'),
                           sanitize=('private func sanitize', 'func sanitize')) + '}\n'
                'enum LocalHistoryContinuation { static var activeDirectory: URL? { nil } }\n')
sources += [write_shim(app, out), copy, ROOT / 'scripts/ai_plan_checks.swift']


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


PARTS = 4  # Shares of the random histories, plus one more part for every other check.


def report(name, command, environment):
    """Run every part at once and add up its checks."""
    def run(part):
        return subprocess.run([*command, str(part), str(PARTS), '-com.apple.CoreData.Logging.stderr', '0'],
                              env=environment, capture_output=True, text=True)
    with ThreadPoolExecutor(PARTS + 1) as parts:
        results = list(parts.map(run, range(PARTS + 1)))
    (out / f'{name}.log').write_text('\n'.join(r.stdout + r.stderr for r in results))
    total = 0
    for result in results:
        count = re.search(r'AI plan: (\d+) checks passed', result.stdout)
        if result.returncode or not count:
            raise SystemExit(f'{name} failed. See {out / name}.log\n{result.stdout[-4000:]}{result.stderr[-4000:]}')
        total += int(count.group(1))
    print(f'{name}: {total} checks passed', flush=True)


# Exercises with equal counts and estimates come out in dictionary order, which Swift otherwise shuffles every time.
fixed_order = {'SWIFT_DETERMINISTIC_HASHING': '1'}
with ThreadPoolExecutor() as pool:
    mac = pool.submit(compile_checks, 'macosx', 'arm64-apple-macos26.0')
    simulator = pool.submit(compile_checks, 'iphonesimulator', 'arm64-apple-ios26.0-simulator') if args.ios else None
report('macOS', [str(mac.result())], env | fixed_order)
env |= {f'SIMCTL_CHILD_{key}': value for key, value in fixed_order.items()}
for version in args.ios:
    # A new simulator each time, so nobody's data or running tests are touched.
    device = simctl('create', f'10WH-aiplan {version}', 'com.apple.CoreSimulator.SimDeviceType.iPhone-17', runtimes[version],
                    check=True).stdout.strip()
    try:
        simctl('bootstatus', device, '-b', check=True)
        report(f'iOS {version}', ['xcrun', 'simctl', 'spawn', device, str(simulator.result())], env)
    finally:
        simctl('shutdown', device)
        simctl('delete', device, check=True)
