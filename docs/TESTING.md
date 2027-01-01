# Testing

Written during implementation, per acceptance criterion — never retrofitted.

| Layer | Proves | Command |
|---|---|---|
| Unit (`ListnrTests`) | Chapter math, filtering/sort/search, note pause/resume policy, engine sleep timer, now-playing payload, formatting | `scripts/test.sh dev` |
| UI (`ListnrUITests`) | Golden paths: tabs + construction screens, filters/search, row → player, play/pause, chapter wheel seeks, speed/sleep, note round-trip, scan and jump | `scripts/test.sh full` |
| Sync (`PositionSyncTests`, `SyncUITests`) | Every situation of the reading sync over real HTTP against `Tests/Shared/MockReadova.swift`: who is newer, conflict, restart with unsent places, wrong clocks, 401, 429, 503, broken JSON, silence, deleted books, switching books mid-request | `scripts/test.sh dev` / `full` |
| ASR smoke (`TranscriberSmokeTests`) | The real Parakeet models produce text and non-empty, monotonic token timings | see below |

Both run on the iPhone 17 Pro simulator with deterministic inputs: `-uitest` forces the
in-memory store and the fixed sample library, `-mockengine` swaps AVFoundation for the
deterministic engine. No test needs the internet, except the speech model tests below; the sync
tests talk to a mock server on 127.0.0.1. `AudioPlayerEngineTests`, `LoadBookTests` and the sync
tests wait in real time, each for a few seconds at most. Covers are gradient placeholders.

`-scanfixture` gives the Scan tab a fixed page image and transcript, because the simulator has no
camera. `-modeldownloading` and `-preparing` pin those two Scan states for screenshots.

`-readova <address> <token>` starts connected to a server, `-synctranscript` gives "Project Hail
Mary" an English transcript (`SyncFixture`). `-publicdomain` swaps the
sample library for four public domain titles a Readova demo server has.

`LiveReadovaTests` (client) and `LiveReadovaUITests` (the whole way through the app) talk to a real
Readova server with demo data and are skipped without these variables. Use a server without real
reading data: the UI test overwrites the place of "Walden".

```bash
TEST_RUNNER_LISTNR_READOVA_URL=http://… TEST_RUNNER_LISTNR_READOVA_TOKEN=rdv_… \
TEST_RUNNER_LISTNR_READOVA_CODE=… \
  xcodebuild test … -only-testing:ListnrTests/LiveReadovaTests -only-testing:ListnrUITests/LiveReadovaUITests
```

`scripts/walkthrough.sh <derivedDataPath>` films that UI test into `artifacts/readova-sync/`; it
takes the same three variables (the code is optional for the tests and works once) without the `TEST_RUNNER_` prefix. Never commit their values.

If package resolution hangs without output, a hidden keychain dialog is waiting: add
`-packageAuthorizationProvider netrc` to `xcodebuild`.

## The speech model tests

`TranscriberSmokeTests` and `TranscriberChunkingTests` run the real Parakeet models inside the unit
suite. The first run on a simulator downloads 460 MB; without a network, or after 240 s, they skip.
To leave them out:

```bash
xcodebuild test -project Listnr.xcodeproj -scheme Listnr \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:ListnrTests \
  -skip-testing:ListnrTests/TranscriberSmokeTests -skip-testing:ListnrTests/TranscriberChunkingTests
```

The fixture is `Fixtures/speech.m4b` — `say`-rendered speech, written by
`scripts/make-fixtures.sh`. The other fixtures are pure sine tones, and a recogniser has
nothing to recognise in a 300 Hz sine.

## Determinism rules

- Every launch argument combination is set in `ListnrUITests.launch()`.
- Absence assertions poll (`waitAbsent`), presence uses `waitForExistence`.
- Row queries target list rows by their "… by …" label shape; pinned resume cards
  ("Resume listening/reading: …") stay above filters by design and must not be matched.

## Pre-push gate

`scripts/verify.sh` runs grep gates (no emoji in app code, accessibility labels on controls,
no `print` in app targets, no force-try in app code), `swiftlint`, a build and the unit suite.
