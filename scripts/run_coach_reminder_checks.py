#!/usr/bin/env python3
"""Exercise the actual Coach reminder scheduling with a fake notification centre and disposable macOS stores."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from persistence_controller_shim import write_shim

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output', type=Path)
args = parser.parse_args()
out = (args.output or Path(tempfile.mkdtemp(prefix='pace-coach-reminders-'))).resolve()
out.mkdir(parents=True, exist_ok=True)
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
    'WorkingOut/Features/Coach/Domain/CoachProgramDocument.swift',
    'WorkingOut/Features/Coach/Domain/CoachPlanValidator.swift',
    'WorkingOut/Features/Coach/Domain/CoachSchedule.swift',
    'WorkingOut/Features/Coach/Data/CoachRepository.swift',
    'WorkingOut/Features/Coach/Data/CoachRepository+Schedule.swift',
    'WorkingOut/Features/Coach/CoachCalendarReviewView.swift',
    'scripts/coach_reminder_test_main.swift']]
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')
command = ['xcrun', 'swiftc', '-swift-version', '5', '-D', 'DEBUG', '-module-cache-path', str(out / 'module-cache'),
           *map(str, sources), str(write_shim(ROOT, out)), '-o', str(out / 'reminder-checks')]
with (out / 'compile.log').open('w') as log:
    subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
# SQLDebug prints every fetch and its row count, so the check counts work instead of time.
result = subprocess.run([str(out / 'reminder-checks'), '-com.apple.CoreData.SQLDebug', '1'],
                        env=env, capture_output=True, text=True)
(out / 'checks.log').write_text(result.stdout + result.stderr)
if result.returncode:
    sys.exit('\n'.join(line for line in (result.stdout + result.stderr).splitlines() if 'CoreData:' not in line)[-4000:])
match = re.search(r'Coach reminders: (\d+) checks passed', result.stdout)
assert match, result.stdout

# 60 reminders are checked before and after each addition, plus the initial capture and selection.
# Each of those reads must return only the 60 selected sessions, however many plans are saved.
log = result.stdout + result.stderr
for label in ('one plan', 'five plans'):
    region = log.split(f'BEGIN {label}\n', 1)[1].split(f'END {label}\n', 1)[0]
    rows = [int(n) for n in re.findall(r'SELECT 0, t0\.Z_PK[^\n]* FROM ZPLANNEDSESSION t0(?:(?!CoreData: sql: )[\s\S])*?'
                                       r'total fetch execution time: [\d.]+s for (\d+) rows', region)]
    assert rows == [60] * 122, f'{label}: expected 122 reads of 60 sessions, got {len(rows)} reads of up to {max(rows, default=0)} rows'
print(f'Coach reminders: {match.group(1)} checks passed; every read returned only the 60 selected sessions')
