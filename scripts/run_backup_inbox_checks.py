#!/usr/bin/env python3
"""Check that restoring inbox items by lookup gives the same rows as comparing every pair.

The shipped restore is compared with a copy that can switch the lookup off, count
comparisons, or carry a deliberate fault. Every fault must be noticed.

SwiftData can return unsorted rows in a different order each time, and the restore
uses that order to settle ties. Each version therefore gets its two inbox fetches in
the same known order; nothing else in the shipped source is changed.
"""
import argparse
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
RESTORE = 'WorkingOut/Services/DataBackupService.swift'
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--output', type=Path)
parser.add_argument('--cases', type=int, default=1500)
parser.add_argument('--seed', type=int, default=1)
parser.add_argument('--against', metavar='REF', help='also compare with the restore at this Git revision')
args = parser.parse_args()
out = (args.output or Path(tempfile.mkdtemp(prefix='backup-inbox-'))).resolve()
out.mkdir(parents=True, exist_ok=True)


def with_known_fetch_order(source: str) -> str:
    for rows, model in [('existingInboxItems', 'HealthWorkoutInboxItem'), ('existingCardioInboxItems', 'CardioWorkoutInboxItem')]:
        fetch = re.compile(rf'({rows} = )(try context\.fetch\(\s*FetchDescriptor<{model}>\(\)\s*\))')
        source, found = fetch.subn(r'\1InboxFetchOrder.apply(\2)', source)
        assert found == 1, f'expected one fetch of {rows}, found {found}'
    return source


def restore_enum(source: str, name: str) -> str:
    marker = '@MainActor\nenum DataBackupService {'
    assert source.count(marker) == 1 and source.rstrip().endswith('\n}'), 'DataBackupService must be the last declaration'
    return 'import Foundation\nimport SwiftData\n\n' + marker.replace('DataBackupService', name) + source.split(marker)[1]


def switchable_copy(source: str) -> str:
    text = restore_enum(source, 'InboxRestoreCopy')

    def edit(old: str, new: str) -> None:
        nonlocal text
        assert text.count(old) == 1, f'expected once in {RESTORE}, found {text.count(old)}: {old}'
        text = text.replace(old, new)

    edit('private static var restoreInProgress = false', '''private static var restoreInProgress = false
    nonisolated(unsafe) static var exhaustive = false
    nonisolated(unsafe) static var fault = ""
    nonisolated(unsafe) static var comparisons = 0
    nonisolated private static func keeps(_ key: InboxMatchKey) -> Bool {
        fault.isEmpty || !"\\(key)".hasPrefix(fault + "(")
    }''')
    # Without the lookup: try every row and every backup item.
    edit('keys.reduce(into: Set<Int>())', '''if InboxRestoreCopy.exhaustive { return rowsByPosition.sorted { $0.key < $1.key }.map(\\.value) }
            return keys.reduce(into: Set<Int>())''')
    edit('in inboxDTOIndicesByKey[key] ?? []', 'in (exhaustive ? Array(inboxDTOs.indices) : inboxDTOIndicesByKey[key] ?? [])')
    # Faults: a missing key, wrong order, or keys left stale after a merge.
    edit('for key in keys { inboxDTOIndicesByKey', 'for key in keys where keeps(key) { inboxDTOIndicesByKey')
    edit('for key in keys(row) { positionsByKey', 'for key in keys(row) where InboxRestoreCopy.keeps(key) { positionsByKey')
    edit('.sorted()\n                .compactMap { rowsByPosition[$0] }',
         '.sorted { InboxRestoreCopy.fault == "order" ? $0 > $1 : $0 < $1 }\n                .compactMap { rowsByPosition[$0] }')
    edit('mutating func index(_ row: Row) {', '''mutating func index(_ row: Row) {
            if InboxRestoreCopy.fault == "stale", positions[ObjectIdentifier(row)] != nil { return }''')
    # Faults: a new match rule that has no key.
    for rule, left, right in [('func cardioItemsMatch(', 'lhs', 'rhs'), ('func cardioItemMatchesDTO(', 'item', 'dto')]:
        assert text.count(rule) == 1, rule
        head, tail = text.split(rule)
        first = f'if {left}.id == {right}.id {{ return true }}'
        assert first in tail[:300], f'{rule} must start with the id rule'
        text = head + rule + tail.replace(first, f'''InboxRestoreCopy.comparisons += 1
            if fault == "cardioRule", abs({left}.startDate.timeIntervalSince({right}.startDate)) < 60 {{ return true }}
            {first}''', 1)
    edit('let candidateUUIDs = knownHealthWorkoutUUIDs(', 'comparisons += 1\n                    let candidateUUIDs = knownHealthWorkoutUUIDs(')
    edit('let itemUUIDs = knownHealthWorkoutUUIDs(', 'comparisons += 1\n                    let itemUUIDs = knownHealthWorkoutUUIDs(')
    near = 'fault == "watchRule" && abs({}.startDate.timeIntervalSince(inboxDTOs[seedIndex].startDate)) < 60'
    edit('guard sharesUUID || sharesID else {', f'guard sharesUUID || sharesID || ({near.format("inboxDTOs[candidateIndex]")}) else {{')
    edit('guard combinedIDs.contains(item.id) || sharesUUID else {',
         f'guard combinedIDs.contains(item.id) || sharesUUID || ({near.format("item")}) else {{')
    return text


sources = sorted(p for p in (ROOT / 'WorkingOut/Models').glob('*.swift') if '@Model' in p.read_text())
sources += [ROOT / 'WorkingOut' / path for path in [
    'Models/ScheduledRunTarget.swift', 'Models/RunCoordinate.swift',
    'Data/CoachPersistence.swift', 'Data/LocalHistoryContinuation.swift', 'Data/CoachLocalOwnership.swift',
    'Data/CoachLocalOwnership+Assets.swift', 'Data/CoachLocalOwnership+Migration.swift',
    'Data/CoachSQLiteReadSnapshot.swift',
    'Features/Coach/Domain/CoachProgramDocument.swift', 'Features/Coach/Domain/CoachPlanValidator.swift',
    'Features/Coach/Domain/CoachSchedule.swift',
    'Features/Coach/Execution/CoachExecutionState.swift', 'Features/Coach/Execution/CoachPreviousResults.swift',
    'Features/Coach/Data/CoachBackupGraph.swift', 'Features/Coach/Data/BackupPhysicalGraph.swift',
    'Features/Coach/Data/CoachHistoryArchive.swift', 'Features/Coach/Data/CoachPhotoStore.swift',
    'Features/Coach/Data/CoachRepository.swift', 'Features/Coach/Data/CoachRepository+Schedule.swift',
    'Features/Coach/Data/CoachDeletionService.swift', 'Features/Coach/Data/CoachWeightRepository.swift',
    'Services/RunRecoveryStore.swift',
    'Services/WearableWorkoutInboxService.swift', 'Services/CardioWorkoutInboxService.swift',
    'Services/CardioHealthRefreshPolicy.swift', 'Services/HealthKitManager.swift',
    'Services/UnitConverter.swift', 'Services/PersistenceSave.swift']]
sources.append(ROOT / 'scripts/backup_inbox_checks.swift')
shipped = with_known_fetch_order((ROOT / RESTORE).read_text())
generated, flags = [out / 'DataBackupService.swift', out / 'InboxRestoreCopy.swift'], ['-D', 'DEBUG']
generated[0].write_text(shipped)
generated[1].write_text(switchable_copy(shipped))
generated.append(write_shim(ROOT, out))
if args.against:
    earlier = subprocess.run(['git', '-C', str(ROOT), 'show', f'{args.against}:{RESTORE}'],
                             capture_output=True, text=True, check=True).stdout
    generated.append(out / 'EarlierInboxRestore.swift')
    generated[-1].write_text(restore_enum(with_known_fetch_order(earlier), 'EarlierInboxRestore'))
    flags += ['-D', 'AGAINST_EARLIER']
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')
binary = out / 'backup-inbox-checks'
command = ['xcrun', '--sdk', 'macosx', 'swiftc', '-wmo', '-swift-version', '5', *flags, '-module-cache-path', str(out / 'module-cache'),
           *map(str, [*sources, *generated]), '-o', str(binary)]
with (out / 'compile.log').open('w') as log:
    if subprocess.run(command, env=env, stdout=log, stderr=subprocess.STDOUT).returncode:
        sys.exit(f'Compile failed. See {out / "compile.log"}')
result = subprocess.run([str(binary), str(args.seed), str(args.cases)], env=env, capture_output=True, text=True)
(out / 'checks.log').write_text(result.stdout + result.stderr)
if result.returncode:
    print(result.stdout[-6000:], result.stderr[-2000:], file=sys.stderr)
result.check_returncode()
count = re.search(r'Backup inbox: (\d+) checks passed', result.stdout)
assert count, result.stdout
print(result.stdout, end='')
report = {'result': 'passed', 'checks': int(count.group(1)), 'cases': args.cases, 'seed': args.seed,
          'against': args.against, 'device_access': False, 'simulators': 0, 'real_records': False}
(out / 'report.json').write_text(json.dumps(report, indent=2) + '\n')
