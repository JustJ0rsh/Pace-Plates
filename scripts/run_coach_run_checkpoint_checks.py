#!/usr/bin/env python3
"""Drive the real run tracker, recovery file and Coach database copy through a planned run."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from persistence_controller_shim import legacy_model_types

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output', type=Path)
args = parser.parse_args()
out = (args.output or Path(tempfile.mkdtemp(prefix='coach-run-checkpoint-'))).resolve()
out.mkdir(parents=True, exist_ok=True)

sources = sorted(p for p in (ROOT / 'WorkingOut/Models').glob('*.swift') if '@Model' in p.read_text())
sources += [ROOT / path for path in [
    'WorkingOut/Data/CoachPersistence.swift',
    'WorkingOut/Models/ScheduledRunTarget.swift', 'WorkingOut/Models/RunCoordinate.swift',
    'WorkingOut/Services/PersistenceSave.swift',
    'WorkingOut/Features/Coach/Execution/CoachExecutionState.swift',
    'WorkingOut/Features/Coach/Execution/CoachExecutionCoordinator.swift',
    'WorkingOut/Features/Coach/Domain/CoachProgramDocument.swift',
    'WorkingOut/Features/Coach/Domain/CoachPlanValidator.swift',
    'WorkingOut/Features/Coach/Domain/CoachSchedule.swift',
    'WorkingOut/Features/Coach/Data/CoachRepository.swift',
    'WorkingOut/Features/Coach/Data/CoachRepository+Schedule.swift',
    'scripts/coach_run_checkpoint_test_main.swift']]
# The tracker shares a file with its screen. Compile the class exactly as written.
page = (ROOT / 'WorkingOut/Features/Runs/RunTrackingView.swift').read_text()
assert page.count('\nstruct RunTrackingProView: View {') == 1
tracker = out / 'RunTracker.swift'
tracker.write_text(page.split('\nstruct RunTrackingProView: View {', 1)[0])
# A Mac command-line tool can write this protection class but not read it back.
# The locked phone case is tested through isProtectedDataAvailable instead.
store_source = (ROOT / 'WorkingOut/Services/RunRecoveryStore.swift').read_text()
assert store_source.count('.completeFileProtectionUnlessOpen') == 1
store = out / 'RunRecoveryStore.swift'
store.write_text(store_source.replace('.completeFileProtectionUnlessOpen', '.completeFileProtectionUntilFirstUserAuthentication'))
models = out / 'LegacyModels.swift'
models.write_text('import SwiftData\nlet legacyModels: [any PersistentModel.Type] = ['
                  + ', '.join(f'{name}.self' for name in legacy_model_types(ROOT)) + ']\n')

# The program's name is also its preferences file, so runs side by side need their own.
program = out / f'coach-run-checks-{os.getpid()}'
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')
sdk = subprocess.run(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], env=env, capture_output=True, text=True, check=True).stdout.strip()
support = f'{sdk}/System/iOSSupport'
# Mac Catalyst has the same Core Location and SwiftUI calls as the iPhone app.
command = ['xcrun', 'swiftc', '-j8', '-swift-version', '5', '-sdk', sdk, '-target', 'arm64-apple-ios26.0-macabi',
           '-Fsystem', f'{support}/System/Library/Frameworks', '-I', f'{support}/usr/lib/swift',
           '-L', f'{support}/usr/lib/swift', '-module-cache-path', str(out / 'module-cache'),
           *map(str, [*sources, tracker, store, models]), '-o', str(program)]
with (out / 'compile.log').open('w') as log:
    if subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT).returncode:
        sys.exit('Compile failed: ' + str(out / 'compile.log'))
result = subprocess.run([str(program)], env=env, capture_output=True, text=True, timeout=120)
(out / 'checks.log').write_text(result.stdout + result.stderr)
subprocess.run(['defaults', 'delete', program.name], capture_output=True)
(Path.home() / f'Library/Preferences/{program.name}.plist').unlink(missing_ok=True)
if result.returncode:
    sys.exit(result.stdout + result.stderr[-2000:])
match = re.search(r'Coach run checkpoints: (\d+) checks passed; (\d+) database saves in one hour', result.stdout)
assert match, result.stdout
print(json.dumps({'result': 'passed', 'checks': int(match.group(1)), 'database_saves_per_hour': int(match.group(2)),
                  'scope': 'Production tracker, recovery file and Coach coordinator; disposable stores',
                  'device_access': False, 'simulators': 0}, indent=2))
