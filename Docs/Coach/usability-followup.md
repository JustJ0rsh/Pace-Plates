# Coach usability follow-up

This September 2026 snapshot covers discovery of planned workouts/runs, the ChatGPT import handoff, and Add Plan layout. The tests used synthetic programs. The workflows reached `main` in October through PR #9 as described in [the integration record](main-app-parity-2026-10-23.md).

## What changed and why

Imported programs already created pending schedule occurrences, but users had to find them through Coach's separate sections. Coach now presents one dashboard with clear links to plans and progress. Workouts and Runs show planned activity alongside their existing history, with an **All planned sessions** destination. These views reuse the same canonical occurrence UUIDs as Coach; viewing a prescription does not copy it into completed workout or run history.

Draft and phase controls were difficult to discover. Saved drafts now explain how to start, and session screens direct users to required plan or phase reviews. Readiness remains an explicit action: advancing the date or viewing a prescription cannot satisfy the gate.

The large Add Plan title crowded the first import row. An inline navigation title, shorter introduction, and separate **Paste Program JSON** and **Import JSON File** choices give those actions distinct space. The prompt flow explains the handoff to ChatGPT and back, and requests individual strength sets, structured running intervals, explicit weeks, and references that actually schedule each template. It includes the complete unchanged v1 schema and a format example, with self-contained generation rules instead of developer implementation instructions. Personal context remains opt-in; the app does not upload the prompt or saved tracking history.

File selection now validates locally and opens review automatically. Review shows scheduled workout/run counts, dated prescriptions, exercise matches, and reachable Start Plan / Save Draft actions. Exact duplicates offer Open Existing at the top. Successful saves have a prominent Open Program destination. Invalid input remains available for correction; unsupported fields or formats are not silently repaired.

Correctness fixes accompany the flow changes: separate-copy and draft-replacement choices cannot conflict; activation checks the active plan against the acknowledgement captured at the save tap; a deferred file-text notification cannot clear the matching validation result; and the saved screen resolves its program from live data so deletion cannot leave a stale Open link.

## Validation snapshot

The September result bundles record ten distinct passing UI journeys across the selected iOS 26.5 and iOS 27 runs, alongside 77 contract assertions and 157 disk-backed assertions.

| Check | Confirmed result |
| --- | --- |
| Foundation contract, strict validation, and expansion | 77 checks passed. |
| Disk-backed regression checks | 157 checks passed. |
| iOS 26.5 Add Plan | Title spacing and separate paste/file routes passed. |
| iOS 26.5 ChatGPT prompt | Preview, deliberate copy, and return to paste passed. |
| iOS 26.5 draft/duplicate lifecycle | Passed. |
| iOS 26.5 readiness | Explicit plan start and phase gate journey passed. |
| iOS 26.5 canonical run from Runs | Relaunch recovery and partial result journey passed. |
| iOS 26.5 native Files import | File selection, review, explicit exercise confirmation, activation, exact session IDs in both tabs and full lists, and deletion with no stale saved-program link all passed. |
| iOS 26.5 manual builder | Duplicate phase and save draft without creating completed activity passed. |
| iOS 26.5 strength execution | Opening from Workouts, recording a set, finishing, and seeing the original Coach session marked Done passed. |
| iOS 27 layout and prompt | Add Plan spacing, separate input routes, copy and return to paste all passed. |
| iOS 27 largest text | Manual builder validation remains reachable with the keyboard open; passed. |
| iOS 27 invalid JSON | Original text survives validation errors, can be corrected into a valid review, and canceling review saves nothing; passed. |

Earlier automation failures selected the filename text instead of its document cell, or trusted a switch as hittable while its thumb remained beneath the pinned footer. The tests now scroll the thumb into the visible content before tapping. The test now selects the actual cell/icon and checks enabled state. No fake file-import callback is used. See [import-guidance-validation.md](import-guidance-validation.md) for the checked-in fixture and test prerequisites, and [contract-validation.md](contract-validation.md) for repeatable domain checks.

Local evidence, under `.tmp/` (result bundles are validation artifacts, not checked-in source):

- `coach-usability-contract.log`: 77 contract assertions.
- `coach-usability-import-final.xcresult`: `testCoachPersistenceAndExecutionRegressions`, 157 disk-backed assertions. Other UI attempts in that bundle were corrected later.
- `coach-usability-flows-pass2.xcresult`: passing Add Plan, explicit readiness, and canonical run tests. Other attempts in that bundle were corrected later.
- `coach-usability-import-workout-pass4.xcresult`: passing prompt and draft/duplicate lifecycle tests. File and strength attempts were corrected later.
- `coach-usability-native-workout-pass6.xcresult`: all three selected tests passed: manual builder, native file lifecycle, and completed strength session.
- `coach-usability-ios27-final.xcresult`: passing Add Plan, prompt handoff, and largest text checks. The invalid-input test needed to scroll back to the editor before reading it from the lazy form.
- `coach-usability-ios27-correction.xcresult`: invalid-input preservation, correction, and cancel passed.
- `coach-usability-dashboard-final.jpg` and `coach-usability-add-plan-final.jpg`: manually inspected final iOS 27 screens.

The UI test helpers were also updated for the new destinations and fixed footer. Existing SwiftUI invalid-frame console warnings occurred during navigation without a failing layout assertion; resolving those app-wide warnings was not established by this follow-up.

## Delivery and limits

The September installation note recorded version 2.5 (build 5) on the development iPhone and a locked device at launch. Physical UI acceptance remained open at that point. The Coach workflow changes were subsequently committed in `0c1cb2e` and merged into `main` in `bec8673`. The [October release-readiness review](release-readiness-2026-10-22.md) gives the historical device context.

Synthetic Simulator checks do not establish compatibility with unavailable personal JSON, real Health data or permissions, physical-device background behavior, or complete coverage of every Coach path. No personal tracking data, publication, or deployment was part of this follow-up.
