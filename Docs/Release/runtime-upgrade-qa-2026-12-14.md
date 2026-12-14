# Pace & Plates upgrade QA • 14 December 2026

[SimSlim follow-up for the three UI findings](#simslim-follow-up-on-the-three-outstanding-issues)

The tested stack restores 2.5.4 (9), adds the exercise picker, then applies both performance passes. The candidate still identifies as 2.5.4 (9). QA used source builds on simulators and macOS. A new distribution build would need a new build number.

Across **42 simulator scenarios**, the candidate preserved the checked history through installation and a second launch. This covers source builds representing **10 of 11** public versions. Exact 2.3 coverage is missing. Two older intermediate versions refused to copy history, but their retained stores opened in the candidate.

## Compatibility issue found and fixed

A faster exercise name comparison grouped `Squat 🏋️` and `Squat🏋️` under the same key. Earlier import code allowed these to remain separate. Combining the names could show the wrong history or estimate and could miss a saved picker preference. #17 now keeps the legacy Unicode behavior while retaining the fast path for ASCII names. The original optimization differed from the previous comparison in 1,379 of 24,336 deliberately difficult inputs. After the fix all 24,336 produced identical UTF-8 keys. The workout suite includes a permanent check for variation selectors and combining accents.

## What each PR changes

| Draft | Tested source | Workout checks | Coach repository checks | Focus |
| --- | --- | ---: | ---: | --- |
| [#15](https://github.com/JustJ0rsh/Pace-Plates/pull/15) | `31526f7` | 76 | 50 | Release recovery, launch and Health access. App, project, UI tests and extensions match `0b4de3b`. |
| [#16](https://github.com/JustJ0rsh/Pace-Plates/pull/16) | `79a1d0e` | 174 | 50 | Picker, saved plans, measurements and integration with 2.5.4. |
| [#17](https://github.com/JustJ0rsh/Pace-Plates/pull/17) | `2d58377` | 190 | 50 | Coach progression, chart and calendar windows, exercise keys, Quick View, splits, streaks and workout totals. |
| [#18](https://github.com/JustJ0rsh/Pace-Plates/pull/18) | `8afb12f` | 190 | 56 | Cardio candidates, backup ordering, weight history, Coach dashboard and week selection. |

From `8afb12f` through `86635b3` only UI tests and documentation changed. The picker and both performance passes leave the persistent models unchanged. The counts are overlapping suites and should not be added across PRs. Reproduce from a given checkout with `python3 -B scripts/run_workout_statistics_checks.py` and `python3 -B scripts/run_coach_repository_checks.py`.

### Behavior checked across the stack

- **Recovery and picker.** The tests reopened retained, continued and recovered history, checked later writes, searched and filtered the catalog, selected multiple exercises, and created a custom exercise without duplicating a built-in.
- **First performance pass.** Checks covered progression after editing recorded results, exercise keys, streak and calendar calculations, and date windows. Quick View showed 4,620 lb in total with two exercises at 1,860 lb and one at 900 lb. A restored run without usable GPS splits showed three kilometers at 6:40 each. A legacy route without timestamps kept its unknown pace.
- **Cardio suggestions.** The checks compared individual and batch matches, including the confidence boundary, ordering, ambiguous candidates, missing data and deleted entries.
- **Backup order.** Physical IDs remained in the same order for rows sharing an application UUID. Exporting and importing 151 runs twice preserved the exact set of IDs.
- **Weight history.** Every time range matched an independent per-entry filter across a daylight-saving change. The 30-day window included day one and excluded tomorrow.
- **Coach dashboard.** Tests covered moved sessions, civil dates in the plan time zone, removed revisions, overdue status updates, draft-only plans and the eight-session upcoming limit.
- **Coach week selection.** Week labels skipped missing source IDs, grouped repeated IDs and used the first scheduled week for each sorted ID. This was a repository test. End-to-end week swapping was not independently exercised on every version.

## Upgrade coverage

The [App Store history](https://apps.apple.com/us/app/pace-plates/id6754347082) identifies the public releases. Short hashes below identify source snapshots. A matching version label alone does not prove a rebuild is identical to the distributed app.

| Prior app | Source used | Store or variant | Direct upgrade and cold launch |
| --- | --- | --- | --- |
| 1.0 | `80f607f` (3) | Legacy | 11 records preserved |
| 2.0 | `35f984a` (4) | Legacy | 13 preserved |
| 2.1 | `fee47a4` (1) | Legacy | 13 preserved |
| 2.2 | `f2dfbf5` (1) | Inline route | 13 preserved |
| 2.3 | No exact source or simulator-compatible archive located | Tested both adjacent route formats with a 1,173,001-byte payload | **Unverified** |
| 2.4 | `a20d64e` and `9657448` (1) | External route, with and without Health workout inbox | 13 and 14 preserved |
| 2.5 | `2c33bb1` (4) | Combined | 21 preserved. Build 4 is a proxy for the build 21 archive. |
| 2.5.1 | Local reconstruction with recovery changes over `2c33bb1` (1) | Combined | 21 preserved |
| 2.5.2 | `d13d6b2` (2) | Split | 21 preserved |
| 2.5.3 | `9d93d55` (8) | Split and continued local | 21 preserved in each |
| 2.5.4 | `0b4de3b` (9) | Split, recovered split and recovered combined | 21 preserved in each |

Each of the 14 direct iPhone cases ran once with a Debug candidate and once with a Release candidate. The early versions through 2.4 required splitting long SwiftUI Settings expressions into smaller expressions to compile on this toolchain. These edits were confined to the disposable builds. The two earliest builds used the original root plists. 2.3 lies between the last inline and first external route revisions in the available source history.

### Test method

- On an iPhone 17 Pro simulator with iOS 26.5, 28 direct runs and 11 additional routes used compatible pre-seeded stores. Each installed the indicated earlier source build and launched it with a synthetic profile and onboarding marked complete. Each subsequent version installed over the preceding one. No uninstall or data reset occurred within a route. The additional routes targeted the Debug candidate.
- On an 11-inch iPad Pro (M5) simulator with iPadOS 27.0 beta, three Release upgrades covered 1.0, standard 2.5.4 and recovered split 2.5.4. They retained 11, 21 and 21 records respectively.
- Across all 154 launch snapshots, checks covered document, preference and app-group markers, SQLite integrity, the selected active stores, seeded IDs, previously populated values and linked rows. The 1,173,001-byte route payload had the same SHA-256 in each snapshot. New default values for previously absent fields are allowed. Comparisons are limited to the seeded records and their links.
- Both candidate launches showed the seeded Home title on all 14 direct Debug upgrades. Some earlier apps showed Health access requests. Location prompts obscured Home in some Release captures, limiting those observations to launch and storage. The upgrade launches used the normal app entry point with UI test mode off.

### Where earlier upgrades stopped

The 2.5 source build refused a copy from 2.4 when its verification encountered additional tables. Its allowlist accepted Coach tables, while the copy also gained cardio inbox and planning tables. The 2.5.1 source accepted those table names and refused additional columns. Both showed a recovery screen and kept the original history. The current code accounts for known model tables and columns. These were observed failures in intermediate builds. They did not recur on the candidate.

| Additional route | Observation |
| --- | --- |
| 1.0 → 2.0 → 2.1 → 2.2 → 2.4 → 2.5 → 2.5.1 → 2.5.2 → 2.5.3 → 2.5.4 → candidate | The 2.5 and 2.5.1 copy attempts stopped. 2.5.2 reopened the history. All 11 original records reached the candidate. |
| 1.0 → 2.2 → blocked 2.5 → 2.5.3 → candidate | 11 original records reopened. |
| 2.0 → 2.2 → blocked 2.5.1 → 2.5.4 → candidate | 13 original records reopened. |
| 2.4 → 2.5 waiting for consent, 2.5 after failed copy, or 2.5.1 after failed copy → candidate | All three paths reopened the original 14 records without requiring an intermediate version. |
| 2.5 combined → 2.5.1 → 2.5.2 → 2.5.3 → 2.5.4 → candidate | All 21 records survived the switch to split storage. |
| 2.5.3 continued history → 2.5.4 → candidate | Kept the local history selection and all 21 records. |
| 2.5.4 → #16 → #17 → #18, with and without a preceding 2.5 combined store | Both routes retained 21 records. The 2.5.4 app sources matched #15. |
| 2.5.4 with two similarly named exercises → candidate | Both picker entries were present with separate 77 lb and 154 lb estimates. 25 records remained intact after restart. |

The older 2.5-series apps promoted a synthetic legacy draft to active on launch when it was the only plan and had no reviewed revision. This also updated its timestamp. The comparisons use the actual state just before each install. The candidate preserved that state. The legacy JSON normalization described below was also observed independently of the performance work.

## Data and backup checks

The separate macOS SwiftData checks ran on Xcode 27.2 (27B52) and Swift 6.4.2. For 16 historical model revisions and five store arrangements they verified 307 synthetic records and 4,512 field and relationship comparisons. Each path checked an upgrade on a copy, a fresh-process reopen, writing a weight and a Coach check-in, and a second reopen. The original fixtures stayed unchanged. Coverage included inline and external GPS data, the 2.5 combined store, split storage, continued history and two recovery choices.

Three legacy JSON exports preserved 29 serialized rows and 197 original values through three imports and cold reopens. On the second import an absent linked Health UUID list was populated from the source primary UUID. The third import was stable. This behavior also exists in the 2.5.4 code. No duplicate identities appeared.

Other passing checks included 47 workout save cases and 15 source checks, 12 calendar checks, 52 Coach execution checks, 12 backup reminders, 22 input and unit checks, 34 archive checks, 77 contract checks, 198 cold snapshot checks, 35 migration protocol tests, 22 migration copy checks and 14 Community consent assertions. Cardio refresh and wearable vitals checks passed.

## UI results

Every one of the 74 iPhone tests passed on the corrected app across multiple runs, with no skipped cases in the final set. This includes 305 synthetic storage checks and 716 Coach checks reported inside the app. The runs covered history search, Quick View totals, split rows, picker behavior, backup operations, recovery, plan edits, photos, wearable imports and the native Files picker.

The first pass had failures. UI test changes reveal offscreen backup and Coach controls, check the current backup message, and select visible system photo controls. The native Files test once stayed on the picker after a tap. A rerun with the same JSON file passed through review and saved the expected workout and run. That intermittent failure is still unexplained.

The wearable tests originally launched directly into Workouts while launch maintenance was still inserting duplicates. The revised tests save raw fixtures in an isolated store and reopen them before the first Workouts sync. The original assertions passed, including preservation of distinct IDs and heart rate. In a separate check, inserting four duplicates just after sync temporarily showed four pending. Opening Workout Inbox immediately repaired them to one. Revisiting Workouts after the one-minute refresh interval also did so. Matching and deletion rules are unchanged.

Five focused cases passed across runs on both iPadOS 26.5 and 27.0 beta. They covered Coach persistence, history filters and weight details, optimization checks, Quick View totals and run splits. The first beta history run was interrupted after repeated waits for animations. The retry passed.

**iPad tap issue in the original run.** Tapping the empty center of the run row did not open details. This happened on the candidate with both runtimes and on the 2.5.4 source build with 27.0 beta. Tapping the visible summary opened details and passed the split assertions on both iPads and iPhone. That run used a temporary test workaround targeting the summary. The follow-up below fixes the full tap area and retests the center.

## SimSlim follow-up on the three outstanding issues

The original upgrade matrix above describes `8afb12f`. The follow-up below covers `d93b3c5`. It includes production changes in addition to UI test changes.

- **Run history.** The button label now includes the empty space beside the summary in its hit area. A center tap failed on the old app. The same tap opened the details on the candidate, where all three expected split rows were present. Two restored runs with a shared application UUID still opened their own notes.
- **Wearable inbox.** Four records arriving after the first sync showed four pending on the old app. The candidate showed one before opening the inbox and retained the 132 bpm reading. The badge uses the existing merge rules on detached copies of potentially matching pending rows. It performs no save, deletion or additional Health request. The original sync still reconciles linked and dismissed items. Checks covered distinct sync IDs, a replacement with a changed time, unchanged physical rows, retirement and the Oura plus Apple Watch case.
- **Files picker.** A clean iPad exposed local storage in its sidebar. The previous test waited for a Browse button. The test now handles both layouts, waits for the named document to become selectable, and checks that Files closed before checking the app’s review screen. A second action is limited to the same visible fixture if the picker stayed open. All import runs used the system picker and checked the saved strength and run IDs. The original intermittent iPhone miss did not reproduce on demand. A SwiftUI frame warning occurred during the transition on both the baseline and the candidate. The import itself succeeded. No app importer behavior changed.

Xcode 27.2 ran the checks with SimSlim 0.16.0. Only disposable devices were slimmed. The profile kept `search`, `health` and `icloud` enabled. SimSlim verified 133 disabled services and checked Files Recents, Spotlight, Health and iCloud availability before testing. This does not verify live account sync or wearable hardware.

| Test device | Focused UI tests on final code |
| --- | ---: |
| iPhone 17 Pro, iOS 26.5 | 12 passed |
| Second iPhone 17 Pro, iOS 26.5 | 4 passed |
| iPad Pro 11-inch (M5), iPadOS 26.5 | 5 passed |
| iPad Pro 11-inch (M5), iPadOS 27.0 beta | 5 passed |

These are 26 executions of 13 distinct tests across devices, with no skips. A Release build launched to Home on the iPadOS 26.5 simulator outside UI-test mode. The system Files test passed seven times across the development and final builds, including on newly seeded devices. The final build accounted for three of these passes. All seven selected the named cell on the first tap. The final storage test reported 305 synthetic checks. The macOS historical harness was rerun for all 21 store cases and three legacy exports. The 42 simulator upgrade scenarios and full iPhone UI suite were run on the earlier candidate only.

## Remaining release checks

An exact 2.3 binary or source snapshot and the distributed 2.5 build 21 would close the largest historical gaps. Repeat the upgrade on signed devices with a test account before release, including one device with retained history and another with an existing iCloud history. Check that the selected store and subsequent edits agree after sync.

## Limits

All data was synthetic. The historical macOS probes used production migration and import logic with CloudKit disabled and isolated dependencies. The simulators had no signed-in iCloud account. Real account sync, cross-device reconciliation, HealthKit data from hardware, physical devices, older iOS releases and App Store installation signatures remain unverified. No production records were accessed. The tests check compatibility and behavior. They do not measure overall device speed.
