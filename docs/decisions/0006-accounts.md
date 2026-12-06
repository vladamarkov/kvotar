---
summary: An account is one login in one workspace. Kvotar shows one live account per tool, remembers the others under a stored digest, keeps each account's history apart, and shows older rows under the first proven account for display only.
read_when: Changing how a Codex reading's owner is established, the account key or the known_accounts table, the account switch, per-account storage, retention or settings keys, the adoption of old rows, or the per-account local activity.
---

# 0006 — Accounts: one live account per tool, several remembered

## Decision

An **account** is one login (one user id) in one workspace (personal or a Business organisation).
Kvotar shows one live account per tool and remembers the others. Each account has its own quota
history, forecast, notification state and local activity. Kvotar stores a digest of the user id
and workspace id, never the raw ids. A switch is its own History event and popover line, with no
notification. Only Codex names its account in this work; Claude stays one unnamed account.

## Why

The maintainer's one Codex login holds a personal workspace (plan `prolite`) and a Business one
(plan `team`). Switching in the Codex desktop app (Codex 0.173.0, installed 0.3.0 beta.12) showed
that Kvotar stayed on the old account until it was restarted, told the switch as one account's
window and plan changes with a false `window_changed` notification each way, and kept both
accounts in one history and forecast. Live checks with Codex 0.174.0 showed that a fresh
app-server child follows a switch at once, that its replies name their own user and workspace,
and that Codex session files are tagged with the account that started them.

## Accepted behavior

- **The key.** `AccountKey.identified` is the SHA-256 hex of `"<tool>|<user id>|<workspace id>"`,
  the Claude app binding's method. One user in two workspaces gives two keys; so do two users in
  one workspace. The account tables and columns and the ordinary account data hold only the
  digest; a reply captured under the extended-diagnostics consent window is the one place the raw
  ids are kept. The digest does not hide who the account is: it sits beside the plain-text email
  and is the same in every export. The fixed key
  `unidentified` is the "no sign-in file" mode, whose history is never merged into a named account.
- **Proof of owner.** A reading from the app-server child is accepted under the ids the child
  itself reports when both calls of the poll name the same workspace and, when the sign-in file
  names a workspace, it is that one. This rests on behaviour seen in Codex 0.173.0 and 0.174.0 (30 of 30 readings of
  an old child named the old account; a fresh child followed every switch), not on a promise by
  Codex. A web reply names its own user and workspace, and when the request carried a workspace
  the reply must name that one. A reading without a proven owner is a failed poll: it is not stored and not compared.
- **A switch** writes the live pointer, the account's row, its first reading and the
  `account_switched` event in one transaction. The first account ever proven is not a switch. A
  new account starts empty; a returning one resumes its own history, forecast and notification
  state. The first poll after a switch sends nothing and records what it shows as already seen.
- **Old rows.** Quota rows recorded before accounts were tracked keep an empty account column and
  are never rewritten. The first identified account of a tool carries the time of adoption, and the
  whole History window shows those older rows under it as its own, with no mark. They are never
  used for the forecast, notifications, the popover or the first comparison. A past local session
  with a tag goes to the account that started it, which can be a later account. A session with
  no tag goes to the first identified account of the tool (the `known_accounts` row of kind
  `identified` written first), whether or not it adopted any quota rows: it reads them beside its own,
  whatever their date, and no other identified account reads them. Their stored owner stays
  empty. The quota side's adoption is unchanged and separate.

## Non-goals

Live numbers for several accounts side by side; reading the inactive workspace; sign-ins run by
Kvotar or a second Codex home folder; a History account picker, a "last seen" line or forgetting
an account; Claude's own identity; credits for a Business plan.

## Required tests

`AccountKeyTests`, `CodexAccountAdapterOwnerTests`, `CodexAuthFileReaderTests`,
`SQLiteStoreAccountsTests` (among them `testAccountStorageHoldsNoRawId`,
`testSwitchAccountAndFirstReadingWrittenTogether`, `testOnlyOneAdopterPerToolAndNeverUnidentified`),
`SQLiteStoreRetentionTests.testTwoAccountsInOneHourGiveTwoRollups`,
`HistoryReportReaderAccountTests.testAdoptedRowsShownOnlyUnderAdopterAndNeverSeedForecast`,
`testFirstAccountReadsItsOwnAndUnownedSessions`,
`testFirstAccountReadsUnownedSessionsWithNoOldQuotaRows`,
`NotificationEngineAccountTests.testArrivalBlockedStaysSilentAndNextUnchangedPollToo`,
`PollCoordinatorAccountSwitchTests` (A→B→A for one user in two workspaces and for two users in
one workspace, a failed switch write, a crash between the switch and its first reading),
`SQLiteStoreTokenEventsTests.testTokensCountUnderTheSessionsAccount`,
`CodexJSONLParserTests.testSessionMetaTagBecomesKey`.

## Tradeoffs

The app-server child restarts each time the sign-in file changes, token rotation included (about
a second, nothing visible). Sessions with no tag count under the first account even when another
account did the work: most stored Codex sessions on a real database had no tag, and hiding them
cost a one-account user months of local history. After a switch in the desktop app,
terminal sessions can keep spending the previous account, and their work shows under it. Two
different emails were tested with synthetic data only. Rules 1–4 are untouched: the sign-in file is
now also read again after a successful child poll, still a passive read with no write and no
refresh, and the stored digest holds no raw id or content.

## Status

Accepted, 2026-12-04, the maintainer's own work, no issue.
