#!/usr/bin/env python3
"""Exercise actual Coach repository guards using disposable macOS SwiftData stores."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from persistence_controller_shim import SOURCE as SHIM_SOURCE, write_shim

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output', type=Path)
parser.add_argument('--simulator', metavar='UDID', help='run in this shut-down simulator: SwiftData accepts different queries on each iOS version')
args = parser.parse_args()
out = (args.output or Path(tempfile.mkdtemp(prefix='pace-repository-evidence-'))).resolve()
out.mkdir(parents=True, exist_ok=True)
schema = ROOT / 'WorkingOut/Resources/Coach/coach-plan-v1.schema.json'
shutil.copy2(schema, out / schema.name)
models = sorted(p for p in (ROOT / 'WorkingOut/Models').glob('*.swift') if '@Model' in p.read_text())
sources = models + [ROOT / p for p in [
    'WorkingOut/Data/CoachPersistence.swift',
    'WorkingOut/Data/LocalHistoryContinuation.swift',
    'WorkingOut/Data/CoachLocalOwnership.swift',
    'WorkingOut/Data/CoachLocalOwnership+Assets.swift',
    'WorkingOut/Data/CoachLocalOwnership+Migration.swift',
    'WorkingOut/Data/CoachSQLiteReadSnapshot.swift',
    'WorkingOut/Services/RunRecoveryStore.swift',
    'WorkingOut/Models/ScheduledRunTarget.swift',
    'WorkingOut/Features/Coach/Execution/CoachExecutionState.swift',
    'WorkingOut/Features/Coach/Execution/CoachPreviousResults.swift',
    'WorkingOut/Features/Coach/Domain/CoachProgramDocument.swift',
    'WorkingOut/Features/Coach/Domain/CoachPlanValidator.swift',
    'WorkingOut/Features/Coach/Domain/CoachSchedule.swift',
    'WorkingOut/Features/Coach/Data/CoachRepository.swift',
    'WorkingOut/Features/Coach/Data/CoachRepository+Schedule.swift',
    'scripts/coach_repository_test_main.swift']]
# SwiftUI builds the closed Delete dialog on every redraw. Sorting the schedule
# again there, once per exported event, froze the plan page for seconds.
page = (ROOT / 'WorkingOut/Features/Coach/CoachProgramViews.swift').read_text()
page = page.split('struct CoachProgramDetailView', 1)[1].split('struct CoachScheduleEditorView', 1)[0]
body = page.split('var body: some View {', 1)[1].split('private func loadProgram()', 1)[0]
assert body.count('let rows = self.rows\n') == body.count('self.rows') == 1, 'the plan page must sort its schedule once per redraw'
assert body.count('CoachRepository.hasCalendarEvents(for: rows, in: calendarMappings)') == body.count('calendarMappings') == 1, \
    'the Delete dialog must reuse the sorted schedule'
# An unreadable old session is reported after the background read, which can finish
# while a set is being edited. The alert must wait for the editor to close.
screen = (ROOT / 'WorkingOut/Features/Coach/Execution/CoachStrengthExecutionView.swift').read_text()
assert screen.count('.sheet(item: $editing, onDismiss: showHistoryError)') == screen.count('if editing == nil { showHistoryError() }') == 1, \
    'a late history alert must not cover the set editor'
compiled = []
for source in sources:
    if source.name in {'CoachRepository.swift', 'CoachRepository+Schedule.swift'}:
        # Notification delivery is unrelated to these persistence guards. Only
        # replace its module import; every repository declaration/body is exact.
        text = source.read_text()
        assert text.count('import UserNotifications') == 1
        copy = out / source.name
        copy.write_text(text.replace('import UserNotifications', '// Inert notification adapter in host fixture.'))
        compiled.append(str(copy))
    else:
        compiled.append(str(source))
# The app's PersistenceController cannot be compiled on the host; the shim
# carries only its legacyModelTypes list, read from the production source.
shim_source = ROOT / SHIM_SOURCE
compiled.append(str(write_shim(ROOT, out)))
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')
target = ['--sdk', 'iphonesimulator', 'swiftc', '-target', 'arm64-apple-ios26.0-simulator'] if args.simulator else ['swiftc']
command = ['xcrun', *target, '-swift-version', '5', '-D', 'DEBUG', '-module-cache-path',
           str(out / 'module-cache'), *compiled, '-o', str(out / 'repository-checks')]
with (out / 'compile.log').open('w') as log:
    subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
run = ['xcrun', 'simctl', 'spawn', '--standalone', args.simulator] if args.simulator else []
result = subprocess.run([*run, str(out / 'repository-checks')], env=env, capture_output=True, text=True)
(out / 'checks.log').write_text(result.stdout + result.stderr)
result.check_returncode()
match = re.search(r'Coach repository: (\d+) checks passed', result.stdout)
assert match, result.stdout
report = {'result': 'passed', 'checks': int(match.group(1)),
          'scope': 'Actual production repository/domain/model code; disposable SwiftData stores',
          'adapters': ['inert notification delivery', 'inert storage-generation gate',
                       'generated PersistenceController exposing only legacyModelTypes'],
          'source_sha256': {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                            for p in sources + [shim_source, schema]},
          'device_access': False, 'simulators': 1 if args.simulator else 0, 'real_records': False}
(out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
print(json.dumps({k: v for k, v in report.items() if k != 'source_sha256'}, indent=2))
