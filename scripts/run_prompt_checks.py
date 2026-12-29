#!/usr/bin/env python3
"""Compare the AI running plan prompt with the one built from the whole history, on this Mac and on each supported iOS version."""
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
parser.add_argument('--source', type=Path, default=ROOT / 'WorkingOut/Services/RunAssistantAIService.swift',
                    help='RunAssistantAIService.swift to test, for trying a deliberate mistake')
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

out = (args.output or Path(tempfile.mkdtemp(prefix='run-prompt-'))).resolve()
out.mkdir(parents=True, exist_ok=True)

# The app's own service with the checks added to the end of it, so they cannot drift from what ships.
service = args.source.read_text()
if service.count('    private func buildPrompt(') != 1:
    raise SystemExit(f'{args.source}: expected one buildPrompt')
service = service.replace('    private func buildPrompt(', '    func buildPrompt(')
checked = out / 'CheckedRunAssistantAIService.swift'
checked.write_text((service + '\n' + (ROOT / 'scripts/run_prompt_checks.swift').read_text()).replace(' Date()', ' RunPromptChecks.now'))
fixtures = out / 'Fixtures.swift'
fixtures.write_text('import Foundation\nenum LocalHistoryContinuation { static var activeDirectory: URL? { nil } }\n'
                    'struct AppLaunchConfiguration { static let current = Self(); let isUITest = false }\n'
                    # StreakService needs this to compile. The prompt never reports to Game Center.
                    '@MainActor final class GameCenterService {\n    static let shared = GameCenterService()\n    let isCommunityAccessEnabled = false\n'
                    '    func performWithCommunityConsent<Value>(prepare: (@escaping (Value) -> Void) -> Void, submit: @escaping (Value) -> Void) {}\n}\n')

sources = sorted(p for p in (ROOT / 'WorkingOut/Models').glob('*.swift') if '@Model' in p.read_text())
sources.append(ROOT / 'SharedWatch/WatchSyncPayload.swift')
sources += [ROOT / 'WorkingOut' / path for path in [
    'Data/CoachPersistence.swift', 'Models/ScheduledRunTarget.swift', 'Features/Coach/Execution/CoachExecutionState.swift',
    'Features/Coach/Domain/CoachProgramDocument.swift', 'Models/RunAssistantProfile.swift', 'Data/RunPlanCatalog.swift',
    'Services/UnitConverter.swift', 'Services/WorkoutStatistics.swift', 'Services/HomeHistory.swift', 'Services/StreakService.swift', 'Services/PersistenceSave.swift',
    'Services/ReminderService.swift', 'Services/RecordIdentityLookup.swift', 'Services/RunAssistantService.swift', 'Services/AIProviderManager.swift',
    'Services/AIStreamSmoothing.swift']]
generator = (ROOT / 'WorkingOut/Services/WorkoutPlanGenerator.swift').read_text()
preview = out / 'PlanPreviewValue.swift'
preview.write_text('import Foundation\nimport FoundationModels\n' + re.search(r'^(?:@available[^\n]*\n)?(?:enum|struct) PlanPreviewValue.*?^}\n', generator, re.S | re.M).group(0))
sources += [preview, write_shim(ROOT, out), fixtures, checked]


def compile_checks(sdk, target):
    binary = out / sdk
    log = out / f'{sdk}-compile.log'
    with log.open('w') as output:
        result = subprocess.run(['xcrun', '--sdk', sdk, 'swiftc', '-swift-version', '5', '-D', 'DEBUG', '-target', target, '-parse-as-library',
                                 '-module-cache-path', str(out / f'{sdk}-modules'), *map(str, sources), '-o', str(binary)],
                                env=env, stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        raise SystemExit(f'The {sdk} build failed. See {log}')
    return binary


def report(name, result):
    (out / f'{name}.log').write_text(result.stdout + result.stderr)
    count = re.search(r'Run prompt: (\d+) checks passed', result.stdout)
    if result.returncode or not count:
        raise SystemExit(f'{name} failed. See {out / name}.log\n{result.stdout}{result.stderr}')
    print(f'{name}: {count.group(1)} checks passed', flush=True)


quiet = ['-com.apple.CoreData.Logging.stderr', '0']
with ThreadPoolExecutor() as pool:
    mac = pool.submit(compile_checks, 'macosx', 'arm64-apple-macos26.0')
    simulator = pool.submit(compile_checks, 'iphonesimulator', 'arm64-apple-ios26.0-simulator') if args.ios else None
report('macOS', subprocess.run([str(mac.result()), *quiet], capture_output=True, text=True))
# The prompt would be the same if it read the whole history again, only slower, so count the rows Core Data returns.
with tempfile.TemporaryDirectory() as directory:
    log = subprocess.run([str(mac.result()), '--long-history', f'{directory}/long.store', '-com.apple.CoreData.SQLDebug', '1',
                          '-com.apple.CoreData.Logging.stderr', '1'], capture_output=True, text=True, check=True).stderr
(out / 'reads.log').write_text(log)
rows = [int(count) for count in re.findall(r'total fetch execution time: \S+ for (\d+) rows', log)]
if not rows or max(rows) >= 300:
    raise SystemExit(f'A prompt read all 300 runs or weights. Rows per read: {rows}. See {out}/reads.log')
for version in args.ios:
    # A new simulator each time, so nobody's data or running tests are touched.
    device = simctl('create', f'10WH-runprompt {version}', 'com.apple.CoreSimulator.SimDeviceType.iPhone-17', runtimes[version],
                    check=True).stdout.strip()
    try:
        simctl('bootstatus', device, '-b', check=True)
        report(f'iOS {version}', simctl('spawn', device, str(simulator.result()), *quiet))
    finally:
        simctl('shutdown', device)
        simctl('delete', device, check=True)
