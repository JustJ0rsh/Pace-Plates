#!/usr/bin/env python3
"""Check that upgrade digests still match the ones saved in recovery journals.

Compiles the app's digest, copy and iCloud restoration code for macOS and runs it
on made-up stores in a temporary folder. No simulator, device, network or real data.
"""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from persistence_controller_shim import write_shim

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'WorkingOut'
SOURCES = [*sorted(p for p in (APP / 'Models').glob('*.swift') if '@Model' in p.read_text()), *(APP / p for p in [
    'Models/ScheduledRunTarget.swift', 'Models/RunCoordinate.swift',
    'Features/Coach/Domain/CoachProgramDocument.swift', 'Features/Coach/Domain/CoachPlanValidator.swift',
    'Features/Coach/Domain/CoachSchedule.swift', 'Features/Coach/Execution/CoachExecutionState.swift',
    'Data/CoachPersistence.swift', 'Data/LocalHistoryContinuation.swift', 'Data/CoachLocalOwnership.swift',
    'Data/CoachLocalOwnership+Assets.swift', 'Data/CoachSQLiteReadSnapshot.swift', 'Data/CloudHistoryReplay.swift',
    'Data/CloudSyncRestoration.swift', 'Services/RunRecoveryStore.swift'])]
DIGESTS = APP / 'Data/CoachLocalOwnership+Migration.swift'

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output', type=Path, help='keep the build and logs here')
args = parser.parse_args()
with tempfile.TemporaryDirectory(prefix='pace-upgrade-digest-') as temporary:
    out = (args.output or Path(temporary)).resolve()
    out.mkdir(parents=True, exist_ok=True)
    # The two digest functions are private. Open them in a copy; their code is unchanged.
    text = DIGESTS.read_text()
    for name in ('tableDigest', 'hash'):
        assert text.count(f'private static func {name}(') == 1, f'{name} moved; update this check'
        text = text.replace(f'private static func {name}(', f'static func {name}(')
    copy = out / DIGESTS.name
    copy.write_text(text)
    env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')
    program = out / 'upgrade-digest-checks'
    for name, command in [
        ('compile', ['xcrun', '--sdk', 'macosx', 'swiftc', '-swift-version', '5', '-module-cache-path', out / 'module-cache', *SOURCES, copy,
                     write_shim(ROOT, out), ROOT / 'scripts/upgrade_digest_checks.swift', '-o', program]),
        ('checks', [program])]:
        result = subprocess.run([str(part) for part in command], env=env, capture_output=True, text=True)
        (out / f'{name}.log').write_text(result.stdout + result.stderr)
        if result.returncode:
            print(result.stdout[-4000:] + '\n'.join(l for l in result.stderr.splitlines() if 'error' in l)[-4000:])
            sys.exit(result.returncode)
print(result.stdout.strip())
