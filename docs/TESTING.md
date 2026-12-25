# Testing

Written during implementation, per acceptance criterion — never retrofitted.

| Layer | Proves | Command |
|---|---|---|
| Unit (`ListnrTests`) | Chapter math, filtering/sort/search, note pause/resume policy, engine sleep timer, now-playing payload, formatting | `scripts/test.sh dev` |
| UI (`ListnrUITests`) | Golden paths: tabs + construction screens, filters/search, row → player, play/pause, chapter wheel seeks, speed/sleep, note round-trip, Transcription screen both jobs | `scripts/test.sh full` |
| Sync (`PositionSyncTests`, `SyncUITests`) | Every situation of the reading sync over real HTTP against `Tests/Shared/MockReadova.swift`: who is newer, conflict, restart with unsent places, wrong clocks, 401, 429, 503, broken JSON, silence, deleted books, switching books mid-request | `scripts/test.sh dev` / `full` |
| ASR smoke (`TranscriberSmokeTests`) | The real Parakeet models produce text and non-empty, monotonic token timings | see below — **off by default** |

Both run on the iPhone 17 Pro simulator with deterministic inputs: `-uitest` forces the
in-memory store and the fixed sample library, `-mockengine` swaps AVFoundation for the
deterministic engine. No test depends on wall-clock time or the internet; the sync tests talk to a mock server on 127.0.0.1. Covers are picsum-free
gradient placeholders, so tests never touch the network either.

`-faketranscriber` is the third deterministic swap: it replaces the 1.2 GB Parakeet models
with `FakeTranscriber`, which emits fixed words per window. `-model ready|missing|downloading`
pins the Transcription screen's model job, and `-transcribed` starts with a finished transcript.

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

## The ASR smoke test

One test touches the real models. It is gated on `LISTNR_ASR_SMOKE=1` because the first run
downloads about 1 GB of Core ML models — that must never happen inside `scripts/test.sh dev`
by accident.

The gate has to reach the *test process*, and `xcodebuild`'s `TEST_RUNNER_` prefix does not
propagate into a hosted unit-test bundle. The scheme's test action therefore carries
`LISTNR_ASR_SMOKE: $(LISTNR_ASR_SMOKE)` (in `project.yml`), which is empty on a normal run and
picks up a build setting passed on the command line:

```bash
xcodebuild test -project Listnr.xcodeproj -scheme Listnr \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:ListnrTests/TranscriberSmokeTests LISTNR_ASR_SMOKE=1
```

The fixture is `Fixtures/speech.m4a` — `say`-rendered speech, written by
`scripts/make-fixtures.sh`. The other fixtures are pure sine tones, and a recogniser has
nothing to recognise in a 300 Hz sine.

Measured wall time (iPhone 17 Pro simulator, Xcode 26, FluidAudio 0.15.6): **16 s for both
tests with the models already on disk** (1.7 s for the whole-file run, 7.2 s for the chunked
comparison). The very first run adds the ~1.2 GB model download, which is network-bound.

## Determinism rules

- Every launch argument combination is set in `ListnrUITests.launch()`.
- Absence assertions poll (`waitAbsent`), presence uses `waitForExistence`.
- Row queries target list rows by their "… by …" label shape; pinned resume cards
  ("Resume listening/reading: …") stay above filters by design and must not be matched.

## Pre-push gate

`scripts/verify.sh` runs grep gates (no emoji in app code, accessibility labels on controls,
no `print` in app targets, no force-try in app code), `swiftlint`, a build and the unit suite.
