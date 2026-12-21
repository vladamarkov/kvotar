---
summary: How Kvotar reads Claude Code's and Codex's own session logs on this Mac — where they are (Codex's compressed logs included), the live watcher and its debounce, the launch backfill and its watermark, what one parsed request is, which repository a request in a git worktree belongs to, token counting and deduplication, surfaces and helper threads, Codex's two local databases, the one-time repairs, which account a session belongs to and the one-time pass that gives past sessions their account, the Elsewhere estimate and the data behind today's local report.
read_when: Changing JSONLDirectoryWatcher, JSONLBackfillReader, SessionFile, ZstdStreamReader, LocalAdapter, WorktreePointer or WorktreeRootCache, ProjectGrouping, ClaudeJSONLParser, ClaudeLocalAdapter, CodexJSONLParser, CodexLocalAdapter, CodexSQLiteMetadataReader, anything under Attribution/ (AttributionEngine, SurfaceWorkSplit, CodexSurface, CacheHit, DisplayedTokens, DailyLocalReport, LocalDayPolicy, LocalReportPeriod, LocalReportRetention), OffMachineEstimator, SQLiteStore+TokenEvents, +Attribution or +DailyLocal, the backfill, the one-time repairs and the session-owner pass in PollCoordinator, a local reader's owner parameter (LocalOwnerFilter, AccountKey.localOwner), or what the local activity figures mean (DisplayFormatter+LocalActivity, LocalActivitySection); adding a Codex originator; touching what is read from a session log line.
---

# Local usage

## Questions for owner

None.

## About this page

This page is the specification for local usage: what Kvotar reads from each tool's own session
logs on this Mac, and what it derives from them. It replaces the private Implementation Baseline
§7.2 (Claude local adapter), §8.4 (Codex local attribution), §8.5 (Codex SQLite databases, except
what the `usage_limited` signal does to a reading) and §12.2 (window off-machine attribution), the
data parts of the private UI Spec §2.5 (local session section) and Part 2 §2.6, Part 2 §3.2
(off-machine detection) and §3.3 (current-window surface attribution), and the private records on
token counting, Codex helper threads, cumulative-counter resets and file growth as activity. Change
this page in the same commit as the code it describes.

IDs such as REV-nn or STEP_nnn in code comments are private record IDs;
[REFERENCES.md](../REFERENCES.md) explains them.

What this page does **not** own:

| Topic | Page |
|---|---|
| The terms *Local activity*, *Surface* and *Elsewhere* | [Product scope](product-scope.md#terms-a-newcomer-needs) |
| Window start and width, and why a window start is derived in one place | [Quota readings](quota-readings.md#limits-and-windows) |
| The Off-machine burn and Multi-surface states, the idle gap they use, and the `jsonl_delta` trigger | [State](state.md#when-state-is-evaluated) |
| The session-start and turn-end polls a local change can cause | [Polling](polling.md#extra-polls) |
| When a quota-limit line becomes a `quota_limit_events` row | [Polling](polling.md#a-refused-poll-is-not-an-exhausted-quota) |
| What a `quota_limit_events` row is for | [Capacity learning](capacity-learning.md) |
| What the `usage_limited` goal signal does to a Codex reading | [Codex account](codex-account.md#from-payload-to-reading) |
| The local tables' retention and the `settings` table | [Storage](storage.md#tables-by-purpose) |
| `parse_anomalies` rows (an undecodable log line) | [Diagnostics](diagnostics.md#where-it-is-stored-and-for-how-long) |
| Prices and the estimated token value | [Estimated value](estimated-value.md) |
| The monthly `This machine` / `Elsewhere` / `Not observed` split of spend | [Credits and monthly limits](credits-and-monthly-limits.md) |
| Where the local figures sit in the popover, and their hover text | [popover](popover.md), [explanations](explanations.md) |
| The never-store and never-write rules | [AGENTS.md](../../AGENTS.md#the-four-safety-rules) |

## Terms used here

| Term | Meaning |
|---|---|
| **Quota window** | The five-hour or weekly refill period ([quota readings](quota-readings.md#the-vocabulary)) |
| **Session log** | One `.jsonl` file a tool writes. For Claude Code one file holds lines of one or more sessions; for Codex one file is one thread. For Codex it can also be the compressed form of that file, `.jsonl.zst`; `x.jsonl` and `x.jsonl.zst` are one session |
| **Request** (token event) | One parsed log line that carries token counts: a `TokenEvent`, stored as one `local_usage_events` row |
| **Bucket** | The label stored with each request: a surface name, or `Subagent · <name>` for a helper thread |
| **Helper** | A subagent thread. It runs inside a surface and is never a surface itself |
| **Local write** | Any completed line appended to a watched log, with or without tokens |
| **Liveness timestamp** | The newest of: the newest request seen since launch, the newest stored request, the last local write (`LocalAttribution.lastActivityAt`), each of the sessions the live account reads where the tool names its account ([Sessions by account](#sessions-by-account)) |
| **Session owner** | The account a session belongs to, stored on `local_sessions.account_key`: for Codex the account that started it, from its file's tag (`creator_user_id`, `creator_account_id` in `session_meta`); for Claude the account its file's `session-owner` lines name (`accountUuid`, `organizationUuid`, `sessionId`). A session whose file has no tag or owner line has none and is *unassigned* |

## Where the session logs are

| Tool | Folders read | Files |
|---|---|---|
| Claude | `~/.claude/projects` | Every `.jsonl` below it, any depth |
| Codex | `~/.codex/sessions` and `~/.codex/archived_sessions` | Every `.jsonl` below them, any depth; and every `.jsonl.zst`, read by the backfill, the one-time repairs and the owner pass only |

Hidden files are skipped. (`ClaudeLocalAdapter.defaultRoot`, `CodexLocalAdapter.defaultRoots`,
`JSONLDirectoryWatcher.discover`)

- **Codex reads two folders, not all of `~/.codex`.** Reason: watching the whole folder cost one
  file handle per directory in it, including trees no session log lives in, and once exhausted the
  process's handle table so that every later file open failed. `archived_sessions` stays in
  because it holds real sessions. (test
  `JSONLDirectoryWatcherTests.testBothRootsAreDiscoveredAndDrained`)
- **A missing folder is normal.** It is logged once at INFO and checked again on every rescan, so
  it is picked up when it appears. A folder that exists but cannot be read is logged once as an
  ERROR, because that tree is then not watched. (`noteRootUnusable`; test
  `testMissingRootDoesNotDisableTheOtherRoot`)
- **Codex compresses old session logs.** A session file that has not changed for 7 days becomes
  `x.jsonl.zst` in the same folder (one zstd frame, no dictionary, its size in the header) and the
  plain file is deleted; the archive keeps the plain file's modification time. Resuming the session
  writes `x.jsonl` back, with the archive's time, and deletes the archive. Both can exist for a
  moment, and Codex itself then prefers the plain file. So does Kvotar: of the two names of one
  session, the plain file is read when it is a session file; the archive otherwise, and when the
  one chosen is gone by the time it is opened, the other is tried before the session counts as
  gone. A directory, a FIFO or a link leaving the roots named like the plain file is neither read
  nor hides the archive. An archive is decoded in memory, a chunk at a time, by the zstd library's
  decoder (`ZstdStreamReader`, the only file that imports it; a unit test keeps every other zstd
  call out); nothing decoded is written anywhere. Codex's temporary names during compression and
  restore never match (wrong ending, or hidden). Claude does not compress its logs, and a
  `.jsonl.zst` under Claude's folder is never read. (`SessionFile.openSession`,
  `SessionFile.Reader`; tests `CompressedSessionReadingTests`, `CodexCompressedSessionTests`,
  `ClaudeLocalAdapterBackfillTests.testCompressedFileUnderTheClaudeRootIsNotRead`)
- **The backfill sweeps exactly the watcher's folders.** A narrower sweep would leave a tree whose
  older bytes are never recovered; a wider one would ingest files the app chose not to watch.
- **No database, no watching.** The attribution engine that starts both watchers exists only when
  the database opened. (`PollCoordinator.init`)
- Codex's `state_5.sqlite` and `goals_1.sqlite` sit outside both folders and are read on demand
  ([below](#codexs-local-databases)).

## The live watcher

One `JSONLDirectoryWatcher` per tool owns the file handling; each adapter supplies its parser and
its change rule. (`JSONLDirectoryWatcher.swift`)

- **At launch every existing file is read from its end.** Its read offset is set to its current
  size, so the live path reports only lines appended after launch. Everything before that is the
  backfill's job. A file that appears later is read from its start. (`start`, `noteDiscovered`)
- **Handles are bounded.** A file gets its own change source only if it was modified in the last
  30 minutes, newest first, at most 128 per watcher. Older files keep their offset and cost no
  handle; a later write promotes them and reading resumes where it stopped. Reason: one handle per
  file ever seen eventually exhausted the process. (`syncFileSources`; tests
  `testHistoricalFilesGetNoSource`, `testFileSourceCountIsCapped`)
- **Each directory has one change source**, so new files are noticed. These are not bounded (see
  Known gaps).
- **Debounce: 5 seconds, cancel and reschedule.** Any file or directory event restarts a 5-second
  timer; the read happens when it runs out. (`scheduleFlush`)
- **A rescan every 45 seconds** discovers new files, promotes recently modified ones and reads
  them. Reason: an append to a file without a change source raises no event (a resumed old
  session is one), so without the rescan it stays unread. It also bounds the delay under a steady
  stream of writes that keeps restarting the debounce. (`startRescanTimer`; test
  `testRescanPromotesResumedUnwatchedFile`)
- **Only whole lines are parsed.** A trailing partial line is held until its newline arrives.
  (`readAppended`; test `testPartialLineIsCarriedAcrossFlushes`)
- **A file that shrank is read again from its start**, and a deleted or renamed file loses its
  offset and the adapter's per-file memory. (test `testRotatedFileIsReReadFromStart`)
- **Compressed files are not watched.** The watcher lists `.jsonl` only. Reason: an archive is made
  from a file unchanged for a week and is never appended to; reading it live would report old work
  as live (a local write, a burn tier, a limit line stamped now). Its contents reach the store
  through the backfill instead. (test `CodexCompressedSessionTests.testLiveWatcherIgnoresArchives`)

Each read that found any new line (a *flush*) produces, in this order:

1. **A local write time.** Liveness only, never an amount: it reaches no token row, no rate, no
   burn tier, no session-start poll and no turn-end poll. Reason: Codex writes a turn's token line
   long after the work starts, so a working machine looked idle on token lines alone.
   (`LocalAdapter.localWrites`; tests `AttributionEngineTests.testFileGrowthKeepsTheToolLiveWithoutTokenLines`,
   `CodexLocalAdapterWatcherTests.testTokenlessAppendEmitsLocalWriteButNoTokenEvent`)
2. **The batch of requests**, if any, which the attribution engine stores in one transaction.
   (`AttributionEngine.ingest`)
3. **A meaningful-change signal**, only when at least one of these fired: a bucket not seen
   since launch appeared; a helper bucket not seen since launch appeared (Claude only); the local
   burn tier crossed a boundary; or a quota-limit line was read. (`LocalDeltaSignal.isMeaningful`)
   What it triggers is [state](state.md#when-state-is-evaluated) and
   [polling](polling.md#extra-polls).

   **Only lines that are not history feed it.** A line is *history* when its own time (a
   request's `recordedAt`, a limit line's `observedAt`) is more than 15 minutes before the flush,
   judged once per flush. History adds no bucket to either first-seen set, no tokens to the burn
   tier and no limit observation. A flush that held history and nothing live does not touch the
   burn tracker at all: recording zero could expire an earlier burst and report a crossing that no
   current work caused. A flush with nothing in it (a write with no usage and no limit line) still
   records zero, as before. Outputs 1 and 2 are unchanged: history's requests are delivered and
   stored with their own times (dedup drops what is already stored), and the flush still reports
   its local write.
   Reason: a file found after launch, or one that shrank, is read from its start. Resuming a
   compressed Codex session writes the whole old log back as a plain file; resuming or forking a
   Claude session copies earlier lines into a new file. Those old lines crossed burn tiers, added
   first-seen buckets and (Codex) dated old limit lines with the read time, which could wake a poll
   early or store a false limit observation against today's reading. The launch backfill already
   keeps old lines out of the signal the same way.
   The 15 minutes is the window of the worktree rule's live request (`WorktreeRootCache.liveWindow`).
   The two rules differ at the edges on purpose: a line with no parsable time carries the read time
   and is never history (dropping untimed lines could lose real limits, whose shape is unconfirmed),
   and a line dated in the future is not history either. Accepted trade-offs (Known gaps): a copied
   line younger than 15 minutes still signals; a line with no parsable time counts as written now,
   however old it is; a genuine limit line first read more than 15 minutes after it was written is
   not recorded as an observation (its requests are still stored).
   The turn-end poll needs no change: it already ignores a flush whose newest request is older than
   2 minutes, judged by each request's own time ([polling](polling.md#extra-polls)).
   (`LiveFlush`, each adapter's `emitDelta`; tests `LiveFlushTests`,
   `CodexLocalAdapterWatcherTests.testRestoredHistoryWithALiveLineSignalsOnlyTheLiveLine`,
   `testHistoryOnlyRaisesNoSignalAndTheNextLiveLineIsTheFirst`,
   `testRestoredPrefixWithATokenlessAppendReportsTheWriteOnly`,
   `testHistoryOnlyFlushAfterTheBurnWindowLeavesTheTierAlone` in both watcher suites,
   `ClaudeLocalAdapterWatcherTests.testForkedHistoryWithALiveLineSignalsOnlyTheLiveLine`,
   `testHistoryOnlyRaisesNoSignalAndTheNextLiveHelperLineIsTheFirst`,
   `TurnBoundaryPolicyTests`)

**Burn tiers** count input plus output tokens over the last 2 minutes: below 100 tokens a minute
is none, then low to 1,000, mid to 3,000, high above. Only a crossing matters; the tier is never
shown. These are fixed starting values, because the adapter knows no plan and no provider states a
token budget per window. (`BurnTierTracker`; tests `BurnTierTrackerTests`)

## The launch backfill

The watcher skips everything written before launch. The backfill reads it, once per launch.
(`JSONLBackfillReader`, `PollCoordinator.startJSONLBackfill`, `runBackfill`)

- **It starts after both watchers set their offsets**, so the sweep's range and the live range
  meet with no gap. Overlap is harmless: duplicates are skipped.
- **One background task, Claude first, then Codex**, with a refresh of today's report after
  each, then the one-time repairs below, then another refresh. Nothing waits for it and it never touches the poll loop.
- **Which files:** every `.jsonl` under the tool's folders modified after the cutoff, newest first
  across all folders. The cutoff is the setting `jsonl_backfill_watermark_<tool>` (unix seconds of
  the last sweep's start), or 90 days ago when there is none. Reason for re-reading a whole file:
  it is the only way to fill gaps in the middle of a session the app was also watching. (test
  `ClaudeLocalAdapterBackfillTests.testMidStreamGapIsFilledExactly`)
- **Codex archives.** A Codex session is a candidate when its `.jsonl` changed after the cutoff or
  its `.jsonl.zst` changed after the compressed cutoff, and it is read once, from the plain file
  when there is one (see [Where the session logs are](#where-the-session-logs-are)). The compressed
  cutoff is the routine one, except during the catch-up below.
- **The catch-up of compressed Codex sessions, once.** Because an archive keeps the plain file's
  modification time, an install with a watermark never sees an old archive as changed: sessions
  compressed before the app read them were missing from every long-period figure. Until
  `jsonl_zst_catchup_done_codex` is set, the Codex sweep also reads every archive newer than a
  lower bound stored on the first attempt, `jsonl_zst_catchup_cutoff_codex` (the earlier of the
  routine cutoff and 90 days ago), and uses that stored bound on every retry, however far the
  watermark and the clock have moved since. The bound is computed from the routine watermark, so
  until it is stored the watermark does not move: a launch that could not store it, or could not
  read the watermark (an absent watermark is a first install; one that failed to read is not, and
  starts no catch-up), leaves the watermark where it was. The done key is written only when the
  sweep met nothing transient: every root listed, every candidate of either name ended clean, with
  an unfinished last line, damaged or gone, every write succeeded, and the task was not cancelled,
  checked again after the last write. Otherwise the next launch tries again; rows already stored
  are skipped. On a first install the bound is the usual 90 days. Long-period figures can rise
  once after the update. No new task: it is the routine Codex sweep with a wider range.
  (`PollCoordinator.runBackfill`, `zstCatchUp`; tests `PollCoordinatorCompressedSessionsTests`,
  `testCatchUpRetryKeepsItsFirstRange`, `testWatermarkThatCannotBeReadStartsNoCatchUp`,
  `testCancelledSweepDoesNotFinishTheCatchUp`,
  `CompressedSessionReadingTests.testCancellationDuringTheLastWriteIsNotComplete`)
- **How:** from byte 0 in 1 MiB chunks split at newlines (an archive decoded in chunks of the same
  size); at most 2,000 requests per write; an unfinished last line is left to the live watcher; a
  file deleted between listing and reading is skipped (after trying its other name, for Codex).
  (tests `JSONLBackfillReaderTests`, `CompressedSessionReadingTests`)
- **A damaged archive** (a decode error, a frame cut short, bytes after the frame, an empty or
  non-zstd file) gives the whole lines the decoder produced before it detected the damage, and is
  counted; the rest is lost for good. Valid data in the same input read as the damage (up to
  128 KiB of compressed bytes) can be lost with it: the decoder can refuse that whole call, so a
  small archive damaged in its second block can give nothing, header included (Known gaps). It is
  permanent, so it does not hold the catch-up open. A file that could not be opened or read
  (permission, an I/O error, the decoder unable to get memory), a root or a path to it that could
  not be looked up for a reason other than its absence, a root that could not be listed and a
  modification time that could not be read are transient: they do. A link in a loop names no file:
  under either name it is not a session file, in the listing and when opened, and does not hold
  anything open. (tests `CompressedSessionReadingTests.testTruncatedFrameKeepsTheLinesBeforeTheCut`,
  `testCorruptFrameKeepsWhatCameBefore`, `testReadErrorPartWayIsTransient`,
  `testUnreadableArchiveIsTransient`, `testDecoderOutOfMemoryIsAFailedReadNotDamage`,
  `testRootLookupFailureIsNotGone`, `testLinkLoopIsNotASessionFileEitherWay`,
  `PollCoordinatorCompressedSessionsTests.testTransientReadFailureKeepsTheCatchUpAndTheOwnerPassOpen`,
  `testLinkLoopDoesNotKeepTheOwnerPassOpen`)
- **A frame that ends exactly where a read slice ends is a clean end**, alone or with another frame
  after it. (test `CompressedSessionReadingTests.testFrameEndingOnTheOutputBoundaryIsClean`)
- **A Codex line waits for its newline in at most 64 MiB.** A longer line is skipped up to its
  newline and counted (`linesOverLimit`); the next line is read. It is an accepted guard against a
  decoded stream with no newline, not a claim about the format: a token line is normally a few
  hundred bytes, but no field has a declared length bound, so a token line over 64 MiB would be
  skipped. It applies to both Codex forms and not to Claude, whose countable line is a whole
  assistant message. Both adapters take their limit from one rule by tool.
  (`JSONLBackfillReader.codexLineLimit`, `lineLimit(for:cap:)`; tests
  `CompressedSessionReadingTests.testGiantLineIsSkippedWithBoundedMemory`,
  `ClaudeLocalAdapterBackfillTests.testLongAssistantRecordIsCounted`, `testProductionLineLimits`)
- **One result per file read.** Each file read returns its header (Codex: taken from its first
  line in that same read, never a second open), how the read ended (clean, an unfinished last
  line, damaged, gone, could not be read) and the lines it skipped. The catch-up and the one-time
  repairs decide from these. (`JSONLBackfillReader.FileRead`)
- **Requests only.** No quota-limit detection: a past limit line would be paired with today's
  reading. No change signal, no local write time, no turn-end hook: a past burst must not trigger
  polls or move the burn tier. (test
  `testBackfillEmitsNoDeltaSignalsAndQueuesNoQuota429s`)
- **The watermark moves to the sweep's start time after the sweep.** A crash mid-sweep keeps the
  old watermark, so the next launch sweeps again for free.
- **Codex keeps a second cumulative-total memory for the backfill**, cleared at each file's first
  chunk. Reason: judging a file read from byte 0 against the live memory, already at the file's
  end, would drop every turn as already counted. (`CodexLocalAdapter.backfillParse`)
- Each sweep logs files scanned, vanished, unreadable and undecodable, lines over the limit, slices
  that were not text, failed writes, a failed listing, whether it was complete, parsed, inserted and the inserted token count
  (and, during the Codex catch-up, its bound), so the one-off jump in long-period figures can be
  explained.

## What one request is

### Claude Code

A line is a request when it decodes with `type == "assistant"` and has a `sessionId` and a
message id or request id. Every other line is ignored, silently; only a line that will not decode
at all is reported as a parse anomaly. (`ClaudeJSONLParser.parseLine`; tests
`testNormalSessionParsesAssistantEventOnly`, `testMalformedAndNonAssistantLinesIgnored`,
`ClaudeParseAnomalyTests`) A `session-owner` line is the one other line read: it gives the
session's owner ([Sessions by account](#sessions-by-account)).

| Kept | From |
|---|---|
| Session | `sessionId` |
| Project | `cwd` |
| Model | `message.model` |
| Bucket | `isSidechain`, `attributionAgent` ([below](#surfaces-and-helpers)) |
| Input, output, cache read | `message.usage.input_tokens`, `output_tokens`, `cache_read_input_tokens` |
| Cache write | `cache_creation_input_tokens`; else the sum of the two `cache_creation` tiers; else 0 |
| 1-hour share of the cache write | `cache_creation.ephemeral_1h_input_tokens`, capped at the cache write; `nil` when the line has no tier breakdown; 0 when the breakdown has no 1-hour field |
| Time | The line's own `timestamp`; the read time only when it is missing or unreadable |

`slug` is decoded but not stored. (tests `testCacheCreationSubTierFallbackAndAbsent`,
`testCacheWriteTiersAreCarriedAsASubsetOfTheTotal`, `testRecordedAtUsesLineTimestamp`)

**The line's own time, not the read time.** Reason: lines read late (after a sleep, or by the
backfill) must land at the moment they happened, or they look like a burst now.

### Codex

Each file is one thread. Its session id is the file name without `.jsonl`; for `x.jsonl.zst`, one
trailing `.zst` is removed first and the same rule applied, so both names give one id and every id
and key already stored stays the same. A request's source name is the plain file name. The thread
row in `state_5.sqlite` is looked up by the plain path first, then by the path as read.
(`CodexLocalAdapter.sessionId`, `resolveMetadata`; test
`CodexCompressedSessionTests.testArchiveReplacingThePlainFileInsertsNothing`)

- **Line 1, `session_meta`,** gives the originator, `source`, `thread_source`, the helper's
  nickname, `parent_thread_id`, `forked_from_id`, and the session's owner: `creator_user_id` and
  `creator_account_id` become an `AccountKey` at once, the same key the account adapter gives a
  reading of that login and workspace, and the raw ids go no further. The owner is read
  independently of the originator; a missing or blank id gives no owner. A header first seen
  incomplete is read again once its line is complete, and bytes that start with a session header
  (a new file, or one cut back and written again under the same path) replace what was
  remembered for that file. (tests `CodexJSONLParserTests.testSessionMetaTagBecomesKey`,
  `testOwnerIsReadWithoutAnOriginatorAndBlankIdsAreNoOwner`, `testUntaggedFileHasNoKey`,
  `CodexLocalAdapterWatcherTests.testHeaderArrivingAfterDiscoveryStillTagsTheSession`,
  `testFileRewrittenUnderTheSamePathTakesItsNewOwner`) It is read once per file, up to the first
  newline, in 64 KiB steps up to 1 MiB, because it embeds the session's configuration and is often
  larger than one small read. A file whose first line is missing or malformed still counts; its
  requests go to the `Unknown` bucket. The optional session fields (`source`,
  `thread_source`, the fork markers, the nickname, and `turn_context`'s model) decode leniently: a
  wrong shape drops that field, never the line. A wrong shape of `type`, `originator` or `info`
  fails the whole line. (`captureOriginator`, `parseSessionMeta`; tests
  `testLargeSessionMetaResolvesOriginator`, `testNestedSourceObjectDoesNotLoseOriginator`)
- **`turn_context` lines** (top-level `type`) give the model. Each request takes the newest
  `turn_context` model above it in the file, remembered across reads; before the first one, the
  thread's model from `state_5.sqlite`. The line must decode: chat lines can mention the word.
  (tests `testTurnContextModelAppliesToFollowingEventsAndSwitchesMidFile`,
  `testEventsBeforeFirstTurnContextUseCarryThenSessionModel`,
  `testChatLineMentioningTurnContextDoesNotChangeModel`)
- **A request is a line with `payload.type == "token_count"`** and a
  `payload.info.last_token_usage.total_tokens`. A token line without usage is skipped. (test
  `testNullInfoTokenEventDropped`)

| Kept | From |
|---|---|
| Input, output | `last_token_usage.input_tokens`, `output_tokens` |
| Cached input | `last_token_usage.cached_input_tokens`, stored in the `cache_creation_tokens` column; cache read is 0 |
| Project | `cwd` from `state_5.sqlite` |
| Time | The line's own `timestamp`; the read time only when it is missing or unreadable |

`reasoning_output_tokens` is decoded and deliberately not added: it is already inside
`output_tokens`. (test `testReasoningTokensAreNotAddedToOutput`)

Three rules drop a token line that would count work twice. Each dropped line writes a parse
anomaly with fixed text, so the rate stays visible.

1. **Re-recorded turn.** Codex sometimes writes the same turn again under a new timestamp. A line
   whose cumulative `total_token_usage.total_tokens` is not above the previous line's in the same
   file is a re-record and is dropped. Lines with no cumulative total are never dropped by this
   rule. (tests `testReEmittedTurnWithUnchangedCumulativeTotalIsDropped`,
   `testCarriedCumulativeTotalDropsReEmissionAcrossReads`,
   `testEventWithoutCumulativeTotalIsExemptFromDropRule`)
2. **Rebuilt counter.** If the cumulative total fell by more than this line's own turn, Codex
   rebuilt its counter (a resumed thread can do this). The line is kept and the memory restarts
   from it. Reason: a re-record sits at most one turn below; treating a rebuilt counter as one
   silenced hours of real turns. Fails soft: an old turn re-recorded after a rebuild is
   counted once more. (tests `testCumulativeCounterResetRebasesCarryInsteadOfDropping`,
   `testRegressionWithinOneTurnIsStillDropped`, `testCounterResetAcrossReadsViaCarry`)
3. **Inherited fork history.** When `session_meta` carries a fork marker and its timestamp parses,
   token lines stamped within 2 seconds of it are the parent thread's history copied into the
   fork, and are dropped before they can set the cumulative memory. Reason: the copy arrives
   within milliseconds and the first real turn many seconds later. A helper that carries
   `parent_thread_id` but inherits nothing loses nothing. Accepted: if the parent was never read,
   those turns are not counted anywhere. (tests
   `testForkedFileInheritedBlockDroppedAndGenuineTurnsKept`,
   `testParentThreadIdWithoutInheritedBlockLosesNothing`,
   `testInheritedBlockDoesNotPoisonCumulativeCarry`)

### What is never decoded or stored

- **Message, prompt and code content is never decoded or stored.** The decoders declare only the
  metadata fields in the tables above; everything else on a line is skipped by the decoder. Codex's
  first line is read whole into memory to find its end, but only its declared fields are decoded.
  (`RawEvent` in both parsers; tests `NoContentStoredTests` in ClaudeAdapter and CodexAdapter,
  which ingest a marked prompt, answer, tool call and tool output through the backfill and the
  live watcher with debug logging and capture on, and find the marker in no table, log or ordinary diagnostics bundle)
- **Error-flagged lines are scanned as raw text** for quota markers by both parsers
  ([below](#quota-limit-lines)). The scan looks for fixed words in memory; nothing from the line
  is kept but the file name and a time.
- **The working directory is stored** as the project (`local_sessions.project`).
- **The one-time import of past limit readings** decodes, on a Codex line whose bytes contain
  `"rate_limits"`, only `type`, `timestamp`, `payload.type` and, in `payload.rate_limits`,
  `limit_id`, `limit_name`, `plan_type` and each window's `used_percent`, `window_minutes` and
  `resets_at`; from the first line only its type, time, the two creator ids (a digest at once) and
  whether a fork marker is there. (`CodexPastLimits`; tests
  `NoContentStoredTests.testPastLimitFieldsReachNoTableLogErrorOrBundle`)
- A line that will not decode is recorded by field names only, never values
  ([diagnostics](diagnostics.md#where-it-is-stored-and-for-how-long)).
- Kvotar never writes to these folders or to Codex's databases
  ([AGENTS.md](../../AGENTS.md#the-four-safety-rules)).

### Quota-limit lines

A *quota-limit line* is the user's own session reporting that it hit a usage limit. It is not
Kvotar's own refused poll ([polling](polling.md#a-refused-poll-is-not-an-exhausted-quota)).

| Tool | A line counts when | Its time |
|---|---|---|
| Claude | It decodes with `isApiErrorMessage == true` | The line's `timestamp`, else the read time |
| Codex | It decodes with `payload.type == "error"` or top-level `type == "error"` | The line's `timestamp`, else the read time |

…and its raw text, lower-cased, contains one of `usage limit`, `rate limit`, `limit reached`,
`rate_limit`, `usage_limit`, `429` or `529`. (`Quota429Observation.lineContainsQuotaLimitMarker`,
`ClaudeJSONLParser.detectQuota429`, `CodexJSONLParser.detectQuota429`; tests
`BurnTierTrackerTests.testQuotaLimitMarkerMatches`, `testQuotaLimitMarkerRejectsOrdinaryErrors`,
`testQuota429ObservationEmittedFromTokenlessFlush`, `testQuota429LineWithoutTimeIsDatedByTheRead`
in both watcher suites, `CodexJSONLParserTests.testQuota429ObservationTakesTheLinesOwnTime`)

- **Both shapes are an unverified working assumption.** No real Claude Code or Codex limit line has
  been captured; the detectors are isolated so the shape can be corrected in one place when one is.
- **Live path only**, never the backfill, and only when the line is not history (see the
  meaningful-change signal under [The live watcher](#the-live-watcher)).
- Observations ride on the meaningful-change signal (a flush with no requests still carries them).
  Whether one becomes a row is [polling](polling.md#a-refused-poll-is-not-an-exhausted-quota)'s
  rule; what the row is for is [capacity learning](capacity-learning.md).

## Counting tokens

Claude's four columns are separate quantities. Codex's cached input is part of its input, and its
reasoning output is part of its output. Every count follows from that.

| | Claude | Codex |
|---|---|---|
| **Displayed token count** | input + output + cache write + cache read | input + output |
| **Cache hit** | cache read ÷ (input + cache read + cache write) | cached ÷ input |
| **Recent rate and burn tier** | input + output | input + output |

- **Displayed count** (`DisplayedTokens.sum`) is the one rule for the popover, the History window,
  today's report, the surface split and the backfill log. Reason: Claude's cache reads are most of
  its tokens and leaving them out understated work many times over; adding Codex's cached slice
  counted it twice. (tests `DailyLocalReportReaderTests.testClaudeTotalsReconcileExactlyAcrossProjectsAndModels`,
  `testCodexTotalsUseInputPlusOutputAndCachedSubset`)
- **Cache hit** (`CacheHit.ratio`) is `nil`, shown as `—`, when the denominator is zero, never 0.
  For Codex the cached amount is read from **both** cache columns: older stored rows kept it in
  `cache_read_tokens`, newer ones in `cache_creation_tokens`, and no row uses both
  (`ModelTokenTotals.codexCachedInputTokens`). (tests
  `AttributionEngineTests.testCodexCacheHitIsIdenticalAcrossBothStorageConventions`,
  `testCodexCacheHitNilWhenNoCachedTokens`)
- **Claude's 1-hour cache-write share** is a part of the cache write, never added to a count. Only
  the estimated value reads it ([estimated value](estimated-value.md)). (test
  `testTierSplitLeavesTheDisplayedTokenColumnsUntouched`)
- **The recent rate is per minute over the last 2 minutes**, by each request's own time, so a
  late-read backlog does not look like a burst. (`AttributionEngine.tokensPerMinute`; test
  `testBackdatedCatchUpBurstDoesNotInflateRate`)

## Deduplication

| Tool | Key |
|---|---|
| Claude | `<message.id>_<requestId>`; `msg:<message.id>` without a request id; the bare request id without a message id; no key, no request |
| Codex | `<session id>_<line timestamp>_<last_token_usage.total_tokens>` |

- **The session is not part of a request's identity.** Resuming or forking a Claude session copies
  earlier lines into a new file under the new session id; the same billed message must not count
  twice. (test `SQLiteStoreTokenEventsTests.testLiveWriteSkipsSameKeyUnderAnotherSession`)
- **One response written as several lines shares one key** and counts once. Changing that would
  double nearly half of Claude's tokens. (test
  `ClaudeJSONLParserTests.testWithinSessionContentBlockRepeatsShareOneKey`)
- **The store skips a request whose key already exists for the tool under any session**, in the
  new or the older Claude key form, and then also skips its session update. The live write and the
  backfill share this check (`SQLiteStore.duplicateExists`). The table's own key (session, tool,
  key) with `INSERT OR IGNORE` is a second guard. (tests `testDuplicateDedupKeyIsIgnored`,
  `testLiveWriteSkipsWhenLegacyKeyRowExists`,
  `testBackfillSkipsKnownDedupKeyAcrossSessionIdConventions`, `testBackfillRerunInsertsNothing`)
- Codex re-records and fork copies carry new timestamps, so no key can catch them; the parser drops
  them ([above](#codex)).
- **A compressed Codex session is the same session as its plain file**: same id, same keys, so a
  session stored from `x.jsonl` and read again from `x.jsonl.zst` inserts nothing. (test
  `CodexCompressedSessionTests.testArchiveReplacingThePlainFileInsertsNothing`)

## Surfaces and helpers

**Claude.** A main-agent line is `Claude Code`. A sidechain line is `Subagent · <attributionAgent>`,
or `Subagent · Unknown` without an agent name. Claude Desktop chat writes no session log, so
Claude has one surface. (`ClaudeJSONLParser.surfaceBucket`; tests `testSubagentNamedBucket`,
`testSubagentUnnamedBucket`)

**Codex.** Decided from the file's first line:

1. `thread_source == "subagent"` **and** a `parent_thread_id` → a helper:
   `Subagent · <nickname>`, or `Subagent · Unknown` without one. Reason: Codex also tags top-level
   threads `subagent`; the parent id is what separates a helper from the thread that spawned it.
2. Otherwise the originator decides (`CodexSurface.bucket`):

| Originator | Bucket |
|---|---|
| `Codex Desktop`, `codex_work_desktop` | `Desktop` |
| `codex_vscode` | `IDE extension` |
| `codex_cli_rs`, `codex_exec`, `codex-tui` | `CLI` |
| anything else | `Unknown` |

`source` is not used: the desktop app reports the editor shell's name for itself, so reading it
told desktop users they had used an editor extension. Editors cannot be told apart. An unmapped
originator stays `Unknown` until it is observed writing local sessions and added here; related
cloud originators are not mapped ahead of time. (tests
`testCodexDesktopWithVSCodeSourceIsDesktop`, `testCodexVSCodeOriginatorStaysIDEExtension`,
`testCodexTUIOriginatorIsCLI`, `testSubagentTagWithoutParentIsATopLevelThread`,
`testParentedThreadWithoutNicknameStaysSubagentUnknown`,
`testUnobservedWorkOriginatorFamilyStaysUnknown`)

**Helpers are not surfaces** (`SurfaceWorkSplit`). A bucket starting `Subagent · ` is a helper; the
rest are surfaces. A surface is *active* when its newest request is less than 8 minutes old;
`Unknown` is never active, because nothing could name it. Helper nicknames never reach the UI. How
state uses the active count: [state](state.md#the-states). (tests `SurfaceWorkSplitTests`)

## Codex's local databases

Two files Codex maintains in `~/.codex` are read, never written.
(`CodexSQLiteMetadataReader`)

| File | Query | Used for |
|---|---|---|
| `state_5.sqlite` | `model`, `cwd`, `source`, `git_branch` from `threads` where `rollout_path` is the log file's full path | `cwd` as the project; `model` as the fallback model. `source` and `git_branch` are read and unused |
| `state_5.sqlite` | `id`, `cwd` from `threads` where `rollout_path` is the log file's full path, at most two rows (`pointerCandidate`) | Only for the [worktree pointer](#worktrees), and only when a live request in a temp folder could cause a read: exactly one row, whose `cwd` bytes are in full valid UTF-8 with no NUL |
| `goals_1.sqlite` | Whether any `thread_goals` row has `status = 'usage_limited'`; for an identified account, the `rollout_path` of every such row's thread (`thread_goals.thread_id` → `threads.id` in `state_5.sqlite`) | The over-quota signal on [Codex account](codex-account.md#from-payload-to-reading); each path's own tag decides whose limit it was |

How they are opened:

- **Directly through `sqlite3`, read-only, opened and closed on every call.** They are not
  Kvotar's database, so not through its store, and no connection is held against Codex's writer.
- **Named columns only, never `SELECT *`**, so added columns and tables change nothing.
- **Two attempts.** First a plain read-only open, the only mode that sees writes still in Codex's
  write-ahead log. Only if that fails with `SQLITE_CANTOPEN` (Codex has closed the file and its
  `-shm` side file is gone, which a read-only connection cannot recreate), open again with
  `immutable=1`; the main file is then the whole truth. Never `immutable` first: while Codex
  writes it would ignore the log. (tests `testClosedWALGoalsFileIsRead`,
  `testClosedWALStateFileIsRead`, `testOpenWALFileSeesUncheckpointedWrites`)
- **A missing file, missing table or failed query reads as no data** (`nil` or `false`). A missing
  file is silent; a failed open or query is logged at DEBUG only. (tests `testMissingDatabaseFilesFallBackGracefully`, `testMissingTableFallsBackGracefully`)
- **The thread lookup runs on every parse** of that file. When it finds nothing (the row is missing
  or locked), the last good answer for that file is used until a lookup succeeds again. Reason: the model changes when the user switches it
  mid-thread. The match is by `rollout_path`: the thread id is not the file name.

## Storing a request

One flush, one transaction (`SQLiteStore.writeTokenEvents`):

- **`local_sessions`, upserted per request:** earliest start time kept, last-seen time advanced,
  `project` is the folder of the earliest request, each other metadata column takes the newest
  non-null value. (test `testSessionProjectIsTheFolderOfItsEarliestRequest`) The session's owner
  is written when the row is first stored and fills a NULL later; **a stored owner is never
  replaced**. A file rewritten under the same path by another account keeps the first owner in
  storage, and the case is logged (see Known gaps). (`SQLiteStore.upsertSession`; tests
  `testTokensCountUnderTheSessionsAccount`, `testStoredOwnerIsNeverReplaced`)
- **`project_root`** is the repository of a worktree folder ([Worktrees](#worktrees)), stored
  beside the raw `project`, which it never replaces. It follows the winning folder: an incoming
  folder that wins and differs brings its own root (none clears it); the same folder fills a
  NULL root and never erases one, so an earlier same-folder request from the backfill, which
  never carries a root, keeps a live root; a losing folder changes nothing. (tests
  `SQLiteStoreProjectRootTests`)
- **A duplicate request changes nothing but a missing root.** A request already stored under any
  session is skipped, tokens and session upsert alike. When the skipped copy carries a root, one
  narrow update fills it on the copy's own session row: only while that row has no root, and only
  when the row's folder is the copy's folder, or the row has no folder and this very session
  already holds the request (its key, in either form; the folder is then filled too). So both
  arrival orders, live then backfill or backfill then live, store the same root, a request still
  counts once, and a fork's copy of its parent's request never fills the fork's folder.
  (`SQLiteStore.fillProjectRoot`; tests
  `testBothArrivalOrdersStoreTheSameRootAndCountTheRequestOnce`,
  `testADuplicateFillsAFolderTheFirstCopyLacked`, `testAForkCopyNeverMovesWork`)
- **`local_usage_events`, one row per request,** with its own model and bucket. Readers use the
  request's values and fall back to the session's where a row has none (older rows).
- **A request with no tokens at all asserts no model.** Claude Code writes a zero-token placeholder
  (model `<synthetic>`) for a turn that failed before the API; it must not rename the session or
  reach a per-model row. (`TokenEvent.attributableModel`; test `testZeroUsageEventNeverAssertsAModel`)
- **Stored rows are permanent** ([storage](storage.md#permanent-means-permanent)); only the
  one-time repairs below changed them.
- `session_summaries` rows are written by the retention job for sessions idle over 24 hours
  ([storage](storage.md#the-retention-job)). Nothing in the app reads them.

## Sessions by account

Local activity is kept per account for both tools ([decision 0006](../decisions/0006-accounts.md)):
tokens, projects and estimated value count under each session's owner, also when that is not the
live account. Reason: after a switch in the Codex desktop app, terminal sessions kept running on
the previous account (they go through a shared Codex background process that keeps its sign-in),
and an open session stays on the account that started it; the tag and the plan in the session's
own replies agreed in every case, so the tag records the account that did the work.

**Claude's owner lines.** Claude Code writes `session-owner` lines into its session files, with
`accountUuid`, `organizationUuid` and `sessionId`; the key is made from the two ids the way a
reading's is ([Claude account](claude-account.md#whose-reading-it-is)). The parser decodes such a
line on its own shape and reads nothing else from it; a missing, odd or non-UUID line means "no
owner", never an error, and its ids are never logged. Reason: the line is new and undocumented
and may change. In file order the first owner line for a session wins. Token lines before the
first owner line are stored without an owner, and the session takes its owner from the first
tagged token line, because the store fills an empty owner and never replaces one. A subagent file
has no owner line; its token lines carry the parent session's id (checked on real files), so
they fall under the parent's owner. A line with no session id in a file of one
known session (a subagent file's parent folder names it) counts as that session's; otherwise it
stays unowned. The backfill reads a subagent's parent file for owner lines first, so a parent
older than the cutoff still gives the owner. The live watcher starts at the end of each file, past
owner lines already in it, so the first time a file is written after launch its whole file (and
its parent's, for a subagent) is scanned once for owner lines; a failed scan is tried again.
What a session file is, is one rule for every reader, both tools (`SessionFile`): a regular file,
links resolved, whose resolved path lies under a resolved root. The watcher, the backfill, the
owner pass and the owner scans use it, and a file is opened without following a link and checked
to be a regular file once open. A subagent's parent is taken only from the
`<root>/<project>/<session>/subagents/` layout. The one exception is Codex's over-quota check, which
reads a rollout path from Codex's own database with no watched root: it keeps only the
regular-file rule. A link inside the sessions folder, under another name, that points at another
session file is read as a second session, and its tokens count twice (Known gaps; this predates
accounts). (`ClaudeJSONLParser.sessionOwners(inFileAtPath:)`,
`ClaudeLocalAdapter`; tests `ClaudeSessionOwnerTests`)

**One rule decides whose sessions a local read takes** (`AccountKey.localOwner`, the same for both
tools): an identified live account reads its own sessions; the tool's *first identified account* (the
`known_accounts` row of kind `identified` written first, by rowid; not by `first_seen_at`, a
wall-clock time that a clock set back would reorder) also reads every session with no owner, whatever its date. This is not the quota
side's adoption mark (`adopted_history_before`): the first account reads them whether or not there
were old quota rows to adopt, so a fresh install shows its past untagged session files too. It
reads them only once the tool's one-time pass below is recorded as complete
(`jsonl_account_tag_done_<tool>`, `SQLiteStore.sessionOwnerPassKey(tool:)`); the other tool's pass
does not count. Before it, a session with no
owner can be one whose file names another account, so until then the first account reads its own
only; the pass's completion reloads the day's report, the popover's figures and History. Any
other identified account reads its own only. The "account not identified" mode and a tool with no
account proven yet read every session of the tool, as before accounts were tracked. Whether
the live account is the first is read once where the live account is learnt
(`SQLiteStore.isFirstIdentifiedAccount`, at launch and at each activation in `PollCoordinator`;
`historyOwner` for History, as `HistoryOwner.liveIsFirstAccount`), never per query; the first
account stays the first. A failed read is not kept as "not first": it stays unknown, the account
reads its own sessions only meanwhile, and its next successful poll reads it again. Every local reader takes the same `owner:` parameter, a `LocalOwner`
(left out = every session of the tool; `.only` = one account's; `.withUnowned` = the first
account's), applied through the session row
(`LocalOwnerFilter`): the token totals by model and by surface,
session counts, the current session, the newest and oldest request, request times, the daily
read, project and session totals, activity hours, and the estimated value. The callers that pass
it: `AttributionEngine`, `DailyLocalReportReader`, `HistoryReportReader`, `OffMachineEstimator`
and `PollCoordinator` (the day grain's session counts, the monthly attribution's local value).
A past session has its real owner or none; nothing is rewritten for the first account.
(tests `HistoryReportReaderAccountTests.testOtherAccountsSessionAddsNothingToTokensProjectsOrValue`,
`testUnidentifiedModeAndUnprovenToolReadEverySession`, `testFirstAccountReadsItsOwnAndUnownedSessions`,
`testFirstAccountWaitsForItsOwnToolsOwnerPass`,
`testFirstAccountReadsUnownedSessionsWithNoOldQuotaRows`,
`testFailedOwnerLookupShowsNoQuotaRows`,
`AttributionEngineTests.testOtherAccountsSessionAddsNothingToPopoverOrDailyReport`,
`testFirstAccountReadsSessionsWithNoAccount`,
`SQLiteStoreTokenEventsTests.testFirstAccountReadsItsOwnAndUnownedSessions`,
`SQLiteStoreAccountsTests.testFirstIdentifiedAccountIsTheIdentifiedRowWrittenFirst`,
`PollCoordinatorAccountSwitchTests.testFirstAccountDayHoldsSessionsWithNoAccount`,
`testFirstAccountReadsNoUnownedSessionBeforeTheOwnerPassCompletes`,
`testFailedFirstAccountLookupRecoversAtTheNextPoll`,
`testFirstAccountDayHoldsSessionsWithNoAccountOnAFreshDatabase`,
`PollCoordinatorClaudeAccountTests.testFirstClaudeAccountReadsNoUnownedSessionBeforeThePassCompletes`,
`testFirstClaudeAccountDayHoldsSessionsWithNoOwner`; the account tests run for both tools)

**While the pass runs, local reads are partial.** From the start of a tool's pass until every
reader knows it is done, an identified live account's own sessions may still have no owner, and
the first identified account's read would also leave out the sessions the pass is about to open
to it. Two rules follow, both shared and keyed by tool, so they hold for Codex too; in practice
they matter at the first launch after an update, when a pass runs.

- **For any identified live account, first or not** (`PollCoordinator.localReadPartial`), the
  state, the forecast rows, the window split on screen and the notification inputs, the Elsewhere
  notification among them, take no local input: no activity time
  (`quota_series.last_local_activity_at` stays empty, so they see "unknown"), no recent local
  tokens, no active surfaces, helpers, model or project, and no window split is shown. This holds
  for the poll, the re-evaluation from the reading on screen and the launch restore. Reason:
  missing local work must not read as Elsewhere.
- **For the first identified account** (`holdsLocalRead`), nothing from the partial read is
  shown either. The popover's local section shows its loading state (`Loading local activity…`)
  as soon as the pass starts, and a daily read that began on the other side of the pass's start or
  end is dropped and read again (`localReadEpoch`). An open History window drops its content and
  waits under its own loading state ([History](history.md#the-30-day-report)). A monthly-meter
  rise that spans the pass is not filed to this Mac or elsewhere: the high-water mark moves and the
  rise stays unattributed
  ([credits and monthly limits](credits-and-monthly-limits.md#the-monthly-attribution-split),
  with its known gap).

The hold ends only after the pass's completion is written and every reader has been told; then
the day's report is read again, whether the pass completed or not. A pass cancelled between files
is not complete and runs again at the next launch. (tests
`PollCoordinatorClaudeAccountTests.testFirstAccountShowsLoadingWhileThePassRuns`,
`testPollUsesNoLocalInputWhileThePassRuns`, `testSecondAccountTakesNoLocalInputWhileThePassRuns`,
`testMonthlyRiseAcrossThePassStaysUnattributed`,
`ClaudeSessionOwnerTests.testCancelledPassStopsBetweenFiles`; Claude only)

**An unassigned session is shown under the first identified account only.** A file that
carries no tag, or one gone from disk before the pass below, leaves its session unassigned: kept
with no owner, read by the first identified account beside its own sessions with no mark, and by
no other identified account. It counts under the first account even when another account did the
work. An event whose session row is missing is read by no identified account, the first
included: the joined readers drop it for every owner. (tests
`SQLiteStoreTokenEventsTests.testUntaggedSessionIsShownUnderNoAccount`,
`testFirstAccountReadsItsOwnAndUnownedSessions`)

**Activity signals carry their session's owner.** Two different rules, one for activity and one
for quota-limit lines.

- *Activity.* A request and a local write count as the live account's activity (liveness, recent
  rate, helper count, active surfaces) only when the live account reads their session by the rule
  above: its own, and for the first identified account a file with no tag too. The session's owner
  is the one the store keeps for it when there is one, which wins over the owner the signal
  carries (`SQLiteStore.storedSessionOwners`); writes and quota-limit lines of both tools carry
  their session id for this. When the stored owner cannot be read, a signal that names a session
  is left out of live activity (its events are still stored). (test
  `AttributionEngineTests.testFailedOwnerLookupLeavesTheSignalOut`) A signal from
  another account's session, or from a file with no tag under any other identified account, is
  stored and counts for nothing live. The in-memory signals are dropped at a switch and the stored
  newest-event time is read for the live account, so liveness survives a relaunch.
  (`AttributionEngine.setLiveAccount`; tests
  `AttributionEngineTests.testOtherAccountsSessionDoesNotKeepLiveAccountActive`,
  `testLivenessOfLiveAccountSurvivesRelaunch`, `testMatchedWriteWithNoTokenRowsIsLocalWork`,
  `testFirstAccountReadsSessionsWithNoAccount`, each for both tools)
- *Quota-limit lines.* A quota-limit observation (a late 429) is written to `quota_limit_events`
  only when its session's owner names the live account: the owner the store keeps for the
  session, else the one its file names. It does not follow the first account's rule: under any
  identified account, an observation from a session with no owner is dropped, the first account
  included. With no identified account live, or in the "account not identified" mode, every
  observation is kept. When the stored owner cannot be read, an observation of a known session
  is left out; when the account changes during that lookup, nothing is written.
  (`PollCoordinator.limitEvents`, `writeQuota429Events`; tests
  `testClaudeLimitEventIsLeftOutWhenTheOwnerLookupFails`,
  `testLimitEventIsDroppedWhenTheAccountChangesDuringItsLookup`,
  `PollCoordinatorAccountSwitchTests.testLate429FromAnotherAccountIgnored`,
  `PollCoordinatorClaudeAccountTests.testClaudeLimitEventNeedsItsSessionsOwnerToNameTheLiveAccount`,
  `testClaudeLimitEventTakesTheStoredOwnerOfItsSession`)

**The one-time pass over past sessions** (`PollCoordinator.runSessionOwnerPass(tool:)`,
`SessionOwnerPass`, `CodexLocalAdapter.sessionOwners`, `ClaudeLocalAdapter.sessionOwners`,
`SQLiteStore.setSessionOwners`). Sessions stored before owners were recorded have none, and a
session whose requests are all stored never passes through the token write again (its duplicates
are skipped before the session row is touched). So at launch, before the backfills, each tool has
one pass, Codex's then Claude's, sharing the listing, re-find, batching and completion logic
(`SessionOwnerPass`). It walks every session file of the tool under its roots, whatever its
modification time and the backfill watermark, and sets `account_key` by session id where it is
NULL. Codex reads only each file's first line, and lists its compressed files too, one entry per
session (the plain file when it is a session file); a session found again after a move is matched
under either name. The header is the physical first line only when it ends within 1 MiB of
(decoded) bytes, the same rule the backfill applies to the same line, so a session's owner does not
depend on which reader saw it; a longer first line is no header, and a later `session_meta` line
is never taken instead. An archive damaged before its first line ends has no header, like a plain
file whose first line carries no tag: its session stays unassigned and the pass can still finish.
Only a transient failure (open or read) keeps the pass open. (`CodexJSONLParser.readLocalFirstLine`,
`SessionFile.readFirstLine`; tests `CodexCompressedSessionTests.testOwnerPassReadsArchives`,
`testHeaderPastTheLimitGivesNoOwner`) Claude scans each whole file for owner lines,
decoding only the lines that hold the marker and skipping a line over 1 MiB; where two files name
the same session, the first read wins. On a large Claude folder this first pass delays the launch
backfill once. It touches no token count, needs no live account and
no poll, and can be interrupted and run again. A file that cannot be opened is looked for again
under both roots (a rollout archived meanwhile); a file that opened and then failed to read is
unreadable, not a file with no first line. Only Codex looks a gone file up again by name (a
rollout name is unique and rollouts move to the archive); a Claude file of the same name in
another project is a different file, so a Claude file that is gone counts as gone, and one that
could not be opened and still exists is unreadable. A root counts as absent only when the lookup says it
does not exist; any other answer (a parent folder that cannot be entered, a root that is not a
folder or cannot be listed in full) is a failed listing. The setting
`jsonl_account_tag_done_codex_v2` is written only when every file was read or is gone, every root
was listed and every owner stored (for Claude, `jsonl_account_tag_done_claude` the same way). Its
first version, `jsonl_account_tag_done_codex`, was written by passes that read plain files only; the
new key makes an existing install run the Codex pass once more on upgrade, in its usual place
before the backfill and with its usual hold, now reading archives. The old key stays, unused. (test
`PollCoordinatorCompressedSessionsTests.testOwnerPassRunsAgainOnUpgradeAndReadsArchives`) A
listed path that could not be looked up, or a file gone from its place that may have come back
under a name the pass did not read, also leaves the pass incomplete (`SessionFile.kind`). A file
moved while the pass is listing files can still be missed; its session then shows under the
first account (Known gaps);
otherwise the pass runs again at the next launch. When it finishes, the day's report is read
again, the popover's local figures are recomputed from the reading on screen, and an open History
window loads again. Session ids follow the file name (`sessionId(forFilePath:)`); a row stored
under another session-id convention does not match and stays unassigned. (tests
`CodexLocalAdapterBackfillTests.testPassReadsEveryFileAndSkipsUntaggedOnes`,
`testFullyStoredSessionGetsOwnerFromMetadataPass`, `testPassStampsOnlyAfterAllReadableFiles`,
`testFileArchivedMidPassIsReadWhereItNowIs`, `testFileGoneFromBothRootsLetsThePassFinish`,
`testFileThatCannotBeOpenedKeepsThePassOpen`, `testMissingRootIsFineUnlistableRootIsNot`,
`testRootBehindAParentThatCannotBeEnteredIsAFailedListing`,
`CodexJSONLParserTests.testReadFailingAfterTheOpenIsNotNoLine`,
`SQLiteStoreTokenEventsTests.testSweepIsRestartableAndCountsOnce`,
`PollCoordinatorAccountSwitchTests.testPassRunsWithNoLiveAccount`,
`testPassWithAFailedWriteRunsAgain`, `testPassWithAnUnreadableFileRunsAgain`,
`testPassRecomputesTheLocalFiguresFromTheReadingOnScreen`,
`PollCoordinatorClaudeAccountTests.testClaudePassRunsWithNoLiveAccount`,
`ClaudeSessionOwnerTests.testPassInterruptedAndRunAgain`, `testFileWithNoOwnerLineStaysUnassigned`,
`testUnreadableFileIsNotReplacedBySameNameElsewhere`)

**Known gaps of Claude's owners**, stated where they apply: a session keeps the first owner it was
stored with, also when a later owner line in the same file names another account; a session whose
only token lines come before its owner line, and that gets no later token line after the pass has
run, stays unassigned; Claude session files from before about November 2026 carry no owner line,
so their sessions are unassigned and count under the first account. A Claude account switch was
tested with synthetic data only (Known gaps).

**Known and accepted:** after a switch in the desktop app, terminal sessions can keep spending
the previous account, so the live account's local section can be empty while the user is working.
Nothing on screen says so (Known gaps).

## From requests to figures

`AttributionEngine.attribution(for:windowStart:)` turns the stored and in-memory data into one
tool's local figures (`LocalAttribution`). It returns nothing when there is no current session, no
estimated value in the last 30 days and no surface split.

| Figure | Meaning |
|---|---|
| Liveness timestamp | Newest of: request seen since launch, newest stored request, last local write. The stored term keeps a relaunch mid-session from reading idle; the write term covers Codex's late token lines. It is the one clock for "is local work alive" ([state](state.md#the-states) uses it with an 8-minute gap) and is stamped on each poll's `quota_series` row for the Elsewhere estimate. (tests `testLivenessSeededFromStoreSurvivesRestart`, `testFileGrowthKeepsTheToolLiveWithoutTokenLines`) |
| Recent rate | Tokens per minute over the last 2 minutes; `nil` when nothing landed |
| Local tokens in the last 2 minutes | The same sum. Passed to state and notifications, read by neither today ([state](state.md#known-gaps)) |
| Helper count | Helper buckets seen since launch whose newest request is under 5 hours old |
| Current session | The session seen most recently since the span start: project, model, bucket |
| Session count | Sessions last seen since the span start (a session that began earlier counts) |
| Surface split | Displayed tokens per bucket since the span start, with each bucket's newest request time |
| Model totals, cache hit, span value | Per-model sums since the span start; the value is [estimated value](estimated-value.md)'s |

**The span start**, in order (`PollCoordinator.pollOnceInner`, `handleLocalDelta`, `localDayGrain`):

1. Local midnight on the monthly layout when today has sessions; yesterday's midnight when only
   yesterday had; local midnight otherwise. Also local midnight on a Codex window whose start is
   not confirmed and that has no last window to recap.
2. The last ended five-hour window, on an empty window with one on record (the idle recap).
3. The window's own start ([quota readings](quota-readings.md#limits-and-windows)).
4. With none of these: the start of the most recently seen session, else 5 hours ago.

The poll path and the between-poll path use the same order, so the figures never change grain
between polls. The launch restore and the stale render use only steps 3 and 4 (see Known
gaps). How each figure is laid out: [popover](popover.md).

## The Elsewhere estimate

*Elsewhere* is defined on [product scope](product-scope.md#terms-a-newcomer-needs). This is how the
window's share is computed. (`OffMachineEstimator`, `WindowAttribution`)

**Inputs.** The current quota window's rows in `quota_series` of the live account (one per
successful poll, picked by reset time within 60 seconds), each with its used percent and the
liveness timestamp at that poll; and the times of the stored requests of the sessions that account
reads ([Sessions by account](#sessions-by-account)) from the window start to now plus the guard.
Two accounts can share a reset time, and another account's session spends that account, not this
one. At a switch the estimator forgets the window it held, and a computation that a switch
overtook keeps nothing. The poll that arrives at an account writes its row with no liveness
timestamp: the only local activity held in memory then is the previous account's. (tests
`OffMachineEstimatorTests.testElsewhereEstimateIgnoresOtherAccountsLocalWork`,
`testComputationOvertakenBySwitchKeepsNothing`, `testComputationOvertakenByABAKeepsNothing`) The window start
is the reset time minus the reported width.

**The walk.** Recomputed over the whole window on every successful poll (after the poll's row is
written) and, without a new reading, on every meaningful local change.

- **Rises only.** Each next reading adds `max(0, used − highest so far)`, so a reading that wobbles
  down and back counts once. (test `testDownwardWobbleDoesNotDoubleCount`)
- **An interval's rise is Elsewhere** when 180 seconds (the guard) have passed since its end and
  there is no request and no liveness timestamp in (its start, its end + 180 s]. Everything else is
  **This machine**: requests or a liveness mark present, or still inside the guard. The start is
  open: a request at exactly the start belongs to the interval before. (tests
  `testZeroTokenIntervalBanksExactly`, `testGuardDefersSettlement`,
  `testActivityMarkAtIntervalStartDoesNotBlockSettlement`, `testActivityMarkInsideTheGuardBlocksSettlement`)
- **The guard** outwaits a call still running at the boundary, whose usage is written when it ends.
- **The leading slice** (used percent at the first reading of the window) is **This machine** at
  once if any request or liveness mark lies in [window start, first reading + 180 s]. It is
  **Elsewhere** if there is none, the guard has passed, and the app's launch records show it ran
  from at or before the window start to the first reading (sleep counts as running). Otherwise it
  stays **Not observed**. Pending is not This machine here: the span was never watched. The
  coverage rule holds even though the launch backfill now reads logs written while the app was
  quit; the maintainer confirmed it on 2026-10-04, to be revisited on evidence. (tests
  `testLeadingSliceWithLocalTokensIsLocal`, `testLeadingSliceLowerBoundIsClosed`,
  `testLeadingSliceStaysUnattributedInsideTheGuard`, `testLiveJuly29WindowStaysUnattributedWhenAppWasQuit`,
  `testSleepInsideLeadingSliceStillCounsAsCovered`, `testRelaunchInsideLeadingSliceBreaksCoverage`)
- **Total** is the highest reading seen. **Not observed** is total minus Elsewhere minus This
  machine, so the three always add up to the total.
- **The total is a floor** (`closeObserved == false`, shown with `≥`) when the window has ended and
  the last reading was more than 300 seconds before its reset. (tests
  `testUnobservedCloseMarksTheTotalAsAFloor`, `testCloseObservationToleranceBoundary`)

Rules with reasons:

- **Elimination, never conversion.** An Elsewhere share is an exact account rise in an interval
  with no local trace; tokens are never converted into percent. Reason: the token-to-percent
  weights proved unstable.
- **In doubt, This machine.** Elsewhere work that overlaps local activity is counted as This
  machine. Accepted: it is invisible, not overstated.
- **Liveness is evidence of work, not an amount.** A mark moves a rise between buckets and never
  changes the total. Reason: a Codex window worked end to end otherwise read mostly Elsewhere,
  because its token lines landed in later intervals. (tests
  `testSept3WindowWithMarksResolvesToThisMachine`, `testActivityMarksNeverMoveTheTotal`)
- **Late lines self-heal**, both ways, on the next recompute; there is no clamp, which would freeze
  a wrong answer. (test `testLateJSONLFlipsProvisionalIdleToLocal`)
- **Between polls it can only settle**, never invent: the total cannot rise without a reading.
  (test `testCurrentMaySettleButNeverInvents`)
- **Unknown data settles nothing.** A failed request read, or no database (then an in-memory
  series), leaves every interior rise as This machine (the leading
  slice stays Not observed unless a liveness mark resolves it). No series at all makes the whole reading Not
  observed.
- **No rows are written.** The database is the state; a per-tool cache only speeds the next call.
  After a restart an empty-window poll recomputes the newest stored window.
- **The window width after a restart** falls back to five hours, because these rows were read
  without their width; see [quota readings](quota-readings.md#known-gaps).

The Off-machine burn *state* is [state](state.md#the-states)'s; the turn-end poll that gives the walk
clean intervals is [polling](polling.md#extra-polls)'s; the monthly split is
[credits and monthly limits](credits-and-monthly-limits.md)'s.

## Today's local report

The data behind the popover's [Usage breakdown](usage-breakdown.md) section and its value rows
(`DailyLocalReport`, `DailyLocalReportReader`, `SQLiteStore.dailyLocalRead`):

- **A report is read for a period:** from its start (included) to its end (excluded), with one
  query shape for every period. Today is one such period; it is read at every daily refresh and
  alone feeds the value rows. The period the [Usage breakdown](usage-breakdown.md#by-project)
  shows, when it is not `Today`, is read when it is picked and at the same refreshes
  (`PollCoordinator.refreshPeriodReport`). The other periods (`5-hour`, `This week`, `Last week`,
  `This month`) and their spans come from `LocalReportPeriod` and, for the reading on screen,
  `LocalReportPeriod.span` (tests `LocalPeriodSpanTests`); a period with no start (an unstarted five-hour window, no weekly window,
  no monthly limit) is not read, and an end before its start reads
  nothing. Each report names which report it is (tool, live account, owner filter, period and
  start) and when it was read: for today the read time is the end; for a finished week it is
  later. (`LocalReportPeriod`, `LocalReportIdentity`; tests `LocalReportPeriodTests`,
  `LocalPeriodReportTests.testRequestAtStartCountsAndAtEndDoesNot`,
  `testTodayThroughThePeriodPathEqualsTodaysReport`)
- **This week and last week** come from the record of weekly windows
  ([usage breakdown](usage-breakdown.md#weeks-and-their-two-ends)): `Last week` from the
  previous week, Claude's adjoining record, start to end (observed when cut short, scheduled
  otherwise), Codex's newest finished week by record or OpenAI's report; with none, the seven
  days before `This week`'s start; `This
  week` from the current record's start, or, for an account with no record (the unidentified
  account included), from the live reading (`QuotaSnapshot.liveWeeklyStart(polledAt:)`): the
  provider's start when the reading's split passes the checks one reading can make, judged at
  that reading's poll time, otherwise the reset less the width. (tests
  `LocalPeriodReportTests.testLastWeek…`, `testThisWeek…`;
  `LocalReportPeriodTests.testLiveWeeklyStart…`)
- **The day is [local midnight, now).** Calendar arithmetic only, never `+ 86,400 s`, so the
  23-hour and 25-hour days and a time-zone change are right; a request dated in the future is left
  out. (`LocalDayPolicy`; tests `LocalDayPolicyTests`)
- **One read** gives project × model cells, bucket × originator cells and the session count, so
  they describe the same moment and always reconcile. It reads the live account's sessions
  ([Sessions by account](#sessions-by-account)). A read that began while another account was live
  is dropped and read again; at a switch the previous account's report is never shown, nor kept
  to stand in for a failed first read. Until the new account's first reading is on screen its
  report is kept and not drawn, so its projects never sit beside the previous account's quota
  (`AppViewModel.shownDailyReport`; test `AppViewModelDailyReportTests.testBsDayReportWaitsForBsQuota`). (tests
  `PollCoordinatorAccountSwitchTests.testLateDailyReportForPreviousAccountDropped`,
  `testDayReportOfPopulatedAIsNotShownUnderEmptyB`, `testFailedFirstReadUnderBRetainsNothingOfA`,
  `testDayReportFollowsABA`)
- **Tokens** follow the displayed-count rule; a cell with none is dropped. The total is the sum of
  the project rows; each project is the sum of its model rows.
- **Sessions** (Claude) or **threads** (Codex): distinct sessions with at least one request that
  carried tokens today. A session begun yesterday counts once. (tests
  `testSessionBegunYesterdayWithUsageTodayCountsOnce`,
  `testZeroUsagePlaceholderEarnsNoSessionNoRowNoModel`)
- **Projects** are one row per stored working directory. The rule is `ProjectGrouping.canonical`:
  the path itself, normalised as text (repeated `/`, `.` and `..` resolved in the string, a
  trailing `/` dropped; grouping never asks the disk, which `make check` enforces). A temporary
  folder, the root or a home folder is `(no project)`. No folder rolls into another; a stored
  session elsewhere never changes a project's identity. (tests `testASubfolderUsedTodayIsItsOwnRow`,
  `testEveryStoredFolderIsItsOwnProjectRow`, `ProjectGroupingTests`) Two exceptions, both for
  git worktrees ([Worktrees](#worktrees)):
  - **A session's folder is its stored repository when it has one:** every usage report groups by
    `COALESCE(project_root, project)` (`SQLiteStore.effectiveProject`). (tests
    `testWorktreeWorkJoinsItsRepositoryBeforeTheTopFiveCut`,
    `testCodexWorktreeThreadsJoinTheirRepositoryInTheCodexReport`)
  - **A Claude built-in worktree, `<repo>/.claude/worktrees/<name>` and anything below it,
    belongs to `<repo>`**, by text alone, for Claude and Codex rows and for stored history alike.
    A `worktreesX` folder inside `.claude`, a `worktrees` folder elsewhere, or a repository named
    `worktrees` stay their own rows. (tests `testAClaudeBuiltInWorktreeAndItsSubfoldersGroupUnderTheRepo`,
    `testLookAlikeFoldersStayTheirOwnRows`)
- **Models** come from each request, falling back to its session; none is `Unknown model`. Tokens
  are never dropped for want of a name. (test `testUnknownProjectAndUnknownModelRetainTheirTokens`)
- **Apps:** a helper's tokens go to the app that spawned it (Codex: through its session's
  originator; Claude: `Claude Code`); a request without a bucket is `Unknown`. (tests
  `testCodexHelperThreadsCountInsideTheAppThatSpawnedThem`, `testClaudeHelpersFoldIntoClaudeCode`)
- **The older selection** (`DailyLocalReport.selection`): the top two projects by tokens, plus the
  project with the newest request if it is not among them. The popover no longer draws it.
  (tests `testSelectionOneTwoThreeAndMany`, `testEqualRecencyBreaksByRankAndEqualTokensByName`)
- **The five-project selection,** which the Usage breakdown draws in every period: the top five projects by tokens and
  the count of the rest, `(no project)` included; the project with the newest request, with its
  rank in the whole list, marked only when it is among the five and never added to them. Equal
  recency goes to the higher-ranked project. (`DailyLocalReport.periodSelection`; tests
  `LocalPeriodReportTests.testNewestProjectKeepsItsTrueRankWhenSixth`,
  `testNewestAmongTopFiveIsMarkedInRows`, `testEqualRecencyGoesToTheHigherRank`)
- **A failed read is never an empty day.** The reader throws; the last good report is kept and
  shown with its date. (tests `testFailedReadThrowsInsteadOfReturningZeros`,
  `testReportStateExposesRetainedReportOnFailure`) For a period, an earlier report is kept only
  when its identity is the one asked for: the same tool, live account, owner filter, period and
  start. A new day, five-hour window, week or billing cycle has a new start and keeps nothing.
  (`LocalReportRetention`; tests `LocalReportRetentionTests`) A period's earlier report is also
  kept only when the span it was read for names the window asked for, the end of a finished
  week included, and it keeps that span: a `Last week` whose end has since moved keeps none of
  the old totals. The coordinator applies this rule to
  today's report too, on top of its account-switch rules: a failed first read after midnight keeps
  nothing of yesterday, and a today read that started before midnight and finishes after it is
  neither shown nor allowed to keep yesterday's report: today is read again. Until that read
  lands, a report of another day is not drawn: `Today` shows loading and its value row no
  figure. A period's finished
  read is handed over only while the span it was read for is the one the reading on screen
  resolved its period to; each reading's spans are resolved for that reading alone, after its
  poll's write attempt ([usage breakdown](usage-breakdown.md#the-section)). A read for another
  reading's span is dropped and the period is read again. Every hand-over renders at its own
  time.
  A request for the same window during a read waits for it, and the finished result is handed
  over before that request runs. (tests
  `PollCoordinatorAccountSwitchTests.testTodaysFailureRetainsOnlyTheSameDay`,
  `testAPeriodsFailureRetainsOnlyTheSameWindow`,
  `testARequestForTheSameWindowStillPublishesThenReadsAgain`,
  `testAReadOfAWeekThatEndedMeanwhileIsNeverHandedOver`,
  `testTheHandOverDecidesOnTheReadingAsItIsAfterTheRecheck`,
  `testATodayReadHeldAcrossMidnightIsNotHandedOver`,
  `testAResetMovedWithinTheJitterAfterTheRecheckIsNeverHandedOver`,
  `testAFailedWriteThenASuccessfulRetryNeverDrawsTheWeekendProject`,
  `testAFailedLastWeekReadNeverKeepsTotalsOfAnotherEnd`,
  `testTodaysCachedReportIsNotDrawnAfterMidnight`, `testAnUnstartedFiveHourIsNotRead`)
- **Every period reads the sessions [Sessions by account](#sessions-by-account) gives the live
  account,** with the same owner filter as today's report. An identified account leaves out the
  sessions tagged to another account (and its first identified account also reads the sessions
  with no owner once the pass is complete); the "account not identified" mode and a tool with no
  account proven yet read every session of the tool. (test
  `AttributionEngineTests.testPeriodReportReadsOnlyTheLiveAccountsSessions`)
- **A bound with a fraction** (a provider's start, a read instant) is rounded up to the whole
  second before the read, because requests are stored to the second: a request at second `s` is
  in the period exactly when `s` is at or after the start and before the end. **Today is the
  exception:** it keeps the cutoff it always had, local midnight and `now` each cut to its
  second, so a read at 12:00:00.5 leaves out a request stored at 12:00:00. The rule follows the
  period, not the entry point: today asked for as today's report or as the `Today` period reads
  the same bounds and gives the same figures, and today's value comes from that same report.
  (`DailyLocalReportReader.storeBounds`; tests
  `LocalPeriodReportTests.testFractionalBoundsCountTheSecondInsideAndNotTheOneBefore`,
  `testOnlyTodayKeepsItsBoundsAsTheyAre`, `testTodayThroughThePeriodPathEqualsTodaysReport`)
  A week read from the record takes its bound from the exact start or reset kept beside the
  whole second, so it counts the same requests as a week read from the live reading. A record row
  without the exact value keeps its whole-second start: up to one second earlier than the
  provider's own when that carried a fraction. (tests
  `testAFractionalProviderStartCountsFromTheNextWholeSecond`,
  `testAMissingStartWithAFractionalResetCountsTheSameThroughRecordAndReading`,
  `testAnExactLegacyStartKeepsTheRequestAtItsSecond`)
- **When it is read:** at launch; after every poll, whatever its outcome; when the popover
  opens; on a meaningful local change; after each tool's backfill and again after the repairs;
  after each session-owner pass, also while it runs (the loading state; see
  [Sessions by account](#sessions-by-account)); at an account switch;
  2 seconds after local midnight; on wake; when the time zone or clock changes. Today's read and
  each other period's read are independent: one read at a time per tool for today, and one per
  tool and period for the others (the period on screen is read with every daily refresh and when
  it is picked); a request during a read runs once after it. A read is local only and never
  causes a poll. (`PollCoordinator.refreshDailyReports`, `refreshPeriodReport`, `pollOnce`)

What the section's figures mean (`DisplayFormatter.localActivitySection`; tests
`DisplayFormatterLocalActivityTests`):

- The summary row reads `On this Mac` and gives the period's tokens and sessions or threads. A
  period with nothing says so instead of printing zeros.
- Codex lists the apps only on `5-hour` and `Today`, and only when there are two or more; Claude
  never does.
- For an identified account of either tool the summary's hover card ends with
  `Activity is grouped by Claude account.` or `Activity is grouped by Codex account.`
  ([explanations](explanations.md)).
- The recent rate shows only while the figures it came from are under 2 minutes old; otherwise `—`.
- There is no source tag on screen: the summary's card carries the age of the newest request in
  the period, before the grouping sentence, as how fresh the evidence is, not whether the read
  worked.
- The value rows are [estimated value](estimated-value.md)'s.

### Where a tool's local records start

History names one date from which a tool's local records are taken as complete: the local day of the
oldest stored request among the sessions shown, but no earlier than the day 90 days before Kvotar
first watched the tool, on any account. Reason: the first sweep reads the files changed in the last
90 days, and one old request inside a long-lived file can lie months before the next. Days just after
the date can still be thin where the tool had already deleted a session file. The full rule, and when
the date is not established, is on [History v2](history-v2.md#coverage).
(`SQLiteStore.readHistoryWork`, `HistoryWorkFacts.recordsStart`; test `HistoryWorkFactsTests`)

## Worktrees

An agent that works in a git worktree records the worktree's folder, not the repository's. Two
rules count that work under the repository it was made from, in every usage report (`Today` and
the other periods of the [Usage breakdown](usage-breakdown.md#by-project), and
[History](history.md)). Token totals never change; only the row they sit in.

**1. Claude's built-in worktrees, by text.** A stored folder whose components contain
`.claude`, `worktrees`, `<name>` in that order belongs to the folder before that `.claude`
(`ProjectGrouping.canonical`). No disk access; stored history regroups too.

**2. A worktree in `/private/tmp`, by one read of its pointer file.** For a live request of a
Claude session or a Codex thread whose folder is directly a folder under `/private/tmp` (or
`/tmp/…`, the same folder), Kvotar reads that folder's `.git` *file* once. A linked worktree's
`.git` is one line, `gitdir: <repo>/.git/worktrees/<id>`; `<repo>` is kept as text in
`local_sessions.project_root` ([Storing a request](#storing-a-request)).
(`WorktreePointer`, `WorktreeRootCache`)

- **A live request** is one the live watcher read (never the backfill) that carries its own time
  `t` (the line's `timestamp`, parsed) with `now − 15 min ≤ t ≤ now`. A line with no time, or one
  that does not parse (the parsers then stamp the read time), or one in the future, is never
  live. A newly discovered file is read from its start, so its old requests are not live: a
  reused temp path cannot lend today's worktree to yesterday's work. Lines that produce no
  request (Codex's dropped fork history and re-emitted turns) cause nothing. The time is carried
  beside each parsed request; the request's own time, its equality and its key are unchanged.
- **Once per (session, folder) per app run,** for each tool's adapter on its own; the answer,
  none included, is kept with the pointer file's modification and status-change times. Each
  request then gets the repository only if the pointer was written at or before the request's
  own time, compared at full resolution: a worktree made later at a reused temp path cannot
  claim work done before it existed, and a later request still uses the kept answer.
- **Codex's folder** is the thread's `cwd` from this flush's own successful lookup in
  `state_5.sqlite`, never the last good answer kept for a missed lookup. Before any root is used,
  kept or newly read, the flush also needs exactly one thread row at the rollout path, whose `id`
  is the thread the file's own header names and whose `cwd` is that folder, both stored as clean
  text; it is checked once per flush. A header counts for its thread id alone, with or without an
  originator or owner. When a rollout file starts again as another thread, the session's
  kept answers are forgotten; an archived copy of the same thread keeps them. A helper thread is a
  session of its own and gets its own read.
- **What is read:** the allowed root (`/private/tmp`) opened as a directory, each folder
  component below it opened as a directory without following a link (the folder is split on the
  slash byte, so each name passed is exactly one component), then `.git` in the last one
  without following a link and without blocking. Before any of that, the folder is checked as
  text: absolute, already normalised, inside the root (`/private/tmpx/…` is not), no empty, `.` or
  `..` component, no NUL. The file must be a regular file of this user with one link and at most
  4096 bytes; it is read once, and its status is taken again on the same descriptor: a read that
  is not the whole file, or a change of size, modification time or status-change time, discards
  the answer. Accepted: exactly one line `gitdir: <abs>` (one trailing newline
  allowed) where `<abs>` is absolute, normalised and ends in `/.git/worktrees/<one component>`.
  Refused: a `.git` directory, git's submodule layout (`.git/modules/…`; a worktree or folder named
  `modules` is fine), a bare repository, a relative path, two
  lines, a FIFO, a link, a hard link, another owner, a repository that is itself not a project.
- **What is never touched:** the repository path. It is returned as text and never opened,
  checked, listed or logged. Nothing outside `/private/tmp` is opened, so no macOS privacy prompt
  can follow: any access under `~/Documents` or `~/Desktop`, even an existence check, would raise
  one.
- **What stays as before:** a session Kvotar only saw through the backfill, a worktree deleted
  before Kvotar saw it live, a worktree anywhere else (`$TMPDIR`, `~/.codex/worktrees`), and any
  folder whose `.git` is not exactly a linked-worktree pointer. A stored root outlives its folder
  and the app run.
- **Banners and receipts keep the raw folder.** The current-session line behind notification
  banners (`SQLiteStore.currentSession`) and the permanent `session_summaries` receipts read the
  raw `project`. (tests `testTheCurrentSessionKeepsTheRawFolder`,
  `testTheSessionReceiptKeepsTheRawFolder`)

Tests: `WorktreePointerTests` (the exact file calls, the text checks, each refusal, the live window
and its edges), `ClaudeLocalAdapterWorktreeTests`, `CodexLocalAdapterWorktreeTests`,
`SQLiteStoreProjectRootTests`, `ProjectGroupingTests`.

## The one-time repairs

The session-owner passes ([Sessions by account](#sessions-by-account)), Codex's then Claude's, run
first, before the backfill. The four repairs below each run once, after the backfill, on the same background task, behind a `settings` key written
when it finishes. Each re-parses the logs with today's parser and changes only rows a clean parse
disagrees with. Why these are allowed to change permanent rows:
[storage](storage.md#permanent-means-permanent). (`PollCoordinator`)

| Order | Key | Logs read | What it does |
|---|---|---|---|
| 1 | `jsonl_attribution_enrichment_done_<tool>` | Last 90 days | Fills a request's model and bucket where empty. Never overwrites, never changes a token count. Claude then gives a session named `<synthetic>` the model of its last request with tokens, or none |
| 2 | `jsonl_reemission_cleanup_done_codex` | All | Deletes Codex rows a clean parse no longer yields (stored re-records) |
| 3 | `jsonl_surface_repair_done_codex_d95` | All | Rewrites a Codex request's bucket where the current rule disagrees, then sets each session's bucket from its newest request. No token count changes |
| 4 | `jsonl_forked_history_cleanup_done_codex` | All | Deletes inherited history from fork-marked Codex files only, and sessions left empty |

- **Order:** fill, delete, rewrite, delete, as numbered. Deletions run after the backfill's
  inserts and the fill, so a deletion never removes a row an earlier sweep was about to justify.
  The bucket rewrite runs after the re-record cleanup, so it never relabels a row about to be
  deleted. The fork cleanup runs last because it only deletes.
- **Bounds on deletion:** rows from the last 10 minutes before the sweep are never touched (a line
  read live during the sweep is not stale). The re-record cleanup skips a session, with a warning, where it
  would delete more than 5 rows and more than a fifth of its rows older than that cutoff. The fork cleanup has no such
  limit, because a fork can be all copy; it is bounded to fork-marked files instead, listed from
  their first lines, so a file whose clean parse yields nothing is still named. (tests
  `testReconcileCodexReEmissionsSkipsSessionOnMassDeletion`,
  `testReconcileForkedThreadHistoryDeletesInheritedRowsAndEmptiedSessions`)
- **The two deletions need a whole read.** Repairs 2 and 4 delete from a session only when its
  file was read in that repair's own sweep, once, from its first byte to a clean end (plain end of
  file, or a complete zstd frame with nothing after it) with no line skipped over the limit and
  every slice valid UTF-8 text (the Codex parser drops a whole slice that is not, so its other
  lines were not seen). A damaged archive, a file gone or unreadable mid-sweep, an unfinished last
  line, a skipped long line, a slice that is not text and a session id two files share give no such
  evidence, so the session and its rows stay. When a root could not be listed in full, or the
  sweep was cancelled, neither deletion runs and neither key is written that launch: a session id
  that looks unique may have another file in the unlisted folder. The
  fork marker and the kept keys come from the same read of the same file; nothing remembered from
  an earlier sweep counts. A fork read whole whose clean parse yields nothing is still emptied.
  Repairs 1 and 3 only fill or relabel. They read archives too. (`PollCoordinator.sessionsReadWhole`;
  tests `PollCoordinatorCompressedSessionsTests.testReEmissionCleanupDeletesOnlyFromSessionsReadWhole`,
  `testForkCleanupDeletesOnlyFromForksReadWhole`,
  `testForkCleanupKeepsAGenuineTurnBesideALineThatIsNotText`,
  `testDeletingRepairsWaitWhenARootCannotBeListed`)
- A crash before the key is written runs the repair again; every repair is safe to repeat.
- A file deleted since it was stored cannot be re-read, so its rows keep their old answer.

**After the four repairs, the import of past limit readings** runs once, last on the same task,
behind `past_limits_done_codex`. It reads the `rate_limits` beside the token counts, in plain and
compressed logs of the last 90 days, and writes them to `past_limit_readings` only, for the time
before Kvotar watched each account; it changes no token row. Its rules, the range, the cutoff and
what happens to a file that cannot be read, are on
[stops and plan check](stops-and-plan-check.md#how-an-import-runs).

## Rejected alternatives

From the private records; reopening any needs the maintainer's approval.

- **Reading only what appears after launch (no backfill).** Lost every line written while the app
  was not running, including gaps inside sessions it was watching.
- **A session-scoped Claude key.** Counted every resumed or forked message again.
- **The timestamp-bearing Codex key alone.** Caught none of the re-recorded turns.
- **Finding the parent thread of a fork at read time.** A stateful parser for a case never seen.
- **`thread_source: "subagent"` alone marks a helper.** Codex writes it on top-level threads too.
- **Reading `source` to tell desktop from editor**, and **mapping unobserved originators ahead of
  time.**
- **Codex's per-line `rate_limits` block as a live quota reading.** Sampled at local turns, so
  blind to work elsewhere; quota comes from the account ([Codex account](codex-account.md)). The
  block is still read once, for the time before Kvotar watched, into a table of its own
  ([stops and plan check](stops-and-plan-check.md#past-limit-readings)).
- **`state_5.sqlite` as the only model source, read once per thread.** Missed model switches.
- **Watching all of `~/.codex`, and one file handle per file ever seen.** Exhausted handles.
- **Off-machine as account rise minus local token rate.** Needs a token-to-percent conversion that
  proved unstable.
- **Classifying each poll's rise at the time of the poll, with an 8-minute liveness proxy.** Could
  never correct itself and blended web work into local.
- **A local token rate as the idle test.** Claude Code writes a line when a turn completes, so a
  long turn read as idle.
- **Rolling sub-folders into the longest stored root (the STEP_157 rule).** A folder became a
  root only when another session had been stored under one of its sub-folders, which happens by
  accident, so one old session launched from a container like `~/Documents` absorbed every repo
  beneath it. Replaced by earliest-request labelling and one row per folder.
- **Finding the checkout on disk**, to fold a sub-folder or a git worktree into its repository
  (walking up to the nearest `.git` entry, or running `git`). Tried on 2026-10-07 and dropped:
  projects live in Documents or Desktop, and the first access to a path there from Kvotar, even a
  check that the path exists, makes macOS ask the user for that folder, and the call waits for
  the answer (on the maintainer's Mac it held the backfill for seven minutes). Kvotar shows no
  system dialog for this. Matching a worktree to a stored checkout by name was rejected on the
  way: two repositories can each have a worktree of that name, so one match proves nothing.
  Sub-folders stay their own rows; a mapping the user defines, or a project the provider itself
  records, would be separate work. Walking up, running `git` and any access to the repository
  stay rejected. **Reading a worktree's own `.git` pointer inside the temp folder was adopted on
  2026-12-09** ([Worktrees](#worktrees)): it touches only `/private/tmp`, which raises no prompt,
  reads one small file whose text names the repository, and never opens the repository itself.

## Known gaps

| Gap | Today | Proposed fix |
|---|---|---|
| A link to a session file counts twice | A link inside the sessions folder, under another name, that points at another session file passes the session-file rule and is read as a second session, so its tokens count twice. This predates accounts | Read each resolved file once, keyed by its resolved path or file identity |
| A file moved during the pass's listing can be missed | A session file moved while the one-time owner pass is listing files can be missed without the pass noticing; its session then has no owner and shows under the first account | Accept (rare, once), or list again until two listings agree |
| Comments and records still say "zero backfill" | `OffMachineEstimator` (type and `unattributedPct` docs, leading-slice comment) says logs written while the app was quit are never read; the launch backfill reads them | Correct the comments only (the coverage rule stays) with the next change to that file |
| A failed backfill write is not retried | `JSONLBackfillReader` says a failed write is retried free next launch, but `runBackfill` moves the watermark after every sweep, so an unchanged file is not read again. The repairs write their key the same way. The summary now counts failed writes, but only the compressed catch-up uses it | Keep the old watermark (or skip the key) when the summary is not complete; a test |
| One invalid byte hides its slice's other lines | The Codex parser reads each slice it is handed (the whole lines one read completes: about 1 MiB, more when a line carried over from earlier reads ends in it) as UTF-8 text and drops the whole slice when it is not, so one line with an invalid byte hides every other line of that slice, token lines included, from the backfill and the repairs. This is the same for plain files and predates compressed-file reading. The two deleting repairs do not act on such a read | Decode each line on its own, so one bad line costs only itself |
| A damaged archive can lose valid data beside the damage | The decoder can refuse a whole call when it meets the damage, so valid bytes in the same input read (up to 128 KiB compressed) are lost with it; a small archive damaged in its second block gives nothing, header included, and its session stays unassigned | Decode at block boundaries that keep verified earlier output, or accept: Codex writes archives whole, so damage is rare |
| A catch-up whose first attempt stored nothing can lose an archive near 90 days | If the database refuses both the catch-up bound and the inserts on the first attempt, nothing fixes the range; when the retry comes days later, its recomputed range (the earlier of the kept watermark and 90 days before the retry) can leave out an archive that was just inside 90 days at the first attempt, and it stays unread | Accept: the 90-day range is fixed only at the first stored bound |
| Old lines younger than 15 minutes still count as live | A fork or resume of a session that was just active, or a file re-read from its start, copies lines whose own time is within 15 minutes of the read; they feed the burn tier, the first-seen buckets and the limit observations as current work. A line with no parsable time counts as written now, however old it is | Accept: telling a recent copy from new work needs state the watcher does not keep. Pinned by `LiveFlushTests.testCopiedLineYoungerThanFifteenMinutesStillSignals` and the untimed-limit tests |
| Overlapping history-only reads can report a burn drop | The watcher's rescan and debounce can overlap at the parse step, and the adapter keeps one shared list of pending limit observations. If one read's old limit line is parsed while another history-only read is still to emit, that other read's emission takes the observation, discards it as history and leaves the tracker alone; the read that held the limit line then emits with nothing in it, records zero and, after an earlier burst has left the 2-minute window, reports a downward burn crossing. Two files each holding only an old limit line are one example; the first read may equally hold just an old request. It needs an earlier burst and the overlap, and can cause one early poll: the tripwire's idle and hold checks and the 45-second floor still apply | Keep each read's limit observations with its own batch, or serialize the watcher's drain through emission with a follow-up read for work that arrives during it; a regression that forces the overlap |
| A limit line read more than 15 minutes late is not observed | A genuine limit line first read more than 15 minutes after it was written (machine asleep, file past the 128-source cap) is history: no observation is recorded. Its requests are still stored | Accept: late, never wrong. Pinned by `LiveFlushTests.testLimitLineReadMoreThanFifteenMinutesLateIsDropped` |
| The local write marks lines read, not work done | A flush reports its local write at the read time, so a file promoted after a quiet spell, or a restored file, reports "written now" for lines that may be older. This predates the history rule, which leaves output 1 as it was | Revisit with evidence that it misleads the Elsewhere check |
| Directory change sources are unbounded | One file handle per directory under the roots, forever; Codex's `sessions` gains a folder per day | One file-system event stream per root, or bound directory sources the way file sources are |
| The quota-limit marker is broad | Any error line containing `429` or `529` anywhere (an id, a count) matches | Tighten to the real shape when a capture exists |
| Yesterday's midnight is computed as midnight − 86,400 s | `PollCoordinator.localDayGrain`, on the monthly layout; wrong by an hour on the day after a 23- or 25-hour day | Use `Calendar` arithmetic, as `LocalDayPolicy` does |
| Two render paths skip the day anchor and the recap | The launch restore and the stale render (`PollCoordinator`, the restore loop and `evaluateStaleness`) pass only the window start, so on a monthly layout or an empty window their local figures can cover a different span from the next poll's | Use `localDayGrain` and the recap on both paths, as the poll and between-poll paths do |
| The last-resort span can be days long | With no window, no day anchor and no recap, the span starts at the most recently seen session's start | Bound it (for example to local midnight), with evidence first |
| A session keeps its first stored owner | A session already stored under one account keeps that account even if a later event of the same session file is tagged with another (for Claude, a later `session-owner` line naming another account); token events, Claude writes and quota-limit lines then count for the stored owner, in memory too. A session file is not known to change its owner, so this is a gap, not a rule (left in the code on purpose) | Revisit only on evidence that a file changes its owner; splitting a session at the change would need more than one owner per session |
| A Claude session whose owner line comes last | A session whose only token lines come before its owner line, and that gets no later token line after the pass has run, stays unassigned | Revisit on evidence |
| A Claude switch is untested on a real account | A Claude account switch, the per-account local activity and the reconnect fold were tested with synthetic data only; the maintainer has one Claude organisation | Check on a real second organisation when one is available |
| Unassigned sessions have no owner of their own | Sessions with no tag, or whose file was gone before the one-time pass, are shown under the first identified account as its own, also when another account did the work | Proposal: a line or view for local activity that has no account |
| Activity on another account goes unsaid | Work under an account other than the live one (terminal sessions after a switch in the desktop app) counts under that account and nothing on screen mentions it | Proposal, with the account picker and "last seen": a line when recent activity belongs to an account other than the one shown |
| A new Codex field is dropped unseen | `cache_write_input_tokens` appears on some lines (zero so far) and is not decoded; nothing would notice if it became non-zero | Record a parse anomaly when it is non-zero |
| No app-level test for the watermark and repair order | The repair order and the routine watermark in `PollCoordinator` are untested; the compressed catch-up and the whole-read rule of the two deletions are (`PollCoordinatorCompressedSessionsTests`) | A test with an injected store and adapters |
| `session_summaries` has no reader | Written by the retention job, read nowhere in the app | Keep (permanent, small); give it a reader or retire the writer in an agreed issue |
| A live session can be read once more after a restart | The stored root is not consulted before the first read after a restart, so a live worktree session's pointer can be read once more per app run; the store keeps the earlier answer. Moving the decision to the live write, with a store lookup, was weighed and left out: it puts disk and database work on the ingest path to save one read of a small file in `/private/tmp` | Accept |
| A request just before git rewrites the pointer stays unassigned | A worktree move or repair rewrites `.git`; a request made just before it is older than the pointer and gets no root | Accept |
| A rewritten Codex rollout with a conflicting stored owner | Two accounts, one rollout path and an index miss: no special handling beyond the thread-id match the pointer read requires | Revisit on evidence |
| A restarted Codex rollout keeps the previous header's account | A Codex rollout that starts over under the same path with a header that names no account keeps the previous header's account (its thread id is replaced, so no worktree root is given) | Revisit on evidence |
| Stale code comments | Both local adapters: "a future consumer persists the stream"; `CodexLocalAdapter`: "Codex has no subagent concept"; `CodexJSONLParser`: refers to a `parseTokenLine` that does not exist | Fix with the next change to each file |

## Code and tests

Code:

- Watching and backfill: `Packages/KvotarCore/Sources/KvotarCore/Adapters/` (`LocalAdapter.swift`,
  `JSONLDirectoryWatcher.swift`, `JSONLBackfillReader.swift`, `SessionOwnerPass.swift`,
  `SessionFile.swift`, `ZstdStreamReader.swift`, `WorktreePointer.swift`, `LiveFlush.swift`); `App/PollCoordinator.swift`
  (`startJSONLBackfill`, `runBackfill`, `zstCatchUp`, `sessionsReadWhole`, `repairMayDelete`, `runSessionOwnerPass`, `holdsLocalRead`, the four repairs, `handleLocalDelta`, `writeQuota429Events`,
  `localDayGrain`, the daily report refresh).
- Parsing: `Packages/ClaudeAdapter/Sources/ClaudeAdapter/` (`ClaudeJSONLParser.swift`,
  `ClaudeLocalAdapter.swift`); `Packages/CodexAdapter/Sources/CodexAdapter/`
  (`CodexJSONLParser.swift`, `CodexLocalAdapter.swift`, `CodexSQLiteMetadataReader.swift`).
- Figures: `Packages/KvotarCore/Sources/KvotarCore/Attribution/` (the period rule, identity and
  retention in `LocalReportPeriod.swift`, `DailyLocalReport.swift`, `LocalReportRetention.swift`),
  `QuotaSnapshot.liveWeeklyStart(polledAt:)` in
  `Packages/KvotarCore/Sources/KvotarCore/Adapters/AccountAdapter.swift`,
  `Packages/KvotarCore/Sources/KvotarCore/History/ProjectGrouping.swift`,
  `Packages/KvotarCore/Sources/KvotarCore/Forecast/OffMachineEstimator.swift`.
- Storage: `Packages/KvotarCore/Sources/KvotarCore/Storage/` (`SQLiteStore+TokenEvents.swift`,
  `+Attribution.swift`, `+DailyLocal.swift`, `+HistoryWork.swift`, `+LocalOwner.swift`; `processRunningSince` in
  `+DiagnosticsCapture.swift`); `Packages/KvotarCore/Sources/KvotarCore/Accounts/AccountKey.swift`
  (`localOwner`).
- Display: `Packages/KvotarUI/Sources/KvotarUI/Model/DisplayFormatter+LocalActivity.swift`,
  `LocalActivitySection.swift`.

Tests:

- `Packages/KvotarCore/Tests/KvotarCoreTests/`: `JSONLDirectoryWatcherTests`,
  `JSONLBackfillReaderTests`, `BurnTierTrackerTests`, `LiveFlushTests`, `AttributionEngineTests`,
  `SurfaceWorkSplitTests`, `OffMachineEstimatorTests`, `DailyLocalReportReaderTests`,
  `LocalDayPolicyTests`, `LocalPeriodReportTests`, `LocalReportPeriodTests`,
  `LocalReportRetentionTests`, `SQLiteStoreTokenEventsTests`, `HistoryReportReaderTests` (project grouping),
  `ProjectGroupingTests`, `WorktreePointerTests`, `SQLiteStoreProjectRootTests`,
  `HistoryReportReaderAccountTests`, `HistoryWorkFactsTests`, `CompressedSessionReadingTests` (the zstd decoder, the choice
  between the two names, damage, the line limit, the decoder-only rule).
- `AppTests/PollCoordinatorAccountSwitchTests.swift`: the pass, late daily reports, local signals
  across a switch. `AppTests/PollCoordinatorClaudeAccountTests.swift`: the same for Claude, and the
  loading state while a pass runs. `AppTests/PollCoordinatorCompressedSessionsTests.swift`: the
  compressed catch-up, the whole-read rule of the two deletions, the Codex owner pass on upgrade.
- `Packages/ClaudeAdapter/Tests/ClaudeAdapterTests/`: `ClaudeJSONLParserTests`,
  `ClaudeLocalAdapterWatcherTests`, `ClaudeLocalAdapterBackfillTests`, `ClaudeParseAnomalyTests`,
  `ClaudeSessionOwnerTests`, `ClaudeLocalAdapterWorktreeTests`,
  `NoContentStoredTests`.
- `Packages/CodexAdapter/Tests/CodexAdapterTests/`: `CodexJSONLParserTests`,
  `CodexLocalAdapterWatcherTests`, `CodexLocalAdapterBackfillTests`, `CodexParseAnomalyTests`,
  `CodexSQLiteMetadataReaderTests`, `CodexLocalAdapterWorktreeTests`, `NoContentStoredTests`,
  `CodexCompressedSessionTests` (with the `codex_local_compressed.jsonl.zst` fixture made by the
  stock `zstd` tool at level 3).
- `Packages/KvotarUI/Tests/KvotarUITests/`: `DisplayFormatterLocalActivityTests`.
