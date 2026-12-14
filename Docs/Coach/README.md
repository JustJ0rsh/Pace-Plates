# Coach engineering notes

[Documentation](../README.md) · [Test guide](../Testing.md) · [Program format](../../WorkingOut/Resources/Coach/coach-json-contract.md)

Start with the [current Coach source](../../WorkingOut/Features/Coach) and [example program](../../WorkingOut/Resources/Coach/example-coach-plan.json). The reports below capture specific builds and design decisions. Check each report’s date and scope before applying it to a later release.

## Programs and sessions

- [Implementation plan](implementation-plan.md) and [acceptance snapshot](implementation-status.md)
- [Program validation](contract-validation.md) and [import guidance](import-guidance-validation.md)
- [Session execution](execution-validation.md) and [planned workout statistics](manual-planned-statistics-2026-10-23.md)
- [UI test matrix](ui-test-matrix.md) and [simulator audit](simulator-audit.md)

## Storage and recovery

- [Storage boundary](storage-boundary.md) and [CloudKit field inventory](cloudkit-field-inventory-2026-10-22.json)
- [Persistence checks](persistence-validation.md) and [portable backup format](portable-backup-physical-identities-v6.md)
- [Sync and backup decision](coach-icloud-sync-recommendation-2026-11-14.md)
- [Upgrade QA and coverage gaps](../Release/runtime-upgrade-qa-2026-12-14.md)

## Release reviews

- [Release readiness](release-readiness-2026-10-22.md) and [data integrity follow-up](data-integrity-followup-2026-10-22.md)
- [Device acceptance](device-acceptance-2026-10-22.md) and [device provenance](release-device-provenance-2026-10-22.md)
- [Privacy review](privacy-growth-audit-2026-10-22.md) and [publication checks](publication-verification-2026-10-22.md)
