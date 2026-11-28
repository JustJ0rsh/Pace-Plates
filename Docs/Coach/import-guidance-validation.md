# Guided program import regression

`CoachImportGuidanceUITests` exercises the Add Plan routes and import UI. The Debug test scheme launches the app in `UITEST_MODE` with an isolated in-memory store and resets test preferences on each launch.

- `testAddPlanSeparatesPasteAndFileWithoutTitleOverlap` checks the separate paste/file destinations, the inline title boundary, disabled empty-input review, and a file route that starts with a chooser.
- `testPromptContainsExecutablePrescriptionsAndAnExplicitReturnStep` checks the prompt for set and interval instructions, schedule guidance, the schema heading and format identifier, and omission of the opt-in personal context section. It taps Copy, checks the confirmation, and opens the return-to-paste destination.
- `testNativeJSONFileProducesReviewedStrengthAndRunSchedule` selects an actual file in the system Files picker, verifies automatic validation into review, requires exercise mapping confirmation, starts the plan, opens the prominent saved-program destination, finds separate strength and run occurrences, verifies their exact UUIDs in Workouts/Runs and both All planned sessions lists, then deletes the program and verifies the saved screen has no stale Open link.

For native Files coverage, copy `scripts/fixtures/Coach Import Test.json` into **Files → On My iPhone/iPad** on a disposable Simulator before running the third test. The default filename is `Coach Import Test.json`; `COACH_IMPORT_FIXTURE_FILENAME` in the test process can override the filename for an identical fixture. Existing files may remain in the provider. Do not clear a user's device or Files library. The test explicitly skips when this prerequisite is missing; a skip is not successful file-import coverage.

The fixture contains one phase, one explicit week, one strength workout with one prescribed set, and one run with a 600-second segment. These are synthetic validation inputs, not a personal training recommendation. It contains no completed activity or private tracking values.

Run with the repository's normal Xcode UI-test scheme on an isolated iPhone/iPad Simulator, selecting `WorkingOutUITests/CoachImportGuidanceUITests`. Build and Simulator results must be recorded separately from syntax parsing. The strict schema/semantic validation suite remains documented in [contract-validation.md](contract-validation.md); the guided flow does not accept alternate workout formats or repair unsupported JSON silently.
