#!/usr/bin/env python3
"""Restore backups into disposable stores: links must match on both sides and cost per row must stay flat."""
import argparse
import hashlib
import json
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
out = (args.output or Path(tempfile.mkdtemp(prefix='restore-links-'))).resolve()
out.mkdir(parents=True, exist_ok=True)
sources = sorted(p for p in (ROOT / 'WorkingOut/Models').glob('*.swift') if '@Model' in p.read_text())
sources += [ROOT / path for path in [
    'WorkingOut/Data/CoachPersistence.swift', 'WorkingOut/Data/LocalHistoryContinuation.swift',
    'WorkingOut/Data/CoachLocalOwnership.swift', 'WorkingOut/Data/CoachLocalOwnership+Assets.swift',
    'WorkingOut/Data/CoachLocalOwnership+Migration.swift', 'WorkingOut/Data/CoachSQLiteReadSnapshot.swift',
    'WorkingOut/Models/ScheduledRunTarget.swift', 'WorkingOut/Models/RunCoordinate.swift',
    'WorkingOut/Features/Coach/Domain/CoachProgramDocument.swift', 'WorkingOut/Features/Coach/Domain/CoachPlanValidator.swift',
    'WorkingOut/Features/Coach/Domain/CoachSchedule.swift', 'WorkingOut/Features/Coach/Execution/CoachExecutionState.swift',
    'WorkingOut/Features/Coach/Execution/CoachPreviousResults.swift',
    'WorkingOut/Features/Coach/Data/CoachBackupGraph.swift', 'WorkingOut/Features/Coach/Data/BackupPhysicalGraph.swift',
    'WorkingOut/Features/Coach/Data/CoachHistoryArchive.swift', 'WorkingOut/Features/Coach/Data/CoachPhotoStore.swift',
    'WorkingOut/Services/DataBackupService.swift', 'WorkingOut/Services/RunRecoveryStore.swift',
    'WorkingOut/Services/WearableWorkoutInboxService.swift', 'WorkingOut/Services/CardioWorkoutInboxService.swift',
    'WorkingOut/Services/CardioHealthRefreshPolicy.swift', 'WorkingOut/Services/HealthKitManager.swift',
    'WorkingOut/Services/UnitConverter.swift', 'WorkingOut/Services/PersistenceSave.swift',
    'scripts/restore_link_checks.swift']]
compile_sources = [*sources, write_shim(ROOT, out)]
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')
command = ['xcrun', 'swiftc', '-swift-version', '5', '-D', 'DEBUG', '-module-cache-path', str(out / 'module-cache'),
           *map(str, compile_sources), '-o', str(out / 'restore-link-checks')]
with (out / 'compile.log').open('w') as log:
    subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
result = subprocess.run([str(out / 'restore-link-checks')], env=env, capture_output=True, text=True)
(out / 'checks.log').write_text(result.stdout + result.stderr)
if result.returncode:
    print(result.stdout, file=sys.stderr)
result.check_returncode()
count = re.search(r'Restore links: (\d+) checks passed', result.stdout)
assert count, result.stdout
report = {'result': 'passed', 'checks': int(count.group(1)),
          'scope': 'Actual DataBackupService, Coach backup graph and persistent models; disposable macOS SwiftData stores',
          'source_sha256': {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in sources},
          'device_access': False, 'simulators': 0, 'real_records': False}
(out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
print(json.dumps({k: v for k, v in report.items() if k != 'source_sha256'}, indent=2))
