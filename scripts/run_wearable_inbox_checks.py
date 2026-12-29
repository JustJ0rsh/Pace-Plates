#!/usr/bin/env python3
"""Run the wearable inbox against real models in disposable stores, counting row comparisons."""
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
out = (args.output or Path(tempfile.mkdtemp(prefix='wearable-inbox-'))).resolve()
out.mkdir(parents=True, exist_ok=True)
sources = sorted(p for p in (ROOT / 'WorkingOut/Models').glob('*.swift') if '@Model' in p.read_text())
sources += [ROOT / path for path in [
    'WorkingOut/Data/CoachPersistence.swift', 'WorkingOut/Models/ScheduledRunTarget.swift',
    'WorkingOut/Models/RunCoordinate.swift',
    'WorkingOut/Features/Coach/Execution/CoachExecutionState.swift',
    'WorkingOut/Features/Coach/Domain/CoachProgramDocument.swift',
    'WorkingOut/Services/UnitConverter.swift', 'WorkingOut/Services/PersistenceSave.swift',
    'WorkingOut/Services/CardioHealthRefreshPolicy.swift', 'WorkingOut/Services/HealthKitManager.swift',
    'WorkingOut/Services/WearableWorkoutInboxService.swift', 'WorkingOut/Services/CardioWorkoutInboxService.swift',
    'scripts/cardio_inbox_run_checks.swift', 'scripts/wearable_inbox_checks.swift']]
# This isolated fixture never activates a continued-history store.
stub = out / 'LocalHistoryContinuationFixture.swift'
stub.write_text('import Foundation\nenum LocalHistoryContinuation { static var activeDirectory: URL? { nil } }\n')
# The elevation helper lives inside a SwiftUI file that cannot compile here, so copy it from source.
view = (ROOT / 'WorkingOut/Features/Runs/RunLogView.swift').read_text()
helpers = re.findall(r'^struct ElevationCalculator \{\n.*?^\}\n', view, re.M | re.S)
assert len(helpers) == 1, 'RunLogView.swift: expected one ElevationCalculator'
elevation = out / 'ElevationCalculatorFixture.swift'
tracker = (ROOT / 'WorkingOut/Features/Runs/RunTrackingView.swift').read_text()
thinning = re.findall(r'^    nonisolated static func downsampleRouteForStorage.*?^    \}\n', tracker, re.M | re.S)
assert len(thinning) == 1, 'RunTrackingView.swift: expected one downsampleRouteForStorage'
elevation.write_text('import CoreLocation\nimport Foundation\n' + helpers[0] + 'enum RunTracker {\n' + thinning[0] + '}\n')
compile_sources = [*sources, stub, elevation, write_shim(ROOT, out)]
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')
command = ['xcrun', 'swiftc', '-swift-version', '5', '-D', 'DEBUG', '-module-cache-path', str(out / 'module-cache'),
           *map(str, compile_sources), '-o', str(out / 'wearable-inbox-checks')]
with (out / 'compile.log').open('w') as log:
    subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
result = subprocess.run([str(out / 'wearable-inbox-checks')], env=env, capture_output=True, text=True)
(out / 'checks.log').write_text(result.stdout + result.stderr)
if result.returncode:
    print(result.stdout, file=sys.stderr)
result.check_returncode()
count = re.search(r'Wearable inbox: (\d+) checks passed', result.stdout)
assert count, result.stdout
report = {'result': 'passed', 'checks': int(count.group(1)),
          'scope': 'Actual WearableWorkoutInboxService, CardioWorkoutInboxService and persistent models; disposable macOS SwiftData stores',
          'source_sha256': {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in sources},
          'device_access': False, 'simulators': 0, 'real_records': False}
(out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
print(json.dumps({k: v for k, v in report.items() if k != 'source_sha256'}, indent=2))
