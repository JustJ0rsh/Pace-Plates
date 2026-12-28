# Testing Pace & Plates

[Documentation](README.md) · [Upgrade report](Release/runtime-upgrade-qa-2026-12-14.md)

Run commands from the repository root on macOS with Xcode installed. The SwiftData checks use disposable stores. The Python runners use Xcode at `/Applications/Xcode.app` and accept an optional `--output` directory for logs.

## Start with the affected code

| If you changed | Run |
| --- | --- |
| Workout history, templates, units or exercise estimates | `python3 -B scripts/run_workout_statistics_checks.py` |
| The last-set hint or an exercise's Recent History | `python3 -B scripts/run_exercise_lookup_checks.py` runs on this Mac and in temporary iOS 26.0, 26.5 and 27.0 simulators |
| Saving a workout or recovering a draft | `bash scripts/test-workout-save.sh` |
| Coach models and persistence rules | `python3 -B scripts/run_coach_repository_checks.py` |
| Run detail route preparation or its elevation and heart-rate charts | `bash scripts/test-elevation-profile.sh` |
| Coach reminders | `python3 -B scripts/run_coach_reminder_checks.py` |
| Wearable workout matching or the inbox badge | `python3 -B scripts/run_wearable_inbox_checks.py` |

### Backup export and restore

`python3 -B scripts/run_backup_size_checks.py` backs up and restores synthetic histories of 1, 4 and 10 years, prints the time and peak memory, and refuses damaged files. Add `--ios 26.0 26.5 27.0` for temporary simulators, or `--against origin/main` to exchange files with an earlier version. `--years 1` is quicker. The longest history needs about 1.5 GB of free disk space.

## Exercise the UI

Use a disposable simulator. These tests reset state and seed synthetic history. In Xcode, select **WorkingOut**, open the Test navigator with **⌘6** and choose the class or method to run.

| Scenario | XCTest selection |
| --- | --- |
| Search, set editing, strength badges and Dynamic Type | [ExerciseCatalogPickerUITests](../WorkingOutUITests/ExerciseCatalogPickerUITests.swift) |
| Open a retained copy, add missing records and relaunch | [RetainedHistoryRecoveryUITests](../WorkingOutUITests/RetainedHistoryRecoveryUITests.swift) |
| Continue with local history, retry a Health write and reopen | [NonblockingHistoryUITests](../WorkingOutUITests/NonblockingHistoryUITests.swift) |
| Run rows, wearable counts and Files import | [WorkingOutUITests](../WorkingOutUITests/WorkingOutUITests.swift) |

For a focused command-line check, use `xcrun simctl list devices available` to find the simulator ID and set `SIMULATOR_ID` in your shell. This example checks that editing a set refreshes the picker even when the number of sets stays the same.

```sh
xcodebuild test -project "Pace & Plates.xcodeproj" -scheme WorkingOut \
  -destination "platform=iOS Simulator,id=${SIMULATOR_ID:?Set SIMULATOR_ID}" \
  -parallel-testing-enabled NO \
  -only-testing:WorkingOutUITests/ExerciseCatalogPickerUITests/testSameCountEditRefreshesReopenedPicker
```

For layout changes, check both iPhone and iPad. For upgrades, record the starting version, storage layout and whether records survive a second launch. Keep live iCloud sync, real Health data and App Store installation checks separate from simulator results.
