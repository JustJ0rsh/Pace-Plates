#!/usr/bin/env python3
"""Back up and restore short and very long synthetic histories, and refuse damaged or hostile files.

Runs on this Mac by default. --ios adds a temporary simulator for each version.
--against REF also builds the backup code at that Git revision and checks that each
version reads the other's files. Large files are made one at a time and removed.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from persistence_controller_shim import write_shim

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output', type=Path, help='folder for logs; test data in it is removed')
parser.add_argument('--years', nargs='*', type=int, default=[1, 4, 10], choices=[1, 4, 10], help='long histories to back up and restore')
parser.add_argument('--ios', nargs='*', default=[], help='iOS versions to run too, such as 26.0 26.5 27.0')
parser.add_argument('--against', metavar='REF', help='also exchange files with the code at this Git revision')
args = parser.parse_args()
out = (args.output or Path(tempfile.mkdtemp(prefix='backup-size-'))).resolve()
out.mkdir(parents=True, exist_ok=True)
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')
MAIN = 'scripts/backup_size_checks.swift'
SOURCES = [f'WorkingOut/{path}.swift' for path in [
    'Models/ScheduledRunTarget', 'Models/RunCoordinate', 'Data/CoachPersistence', 'Data/LocalHistoryContinuation',
    'Data/CoachLocalOwnership', 'Data/CoachLocalOwnership+Assets', 'Data/CoachLocalOwnership+Migration', 'Data/CoachSQLiteReadSnapshot',
    'Features/Coach/Domain/CoachProgramDocument', 'Features/Coach/Domain/CoachPlanValidator', 'Features/Coach/Domain/CoachSchedule',
    'Features/Coach/Execution/CoachExecutionState', 'Features/Coach/Execution/CoachPreviousResults',
    'Features/Coach/Data/CoachBackupGraph', 'Features/Coach/Data/BackupPhysicalGraph', 'Features/Coach/Data/CoachHistoryArchive',
    'Features/Coach/Data/CoachPhotoStore', 'Services/DataBackupService', 'Services/RunRecoveryStore',
    'Services/WearableWorkoutInboxService', 'Services/CardioWorkoutInboxService', 'Services/CardioHealthRefreshPolicy',
    'Services/HealthKitManager', 'Services/UnitConverter', 'Services/PersistenceSave']]


def build(name, root, sdk, target, *flags):
    models = sorted(p for p in (root / 'WorkingOut/Models').glob('*.swift') if '@Model' in p.read_text())
    work = out / name
    work.mkdir(exist_ok=True)
    log = work / 'compile.log'
    command = ['xcrun', '--sdk', sdk, 'swiftc', '-O', '-wmo', '-swift-version', '5', '-D', 'DEBUG', *flags, '-target', target,
               '-module-cache-path', str(work / 'modules'), *map(str, [*models, *(root / p for p in SOURCES), ROOT / MAIN, write_shim(root, work)]),
               '-o', str(work / 'checks')]
    with log.open('w') as output:
        if subprocess.run(command, env=env, stdout=output, stderr=subprocess.STDOUT).returncode:
            raise SystemExit(f'The {name} build failed. See {log}')
    return work / 'checks'


class Host:
    """Runs one command per process, so each peak memory figure starts clean."""
    def __init__(self, name, device, part):
        self.name, self.device, self.log = name, device, out / f'{name.replace(" ", "-")}-{part}.log'
        self.root = out / 'data' / part
        shutil.rmtree(self.root, ignore_errors=True)
        (self.root / 'tmp').mkdir(parents=True)

    def run(self, binary, *command):
        # A private home and temporary folder, so parts can run together and leftovers are easy to see.
        folders = {'BACKUP_CHECK_ROOT': str(self.root), 'CFFIXED_USER_HOME': str(self.root)}
        prefix = ['xcrun', 'simctl', 'spawn', self.device] if self.device else []
        if self.device:
            folders = {f'SIMCTL_CHILD_{key}': value for key, value in folders.items()}
        result = subprocess.run([*prefix, str(binary), *map(str, command), '-com.apple.CoreData.Logging.stderr', '0'],
                                env={**env, **folders}, capture_output=True, text=True)
        with self.log.open('a') as log:
            log.write(f'$ {" ".join(map(str, command))}\n{result.stdout}{result.stderr}\n')
        if result.returncode:
            raise SystemExit(f'{self.name}: {command[0]} failed\n{result.stdout[-3000:]}{result.stderr[-3000:]}')
        return result.stdout.strip()


def remove(*paths):
    for path in paths:
        shutil.rmtree(path) if path.is_dir() else path.unlink(missing_ok=True)


def records(archive):
    """Header and every row's exact values. Row order follows SwiftData's ID text, which changes at each launch."""
    data = archive.read_bytes()
    start = 19 + int.from_bytes(data[11:19], 'big')
    rest = json.loads(data[start:], parse_float=str, parse_int=str)
    del rest['exportedAt']
    # These name rows by that same ID text; the small checks compare them inside one launch.
    rest['physicalRecords'] = len(rest.pop('physicalRecords', {}).get('rows', []))
    rest.update({f'coach.{name}': rows for name, rows in rest.pop('coach').items()})
    return data[:11], {name: sorted(json.dumps(row, sort_keys=True) for row in rows) if isinstance(rows, list) else rows for name, rows in rest.items()}


def long_history(host, binary, years, earlier=None, repeated=False):
    label = f'{host.name}: {years} years' + (' with a repeated ID' if repeated else '')
    source, copy, archive = host.root / 'source', host.root / 'copy', host.root / 'long.pacebackup'
    try:
        host.run(binary, 'seed', source / 'default.store', years, *(['repeated'] if repeated else []))
        original = host.run(binary, 'digest', source / 'default.store')
        exported = host.run(binary, 'export', source / 'default.store', archive)
        print(f'{label}: {exported.splitlines()[0]}', flush=True)
        assert 'error=' not in exported and 'leftovers=0' in exported, exported
        if earlier:
            assert host.run(earlier, 'digest', source / 'default.store') == original, f'{label}: a different history was read'
            before = host.run(earlier, 'export', source / 'default.store', host.root / 'earlier.pacebackup')
            print(f'{label}: earlier {before.splitlines()[0]}', flush=True)
            if 'error=' not in before:
                assert records(archive) == records(host.root / 'earlier.pacebackup'), f'{label}: the records are not the same as before'
        imported = host.run(binary, 'import', archive, copy / 'default.store')
        print(f'{label}: {imported.splitlines()[0]}', flush=True)
        assert 'error=' not in imported and 'leftovers=0' in imported, imported
        assert host.run(binary, 'digest', copy / 'default.store') == original, f'{label}: the restored history differs'
        again = host.run(binary, 'import', archive, copy / 'default.store')
        print(f'{label}: second {again.splitlines()[0]}', flush=True)
        assert 'error=' not in again and host.run(binary, 'digest', copy / 'default.store') == original, f'{label}: a repeated restore changed the history'
        if earlier:
            remove(copy)
            old = host.run(earlier, 'import', archive, copy / 'default.store')
            print(f'{label}: earlier {old}'.replace('\n', ' '), flush=True)
            if archive.stat().st_size < 64 * 1024 * 1024:
                assert host.run(earlier, 'digest', copy / 'default.store') == original, f'{label}: the earlier version restored something else'
            else:
                assert 'error=' in old and 'leftovers=0 runs=0' in old, old
            saved = host.root / 'earlier.pacebackup'
            if saved.exists():
                remove(copy)
                host.run(binary, 'import', saved, copy / 'default.store')
                assert host.run(binary, 'digest', copy / 'default.store') == original, f'{label}: an earlier backup restored something else'
    finally:
        remove(source, copy, archive, host.root / 'earlier.pacebackup')


def small_checks(host, binary):
    result = host.run(binary, 'checks')
    count = re.search(r'Backup size: (\d+) checks passed', result)
    assert count, result
    print(f'{host.name}: {count.group(1)} checks passed', flush=True)


def old_limit(host, binary, earlier):
    """Records of exactly 64 MiB still open in the earlier version; one byte more must be refused whole."""
    host.run(binary, 'edge', host.root)
    for name, expected in [('under', 'leftovers=0 runs=49'), ('over', 'leftovers=0 runs=0')]:
        result = host.run(earlier, 'import', host.root / f'{name}.pacebackup', host.root / name / 'default.store')
        assert expected in result and ('error=' in result) == (name == 'over'), result
        print(f'{host.name}: earlier version, just {name} the old limit: {result}'.replace('\n', ' '), flush=True)


def run_host(name, binary, earlier=None, device=None):
    """The small checks run beside the long histories, which take turns because of their size."""
    with ThreadPoolExecutor() as pool:
        small = pool.submit(small_checks, Host(name, device, 'small'), binary)
        for years, repeated in [(years, False) for years in args.years] + [(years, True) for years in args.years if years < 10]:
            long_history(Host(name, device, 'long'), binary, years, earlier, repeated)
        if earlier:
            old_limit(Host(name, device, 'long'), binary, earlier)
        small.result()


def simctl(*command, **options):
    return subprocess.run(['xcrun', 'simctl', *command], env=env, capture_output=True, text=True, **options)


runtimes = {r['version']: r['identifier'] for r in json.loads(simctl('list', 'runtimes', '-j', check=True).stdout)['runtimes']
            if r['isAvailable'] and r['platform'] == 'iOS'} if args.ios else {}
missing = [version for version in args.ios if version not in runtimes]
if missing:
    parser.error(f'iOS {", ".join(missing)} is not installed. Add it in Xcode > Settings > Components.')
try:
    with ThreadPoolExecutor() as pool:
        mac = pool.submit(build, 'mac', ROOT, 'macosx', 'arm64-apple-macos26.0')
        ios = pool.submit(build, 'ios', ROOT, 'iphonesimulator', 'arm64-apple-ios26.0-simulator') if args.ios else None
        old = None
        if args.against:
            tree = out / 'earlier-source'
            tree.mkdir(exist_ok=True)
            files = subprocess.run(['git', '-C', str(ROOT), 'archive', args.against, 'WorkingOut/Models', 'WorkingOut/Data/PersistenceController.swift', *SOURCES],
                                   capture_output=True, check=True).stdout
            subprocess.run(['tar', '-x', '-C', str(tree)], input=files, check=True)
            old = pool.submit(build, 'earlier', tree, 'macosx', 'arm64-apple-macos26.0', '-D', 'EARLIER')
    run_host('macOS', mac.result(), old.result() if old else None)
    for version in args.ios:
        # A new simulator each time, so nobody's data or running tests are touched.
        device = simctl('create', f'10WH-backup-{version}', 'com.apple.CoreSimulator.SimDeviceType.iPhone-17', runtimes[version], check=True).stdout.strip()
        try:
            simctl('bootstatus', device, '-b', check=True)
            run_host(f'iOS {version}', ios.result(), device=device)
        finally:
            simctl('shutdown', device)
            simctl('delete', device, check=True)
finally:
    shutil.rmtree(out / 'data', ignore_errors=True)
print(f'Passed. Logs: {out}')
