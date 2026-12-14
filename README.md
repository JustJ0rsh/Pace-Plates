<p align="center">
  <img src="WorkingOut/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="80" alt="">
</p>

<h1 align="center">Pace &amp; Plates</h1>

<p align="center">
  Plan your training, log each set and run, and follow your progress on iPhone and iPad.
</p>

<p align="center">
  <a href="#run-the-app">Run the app</a> ·
  <a href="Docs/README.md">Documentation</a> ·
  <a href="Docs/Testing.md">Testing</a> ·
  <a href="PRIVACY.md">Privacy</a>
</p>

<p align="center">
  <img src="AppStoreScreenshots/2.5/final/01-your-fitness.png" width="23%" alt="Home with today's run and quick logging">
  <img src="AppStoreScreenshots/2.5/final/02-every-rep.png" width="23%" alt="Workout history and daily lifting volume">
  <img src="AppStoreScreenshots/2.5/final/03-every-workout.png" width="23%" alt="Run history and distance by day">
  <img src="AppStoreScreenshots/2.5/final/05-plan-smarter.png" width="23%" alt="Coach with a weekly training plan">
</p>

<p align="center"><sub>Version 2.5 · <a href="AppStoreScreenshots/2.5/README.md">iPhone and iPad screenshots</a></sub></p>

## Run the app

Use Xcode with the iOS SDK and an iPhone or iPad simulator running **iOS or iPadOS 26.0 or later**. The app uses SwiftUI and SwiftData.

```sh
open "Pace & Plates.xcodeproj"
```

Select the **WorkingOut** scheme, choose the simulator, and press **⌘R**. Use a disposable simulator for [UI tests](Docs/Testing.md) that reset app history.

Built-in plan generation uses Apple Intelligence on supported devices. [AIProviderManager](WorkingOut/Services/AIProviderManager.swift) checks model availability at runtime. You can also [import a Coach plan](WorkingOut/Resources/Coach/example-coach-plan.json).

## Find your way around

| Area | Start here |
| --- | --- |
| App launch and tabs | [App](WorkingOut/App) and [Home](WorkingOut/Features/Home) |
| Exercise picker, sets and templates | [Workouts](WorkingOut/Features/Workouts) and [workout statistics](WorkingOut/Services/WorkoutStatistics.swift) |
| Routes, splits and Live Activities | [Runs](WorkingOut/Features/Runs) and [RunningWidget](RunningWidget) |
| Programs, sessions and check-ins | [Coach](WorkingOut/Features/Coach) and the [program format](WorkingOut/Resources/Coach/coach-json-contract.md) |
| Weigh-ins and trends | [Weight](WorkingOut/Features/Weight) |
| Storage and recovery | [Models](WorkingOut/Models), [persistence](WorkingOut/Data) and [upgrade QA](Docs/Release/runtime-upgrade-qa-2026-12-14.md) |

Core history can sync through private iCloud. Additional Coach details and app-owned progress photos stay on the device. To move those records, export a history backup and include photos if needed. See [privacy and storage](PRIVACY.md) for details.
