# CLAUDE.md

Read [`AGENTS.md`](AGENTS.md) first: build commands, code map and conventions.

## Status (2026-12-31)

- `VERSION` is **`1.3.0`**: after beta.16 the owner declared it final (2026-12-31). The teacher's picture stays
  on screen while switched on and can be dragged; the toolbar reaches every edge. Publish the notarized DMG by hand
  first, then merge. Not tried: another Mac, a real meeting's student view, captions with long real speech.
- 2026-12-31, part of 1.3.0: shake-to-find and the growing click rings are
  gone at the owner's request (the highlight ring and its size stay); click rings share the ring's
  window; live zoom follows by display link and stays under the ring; caption on/off notices
  and top/bottom edge, mixed Chinese and English captions (`BilingualCaptions.swift`, macOS 26+),
  window mirroring no longer picks the pointer. Checked by program only; the owner's cases are in
  section 23 of the checklist.
  The teacher's picture in recordings is a circle at the bottom left; the cursor ring turns blue (left) or
  red (right) while a button is down; self-tests are compiled in debug builds only. Not tried with a camera.
  A GUI test of a beta.12 test build passed 24 of 26 cases (2 undecided); after it came more misheard AI
  names and a restart when speech brings no words, tested with sound files only.

- beta.11 is beta.10 plus a review of every feature (contrast on glass,
  whiteboard ink, mirroring, Auto Typing, guide; see the end of the test report). Not hand-tested.
- beta.10 is beta.9 plus the owner-approved plan
  `docs/plans/2026-12-29-next-phase-plan.md` (18 fixes, 16 tweaks, additions 01–05, 07, 09:
  whiteboard redo/ellipse/move/duplicate, drawing on the live screen, recording countdown and
  1080p, optional shortcuts, class time, microphone check). Not approved: 08 (transcript on
  disk). Waiting: 06 (caption word list, after test F-12). Postponed: 10–16.
- 2026-12-29: beta.10 was tried on the owner's Mac with real mouse, keyboard and microphone: 133 of
  245 cases pass (`docs/test-plans/2026-12-29-full-checklist.md`); two rounds of fixes followed, see
  the end of the test report. The fixes were retried. Not tested:
  Keynote/PowerPoint shows, a second display, a camera, real online meetings.
- 2026-12-30: route confirmed by the owner: Developer ID + notarization on GitHub Releases, no Mac
  App Store. The certificate does not exist yet; `Scripts/notarize.sh` and the notarization steps in
  `release.yml` are drafts that stay off. What is left before 1.3.0:
  `docs/plans/2026-12-30-release-readiness.md`. All windows share one backdrop (`WindowBackdrop`),
  capsule buttons and `ChromeSwatch`/`ChromeWidthDot`; use them for new UI.
- Glass panels carry a thin base layer (`glassBase`); the whiteboard pen draws in `model.ink`.
- beta.9 (never released) contains the repair round (beta.6 to beta.8, never
  released separately) and the owner-approved list A1–A12, B1–B7, C1–C5: safe recordings with
  pause, capture card and history, text and QR recognition, saved texts, whiteboard paste, pen
  palette, end-of-class save, class countdown controls. Latest release: beta.11, published from the
  owner's Mac on 2026-12-30.
- 2026-12-27: beta.9 builds without warnings on a Mac (Xcode 27.3); self-tests pass, also under
  the thread, address and undefined-behavior sanitizers. A repair round followed (recordings kept
  when they stop early, frozen live zoom, settings layout); see the test report.
- 2026-12-27: automated runs on the owner's Mac (virtual displays) covered recording, zoom, mirror,
  text recognition, whiteboard and class flow; three fixes followed. See the end of the test report.
- 2026-12-27: a second round covered screenshots, panorama, recording sound, captions, screen sharing
  and the menus; fixes: panorama joining, dark glass behind keystrokes and captions, permission notices.
  Keystroke display, Auto Typing, saving through the save dialogs and the toolbar by mouse were skipped.
- Cases without a "beta.10 通過" mark in the checklist are untested. Say so when reporting.
- Work branch: `claude/kind-wright-s320u2`, restarted from `main` after each merge.
  Open a draft PR for new work; merge only when the owner asks.
- CI (`.github/workflows/build.yml`) builds on **macOS 26 only**. The macOS 15 job was dropped
  on 2026-11-24: its hosted runners stopped being assigned (cancelled after 15 minutes in the
  queue, six runs in a row). The app still targets macOS 14+.
- Before pushing, run `swift build && swift run TeachLensSelfTest` when a Mac is available.

## What beta.3 shipped

- The 11 ZoomIt settings panes rewritten as SwiftUI grouped forms; hotkey conflicts name the
  feature that owns the shortcut; optional shortcuts can be cleared.
- Keystrokes: teacher-defined custom shortcuts (always shown, caption under the pill, Windows
  override; test case E-14); "Shortcuts only" no longer shows a lone modifier.
- Toolbar: Small / Medium / Large buttons; the open column fits its content; tighter spacing.
- Fixes and performance: Settings no longer overwrites values changed elsewhere; video editor
  uses the async AVFoundation `load…` APIs; about 1,450 lines of dead code removed.

## Phase: polish

The overall structure is frozen: no new panes, windows, modules or settings architecture
changes. Only fixes, wording, spacing, icons and small behavior
tweaks, plus additions the owner approved from a list.

## Next round

1. The owner tests each beta DMG by hand (Codex is no longer used). Cases:
   `docs/test-plans/2026-12-29-full-checklist.md`; setup and reset:
   `docs/test-plans/1.3.0-beta.3-test-plan.md`; report:
   `docs/test-reports/2026-11-24-1.3.0-beta.3.md`.
2. Fix what they report and update the report. Bump `VERSION` for the next pre-release;
   the release workflow publishes on a `VERSION` change.

## Owner preferences

- Reply in Traditional Chinese; be direct and use lists.
- Keep the UI simple and in the Liquid Glass style (`TeachLensChrome`).
- Merge only when asked; a `-beta.N` VERSION publishes a pre-release.
