# Testing Pace & Plates

[Documentation](README.md) · [Upgrade report](Release/runtime-upgrade-qa-2026-12-14.md)

Run commands from the repository root on macOS with Xcode installed. The SwiftData checks use disposable stores. The Python runners use Xcode at `/Applications/Xcode.app` and accept an optional `--output` directory for logs.

After changing which runs can complete a running plan, run `python3 -B scripts/run_workout_statistics_checks.py`.

## Start with the affected code

If you changed how the upgrade from 2.5 checks its copies, also run `python3 -B scripts/run_upgrade_digest_checks.py`. It confirms that recovery journals already saved on phones still match.

| If you changed | Run |
| --- | --- |
| Remove All Duplicates or the rule for equal runs, weights and workouts | `python3 -B scripts/run_duplicate_removal_checks.py` |
| Workout history, templates, units or exercise estimates | `python3 -B scripts/run_workout_statistics_checks.py` |
| What the AI running plan is told about past runs and weight | `python3 -B scripts/run_prompt_checks.py` runs on this Mac and in temporary iOS 26.0, 26.5 and 27.0 simulators |
| The last-set hint or an exercise's Recent History | `python3 -B scripts/run_exercise_lookup_checks.py` runs on this Mac and in temporary iOS 26.0, 26.5 and 27.0 simulators |
| Which planned session Home's Today card shows | `python3 -B scripts/run_today_card_checks.py` |
| Saving a workout or recovering a draft | `bash scripts/test-workout-save.sh` |
| Restoring watch or cardio inbox items from a backup | `python3 -B scripts/run_backup_inbox_checks.py` (`--against REF` also compares with an earlier restore) |
| Coach models and persistence rules | `python3 -B scripts/run_coach_repository_checks.py` |
| Restoring a backup, or how restored rows are linked | `python3 -B scripts/run_restore_link_checks.py` |
| Run detail route preparation or its elevation and heart-rate charts | `bash scripts/test-elevation-profile.sh` |
| Place names in the activity list | `bash scripts/test-map-search.sh` |
| Coach reminders | `python3 -B scripts/run_coach_reminder_checks.py` |
| Searching workout history. `--ios` covers every installed iOS runtime from 26.0 in temporary simulators | `python3 -B scripts/run_history_search_checks.py --ios` |
| Wearable workout matching or the inbox badge | `python3 -B scripts/run_wearable_inbox_checks.py` |
| Cardio Health sync, attempt times, its refresh batches or which Health data it reads | `python3 -B scripts/run_cardio_sync_checks.py` |

After changing how a planned Coach run is recorded or recovered, run `python3 -B scripts/run_coach_run_checkpoint_checks.py`.


## Exercise the UI

Use a disposable simulator. These tests reset state and seed synthetic history. In Xcode, select **WorkingOut**, open the Test navigator with **⌘6** and choose the class or method to run.

| Scenario | XCTest selection |
| --- | --- |
| Search, set editing, strength badges and Dynamic Type | [ExerciseCatalogPickerUITests](../WorkingOutUITests/ExerciseCatalogPickerUITests.swift) |
| Open a retained copy, add missing records and relaunch | [RetainedHistoryRecoveryUITests](../WorkingOutUITests/RetainedHistoryRecoveryUITests.swift) |
| Continue with local history, retry a Health write and reopen | [NonblockingHistoryUITests](../WorkingOutUITests/NonblockingHistoryUITests.swift) |
| Run rows, wearable counts and Files import | [WorkingOutUITests](../WorkingOutUITests/WorkingOutUITests.swift) |

After changing the streaks sent to Game Center, run `python3 -B scripts/run_streak_report_checks.py`. It runs on this Mac and in temporary iOS 26.0, 26.5 and 27.0 simulators.

For a focused command-line check, use `xcrun simctl list devices available` to find the simulator ID and set `SIMULATOR_ID` in your shell. This example checks that editing a set refreshes the picker even when the number of sets stays the same.

```sh
xcodebuild test -project "Pace & Plates.xcodeproj" -scheme WorkingOut \
  -destination "platform=iOS Simulator,id=${SIMULATOR_ID:?Set SIMULATOR_ID}" \
  -parallel-testing-enabled NO \
  -only-testing:WorkingOutUITests/ExerciseCatalogPickerUITests/testSameCountEditRefreshesReopenedPicker
```

After changing which runs the Cardio Inbox loads, run `python3 -B scripts/run_wearable_inbox_checks.py`.

For layout changes, check both iPhone and iPad. For upgrades, record the starting version, storage layout and whether records survive a second launch. Keep live iCloud sync, real Health data and App Store installation checks separate from simulator results.

After changing what an AI plan reads or how exercise baselines are worked out, run `python3 -B scripts/run_ai_plan_checks.py`. It compares the results with the reads it replaced, on this Mac and in temporary iOS 26.0, 26.5 and 27.0 simulators.
