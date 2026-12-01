## 2026-12-01, Mac toolbar save-state note wording (#1057)

Review follow-ups from #1054 (#1030), docs only:

- [`docs/apps.md`](../apps.md): the Mac toolbar's **Unreleased.** note now lists everything #1054 added there, as the iPad and iPhone notes do: red warning emphasis for non-locked save warnings in the toolbar's save note, and the save state, warning details, **Retry Save** and **Review Recovery Copies…** items in the kernel popover (`NativeChrome.swift` `saveNoteStyle` and `KernelPopover`, from `HeaderStatus.saveNeedsAttention`, `saveDetail` and `saveMenuAction`). #1054 is not in v0.19.0, so the note stays.
- [`2026-11-29-native-header-save-states.md`](2026-11-29-native-header-save-states.md): the docs line now names `README.md`, which #1054 also updated.

Checked with `npm run check`.
