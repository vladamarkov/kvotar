---
summary: An account is one login in one workspace (Codex) or one organisation (Claude). Kvotar shows one live account per tool, remembers the others under a stored digest, keeps each account's history apart, and shows older rows under the first proven account for display only.
read_when: Changing how a Codex or Claude reading's owner is established, the account key or the known_accounts table, the account switch, per-account storage, retention or settings keys, the adoption of old rows, the carry of notification state at the update, or the per-account local activity.
---

# 0006 — Accounts: one live account per tool, several remembered

## Decision

An **account** is one login (one user id) in one workspace (personal or a Business organisation).
Kvotar shows one live account per tool and remembers the others. Each account has its own quota
history, forecast, notification state and local activity. Kvotar stores a digest of the user id
and workspace id, never the raw ids. A switch is its own History event and popover line, with no
notification. Codex named its account first (2026-12-04). Claude names its account since
2026-12-06: a Claude account is one login in one organisation, and the rules below hold for both
tools unless a bullet names one.

## Why

The maintainer's one Codex login holds a personal workspace (plan `prolite`) and a Business one
(plan `team`). Switching in the Codex desktop app (Codex 0.173.0, installed 0.3.0 beta.12) showed
that Kvotar stayed on the old account until it was restarted, told the switch as one account's
window and plan changes with a false `window_changed` notification each way, and kept both
accounts in one history and forecast. Live checks with Codex 0.174.0 showed that a fresh
app-server child follows a switch at once, that its replies name their own user and workspace,
and that Codex session files are tagged with the account that started them.

Claude followed for the same reasons: one Claude login can belong to several organisations, and
a switch in Claude Code would otherwise land in one history and forecast. The profile call
Kvotar already made once per token names `account.uuid` and `organization.uuid`, and Claude Code
session files carry `session-owner` lines with the account, organisation and session ids. These
lines are new and undocumented: before about November 2026 almost no file has one.

## Accepted behavior

- **The key.** `AccountKey.identified` is the SHA-256 hex of `"<tool>|<user id>|<workspace id>"`,
  the Claude app binding's method. For Claude the user id is the profile's `account.uuid` and the
  workspace id its `organization.uuid`, both in lower-case UUID form, so a session line that spells
  them in another case gives the same key (`ClaudeAccountAdapter.accountKey(accountUuid:organizationUuid:)`,
  the one helper for the adapter, the Claude app source and the session parser). One user in two workspaces gives two keys; so do two users in
  one workspace. The account tables and columns and the ordinary account data hold only the
  digest; a reply captured under the extended-diagnostics consent window is the one place the raw
  ids are kept. The digest does not hide who the account is: it sits beside the plain-text email
  and is the same in every export. The fixed key
  `unidentified` is the "account not identified" mode, whose history is never merged into a named
  account: for Codex, no sign-in file; for Claude, a token whose profile call is refused.
- **Proof of owner.** A reading from the app-server child is accepted under the ids the child
  itself reports when both calls of the poll name the same workspace and, when the sign-in file
  names a workspace, it is that one. This rests on behaviour seen in Codex 0.173.0 and 0.174.0 (30 of 30 readings of
  an old child named the old account; a fresh child followed every switch), not on a promise by
  Codex. A web reply names its own user and workspace, and when the request carried a workspace
  the reply must name that one. A reading without a proven owner is a failed poll: it is not stored and not compared.
- **The Codex weekly history exception** (2026-12-07). The usage breakdown's history reply
  (`plan_limit_history`) names no user and no workspace, so it cannot prove its own owner. It is
  accepted for an account only when all of these hold: the live Codex account is identified; an
  ordinary reading in this launch proved it, from a sign-in file that names a workspace, the
  reading's own; the request is built from that reading's account key, its workspace and the
  fingerprint of the very file read that supplied the token, held in memory only; the
  fingerprint is unchanged when the request is sent and when the reply arrives, and the live
  account is still that one; and the file is where it was when the token was read (its device,
  inode, size, modification and change time, by the descriptor its bytes came from and by
  `lstat` of the path; the Codex home folder's device and inode, not its timestamps, which
  Codex changes all the time), checked again inside the write that accepts the reply. A sign-in
  file or Codex home folder that is a link gets no history at all: its continuity cannot be
  established by `stat`; this is checked again right before the day's attempt is reserved. A
  whole Codex home moved away and back with its files untouched is accepted: the file is the
  same file, so the data is that account's. Only the reading that proved the account may lift
  a refusal marker: the sign-in change count is captured with that reading. A second sign-in in the same workspace changes
  the file, not the workspace, so it is never saved under the first person
  ([usage breakdown](../spec/usage-breakdown.md#whose-history-it-is)).
- **Proof of owner, Claude.** A Claude reading's owner is the account the profile of the token it
  was read with names. The adapter keeps one pair in memory, the current token and its owner,
  email and plan; nothing about the token is stored. The profile is read once per token, before
  the reading is returned, on a warm poll; a token whose profile has answered is not asked again
  while it stays the current token, and a return to an earlier token reads its profile again. The
  connected Claude app source hands over the profile it already verified for the selected entry,
  so its readings need no call of their own. Email and plan are the owner's own: the email in
  `~/.claude.json` is used only when that file names the same account and organisation.
- **While a Claude owner is not proven.** A new token on a cold poll (the profile waits one
  cadence), or a profile call that failed in a way that may pass (a network error, a status other
  than 401, 403 or 429, an answer that does not decode or names no usable ids), ends the poll as
  "owner not established", the error Codex uses: nothing is stored or compared, and the next warm
  poll asks again. A profile 429 is a refused poll under the polling rules, recorded for the
  profile endpoint. The cold-poll clock still advances on such a poll, so the next one is warm.
- **The refused profile.** A profile call answered with 401 or 403 (for example a token without
  the profile scope) settles that token as the "account not identified" mode, like Codex with no
  sign-in file: one unnamed account, one history, no email shown. It is not asked again for that
  token. A later token whose profile names an account is a switch from the unnamed account.
  Reason: otherwise such a user would lose the Claude reading entirely.
- **A switch** writes the live pointer, the account's row, its first reading and the
  `account_switched` event in one transaction. The first account ever proven is not a switch. A
  new account starts empty; a returning one resumes its own history, forecast and notification
  state. The first poll after a switch sends nothing and records what it shows as already seen.
- **Notification state at the update.** In the transaction that writes a tool's first identified
  account, what the plain per-tool notification keys say was already sent (a block, a
  nearly-spent warning, a weekly step, and a "resets soon" notice of the current window) is copied
  to that account's own keys, so it is not sent again after the update. Once, never for the
  unidentified account or a later account, and never over a value the account already has. The
  same code serves both tools; a Codex user who already had an identified account before this
  change has nothing left to carry.
- **Old rows.** Quota rows recorded before accounts were tracked keep an empty account column and
  are never rewritten. The first identified account of a tool carries the time of adoption, and the
  whole History window shows those older rows under it as its own, with no mark. They are never
  used for the forecast, notifications, the popover or the first comparison. A past local session
  with a tag goes to the account that started it, which can be a later account. A session with
  no tag goes to the first identified account of the tool (the `known_accounts` row of kind
  `identified` written first), whether or not it adopted any quota rows: it reads them beside its own,
  whatever their date, and no other identified account reads them. Their stored owner stays
  empty. The quota side's adoption is unchanged and separate.
- **Old rows in the plan check's early look** (amended 2026-12-16). The early look also reads the
  quota rows and plan events with no account, as the adopting account's, under stricter
  conditions: only rows from before the adoption time, and only while no other account key is
  known for the tool (in `known_accounts`, as a session's owner, or in the imports; the
  unidentified key counts as another). Its note says they are counted as this account's. Without
  them most existing users would see no early look in their first weeks after the update.
- **Claude sessions' owners.** A Claude session's owner is the account its `session-owner` lines
  name (`accountUuid` and `organizationUuid`, keyed by `sessionId`), read in file order; the
  first owner line for a session wins. A subagent file has no owner line; its token lines carry
  the parent session's id (checked on real files), so its work falls under the parent's owner. A line that is missing or odd
  means "no owner", never an error. Token lines before the first owner line are stored without
  an owner, and the session takes its owner from the first tagged line, because the store fills
  an empty owner and never replaces one. Each tool has its own one-time pass over past session
  files (`jsonl_account_tag_done_codex`, `jsonl_account_tag_done_claude`); the Claude pass scans
  every file whole, once, for owner lines; a pass that may have missed a file stays incomplete
  and runs again. From a pass's start until every reader knows it is done, an identified live
  account's state, forecast rows, window split and notifications get no local input, and for the
  tool's first identified account the local figures show as loading, History waits and a monthly
  rise across the pass stays unattributed, so a partial read is never shown, stored or notified;
  this also holds for Codex.

## Non-goals

Live numbers for several accounts side by side; reading the inactive workspace; sign-ins run by
Kvotar or a second Codex home folder; a History account picker, a "last seen" line or forgetting
an account; credits for a Business plan; splitting one Claude session between two accounts.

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
For the Codex weekly history exception: `CodexHistoryRequestTests` (among them
`testTheWebReadingIsBoundToTheTokenItSent`, `testASecondSignInInTheSameWorkspaceGetsNoRequest`,
`testASwitchThereAndBackFailsTheIdentityCheck`, `testALinkedSignInGetsNoBinding`),
`PollCoordinatorCodexHistoryTests` (among them `testTheSignInFileDecidesThroughTheAcceptingWrite`,
`testASwitchDuringTheRequestSavesNothing`, `testARestoredReadingShowsNoProductsUntilProven`),
`SQLiteStoreCodexWeeksTests`.
For Claude: `ClaudeAccountAdapterOwnerTests` (among them `testOwnerComesFromTheProfile`,
`testSameTokenKeepsItsOwnerWithNoCall`, `testNewTokenOnAColdPollWaitsForTheNextPoll`,
`testRefusedProfileIsTheUnidentifiedModeAndIsNotAskedAgain`, `testAToBToAEachReadingNamesItsOwnAccount`,
`testNoRawIdInTheLogOrAnyTable`), `ClaudeAppSourceTests.testAppSourceReadingCarriesTheVerifiedOwner`,
`ClaudeSessionOwnerTests`, `PollCoordinatorClaudeAccountTests` (among them
`testFirstIdentificationAfterTheUpdateIsNotASwitch`, `testSwitchABAIsOneEventEachAndSilent`,
`testFirstAccountShowsLoadingWhileThePassRuns`),
`SQLiteStoreAccountsTests.testFirstIdentifiedAccountInheritsThePlainNotificationState`, and the
account tests above that now run for both tools.

## Tradeoffs

The app-server child restarts each time the sign-in file changes, token rotation included (about
a second, nothing visible). Sessions with no tag count under the first account even when another
account did the work: most stored Codex sessions on a real database had no tag, and hiding them
cost a one-account user months of local history. After a switch in the desktop app,
terminal sessions can keep spending the previous account, and their work shows under it. Two
different emails were tested with synthetic data only. Rules 1–4 are untouched: the sign-in file is
now also read again after a successful child poll, still a passive read with no write and no
refresh, and the stored digest holds no raw id or content.

For Claude: a new token's first reading can wait one poll for its profile, longer after a wake.
No new endpoint or call is made; the profile is the call Kvotar already made, now asked again
after a failure that may pass. A session keeps the first owner it was stored with, also when a
later owner line in the same file names another account. A session whose only token lines come
before its owner line, and that gets no later token line after the pass has run, stays without an
owner, so it is read only by the first account. Older session files have no owner line and count
under the first account. A Claude account switch was tested with synthetic data only: the
maintainer has one Claude organisation. The forecast starts fresh at the update: readings from
before it name no account and never seed the first account's forecast. Rules 1–4 are
untouched: the profile is read with the token already in use, nothing about the token is
stored, and session files are only read.

## Status

Accepted, 2026-12-04, the maintainer's own work, no issue. Amended 2026-12-06 for Claude
accounts, the maintainer's own work, no issue. Amended 2026-12-07 for the Codex weekly history
exception, the maintainer's own work, no issue. Amended 2026-12-16 for the plan check's early
look, the maintainer's own work, no issue.
