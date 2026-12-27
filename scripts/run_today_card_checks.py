#!/usr/bin/env python3
"""Check which planned session Home's Today card picks, against the rule in plain Swift.

HomeTodayCard.swift is a view, so only its HomePlanSchedule block is compiled here.
"""
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
card = (ROOT / 'WorkingOut/Features/Home/HomeTodayCard.swift').read_text()
block = re.search(r'^enum HomePlanSchedule \{\n.*?^\}\n', card, re.M | re.S)
assert block, 'HomePlanSchedule is no longer in HomeTodayCard.swift'
env = dict(os.environ, DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer')
with tempfile.TemporaryDirectory(prefix='today-card-') as folder:
    out = Path(folder)
    (out / 'HomePlanSchedule.swift').write_text('import Foundation\nimport SwiftData\n\n' + block.group(0))
    (out / 'main.swift').write_text((ROOT / 'scripts/today_card_checks.swift').read_text())
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-module-cache-path', str(out / 'cache'),
                    str(out / 'main.swift'), str(out / 'HomePlanSchedule.swift'),
                    str(ROOT / 'WorkingOut/Models/TrainingPlan.swift'), str(ROOT / 'WorkingOut/Models/PlannedSession.swift'),
                    '-o', str(out / 'checks')], env=env, check=True)
    subprocess.run([str(out / 'checks')], env=env, check=True)
    log = subprocess.run([str(out / 'checks'), '--one-row', '-com.apple.CoreData.SQLDebug', '1'],
                         env=env, check=True, capture_output=True, text=True).stderr
    rows = [int(n) for n in re.findall(r'for (\d+) rows', log.split('BEGIN CARD')[1].split('END CARD')[0])]
    assert 1 <= len(rows) <= 3 and sum(rows) == 1, f'the card loaded {rows} rows, expected one session in at most three queries'
print(f'Today card: one session loaded in {len(rows)} queries from a plan of 84')
