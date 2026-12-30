# The soak

Plays random but realistic orders of events against the app's own logic, for as long as it is given, and
reports the shortest orders after which a rule is broken. It runs on Linux, without a network, and is never part
of the iOS app: `project.yml` doesn't know it, and `Package.swift` adds it on Linux only.

## Running it

    Soak/build.sh                                             # prints the path of the program
    NoveletteSoak run --seconds 600 --seed 1 --cores 4 --out DIR [--commit ID]
    NoveletteSoak replay --id ID --out DIR                    # a finding of DIR/result.json, step by step
    NoveletteSoak replay --seed S --out DIR                   # any situation, by its own seed

`run` ends with 0 also when it found something, with 1 when it couldn't run or write, and with 2 for wrong
options. It writes only in DIR: `result.json`, and `work/` while it runs. Shortening what was found last may
take up to 20 seconds longer than `--seconds`. Give `--commit` where there is no git; otherwise it asks git.

A seed says everything: the same `replay` gives the same story. A `run` with the same seed plays the same
situations in the same order, and how many it gets through depends on the machine. Use another seed every
night. A seed belongs to a build: after a change here or in the app, it can be another story.

`result.json`:

    app, commit, seconds, seed      "novelette", and the seed of the run
    areas                           what was played
    situations                      how many, and situationsByArea for each
    findings                        at most 20
      id                            the same for the same rule broken by the same kinds of events
      area, rule                    what should always hold, in plain English
      steps                         the shortest order that breaks it, one line each, with the time
      expected, got
      seed                          the situation it was found in

## What it plays

- **Places**: two devices reading the same books and novels, offline and online by turns, places kept until
  sent, server answers late, lost, or twice, clocks a little apart, finish queue with failed sends, history,
  and reading on (`UnsentPlaces`, `BookPlace`, `ReadMarks`, `FinishQueue`, `HistoryLogic`, `ReadingOn`).
- **Saved**: highlights and words added, changed, noted, deleted on two devices, pushes answered partly or not
  at all, pages of news in between, older versions, damaged or unreadable entries, and restarts at any moment
  (`SavedPassages`, `SavedSyncRules`).
- **Word practice**: days of answers, undo (both unsent and with the server), midnight, other time zones and
  DST transitions, changed clocks, server restarts/deletions/joins, decks arriving while answers wait, and
  state persistence (`WordPractice`).
- **Downloads**: failing and retried chapter and picture downloads, kept-next counts, source migrations with
  copy replacements, prologue shifts, disk write failures, and `OfflineStore` restarts (`DownloadRules`,
  `DownloadRetry`, `CopyReplacement`).

Every situation ends twice, with either device syncing first, and must converge to the same state when there
is no conflicting concurrent edit on the same item. An order that breaks a rule is shortened to the fewest
and plainest events before it is reported. A crash or hang is a finding too.

## What the server models assume and what the soak can't see

Because the soak runs without a network, small in-memory models stand in for the backend API:

- **Places server**: stamps `updatedAt` with the server clock when a book progress `PUT` arrives, stores one
  locator per book, and applies `ReadMark`s using `ReadMarks.apply`. If both devices advance the same book
  offline without syncing in between, `UnsentPlaces.replay` returns `.leave` and `PlaceLogic.remote` returns
  `.offer`; the soak resolves that final offer by adopting the furthest progression so the end state can be
  checked across both sync orders.
- **Saved server**: mirrors `SavedSyncTests.Server` — merges concurrent notes with `SavedSyncLogic.both`,
  joins matching highlights into one id, honours notes written after a deletion, pages news in batches of
  2–3 items, and can refuse notes or return 400/503 errors. When two devices write notes concurrently without
  syncing first, the resulting paragraph order depends on who pushes first, so end comparison checks the
  set of paragraphs rather than their order.
- **Word practice server**: applies `PracticeSchedule.next` using `answeredAt` unless ahead of server time by
  more than 60 seconds (in which case it returns 400 so the client falls back to undated submission), tracks
  the latest server undo, and deduplicates retries by `answerId`. Due-list convergence is checked outside
  `PracticeState.merge`'s 60-second grace window plus maximum device clock skew.
- **Downloads**: exercises `OfflineStore` directly on disk inside `DIR` rather than `URLSessionTransport` or
  `DownloadQueue`'s UI/background task wrapper.

The soak cannot see: SwiftUI/UIKit screens, real HTTP/WebSocket connections (`URLSessionTransport`,
`ServerSocket`), iOS background refresh budgets, Keychain/file-protection locks, or anything the rules don't say.
