---
summary: Where Kvotar keeps its data and how — the one database file, its tables grouped by purpose and how long each kind of row lives, which account each row belongs to, the retention job, the settings table, how migrations are numbered and pinned in tests, which code may write to disk, the copy-only AgentPilot import and the single-instance lock.
read_when: Adding or changing a table, a column or a migration (SQLiteStore+Migrations.swift); changing a retention rule (runRetentionCleanup, RetentionScheduler); adding a settings key or changing writeSetting; changing how SQLiteStore opens the database or what happens when it cannot; changing the account tables or columns (known_accounts, account_key, writeAccount, historyOwner, the owner filters); changing the record of weekly windows or the saved split (weekly_windows, claude_weekly_split_rows, SQLiteStore+WeeklyWindows.swift); changing LegacyDataMigrator or PIDLock; adding a file writer to the R2 list in scripts/check_rules.sh.
---

# Storage

## Questions for owner

None.

## Decided

The maintainer ruled on these on 2026-10-04 (STEP_250; the second in STEP_253). The code does not
follow them yet; each has a row in *Known gaps* below, which a later agreed issue closes.

1. **A lock-file failure is a lock error, not "another copy is running".** If `kvotar.pid` cannot be
   opened or written, the app reports a lock error and does not poll. It never runs unguarded as a
   possible second poller, and never takes the second-copy path (no hand-off, no quit, no conflict
   window) for it. Reason: two copies polling share one provider budget
   ([polling](polling.md)), and the user must see the real cause. Today `PIDLock.acquire` returns
   `.alreadyRunning(pid: -1)` on an open or write failure, and the app treats it as a second copy.
2. **A missing support folder is a lock error too.** If the Application Support folder cannot be
   found, the app reports a lock error and does not poll, as in Decided 1. Reason: without that
   folder there is no database either, so an unguarded run saves nothing and risks two pollers on
   one budget. Today `PIDLock.defaultPath` fails, the app logs an error and polls with no lock.

## About this page

This page is the specification for Kvotar's own storage. It replaces the private Implementation Baseline §17 (the storage baseline),
§17.1 (the table definitions) and §17.2 (the shared cleanup job), except their diagnostics parts,
which [diagnostics](diagnostics.md) already replaced, and §17's network paragraph, which
[credentials and privacy](../credentials-and-privacy.md) covers. §17.3 listed open questions about
provider reply shapes; those belong to the account pages, not here. Change this page in the same
commit as the code it describes.

IDs such as REV-nn or STEP_nnn in code comments are private record IDs;
[REFERENCES.md](../REFERENCES.md) explains them. The rules here stand without them.

What this page does **not** own:

| Topic | Page |
|---|---|
| What is never stored (prompts, code, transcripts, tool outputs, refresh tokens) | [AGENTS.md — the four safety rules](../../AGENTS.md#the-four-safety-rules) |
| What Kvotar keeps and reads, told to the user; how to remove it | [Credentials and privacy](../credentials-and-privacy.md) |
| The diagnostics tables (`raw_payloads`, `payload_shapes`, `parse_anomalies`, `app_lifecycle_events`) and the debug and capture settings | [Diagnostics](diagnostics.md) |
| Which poll table a refusal or a quota 429 goes to (`poll_health_events`, `quota_limit_events`), and the stored hold | [Polling](polling.md) |
| The launch restore of the last reading, and why a restored reading is stale | [Quota readings](quota-readings.md) |
| What happens when a second copy starts, and the message an AgentPilot conflict shows | [App lifecycle](app-lifecycle.md) |
| The `kvotar` CLI's commands | [CLI](cli.md) |
| Finding and parsing session logs, the backfill and its one-time repairs, the session-owner pass | [Local usage](local-usage.md) |
| What an account is and how a reading's owner is proven | [decision 0006](../decisions/0006-accounts.md), [Codex account](codex-account.md#whose-reading-it-is), [Claude account](claude-account.md#whose-reading-it-is) |

## Where the data lives

| File | What it is |
|---|---|
| `~/Library/Application Support/Kvotar/kvotar.db` (with `-wal` and `-shm`) | The database. Everything on this page except the two files below |
| `~/Library/Application Support/Kvotar/kvotar.pid` | The single-instance lock |
| `~/Library/Application Support/Kvotar/agentpilot-migration.json` | The AgentPilot import receipt |
| `~/Library/Application Support/Kvotar/analysis/` | The CLI's separate analysis database, built from imported diagnostics bundles. The app never opens it |

(`ProductIdentity.swift`: `applicationSupportDirectory`, `databaseFilename`, `pidFilename`,
`migrationReceiptFilename`; `KvotarCLI/Import.swift` for the analysis folder)

- **One location for every build.** A Debug build and the installed app share the folder, the
  database and the lock, so only one runs at a time. The app has no path override.
- **The app is not sandboxed** (`App/Kvotar.entitlements`), so the CLI reads the same folder
  without an app-group entitlement.
- **Outside the database:** Sparkle keeps its automatic-check setting in user defaults
  (`App/UpdaterService.swift`); launch at login is the system's `SMAppService` state.
- Logs are files under `~/Library/Logs/Kvotar/`; see [ARCHITECTURE.md](../../ARCHITECTURE.md#logging).

## One store, one connection pool

- **All access goes through the `SQLiteStore` actor,** which owns one GRDB `DatabasePool` in WAL
  mode. Reason: one place for every query, and the CLI can read the file while the app writes.
- **A busy database waits up to 5 seconds** (`busyMode = .timeout(5)`) instead of failing at once.
  Reason: most write callers use `try?`, so an instant `SQLITE_BUSY` during a CLI write would
  silently drop a poll, a notification row or token events.
- **Foreign keys are on for every connection** (`PRAGMA foreign_keys = ON`). Today only
  `local_usage_events` → `local_sessions` uses one.
- **Timestamps are stored as `Int` unix seconds.** See [PATTERNS.md](../../PATTERNS.md#sqlite-access-baseline-17).
- **Write failures are logged by the store** and then thrown. Callers may ignore the error; the
  log line is the record.
- **The app runs without storage rather than not at all.** If the AgentPilot import fails, or the
  database cannot be opened or migrated, the app logs it and runs with no store: polling and the
  menu bar work, and nothing is saved or restored for that launch. (`App/AppDelegate.swift`)

(`SQLiteStore.swift`)

## Who may write to disk

Only the writers listed under R2 in [safety checks](../safety-checks.md) may write files; a new
writer fails `make check`.

In the app, only `SQLiteStore` and `LegacyDataMigrator` import GRDB. The CLI's `AnalysisStore`
also does, for its own separate database.

Who touches `kvotar.db`:

| Who | How | Migrates |
|---|---|---|
| The app | Opens read-write at launch | Yes, every launch, before any read or write |
| The CLI, most commands | `SQLiteStore.openReadOnly` | Never |
| The CLI, `debug --enable`/`--disable` and `capture --disable` | `SQLiteStore.openReadWrite`; writes `settings` rows (and `capture --disable` deletes captured replies) | Never |

The CLI never migrates, because the running app owns the schema and a CLI migration would race
it, and never creates the database. (`SQLiteStore.init`, `openReadOnly`, `openReadWrite`) The
commands belong to [CLI](cli.md) and [diagnostics](diagnostics.md#cli-commands-today).

## Tables by purpose

29 tables. "Kept" is what the code deletes, not a promise about disk size.

| Purpose | Table | One row is | Kept | Meaning owned by |
|---|---|---|---|---|
| Account quota | `poll_snapshots` | One account-quota poll, as normalized, with its account and the plan at poll time | 2 hours; the newest row per tool and account always stays; rolled up before deletion | [Quota readings](quota-readings.md) |
| | `quota_series` | A slim copy of a poll whose [primary](quota-readings.md#the-vocabulary) window had a used percent and a reset, whatever its width (used %, reset, width, the secondary beside it, the last local activity) | Permanent | Quota readings; [local usage](local-usage.md) |
| | `model_limit_series` | One window of one model allowance, from one poll | Permanent | [Claude account](claude-account.md), [Codex account](codex-account.md) |
| | `history_rollups` | One tool-account-hour of `poll_snapshots`: min, max and last values, and the plan of the hour's last poll | Permanent | Read by the [History window](history.md) and [capacity learning](capacity-learning.md) |
| | `accounts` | One tool's live account: its key, email (plain text) and plan | Permanent, overwritten in place | [Accounts](#accounts) |
| | `known_accounts` | One account ever proven for a tool: key, kind, email, plan, first and last seen, the adoption mark, the owed-baseline mark | Permanent | [Accounts](#accounts) |
| | `reading_runs` | One run of an account's readings: consecutive fresh polls whose meaning did not change, with each limit's percent and reset at both ends, the plan readings, the credits, balance and monthly figures, and whether the reading was blocked. Stops are worked out from it, never stored | Permanent | [Stops and plan check](stops-and-plan-check.md#the-stop-record) |
| | `weekly_series` | One weekly reading of one account, from a poll that left no `quota_series` row of its own: used %, reset and width, keyed by `(tool, account_key, polled_at, slot)` | Permanent | [Stops and plan check](stops-and-plan-check.md#the-weekly-readings) |
| | `past_limit_readings` | One limit reading a tool recorded before Kvotar watched that account, imported once: Codex's from the `rate_limits` of its session logs, Claude's from the Claude desktop app's own file. Tool, source (`codex_log` or `claude_app`), account (NULL when the session has no owner), the reading's own time, the limit (`''` the account's, else a model limit's id) and its name, the slot, used %, reset and width when known, plan. Kept only older than the account's first own record | Permanent | [Stops and plan check](stops-and-plan-check.md#past-limit-readings) |
| | `discontinuity_events` | An instant something changed, for example a limit, the plan, credits, a window reset, early reset, withdrawal or width change, a monthly rollover, an account switch | Permanent | [Quota readings](quota-readings.md#resets) |
| Usage breakdown | `weekly_windows` | One weekly window of one account, for either tool: the latest and the earliest reset reported for it, the provider's start when a valid split supplied one, the width when reported, when it was first and last seen, the last weekly meter reading with its time, and the observed end when it was cut short. Every time is a whole second; the start and the latest reset are also kept with their fraction (`provider_started_at_exact`, `scheduled_reset_at_exact`, real, nullable), read only for a week's period bound | Permanent | [Usage breakdown](usage-breakdown.md#weeks-and-their-two-ends) |
| | `weekly_window_polls` | One `poll_snapshots` row that resolved to a weekly window, and that window, so the window of the poll the launch restore picks is found again | Goes with its `poll_snapshots` row | [Usage breakdown](usage-breakdown.md#code-and-tests) |
| | `codex_week_reports` | One finished Codex week of one account, keyed by `(account_key, period_id)`: plan, start, end, width, the total in basis points, whether a `surface` group came, OpenAI's `data_as_of` and its `approximate`, `coverage_complete` and `accounting_complete` flags, and when Kvotar read it. Times are real seconds | Permanent | [Usage breakdown](usage-breakdown.md#what-is-saved) |
| | `codex_week_report_rows` | One `surface` row of a saved week: its place in OpenAI's order, its key and its basis points (nullable). Deleted with its week | Permanent | [Usage breakdown](usage-breakdown.md#what-is-saved) |
| | `codex_history_accounts` | One row per account: when the history request was last attempted, "no report" until when, and whether it was refused | Permanent | [Usage breakdown](usage-breakdown.md#when-it-is-asked) |
| | `claude_weekly_split_rows` | One product of the latest valid split of one Claude weekly window: key, display name, both percentages, the provider's start and as-of, the read time and the weekly used percent of the same reply | Permanent | [Usage breakdown](usage-breakdown.md#claudes-saved-split) |
| Local usage | `local_sessions` | One Claude Code or Codex session: project folder, model, surface, the account it belongs to, and, for a session in a linked git worktree, the repository its live work belongs to (`project_root`, nullable) | Permanent | [Local usage](local-usage.md) |
| | `local_usage_events` | One request's token counts | Permanent | [Local usage](local-usage.md) |
| | `session_summaries` | One session's totals, written once it has been idle 24 hours | Permanent | [Local usage](local-usage.md) |
| | `unpriced_models` | One model the price table did not know | Permanent | [Estimated value](estimated-value.md) |
| Polling | `poll_health_events` | One refused or failed poll of Kvotar's own | 90 days | [Polling](polling.md#a-refused-poll-is-not-an-exhausted-quota) |
| | `quota_limit_events` | One quota 429 seen in a session log | Permanent | [Polling](polling.md#a-refused-poll-is-not-an-exhausted-quota); [capacity learning](capacity-learning.md) |
| State and alerts | `state_transitions` | One change of state | 90 days | [State](state.md) |
| | `notification_events` | One notification sent; `beside_runs` = 1 when a build with runs wrote it | 90 days | [notifications](notifications.md) |
| | `forecast_log` | One forecast, with what was on screen then | Permanent | [Forecast](forecast.md) |
| | `popover_opens` | One open of the popover or the app window: tab and the states shown | Permanent | [popover](popover.md#the-glance-row) |
| Settings | `settings` | One key and its text value | Permanent | [The settings table](#the-settings-table) |
| | `settings_changes` | One settings write, old value to new | Permanent | The settings table |
| Diagnostics | `raw_payloads`, `payload_shapes`, `parse_anomalies`, `app_lifecycle_events` | | See [diagnostics](diagnostics.md#where-it-is-stored-and-for-how-long) | [Diagnostics](diagnostics.md) |

Who writes:

- **One poll is one transaction.** `writePoll` writes the account part (below), appends the
  `poll_snapshots` row, the `quota_series` row (only when the primary window has a used percent
  and a reset) and a `model_limit_series` row per reported model window, each with the reading's
  account. Then it records the reading's weekly window in `weekly_windows`, links the new
  `poll_snapshots` row to it in `weekly_window_polls` and, when the reply
  carried a valid split, replaces that window's rows in `claude_weekly_split_rows`
  ([usage breakdown](usage-breakdown.md#weeks-and-their-two-ends)). That part checks everything
  before it changes a row and skips odd data with a log line instead of failing. A failure rolls
  back all of them. Last, with the poll's own instant, it writes the weekly reading to
  `weekly_series` (only when no `quota_series` row of its own was written) and extends or starts
  the account's run in `reading_runs`. **Each of these two has a savepoint of its own:** a failure
  there rolls back only that part, is logged without contents, and keeps the poll. A reading with
  no account key writes neither. (`SQLiteStore+Poll.swift`, `SQLiteStore+WeeklyWindows.swift`,
  `SQLiteStore+ReadingRuns.swift`)
- **The account email is stored in plain text** in `accounts.email`, for both tools (maintainer's
  ruling, 2026-10-04). Reason: the launch restore shows it in the popover header before the first
  poll, and [credentials and privacy](../credentials-and-privacy.md#what-kvotar-keeps) tells users
  the database keeps it. Logs still write it as `<redacted>`. The old "redacted or hashed" wording
  is retired.
- **A write never replaces another account's row.** `quota_series` and `model_limit_series` keep
  their primary keys (one row per tool and second, and per allowance window). Two polls can land in
  the same second and a key clash must not roll back the poll, so a write is
  `INSERT … ON CONFLICT … DO UPDATE … WHERE <table>.account_key IS excluded.account_key`: the same
  account at the same second replaces as before, and another account's row at that second is left
  untouched. The later reading then adds no sample to that series for that second; the skip is
  logged, and `poll_snapshots` and the hourly summary still hold the reading. Reason: no rebuild,
  no new table, and one account's sample is never overwritten by another's. (Tests
  `SQLiteStoreAccountsTests.testTwoOwnersInOneSecondFirstRowSurvives`, `testSameOwnerSameSecondReplaces`)
- `StateEngine` writes `state_transitions` and `discontinuity_events`; `NotificationEngine` writes
  `notification_events`; the retention job writes `history_rollups` and `session_summaries`.

**Why `poll_snapshots` is short-lived and the series permanent.** A snapshot row is wide and arrives
about every two minutes per tool. The permanent tables keep only what a later question needs:
window boundaries, an hourly summary, and the model allowances (`model_limit_series`, written on
every successful poll that reports one, whether or not a five-hour window runs).

## Accounts

An account is one login in one workspace, for Claude one organisation
([decision 0006](../decisions/0006-accounts.md)). Its key is `AccountKey`: the SHA-256 hex of
`"<tool>|<user id>|<workspace id>"`, or the fixed value `unidentified` for the "account not
identified" mode (Codex with no sign-in file, Claude with a refused profile). The same rules hold
for both tools. **The account tables, the account columns and
ordinary account data hold no raw id and no workspace name;** a reply captured under the
extended-diagnostics consent window (`raw_payloads`) is the one place raw ids are kept
([diagnostics](diagnostics.md#redaction-before-storage)).
(Test `SQLiteStoreAccountsTests.testAccountStorageHoldsNoRawId`)

- **`known_accounts`**, primary key `(tool, account_key)`: `kind` (`identified` or `unidentified`),
  `email`, `plan_type`, `first_seen_at`, `last_seen_at`, `adopted_history_before`,
  `baseline_pending`. An account's email and plan are only ever its own: a poll that omits one
  keeps what that account had.
- **`accounts.account_key`** is the live account per tool. While the account is the same, a poll
  that omits the email or plan keeps the stored one; when it differs both are replaced, also by
  nothing, so the previous account's label is never borrowed.
- **A nullable `account_key`** on `poll_snapshots`, `quota_series`, `model_limit_series`,
  `discontinuity_events`, `notification_events`, `state_transitions`, `forecast_log`,
  `quota_limit_events` and `history_rollups` says whose row it is; on `local_sessions` it is the
  account the session belongs to ([local usage](local-usage.md#sessions-by-account)). NULL is what
  a tool recorded before accounts were tracked for it.
- **`poll_snapshots.plan_type`** is the plan at poll time, so an hour keeps the plan it was
  recorded under.
- **`weekly_windows.account_key` is NOT NULL** and is never `unidentified`: a reading with no
  account or the unidentified account records no weekly window and saves no split.
  `claude_weekly_split_rows` and `weekly_window_polls` belong to their window's account through
  `window_id`, a declared foreign key. Both are read by exact owner only: every reader takes the tool and an account and
  constrains both, and none takes a bare row id. (Tests
  `SQLiteStoreWeeklyWindowsTests.testEachAccountReadsOnlyItsOwnRecordAndSplit`,
  `testReadersEnforceTheOwner`, `testUnidentifiedAccountGetsNoRecordAndNoSplit`)

**The account part of a poll write** (`SQLiteStore.writeAccount`, inside `writePoll`'s
transaction) upserts the account's `known_accounts` row and moves the live pointer. When the live
account was another one, the same transaction sets `baseline_pending` on the arriving account and
writes an `account_switched` row in `discontinuity_events` whose `old_value` and `new_value` are the
two account keys. The first account ever proven for a tool moves the pointer with no event. So a
crash or a failed write leaves either the previous account or the complete switch, and a retry
gives exactly one event. `writePoll` returns what happened (`PollWrite.Change`: none, first proof,
switched). (Tests `testSwitchAccountAndFirstReadingWrittenTogether`, `testFirstProvenAccountIsNotASwitch`,
`testSwitchThereAndBackGivesTwoEvents`, `testSwitchMovesPointerWhenEmailAndPlanAreMissing`,
`testUnnamedSnapshotDoesNotMoveThePointer`)

**Adoption.** When the first identified account of a tool is written and the tool has rows with no
account (in `quota_series`, `poll_snapshots` or `history_rollups`), its `adopted_history_before` is
set to that moment. At most one account per tool carries it, and the unidentified account never
does. Old rows are never rewritten; the mark is what shows them under the adopter, so it cannot be
lost in compaction. The same transaction carries the tool's plain notification state to that
account once ([notifications](notifications.md#accounts)). (Tests `testOnlyOneAdopterPerToolAndNeverUnidentified`,
`testNoAdoptionWithoutOlderHistory`, `testHourlySummariesAloneAreAdopted`,
`testSummariesOfTheNoSignInFileModeAreNotAdopted`)

**`baseline_pending`** is set in the switch transaction and cleared in the same transaction that
records the arriving account's silent notification baseline; a process that ends in between finds
it at launch ([notifications](notifications.md)).

**Two kinds of read, never one helper.**

- *Exact owner*: a reader's `owner:` or `account:` parameter returns rows whose `account_key` is
  that key and nothing else (nil inside means the rows with no account). Launch restore, the
  forecast seed, the first comparison, plan damping, notification caps, the Elsewhere estimate,
  shadow training, window outcomes and the record of weekly windows use only this. An older
  reader whose owner parameter may be left out reads every row of the tool when it is, as
  before; the weekly-window readers take a required account and have no such form.
- *Legacy presentation*: a reader's `history:` entry point, with the `HistoryOwner` that
  `historyOwner(tool:)` decides: the live account's rows, plus the tool's rows with no account
  when the live account carries the adoption mark, or when the tool has no live account yet (so
  History is not empty on the day of the update). Those rows are shown as the account's own,
  with no mark. Only the History window uses it ([History](history.md)). When the owner cannot be
  read, History reads no quota row at all.
- *Early look*: the plan check's early look also reads the rows with no account, under stricter
  conditions: only for the adopting account, only rows from before the adoption time, and only
  while no other account key is known for the tool, the unidentified one included
  ([plan check](stops-and-plan-check.md#the-first-weeks-and-thin-records)).

(`SQLiteStore+Accounts.swift`, `SQLiteStore+HistoryOwner.swift`; tests
`testExactOwnerReadsNeverReturnNullRows`, `testHistoryReadersGivenAnOwnerReturnOnlyItsRows`,
`HistoryReportReaderAccountTests.testLegacyReadWithNullUnidentifiedAAndB`,
`testHistoryOwnerFollowsTheAdoptionMark`, `testFailedOwnerLookupShowsNoQuotaRows`)

Local reads have one kind only: a session's stored owner, from its tag or owner line, or none, read through one
rule (`AccountKey.localOwner`, `LocalOwnerFilter`). The tool's first identified account (the
`known_accounts` row of kind `identified` written first, by rowid) also reads the sessions with no
owner, as its own, whether or not it carries the adoption mark; `local_sessions.account_key` stays
NULL for them ([local usage](local-usage.md#sessions-by-account)). The adoption mark decides quota
rows only.

**Settings that hold one account's state** take the account key as a suffix for every account of
either tool, the unidentified one included, so no account starts from state recorded for another
or before accounts were tracked (`AccountKey.settingsKey`). The one exception is the update's
carry of notification state to a tool's first identified account. See
[The settings table](#the-settings-table).

## Store observations, not conclusions

A stored row records something measured, or what the app decided, said or showed at that moment.
It never stores a conclusion as if it were the quota's own history. The test: if a threshold or
formula changes next month, does this row become false? A used percent stays true; a stored
"elevated" on a quota row would not.

The app's own decisions are allowed as dated facts about the app: `state_transitions` (the state it
entered), `notification_events` (what it sent), `discontinuity_events` (what it detected),
`forecast_log` (its forecast, which is graded later, and the state on screen when it was made) and
`popover_opens` (what was shown). None of them is read as the quota's own history; that is
`quota_series` and `history_rollups`.

Two more rules with the same root:

- **No backfill.** A new column starts `NULL` on old rows. Nothing is copied from a neighbouring
  row or from today's reading, because that would invent a past observation. Readers treat `NULL`
  as "not recorded".
- **Retention is part of a read's contract.** Code that reasons about a past state must read a
  table that keeps rows at least as long as that state lasts. A "last window" read from
  `poll_snapshots` vanishes after two hours, because during an idle stretch its surviving row has no
  window. Read `quota_series`, `history_rollups` or the local tables instead.

## The retention job

`SQLiteStore.runRetentionCleanup` runs these steps in **one transaction**:

1. **Roll up, then purge.** Fold the `poll_snapshots` rows that step 2 will delete into
   `history_rollups`, one row per tool, account and UTC hour. Rows of different accounts, or with
   and without one, never merge, also when the first verified poll lands in an hour of old rows.
   An hour's plan is the `plan_type` of its last poll; `accounts.plan_type` is the fallback only
   for a row with neither a plan nor an account (rows from before `v26`). An hour is purged across
   up to three runs, so the write merges (min, max, count, and "last" only when newer; a row folded
   in a later run wins a tie of the same second).
2. **Delete `poll_snapshots` older than 2 hours,** except the newest row (highest id) per tool and
   account. That row stays for the launch restore and is rolled up once a newer row replaces it.
   The rows with no account are exempt as a group only while the tool has no live account; once
   one is live, the last reading from before the update reaches its hourly summary like any other
   old row. The `weekly_window_polls` links of the deleted rows go with them.
3. **Summarize idle sessions:** every `local_sessions` row last seen more than 24 hours ago gets a
   full recomputed `session_summaries` row. A session that resumes is summarized again next time.
4. **Delete after 90 days:** `poll_health_events` and `state_transitions` by `timestamp`,
   `notification_events` by `fired_at`.
5. **Delete `raw_payloads` older than 24 hours** ([diagnostics](diagnostics.md)).

Reason for steps 1 and 2 sharing one transaction and one `WHERE` clause: nothing leaves
`poll_snapshots` without leaving its summary behind. Reason for the plan of the last poll: stamping
today's plan from `accounts` labelled one account's past hours with another's plan. (Tests
`SQLiteStoreRetentionTests.testTwoAccountsInOneHourGiveTwoRollups`,
`testAssumedRowsStayApartWhenFirstVerifiedPollSharesTheHour`, `testHourKeepsPlanOfItsLastPoll`,
`testPlanChangeInsideOneAccountHour`, `testNewestRowOfEachAccountIsKept`,
`testThreeCleanupPassesMergeOneAccountHour`, `testLastReadingBeforeUpdateIsRolledUpOnceAnAccountIsLive`,
`testRowWithNeitherPlanNorAccountTakesThePointersPlan`)

**When it runs:** after the first poll of the launch completes (any tool, any outcome), so it never
races the popover's first fill; then every 30 minutes. A failed run is logged and the schedule
continues. (`PollCoordinator.startRetentionIfNeeded`, `RetentionScheduler`)

## Permanent means permanent

Every table not named in the retention job is permanent: no scheduled job deletes from it. Reason:
these rows hold no prompt or content, they are small, and a
deleted observation cannot be recovered when a later question needs it.

The exceptions, all one-time corrections of rows that recorded nothing real:

| Where | What it deleted | Why it was allowed |
|---|---|---|
| Migration `v11_quota_ceiling_floor` | `quota_limit_events` below 50 % used | A "limit reached" at 5 % cannot be a real limit, and the ceiling resolver takes the minimum, so one bad row would pin it forever. Nothing reads the table today ([capacity learning](capacity-learning.md#dormant-today)) |
| Migration `v12_unanchored_window_cleanup` | Every Codex `window_reset` row in `discontinuity_events` and every Codex `window_reset_post` row in `notification_events` stored until then | The reset time moved on every poll while nothing was used, so each poll looked like a rollover and every such row was false |
| Migration `v16_duplicate_event_cleanup` | `local_usage_events` the app stored twice under two of its own naming schemes, and `local_sessions` left empty | One turn, two rows |
| Migration `v19_fixture_session_cleanup` | Seven Codex sessions that were Kvotar's own test fixtures, by exact id, from `local_usage_events`, `local_sessions` and `session_summaries` | They were never anyone's work |
| One-time sweeps: `SQLiteStore.reconcileCodexReEmissions` and `reconcileForkedThreadHistory`, called from `PollCoordinator.runCodexReEmissionCleanup` and `runCodexForkedHistoryCleanup` | Codex `local_usage_events` a clean re-parse no longer produces (re-emitted lines; history copied into a forked thread); the fork sweep also deletes `local_sessions` it empties | Second copies of turns already stored. Each ran once behind a `jsonl_*_done_codex` setting |

Two migrations deleted rows that were not observations: `v13_drop_persisted_poll_base` removed a
setting no code reads any more, and `v20_time_limited_diagnostics` removed stored reply bodies,
cleared the reply columns of `poll_health_events` and switched capture off
([diagnostics](diagnostics.md)). Neither wrote a `settings_changes` row.

A new exception must be bounded exactly (ids or a fixed literal, never a pattern that could match
real rows, never a constant the app may later tune), delete child rows explicitly rather than by
cascade, and say in the code why the rows recorded nothing. This is stricter than the early
cleanups: `v12` deleted by tool and type alone, and `v13` and `v16` match with `LIKE`. `v19`, with
exact ids, is the pattern to follow.

The two one-time Codex sweeps are narrow exceptions (maintainer's ruling, 2026-10-04). Each runs
once behind its `settings` flag and touches only rows older than 10 minutes before the sweep; the
re-emission sweep skips a session where it would delete more than a fifth of the rows, and the fork
sweep reads only fork-marked files. They are **not** permission for routine deletion: any new
deletion from a permanent table is a migration that follows the rule above.

## The settings table

One row per key: `key` (primary key), `value` (text, may be `NULL`), `updated_at`.
(`SQLiteStore+Settings.swift`)

- **Write through `writeSetting`.** It upserts the row and, in the same transaction, appends a
  `settings_changes` row with the old and new value. A write that changes nothing is skipped: no
  update and no audit row. Reason: `INSERT OR REPLACE` alone erased the history of a setting.
- **An absent row means the default.** Each reader defines its own default. Store values as text;
  the convention per key is the owner's (`"1"`/`"0"`, `"true"`/`"false"`, unix seconds, JSON).
- **Raw SQL in a migration bypasses the audit.** A migration that changes a value a person chose
  writes its own `settings_changes` row, as `v21_retire_menu_bar_modes` does.
- **One documented exception: the usage breakdown's off switch.** It has no menu item, so it
  is changed with a raw `sqlite3` line that writes the row and its own `settings_changes` row in
  one transaction, and nothing when the value is already set
  ([usage breakdown](usage-breakdown.md#the-off-switch)).
- **A key that might ever hold something sensitive** must log its change with both values `NULL`.
  The `plan_check.` family is such a key: `writeSetting` keeps each change as an event with both
  values `NULL`, and a failed write logs only the key's family and the kind of error, never the
  value or the database's own text. (`SQLiteStore.isSensitiveSetting`; `PlanCheckStateTests`)

The keys in use, by owner:

| Key | Owner |
|---|---|
| `schema_version` | This page ([Migrations](#migrations)) |
| `debug_mode_enabled`, `diagnostics_capture_enabled`, `diagnostics_capture_expires_at`, `diagnostics_consent_expiry` (the receipt `<expiry>|<version>`: the permission's expiry when the consent text was agreed to, and that text's version; the expiry alone is an older build's) | [Diagnostics](diagnostics.md) |
| `poll_cooldown_until.<tool>` (per tool, never per account) | [Polling](polling.md#the-hold) |
| `onboarding_completed` | [First-run window](first-run-window.md) |
| `notification_<group>_enabled` (`at_risk`, `fast_burn`, `over_quota`, `window_reset`), `notification_project_name_enabled` | [First-run window](first-run-window.md); [notifications](notifications.md) |
| `block_episode.<tool>`, `nearly_spent.<tool>.<limit>`, `ladder.<tool>.<limit>`, `prereset_seen.<tool>`; each `.<account key>` | [notifications](notifications.md) |
| `menu_bar_display_mode`, `menu_bar_style`, `reminder_episode.<tool>.<limit>` (`.<account key>`) | [menu bar](menu-bar.md) |
| `last_open_snapshot_<tool>` (`.<account key>`) | [explanations](explanations.md) |
| `monthly_attrib_accum_<tool>` (`.<account key>`) | [Credits and monthly limits](credits-and-monthly-limits.md) |
| `usage_breakdown_products_enabled`: absent is on, `false` is off, any other value is on; one value for the whole app | [usage breakdown](usage-breakdown.md#the-off-switch) |
| `jsonl_backfill_watermark_<tool>`, `jsonl_attribution_enrichment_done_<tool>`, `jsonl_reemission_cleanup_done_codex`, `jsonl_forked_history_cleanup_done_codex`, `jsonl_surface_repair_done_codex_d95`, `jsonl_account_tag_done_claude`, `jsonl_account_tag_done_codex_v2` (the owner pass; `jsonl_account_tag_done_codex`, its first version, stays unused), `jsonl_zst_catchup_done_codex` and `jsonl_zst_catchup_cutoff_codex` (the one-time read of compressed Codex sessions and its stored lower bound, kept unused once done) | [Local usage](local-usage.md) |
| `plan_check.<tool>.<account key>`: one JSON value per account, what the developer told the plan check (the answer about work, who pays, whether a monthly limit is shared, an entered price with the plan it was entered for, and, in a value an older build wrote, the popover line's close mark with the latest stop's first run id), each with its instant and whether it ended. The popover creates no new close marks. Existing marks cannot hide the row; one can still be read, marked ended and saved again. An ended part is kept, so it cannot return. The Plan check window writes it; an older build ignores what it does not know. A `notNow` part an older build wrote is no longer used (2026-12-22): it is ignored when read and dropped at the account's next ordinary save, never by a read alone | [Stops and plan check](stops-and-plan-check.md#the-question-about-work) |
| `past_limits_started_<tool>` (the first try's start, which fixes the range of every retry), `past_limits_done_<tool>` (set in the import's own transaction), `past_limits_unreadable_codex` (attempts per session id of a file that could not be read, saved in the import's own transaction and cleared with an audit row when done) | [Stops and plan check](stops-and-plan-check.md#past-limit-readings) |

The notification preferences and `poll_cooldown_until.<tool>` stay per tool. A key written before
accounts were tracked keeps its plain name and is read by no account; the four notification keys
are copied once to the tool's first identified account, and the plain keys stay as they are
(tests `NotificationEngineAccountTests.testUnidentifiedStartsWithFreshSettingsState`,
`SQLiteStoreAccountsTests.testFirstIdentifiedAccountInheritsThePlainNotificationState`).

## Migrations

Schema changes go through GRDB's `DatabaseMigrator`, registered in one function,
`SQLiteStore.registerMigrations` (`SQLiteStore+Migrations.swift`). The app applies every
unapplied migration at launch, before the first read or write. GRDB records each applied
identifier in its own `grdb_migrations` table; the newest one is what logs, `kvotar doctor` and
diagnostics bundles report (`latestSchemaMigration`).

**Today the schema is at `v34_saved_resets_and_units`, and `schema_version` is
`"34"`.** The three newest:

| Migration | What it does |
|---|---|
| `v32_reading_runs` | Adds `reading_runs`, with indexes on `(tool, account_key)` and `(tool, account_key, last_at)`, and `weekly_series`, primary key `(tool, account_key, polled_at, slot)`, without rowid; both permanent and empty at first, no backfill. Adds a nullable `beside_runs` on `notification_events`, the only existing table changed: an older build inserts there by column name and only deletes old rows, so its rows stay unmarked and the runs are left alone ([stops and plan check](stops-and-plan-check.md#old-rows-and-an-older-build)) |
| `v33_past_limit_readings` | Adds `past_limit_readings`, with an index on `(tool, account_key, read_at)`; permanent and empty at first, filled once per tool by the past limit import, never by the migration. Nothing existing changes, and an older build ignores the table |
| `v34_saved_resets_and_units` | Adds two nullable text columns on `reading_runs`: `saved_resets`, the saved-reset count at both ends of a run, and `monthly_units_sent`, the monthly limit's currency and exponent as the provider sent them ([stops and plan check](stops-and-plan-check.md#what-a-run-holds)). No backfill. An older build inserts and updates by column name and leaves both alone; an end counts only when its time is the run's own first or last reading, so one an older build left behind is ignored |

(Tests `SQLiteStoreReadingRunsMigrationTests`, `SQLiteStorePastLimitReadingsMigrationTests`,
`SQLiteStoreSavedResetsMigrationTests`)

### Rules for a new migration

1. **Append only.** Add the new migration at the end of `registerMigrations`. Never edit, reorder,
   rename or remove one that has shipped. Reason: GRDB keys on the identifier string, so a database
   that already ran a migration never runs it again, and a renamed one runs twice.
2. **Name it `v<N>_<what_it_does>`,** with N one more than the highest in the file (the next is
   `v35_…`). The numbers skip 2 and 3: early databases may carry `v2_local_usage_reasoning_tokens`
   and `v3_codex_desktop_surface_bucket` from work whose migrations were never registered here, so `v4` was named past
   them. Do not reuse those names.
3. **End it by writing `schema_version`** = N, with `INSERT OR REPLACE INTO settings` (as every
   migration since `v1` does).
4. **Add, don't rebuild.** Add nullable columns with `ALTER TABLE … ADD COLUMN` (or GRDB's
   `alter(table:)`). Never rebuild `local_usage_events`: some older databases carry an extra column
   from the unregistered `v2`, and a rebuild would make machines behave differently. Two tables
   were rebuilt so far: `v8`, of `poll_health_events`, for a `NOT NULL` SQLite cannot drop in
   place, and `v27`, of `history_rollups`, for a primary key SQLite cannot change in place (two
   accounts could not share an hour). A failed rebuild rolls back and is retried at the next
   launch; until then the app runs without storage, as after any failed migration.
5. **No backfill** (see [above](#store-observations-not-conclusions)); a deletion follows
   [Permanent means permanent](#permanent-means-permanent); a value that must not drift is a
   literal, not a constant the app may tune later (as `v11`'s 50.0).
6. **Leave a retired column in place.** Dropping one costs a table rebuild for no behaviour gain.
7. **Test it from the previous version:** migrate a fresh file `upTo:` the previous identifier,
   insert old-shaped rows, run the full migrator, and check the rows survive unchanged and new
   columns are `NULL`. `SQLiteStoreQuotaSeriesTests` (`v23`, `v24`) and
   `SQLiteStoreModelLimitSeriesTests` (`v25`) are the pattern.

A migration changes storage, which is on the approval list in [VISION.md](../../VISION.md); it needs
an agreed issue whose pull request updates this page.

### The version pin

These tests fail until they are moved to the new version. Change all of them in the migration's
commit:

| Test file (`Packages/KvotarCore/Tests/KvotarCoreTests/`) | Pins |
|---|---|
| `SQLiteStoreTests.swift` (`testMigrationCreatesAllTablesAndSchemaVersion`) | `schema_version` = `"34"`, and the list of every table (add a new table here) |
| `SQLiteStorePollHealthTests.swift` | `schema_version` = `"34"` |
| `SQLiteStoreQuotaSeriesTests.swift` (two tests) | `schema_version` = `"34"` |
| `SQLiteStoreTokenEventsTests.swift` (two tests) | `schema_version` = `"34"` |
| `SQLiteStoreModelLimitSeriesTests.swift` | `schema_version` = `"34"` |
| `SQLiteStoreAccountsTests.swift` (`testV26KeepsOldRowsAndAddsNullColumns`) | `schema_version` = `"34"` |
| `SQLiteStoreRetentionTests.swift` (`testV27CopiesRollupsUnchanged`) | `schema_version` = `"34"` |
| `SQLiteStoreWeeklyWindowsTests.swift` (`testV29MigrationIsAdditive`) | `schema_version` = `"34"` |
| `SQLiteStoreCodexWeeksTests.swift` (`testV30MigrationIsAdditive`) | `schema_version` = `"34"` |
| `SQLiteStoreProjectRootTests.swift` (`testV31KeepsRawFoldersAndStartsEmpty`) | `schema_version` = `"34"` |
| `SQLiteStoreReadingRunsMigrationTests.swift` | `schema_version` = `"34"` |
| `SQLiteStoreSavedResetsMigrationTests.swift` | `schema_version` = `"34"` |
| `DiagnosticsBundleTests.swift` (`testManifestReportsIdentityCaptureAndSchema`) | The newest identifier, `"v34_saved_resets_and_units"` |

## The AgentPilot import

Kvotar used to be called AgentPilot. On every launch, before the store opens,
`LegacyDataMigrator.migrateIfNeeded` decides whether to copy AgentPilot's database in. This stays
(maintainer's ruling).

In order:

1. Create Kvotar's folder; delete any leftover `.kvotar-migration-*` temporary copy.
2. **A Kvotar database exists:** an empty file is deleted and treated as absent. A non-empty valid
   one is kept, always (receipt `preservedExistingKvotarStore`). A non-empty invalid one is left
   untouched and the launch runs without storage.
3. **No Kvotar database, but a receipt says an earlier launch already set storage up** (any outcome
   except `cleanInstall`, or a receipt that will not decode): start empty and do not import
   (`cleanStartAfterPriorRun`). Reason: the database was deleted or moved on purpose, and
   re-importing would bring back data months stale.
4. **No AgentPilot database:** start empty (`cleanInstall`). A later launch can still import if
   AgentPilot data appears.
5. **Otherwise copy:** byte-copy AgentPilot's database and its `-wal` or `-journal` file to a
   temporary file (mode 600), fold the journal into the copy, check the copy (`PRAGMA quick_check`
   is `ok`, and it has `grdb_migrations` and `settings`), then move it into place in one step
   (`migrated`). The store then opens it and applies Kvotar's newer migrations.

Rules, with reasons:

- **The AgentPilot files are never opened or changed.** Only the copy is opened. Reason: AgentPilot
  must keep working if the person goes back to it, and opening a SQLite file can change it.
- **The copy happens while Kvotar holds the AgentPilot lock** (below), so AgentPilot cannot be
  writing.
- **Existing Kvotar data always wins.** An update never imports over it.
- **Deleting the receipt** forces a deliberate re-import on the next launch with no Kvotar database.

## The single-instance lock

Only one copy of Kvotar may poll, and Kvotar and AgentPilot must not both poll one account.
(`Lifecycle/PIDLock.swift`; taken at launch in `App/AppDelegate.swift`, before the store, polling and
UI)

- **An advisory file lock plus the PID as text.** `PIDLock.acquire` opens `kvotar.pid`, takes
  `lockf(F_TLOCK)` (closing the read-then-write race between two copies) and writes its PID, the
  only format released AgentPilot builds understand.
- **A live PID blocks; a dead one is reclaimed.** If the file names another process that is alive
  (or exists but cannot be signalled), acquisition fails. A PID whose process is gone is
  overwritten.
- **Release removes the file only if it still holds this process's PID,** then unlocks.
- **The AgentPilot lock is taken only if AgentPilot's support folder exists.** Kvotar then holds
  AgentPilot's `agentpilot.pid` too, with its own PID, so an old AgentPilot sees a live process and
  refuses to poll. If AgentPilot already holds it, Kvotar releases its own lock and stops. A clean
  install never creates AgentPilot's folder. This stays (maintainer's ruling).
- **No lock path, no guard.** If the support folder cannot be found, the app logs an error and runs
  unguarded. It must instead report a lock error and not poll (Decided 2).
- **A lock file that cannot be opened or written** must be reported as a lock error, and the app
  must not poll (Decided 1). Today `acquire` reports "already running" with PID −1, and the app
  acts as for a second copy.

What the user sees when the lock is taken, and how a second copy hands off to the first, is
[app lifecycle](app-lifecycle.md).

## Rejected alternatives

- **A current-state table per account** (`account_windows`). It would duplicate the newest
  `poll_snapshots` row and could drift from it. The newest row per tool and account is kept by
  retention instead.
- **Giving old rows to the first account by rewriting their `account_key`.** It would be a
  backfill, and the ownership is assumed, not observed. One mark on the account instead
  ([decision 0006](../decisions/0006-accounts.md)).
- **A second rollup table per account, or account-keyed series tables so both same-second samples
  survive.** Two code paths in every reader; the `v27` rebuild and the guarded series writes
  instead.
- **Storing the raw user and workspace ids.** A digest is enough to tell accounts apart.
- **A stored per-window attribution table** (`attribution_windows`). Computed on demand from
  `local_usage_events` instead.
- **`DatabaseQueue`.** It cannot share the file with the CLI.
- **Deleting local sessions after 30 days.** Shipped once, then made permanent: the rows hold no
  content, are small, and are what every later question about usage rests on.
- **Money stored in dollars, with the unit guessed from the tool.** Loses the currency. Monthly
  amounts are stored in the unit the provider gave (minor units plus a currency for money).

## Known gaps

| Gap | Today | Proposed |
|---|---|---|
| The version pin is copied into eleven test files | Each migration edits eleven files by hand | One test constant read by each test, plus a test that it matches the last registered migration |
| `extra_usage_is_enabled` cannot say "unknown" | `writePoll` writes `0` when a reading has no extra-usage data, including every Codex row; the restore always builds `isEnabled = false`. The column comment says Claude-only | Write `NULL` and restore `nil`, with a test; check the readers of a restored reading first |
| A lock-file failure takes the second-copy path | `acquire` returns `.alreadyRunning(pid: -1)` on an open or write failure, and the app hands off and quits, quits silently, or shows the conflict window | (Decided 1) Report a distinct lock error (not PID −1), show the real cause, do not poll; tests for the open and write failures |
| A missing support folder runs unguarded | `PIDLock.defaultPath` fails, the app logs an error and polls with no lock | (Decided 2) Report the same lock error and do not poll; a test with no support folder |
| Columns never written | `poll_snapshots.raw_payload_redacted`, `primary_window_limit`, `secondary_window_limit` (and the two rollup copies); `poll_health_events.response_headers_json`, `response_body` | Keep them (rule 6); mark them retired in the `v1` / `v4` comments with the next change to that file |
| `PATTERNS.md` names one GRDB carve-out | It omits `LegacyDataMigrator`, which `ARCHITECTURE.md` names | Add it with the next `PATTERNS.md` edit |
| The privacy page's file list is incomplete | [What Kvotar keeps](../credentials-and-privacy.md#what-kvotar-keeps) omits the import receipt and the CLI's `analysis/` folder | Add both with the next edit to that page |
| Hourly summaries merged across accounts by a stage 1 build | A database that ran an unreleased build from before `v27` has summaries merged across accounts; `v27` copies them as rows with no account | Accepted: that build was never released |
| An account is never forgotten | `known_accounts` rows and their settings keys stay for good | Proposal, its own decision: a way to forget an account |
| `RetentionScheduler` has no test | Start-after-first-poll and the 30-minute repeat are untested | Add a test with an injected interval with the next change to it |
| Stale code comments | `SQLiteStore+Retention.swift` (permanent list omits `unpriced_models`, `model_limit_series`); `SQLiteStore.swift` (says `debug` is the CLI's only write); `SQLiteStore+Migrations.swift` (header cites a private file; `v1` "Pre-Alpha keys", "AgentPilot-caused"; `v13` "fixed at 60s"); `RetentionScheduler.swift` ("Step 15") | Fix with the next change to each file. The "7-day" comment in `SQLiteStore+PollHealth.swift` is on [polling](polling.md#known-gaps) |

## Code and tests

Under `Packages/KvotarCore/Sources/KvotarCore/`: `Storage/SQLiteStore.swift` (opening),
`Storage/SQLiteStore+Migrations.swift`, `Storage/SQLiteStore+Poll.swift` (poll write, restore
read), `Storage/SQLiteStore+Accounts.swift` (the account part of a write, `known_accounts`),
`Storage/SQLiteStore+HistoryOwner.swift` (the two kinds of read), `Storage/SQLiteStore+LocalOwner.swift`,
`Storage/SQLiteStore+WeeklyWindows.swift` (the record of weekly windows, the saved split),
`Storage/SQLiteStore+CodexWeeks.swift` (Codex's saved weeks and the history attempt record),
`Accounts/AccountKey.swift`, `Storage/SQLiteStore+Retention.swift`, `Lifecycle/RetentionScheduler.swift`,
`Storage/SQLiteStore+Settings.swift`, `Storage/LegacyDataMigrator.swift`, `Lifecycle/PIDLock.swift`,
`ProductIdentity.swift`. Launch order: `App/AppDelegate.swift`. Writer list: `scripts/check_rules.sh`.

Tests in `Packages/KvotarCore/Tests/KvotarCoreTests/`: `SQLiteStoreTests` (tables, version,
settings audit, `v21`), `SQLiteStoreAccountsTests` (`v26`, accounts, the guarded series writes),
`SQLiteStoreRetentionTests` (`v27`, retention per account), `SQLiteStoreWeeklyWindowsTests` (`v29`,
the weekly-window record and the saved split), `SQLiteStoreCodexWeeksTests` (`v30`, Codex's
saved weeks), `SQLiteStoreProjectRootTests` (`v31`, the stored repository of a worktree
session), `AccountKeyTests`, `SQLiteStorePollTests`,
`SQLiteStoreQuotaSeriesTests` and `SQLiteStoreModelLimitSeriesTests` (migrating from the previous
version), `SQLiteStoreTokenEventsTests` (`v19`), `SQLiteStoreQuotaLimitEventsTests` (`v11`,
`v13`), `LegacyDataMigratorTests`, `PIDLockTests`, `CredentialTreesUntouchedTests`; and
`Packages/KvotarCLI/Tests/KvotarCLITests/CredentialTreesUntouchedTests.swift`.

## Claude app connection metadata

The `claude_app_connection` setting holds JSON: `identityDigest` (SHA-256 of the verified account
and organization joined), `connectionRequested`, `permissionDenied`, and `requiresReconnect`.
It never holds account IDs, access tokens, refresh material or decryption keys. Reads fail closed
on malformed or unavailable storage. Effective writes retain the normal `settings_changes` audit.
An explicit rebind to a different identity writes one `account_rebound` discontinuity in the same
transaction, with tool, time and type, and as `new_value` the arrived account's key (the digest a
switch row holds, computed from the verified ids; never the binding's identity digest), so History
can fold it into the switch it led to ([History](history.md#claude-app-account-reconnection)). It
clears no "since you last looked" key: each Claude account reads its own suffixed
`last_open_snapshot_claude.<account key>`, so the delta line cannot compare the new account with
the previous one. Existing quota rows are retained
and kept per account like every tool's ([Accounts](#accounts)).

Tests: `ClaudeAppPresenceTests.testConnectionAndReboundAreWrittenTogetherWithoutIdentityPayloadInEvent`
(the event's `new_value` is the account key, never the identity digest).
