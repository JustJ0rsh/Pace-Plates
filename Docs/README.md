# Documentation

[Project overview](../README.md) · [Testing](Testing.md) · [Privacy](../PRIVACY.md) · [Archive](Archive/README.md)

## Build and test

- [Run Pace & Plates](../README.md#run-the-app) with the shared Xcode scheme.
- [Choose a test suite](Testing.md) for workouts, Coach, history recovery or UI changes.
- [Review the upgrade results](Release/runtime-upgrade-qa-2026-12-14.md) for the 2.5.4 baseline and performance changes. The report identifies the source versions tested and gaps in coverage.

## Work on a feature

| Task | References |
| --- | --- |
| Change the appearance | [Shared components](../WorkingOut/Components) · [Theme](../WorkingOut/Theme/AppTheme.swift) · [Assets](../WorkingOut/Assets.xcassets) |
| Import a Coach plan | [Format and validation rules](../WorkingOut/Resources/Coach/coach-json-contract.md) · [JSON schema](../WorkingOut/Resources/Coach/coach-plan-v1.schema.json) · [Example plan](../WorkingOut/Resources/Coach/example-coach-plan.json) |
| Change the exercise picker | [Picker UI](../WorkingOut/Features/Workouts/ExerciseCatalogSheet.swift) · [Strength summaries](../WorkingOut/Services/ExerciseCatalogStrength.swift) · [Picker tests](../WorkingOutUITests/ExerciseCatalogPickerUITests.swift) |
| Investigate wearable imports | [Workout inbox](../WorkingOut/Services/WearableWorkoutInboxService.swift) · [Cardio inbox](../WorkingOut/Services/CardioWorkoutInboxService.swift) |
| Review Coach storage | [Coach engineering notes](Coach/README.md) · [Portable backups](Coach/portable-backup-physical-identities-v6.md) |
| Trace a recovery | [Startup](../WorkingOut/Data/PersistenceController.swift) · [Saved copies](../WorkingOut/Data/RetainedHistoryRecovery.swift) · [Continue locally](../WorkingOut/Data/LocalHistoryContinuation.swift) |

## Release materials

- **Release notes** · [2.5.4](Release/release-notes-2.5.4.txt) · [2.5.3](Release/release-notes-2.5.3.txt) · [2.5](Release/release-notes-2.5.txt)
- **App Store** · [2.5 description](Release/app-store-description-2.5.txt) · [iPhone and iPad artwork](../AppStoreScreenshots/2.5/README.md)
- **Earlier work** · [Design notes, experiments and setup guides](Archive/README.md)

Keep new developer guides in `Docs/` and link them here. Put dated release evidence in [Release](Release) and superseded plans in [Archive](Archive/README.md).
