---
summary: How Kvotar reads Codex quota — finding and starting the local `codex app-server`, the `wham/usage` web fallback, what is sent with the token, which payload fields become a reading, the placeholder-reset rule and exactly when its drift clause applies, model allowances, how plan_type strings (Free, Go, Plus, Pro, Enterprise, Business) are read, and whose account a reading belongs to: the identity fields, the proof rule and the restarts of the app-server child.
read_when: Changing CodexAccountAdapter (normalize, isUnanchoredWindow, isUnanchoredCandidate, recordRawAnchor, anchorDriftTolerance, additionalLimits, the monthly supplement, applyUsageLimitedSignal), CodexRPCClient or CodexProcessTransportLive (launch arguments, initialize, restarts, timeouts), CodexWhamHTTPClient or CodexURLSessionFetcher (headers, status mapping, the weekly history request), CodexRPCResponses or CodexWhamResponses (decoding), the owner of a reading (readChild, webOwner, noteOwner, CodexSignInFile, the child's restart rules), CodexBinaryCandidates or DefaultCodexBinaryLocator, or any code that reads a Codex plan_type.
---

# Codex account

## Questions for owner

None.

## Decided

The maintainer ruled on these on 2026-10-04 (STEP_252). The code does not follow them yet, except
Decided 1's sentence on clearing the cached identity, which the account boundary does
([decision 0006](../decisions/0006-accounts.md)); each open part has a row in *Known gaps* below,
which a later agreed issue closes.

1. **The plan follows `account/read`.** Once `account/read` names a plan, the app-server's
   `rateLimits.planType` and the web `plan_type` only fill an empty one. The cached identity (plan
   and email) is cleared when the account changes. A `business` or `enterprise` plan label never
   hides credits that the data says exist. Reason: the earlier record already chose `account/read`
   as the plan shown; a source disagreement must not flip the badge, write `plan_changed` rows or
   hide data. Caveat: a long-running app-server can itself report an old plan until it restarts
   (see Rejected alternatives). Today the last source to answer wins within one account (identity is
   cleared when a reading belongs to another account, see [Whose reading it
   is](#whose-reading-it-is)), and the Codex credits section appears only for the exact plan
   `enterprise`.
2. **The monthly supplement also accepts `enterprise_cbp_usage_based` and
   `self_serve_business_usage_based`,** and a refusal of the supplement call is reported to polling
   (or the call is skipped while a hold is pending) before or in the same pull request. Reason: the
   badge already treats those strings as Enterprise and Business, and more accounts must not
   repeatedly call an endpoint that is refusing them. Today the gate accepts only `enterprise` and
   `business`, and a refused supplement call is swallowed.

## About this page

This page specifies how Kvotar reads Codex quota. It replaces the private Baseline §8.1 (the app-server as primary
source), §8.2 (the web fallback), the parts of §8.3 (Codex Enterprise behaviour and the
not-started rule) that [quota readings](quota-readings.md) did not take, §8.6 (binary discovery)
and §8.7 (the app-server process lifecycle), and the data parts of the private UI Spec Part 2 §0
(Codex context, the null-window state and plan_type handling). Change this page in the same commit
as the code it describes.

What this page does **not** own:

| Topic | Page |
|---|---|
| What a reading, a window, a null, not-started or expired window, a reset and freshness mean; rule W | [quota-readings.md](quota-readings.md) |
| States, over quota, spend control as a state, the low-allowance shape | [state.md](state.md) |
| Percent left, the source tag, plan badge wording, every user string | [display-semantics.md](display-semantics.md) |
| Cadence, the 429 ladder, holds, `Retry-After`, the refusal record | [polling.md](polling.md) |
| Finding and reading `~/.codex/auth.json` (passive read, never written, never refreshed) | [credentials](credentials.md); [credentials and privacy](../credentials-and-privacy.md) and [decision 0001](../decisions/0001-never-refresh-a-token.md) |
| Credits and the monthly limit as a product | [Credits and monthly limits](credits-and-monthly-limits.md) |
| Codex session logs and its local databases as a source | [Local usage](local-usage.md) |
| How readings, plan changes and the email are stored; the account tables | [storage](storage.md) |
| What an account is, why a digest, the old rows | [decision 0006](../decisions/0006-accounts.md) |
| What a switch does to the forecast, notifications, History and local activity | [forecast](forecast.md), [notifications](notifications.md), [History](history.md), [local usage](local-usage.md) |

## Terms used here

| Term | Meaning on this page |
|---|---|
| **App-server** | The `codex app-server` child process Kvotar starts from the user's installed Codex and speaks newline-delimited JSON-RPC to over stdin and stdout. The primary transport |
| **Web fallback** | `GET https://chatgpt.com/backend-api/wham/usage`, called directly by Kvotar with the token from `~/.codex/auth.json` |
| **Transport** | Which of the two produced a reading (`QuotaSnapshot.source`: `.appServerRPC` or `.wham`) |
| **Placeholder reset** | A reset the provider computes as "now + width" on every request while no window has started |
| **Placeholder-shaped** | A window at 0 % used, with a known width, whose reset sits within 60 s of exactly one width from the time Kvotar asked (`isUnanchoredCandidate`) |
| **Raw anchor pair** | The previous poll's (time asked, reset reported) pair for one window, kept by the adapter before it drops a placeholder reset: one for the main primary (`lastRawAnchor`), one for the main secondary (`lastRawSecondaryAnchor`) |
| **Drift** | How much `reset − time asked` changed between the raw anchor pair and this poll |
| **Owner** | The account a reading belongs to: an `AccountKey`, the digest of a user id and a workspace id ([decision 0006](../decisions/0006-accounts.md)) |
| **Sign-in file state** | What `~/.codex/auth.json` looks like right now: absent, unreadable, malformed, or present with its workspace id (`tokens.account_id`), plus a SHA-256 fingerprint of its bytes held in memory only (`CodexSignInFile`) |

## Two transports, one reading

**Each poll asks the app-server first and uses the web endpoint only if that fails.** Any app-server failure (missing binary, failed start, timeout, crash, RPC error, decode failure), and replies that name no owner, fall through in the same poll. A conflict about the owner and a cancelled poll do not ([Whose reading it is](#whose-reading-it-is)). A poll takes its windows from one transport. (`CodexAccountAdapter.fetchQuotaSnapshotInner`; test
`CodexAccountAdapterTests.testRPCFailureFallsThroughToWham`) Reason: the app-server is local and needs no token from Kvotar; the web endpoint keeps numbers flowing when it breaks. Refusals are [polling.md](polling.md)'s.

**One exception: the monthly supplement.** If the app-server answers with both windows null, no
monthly limit, and a plan of exactly `enterprise` or `business` (case-insensitive), Kvotar also
calls the web endpoint and takes its monthly limit, spend-control flag, banked resets, credits
balance, rate-limit headers and (if the app-server had none) model allowances. Windows and plan
stay the app-server's; the reading's source becomes `.wham`. If the web call fails for any reason,
a 429 included, or carries no monthly limit, the app-server reading stands and the failure is only
logged. The supplement is a second request, so it is merged only when its reply's own ids give the
reading's owner; otherwise it is discarded and the app-server reading stands. If the sign-in file
changed while it ran, or the poll was cancelled, the whole poll fails: the reading may be of an
account no longer signed in. (Tests `CodexAccountAdapterOwnerTests.testSupplementFromAnotherAccountIsDiscarded`,
`testSignInChangeDuringSupplementFailsThePoll`, `testUnavailableSupplementUnderUnchangedSignInKeepsReading`) (`supplementMonthlyLimitIfNeeded`, `isPeriodQuotaPlan`, `mergeWhamSupplement`; test
`testRPCNullWindowSupplementsMonthlyLimitFromWham`) Reason: such accounts got window-less app-server replies without the monthly limit the web endpoint carried, which erased the monthly layout. See Decided 2.

**One poll has an 18 s budget** across both legs, a restart of the child and its one retry included. Past it both legs are cancelled and the poll fails as an ordinary failure (health unknown). Inside it: app-server
start plus `initialize` 8 s, each app-server call 2 s, and the web request's 10 s idle timeout.
(`overallBudget`, `CodexRPCClient.init` defaults, `CodexURLSessionFetcher.init`; test
`testOverallBudgetBoundsSlowRPCPlusWham`)

**Health:** healthy after any success; a web failure maps to: 401 or 403 → re-auth
required; `auth.json` missing, or a valid file with no `tokens` object ([credentials](credentials.md)) → setup required;
`auth.json` unreadable or malformed → unknown; 429 → rate-limited with the wait; anything else → unknown.
A reading whose owner is not established (`AccountAdapterError.ownerNotEstablished`) → unknown,
an ordinary failed poll. A web failure that came while the sign-in file changed, or one that
only had to prove an owner a working child did not name, is "owner not established", never
re-auth or setup required: it says nothing about the current sign-in. App-server failures never set health on their own. Codex has no credential-expiry gate and no
retry after a 401 or 403. (`CodexAccountAdapter.health(for:)`, `CodexWhamHTTPClient.checkStatus`)

## Finding and starting the app-server

**Discovery, first executable wins** (duplicates dropped, order kept):

1. Inside the app bundle that LaunchServices resolves for the bundle id `com.openai.codex`:
   `Contents/Resources/codex-cli/bin/codex`, then `Contents/Resources/codex`, then
   `Contents/MacOS/codex`.
2. `/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex`, then
   `/Applications/ChatGPT.app/Contents/Resources/codex` (an install not yet updated).
3. `/Applications/Codex.app/Contents/Resources/codex` (an older install).
4. `~/.local/bin/codex`, then `~/.codex/packages/standalone/current/bin/codex` (the standalone
   installer).
5. `/opt/homebrew/bin/codex`, then `/usr/local/bin/codex`.
6. `which codex`, run only when nothing above matched.

(`Packages/KvotarCore/Sources/KvotarCore/Adapters/CodexBinaryCandidates.swift`;
`DefaultCodexBinaryLocator.locate`; the bundle lookup is injected by `App/AppDelegate.swift`; tests
`CodexBinaryDiscoveryTests`) Reasons: the binary's path has moved more than once but the bundle id has not, and packages may not import LaunchServices, so the App target resolves it. The current app keeps the program in a `codex-cli` folder whose `bin/codex` is the declared entry point; the older in-bundle paths stay for installs that have not updated. The standalone paths are literal because a Finder-launched app's `PATH` contains none of them, which also makes `which` weak. `Contents/Frameworks` holds Electron helpers and is not searched. The diagnostics version line uses the same literal list, without the bundle lookup.

**A lookup result is cached for 300 s**, a miss included, and dropped whenever a start fails, so a
Codex update that moves the binary recovers without a relaunch. A miss is logged once per episode, with every path tried. (`CodexRPCClient.resolveBinary`; tests
`testClientCachesDiscoveryAcrossPolls`, `testMissingBinaryIsResolvedOncePerCooldown`) Reason: a lookup per poll spawned a process every two minutes and flooded the log.

**Launch arguments: `-s read-only -a never app-server`.** The sandbox is read-only and the child
never asks for approval. (`CodexProcessTransportLive.launchArguments`; test
`testLaunchArgumentsArePinned`) Reason: Kvotar only reads account data, so read-only cannot be escalated. Codex stopped accepting `-a untrusted` (every start then looked like a timeout); `never` works on old and new versions. The environment is inherited; stdin, stdout and stderr are pipes, and stderr is drained so it cannot stall the child.

**Handshake and poll.** On first use (the first poll, not at launch) Kvotar starts the child and
sends `initialize` with `clientInfo` `{"name": "Kvotar", "version": …}`. Each poll then sends `account/read`, then `account/rateLimits/read`, with empty params. Nothing else is sent. Today the version string is the literal `pre-alpha` (Known gaps).
(`CodexRPCClient.ensureStarted`, `poll`; test
`NoRefreshNetworkSeamTests.testAFullCycleSpeaksOnlyTheQuotaMethodsAndNeverSendsARefreshToken`)

**Persistent process.** The child stays up between polls. A line with an integer `id` resolves the
waiting call (an unknown id is dropped); a line with a `method` and no integer `id` is a
notification, logged at DEBUG and dropped; anything else is dropped. A child that exits fails every
call waiting on it; the exit of a child that has already been replaced fails nothing, and its exit or late output never reaches the new child's pipes or buffer (`CodexProcessTransportLive`; tests `CodexProcessTransportLiveTests`). The child is also restarted on purpose by the rules in [Whose reading it is](#whose-reading-it-is) (`CodexRPCClient.restart`). The next poll restarts the child and sends `initialize` again. After three start
failures in a row the client reports unavailable (so the poll goes to the web endpoint) until 300 s
after the last failure; then the count starts again, allowing up to three more tries. The child is
terminated when the app quits. A start failure logs one line of the child's stderr (the first non-empty line of its last 2 KB, at most 300 characters). (`handleLine`, `handleTransportClosed`, `restartCooldown`, `PollCoordinator.stop`; tests `CodexRPCClientTests`) Reason: one long-lived child is cheaper than a start per poll; correctness rests on the two reads, never on notifications.

**On the app-server path Kvotar sends no token;** the child uses its own sign-in ([credentials and privacy](../credentials-and-privacy.md#launching-codex)).

## The web fallback

**The request:** `GET https://chatgpt.com/backend-api/wham/usage` with
`Authorization: Bearer <access token>`, `ChatGPT-Account-Id: <account id>` when `auth.json` has
one, and `User-Agent: Kvotar/<version>`. No body and no other header set by Kvotar; an ephemeral
session with no response cache and no cookies, so nothing is kept on disk and nothing of one
account reaches the next (test `CodexWhamHTTPClientTests.testOneURLSessionAcrossSwitchReturnsNoCachedReply`). The token is read fresh from `auth.json` on every call. (`CodexWhamHTTPClient.fetchUsage`,
`CodexURLSessionFetcher`; tests `NoRefreshNetworkSeamTests`,
`CodexWhamHTTPClientTests.testMissingCredentialIsSetupRequired`)

**Status handling:** 2xx decodes; 401 and 403 are re-auth required; 429 is rate-limited with
`Retry-After` (a missing header becomes 120 today, which [polling.md](polling.md) rules on); any
other status is an HTTP error. A 429 also builds the refusal record, with credential headers
dropped and the token redacted from the body (`checkStatus`, `forensicHeaders`, `redactedBody`;
tests `testPoll429UsesRetryAfter`, `testExpiredToken401`).

**`X-RateLimit-Limit`, `-Remaining` and `-Reset`** are read from the web response when present,
carried on the reading and stored with the poll. Absent headers are fine. (`parseRateLimitHeaders`; test
`testRateLimitHeadersCaptured`)

## The weekly history request

One more web request, for the usage breakdown's finished weeks only
([usage breakdown](usage-breakdown.md#codexs-weekly-history), which owns when it is asked, what
is saved and what is shown): `GET https://chatgpt.com/backend-api/wham/usage/plan_limit_history?days=7`
with `Authorization: Bearer <access token>`, `ChatGPT-Account-Id: <workspace>` and
`User-Agent: Kvotar/<version>`. No body, no cookie, nothing cached, and **no redirect is
followed**: a 3xx reply is a failure. It has its own fetcher, which the diagnostics capture
wrapper never wraps. (`CodexWhamHTTPClient.fetchPlanLimitHistory(binding:)`, `historyURL`,
`CodexURLSessionFetcher.noRedirects()`, `CodexAdapterComposition.webClient`; tests
`CodexHistoryRequestTests.testAnEligibleHistoryRequestIsOneGetToOneAddress`,
`testARedirectIsNotFollowedAndCountsAsAFailure`, `testAHistoryReplyIsNeverCaptured`)

- **It is built from the binding alone.** The adapter keeps, in memory only, the proof of its
  last accepted reading (`CodexHistoryBinding`): the account key, the workspace the sign-in
  file named, the fingerprint of that file and a serial. It is set only by an identified
  reading of a file that names a workspace: on the app-server path from the file that passed
  the owner checks, on the web path only when the fingerprint of the read that supplied the
  request's bearer (`CodexWhamResult.sentFingerprint`) equals the adapter's reads before and
  after the call. It is cleared when a poll starts. (`CodexAccountAdapter`; tests
  `testTheWebReadingIsBoundToTheTokenItSent`, `testNoWorkspaceInTheFileGivesNoBinding`,
  `testANewPollClearsTheBinding`)
- **One read of the sign-in file supplies the token.** Its fingerprint and workspace must be the
  binding's, or nothing is sent; the same read records the file's identity
  (`CodexSignInIdentity`: the file's device, inode, size, modification and change time by
  `fstat` of the descriptor its bytes came from, which `lstat` of the path must match, and the
  Codex home folder's device and inode; never its timestamps). A sign-in path or Codex home
  that is a link has no identity, so the reading gets no binding and no request is made. After the reply the file is read again: a changed
  fingerprint discards it. The identity is compared again inside the store's accepting write
  (`CodexHistoryFetch.stillValid`). (`CodexAuthFileReader.signInRead()`, `identityNow()`; tests
  `testASecondSignInInTheSameWorkspaceGetsNoRequest`,
  `testAFileChangedDuringTheRequestSavesNothing`,
  `testASwitchThereAndBackFailsTheIdentityCheck`, `testASignOutFailsTheIdentityCheck`)
- **Status:** 2xx decodes; 401 and 403 are a refusal; 404 is "no report"; 429 keeps
  `Retry-After` as sent, an absent header staying absent; a 3xx, a 5xx, any other status, a
  timeout and a body that is not a JSON object are failures with a fixed category. The log line
  holds the status, the category and counts, never an id, a figure or a member name.
  (`historyOutcome`; test `testStatusesMapToOutcomes`)
- **The decode is lenient.** Every field is optional and each period decodes on its own; a
  period with no usable id is dropped. The id is `id`, else `period_id`; times are ISO-8601 with
  or without a fraction, or unix seconds. Only the total and the `surface` group are read.
  (`CodexPlanLimitHistory`; tests `testTheDecodeIsLenientAndReadsOnlyTheSurfaceGroup`,
  `testEveryFieldAbsentInTurn`)
- **The coordinator sees a serial, never the token, the workspace or the fingerprint**
  (`CodexHistoryReading`: `historyBindingSerial(for:)`, `fetchWeeklyHistory(serial:)`, and
  `signInChanges()`, how many times this process saw the sign-in file change between polls).

## From payload to reading

| Reading field | App-server (`account/rateLimits/read`, camelCase) | Web fallback (snake_case) |
|---|---|---|
| Primary used % | `rateLimits.primary.usedPercent` | `rate_limit.primary_window.used_percent` |
| Primary reset | `primary.resetsAt` (unix s), unless placeholder | `primary_window.reset_at` (unix s), unless placeholder |
| Primary width | `primary.windowDurationMins` × 60 | `primary_window.limit_window_seconds` |
| Secondary used %, reset, width | `secondary.…`, same keys and units; reset unless placeholder | `secondary_window.…`, same keys and units; reset unless placeholder |
| Over quota (`rateLimitReached`) | `rateLimitReachedType` is non-null; `nil` when both windows are null | `rate_limit.limit_reached` (missing = false); `nil` when `rate_limit` is null |
| Spend control reached | `rateLimits.spendControlReached` | `spend_control.reached` |
| Monthly limit | `rateLimits.individualLimit` | `spend_control.individual_limit` |
| Credits balance | `rateLimits.credits.balance` | `credits.balance` |
| Banked resets (the count on the reading) | not mapped (`nil`), so `poll_snapshots` and the hourly summary are as before | `rate_limit_reset_credits.available_count` |
| Saved resets (the record of runs only) | `rateLimitResetCredits.availableCount`, and from `credits[]` only each entry's `status` and `expiresAt`; complete when exactly that many `available` entries were listed, each with a readable expiry or an explicit `null`. Never an id, title or description | the same count, never complete. A supplemented reading takes the app-server's value whole when it sent a count ([stops and plan check](stops-and-plan-check.md#what-a-run-holds)) |
| Model allowances | `rateLimitsByLimitId`, minus the main limit | `additional_rate_limits[]` |
| Email, plan | `account/read` `account.email`, `account.planType` (else `rateLimits.planType`) | `email`, `plan_type` |
| Owner: user id | `account/read` `userId` | `user_id` |
| Owner: workspace id | `account/read` `workspaceRouting.chatgptAccountId`, and `account/rateLimits/read` `accountId` | `account_id` |
| Extra usage | always `.disabled` | always `.disabled` |

(`CodexAccountAdapter.normalize(account:rateLimits:now:)`, `normalize(wham:headers:now:)`)

- **Widths are normalized to seconds** at the adapter, so both transports reach the same verdict. (Tests `testRPCSecondaryWindowWidthIsNormalizedToSeconds`, `testWhamSecondaryWindowWidthIsCarried`)
- **`resetsInSeconds` and `reset_after_seconds` are never read;** the absolute reset is used.
- **A null window stays null.** Both windows null, or `rate_limit: null`, is the healthy idle shape seen on Enterprise; not an error, not over quota
  ([quota readings](quota-readings.md#null-not-started-and-expired-windows)). (Tests
  `testHealthyNullWindowViaRPC`, `testHealthyNullWindowViaWham`)
- **Email and plan are cached** in the adapter and kept when a later poll omits them. A value from any source overwrites it (ruled otherwise: Decided 1). Both are cleared, with the raw anchor pair, when a reading belongs to another owner than the last accepted one, before it is normalized (`noteOwner`; test `testIdentityAndRawAnchorClearedAtSwitch`).
- **The identity fields decode leniently** and are never stored, logged or passed on: the adapter turns them into an owner at once. Logs write
  the email as `<redacted>`. (`mergeIdentity`, `logPoll`)
- **The provider's block flag and the goal database are kept as signals** beside
  `rateLimitReached`, for the record of runs: `provider` when the web `limit_reached` or the
  app-server's `rateLimitReachedType` set the flag, `goalDatabase` when the goal database did. They
  expire with the flag when its window passes. (`ReadingProvenance.reachedSignals`)
- **The credit balance is kept as sent, for the record only:** a finite number, or text that is one
  (`"0"`, `"12.5"`), as `CodexCredits.recordedBalance`. Nothing shown changes: the credit row and the
  low-allowance shape still read `balance`, a number only. A merged web reply's balance wins where it
  has one. (Test `testTheBalanceIsRecordedAsSentOnBothTransports`)
- **The monthly limit** keeps the provider's string amounts and remaining percent; an unparseable
  amount yields no monthly limit at all. (`monthlyLimit(from:)`; test `testMonthlyLimitUnparseableNumericsNormalizeToNil`)

**Only what the app acts on may fail a poll.** Strict: the windows and their three numbers (used %,
width, reset), the web `rate_limit` object and its `limit_reached`, the app-server's `rateLimits`
object, and `account/read`'s `account` object with its `type`, `email` and `planType` (a wrong type there fails the app-server poll, which falls through to the web). Every other field degrades to `nil` on an unexpected shape and the poll still lands.
`rate_limit_reached_type` / `rateLimitReachedType` is read as a string or as an object (its `type`)
on both transports. (tests `testUnexpectedShapesDegradeTheFieldNotThePoll`, `testWindowNumbersRemainStrict`, `testReachedTypeAcceptsStringObjectAndNull`) Reason: twice a secondary field changed shape and discarded every poll, once at the minute the user ran out. A wrong number is worse than none, so the numbers stay strict.

**A third over-quota signal: Codex's own goal database.** If `~/.codex/goals_1.sqlite` has a
`thread_goals` row with status `usage_limited`, the over-quota flag is set to true on either
transport, even on a null-window reading. The database is shared by every account that used this
Codex home, so for an identified account a row counts only when its thread
(`threads.id` → `rollout_path`) points to a session file tagged with that account; every row is
resolved, and a missing, untagged or unreadable file is skipped. A reading of the "account not
identified" mode keeps the plain "any row" rule. It only ever turns the flag on; a missing file or table
reads as no signal. How the file is opened is [local usage](local-usage.md)'s.
(`applyUsageLimitedSignal`, `CodexSQLiteMetadataReader.hasUsageLimitedGoal`,
`usageLimitedRolloutPaths`; tests `testUsageLimitedGoalOverridesRateLimitReached`,
`CodexAccountAdapterOwnerTests.testGoalSignalFromAnotherAccountIgnored`,
`testSecondGoalRowOfLiveAccountIsFoundAfterAnotherAccounts`)

**The app-server's blocked shape has never been captured.** Reading a non-null `rateLimitReachedType` as over quota is a working assumption; the web blocked shape was captured and matches.

## Whose reading it is

**A reading is returned only with a proven owner** ([decision 0006](../decisions/0006-accounts.md)).
Every Codex snapshot carries `accountKey`; a reading whose owner cannot be established is never
returned, the poll fails with `ownerNotEstablished` instead, and nothing of it is stored or
compared ([quota readings](quota-readings.md#a-reading-has-an-owner)). Reason: a switch in the
Codex desktop app left Kvotar reading the old account, and both accounts' readings in one history.

**The app-server reading is accepted under the ids the child itself reports** when all of these
hold (`CodexAccountAdapter.readChild`):

1. `account/read` names a user id and a workspace id, and `account/rateLimits/read` names a
   workspace id (blank counts as missing), so both replies always name a workspace;
2. those two workspace ids are the same, and so is the sign-in file's when the file names one (a
   file with no `tokens.account_id` is not compared).

The owner is then `AccountKey.identified(tool: .codex, userId:, workspaceId:)`. Reason: in the live
checks a child that started before a switch answered for its old account 30 times out of 30, and
the workspace id was the same in both calls of every reading. This rests on behaviour seen in
Codex 0.173.0 and 0.174.0, not on a promise. (Tests `testChildReadingAcceptedWhenBothCallsAgree`,
`testCallsNamingTwoWorkspacesAreNotAccepted`, `testConflictWithAMissingIdIsStillAConflict`,
`testBlankIdsAreNotAnOwner`)

**Missing ids are not a conflict.** Replies that name no owner (for example without
`workspaceRouting`, which is experimental upstream) take the web path, whose reply names its own
owner. No restart. (Tests `testMissingIdsAreNotAccepted`, `testMissingWorkspaceRoutingIsNotAConflict`)

**The restart rules**, checked around every poll against the sign-in file read at its start:

1. **The file changed** since the child started (its fingerprint differs): restart the child
   before the calls, once per fingerprint. This covers a switch, a sign-out and sign-in, and token
   rotation. A hash of the bytes, because a replacement can keep the size and the modification
   time.
2. **The child's workspace differs from the file's**, or **the two calls name different
   workspaces**: the child is out of date. Nothing from the reading is kept; the child is
   restarted and asked once more, inside the poll's 18 s budget. A conflict that persists, or a
   restart that fails, fails the poll.
3. **The file changed while the calls ran**: the result is dropped and the poll fails; the next
   poll starts with rule 1. The same when a call failed and the file changed meanwhile: the web
   path, which would start from the new sign-in, is not taken in that poll.
4. As before: a child that exited or a start that failed.

A conflict or a dropped result never falls through to the web path; neither does a cancelled poll.
After three polls in a row with a persisting conflict the child is no longer restarted for it,
and each poll fails until the file changes or a poll's replies agree again; either resets the
count (`maxMismatchPolls`). The three-start lockout of 300 s
stays. Each restart is logged without ids. (Tests `testFileChangeRestartsChildOnce`,
`testTokenRotationOnSameAccountKeepsKey`, `testChildWorkspaceDifferentFromFileRestartsAndStoresNothing`,
`testStaleFileForOneAccountWhileAnotherIsActive`, `testFileChangedDuringPollDropsTheResult`,
`testFileChangedWhileTheCallFailsMakesNoWebCall`,
`testRetryRunsOnlyInsideTheSharedDeadline`, `testPersistentMismatchStopsRestarting`,
`testOwnerConflictAndCancelledPollDoNotUseWebPath`, `testFailedRestartAfterConflictDoesNotUseWebPath`,
`CodexRPCClientTests.testRestartReplacesChildAndFailsNoNewCall`) Reasons: a fresh child followed
every switch, the first one second after the file changed, so restarting only the child is enough.
Restarting on every file change does not depend on how Codex rewrites the file when one login
replaces another, which is untested; rotation costs one restart of about a second. It also ends
the old behaviour where, after a sign-out and sign-in, Kvotar stayed on the web fallback until it
was relaunched, because the old child never recovers its sign-in (test
`testSignOutThenSignInReturnsToTheChild`).

**The web reply names its own owner.** It must carry `user_id` and `account_id`, and when the
request was sent with a workspace id, `account_id` must equal it; otherwise the owner is not
established. The sign-in file is read again when the call ends, also when it fails: a reply from a
request sent under the previous sign-in never reaches the current account, and a failure from one
never marks it signed out. Such a failure becomes an unproven poll (`ownerNotEstablished`), which
sets health to unknown. (`webOwner`, `fetchViaWham`; tests
`testWebReplyGivesKeyAndMustMatchSentWorkspace`, `testLateFailureFromPreviousSignInDoesNotTouchLiveAccount`,
`testWebFailureAfterAnOwnerlessChildIsAnUnprovenPoll`)

**The "account not identified" mode.** No sign-in file at all (Codex keeps its sign-in somewhere
Kvotar does not read) and a child that answers: the reading is accepted under the fixed key
`AccountKey.unidentified`. Codex then works as one history, with no switch detection, kept apart
from every named account and never merged into one. History captions it `Account not identified`
([History](history.md)). An unreadable or malformed file never selects this mode: the poll fails,
because without the file the child's workspace cannot be checked. A sign-out is not mistaken for
it either: during the gap the child does not answer. (Tests
`testNoSignInFileWithWorkingChildIsUnidentified`, `testMalformedOrUnreadableFileIsNotUnidentified`)

**The app-server's `account/updated` message is not a switch signal.** A child does not see a
switch it started before, so it cannot report one. The message stays ignored, logged at DEBUG.

What a switch then does is the coordinator's: [storage](storage.md#accounts), and the pages that
keep per-account state. The identity fields and the fingerprint never leave the adapter; the owner
key is the only thing passed on.

## Model allowances

**App-server:** every entry of `rateLimitsByLimitId` whose key and `limitId` differ from the main
`rateLimits.limitId`, sorted by key. **Web:** every `additional_rate_limits[]` entry in the
provider's order, windows from its nested `rate_limit` (flat pre-capture fields are a lenient
fallback). The id is the entry's `limitId` (else its key) on the app-server, and `metered_feature`
(else `limit_id`) on the web; the two are the same string, so an allowance keeps its identity
across a transport switch. Each window keeps its own used %, reset and width; a missing field
stays missing. (`additionalLimits`; tests `testRPCAndWhamAgreeOnSparkIdentityAndWindows`, `testRPCMissingModelWindowFieldsStayUnknown`, `testWhamOddModelEntryDegradesWithoutFailingThePoll`)

**Both windows of a model allowance get the two-clause placeholder test only** (below): 0 % used
and a reset one width out drops the reset and keeps the 0 %. No drift clause, because no reset
detection, notification or forecast reads a model window; the worst case is "not started" for one
poll at a real start. (`modelWindow`; test `testRPCSparkFiveHourAnchorSurvivesWhenNotPlaceholderShaped`)

## The placeholder reset

**The provider never says "not started".** While a Codex window is at 0 % used and has not begun,
both transports answer with `reset = time of request + window width`, recomputed on every request.
Taken at face value, every "did the reset move?" check fires: it once produced a reset notification and an invented window-reset row on almost every poll. A window begins with the user's first request, never with a quota read.

**The rule, applied to the main primary and the main secondary window on both transports.** The
adapter drops a window's reset, and keeps its used percent and width, when all of these hold
(`CodexAccountAdapter.classifyWindow`):

1. Used percent is exactly 0, the width is known, and a reset is present.
2. **The reset could be a placeholder computed during this request.** Kvotar does not know the
   instant the provider computed it: somewhere between sending the request and reading the reply,
   on a clock that can be off. So the test is an interval: reset − width falls between 60 s
   (`QuotaSnapshot.resetJitterTolerance`) before the request was sent and 60 s after the reply was
   read (`isPlaceholderShaped`). With an instant reply this is the old "within 60 s of one width
   after the time asked". A single instant, first the reply time and then the send time, let a
   slow reply on a skewed clock (55 s behind or ahead, an 8 s reply) push a placeholder out of the
   band and keep its date.
3. **When the previous poll was placeholder-shaped, with the same width:** drift is at most 5 s
   (`anchorDriftTolerance`) plus the longer reply time of the two polls. Drift = (previous reset −
   previous time sent) − (this reset − this time sent). A drift a slow reply can explain is no
   evidence of a start. No extra request is made.

Clause 2's one result decides both the verdict and whether the reading is kept as the next poll's
predecessor.

The result is the [not-started shape](quota-readings.md#not-started). On the main secondary (the
weekly on Plus, Pro and Business) it is the same shape, read as `secondaryWindowIsUnanchored`: the
popover's weekly row says *not started*, with no date and no pace, and no weekly record, weekly
pace or weekly history request is made from it. Each window has **its own raw anchor pair**, because
the two start at different times and one shared pair would clear the other window's evidence.
Rule W is ruled to apply to Codex and does not yet: see
[quota readings, Decided 1](quota-readings.md#decided).

**When the drift clause applies — exactly.** Each window's raw anchor pair is recorded after every
normalized poll, from the payload as received, but **only if that window's reading was
placeholder-shaped** (clauses 1 and 2); otherwise it is cleared. One step classifies a window and
updates its pair together (`classifyWindow`), so a verdict and the evidence it leaves cannot come
from different windows or transports. So the two-clause test alone decides:

- on the first poll after launch (the pair is never stored across relaunches);
- after any poll that was not placeholder-shaped: a live window with a fixed reset, a poll above
  0 %, a null window, or a window without a width;
- when the width changed since the pair was recorded (a 14-day placeholder followed by a seven-day
  one is a first observation of the new width, not 7 days of drift).

A poll that fails before normalization does not touch either pair; each pair serves both transports, so a switch between
them keeps it; the monthly supplement does not touch them; a reading of another account clears both
(`noteOwner`). (Tests `testWidthChangeIsNoPredecessor`, `testDelayedReplyOfTwoPlaceholdersStaysUnanchored`, `testSkewedClockAndSlowReplyMatrixStaysUnanchored`, `testGenuineStartKeepsItsDateWithAFastOrSlowReply`, `testFirstPollWithoutAPredecessorFallsBackToTwoClauses`, `testRealAnchorSurvivesTheWindowStart`, `testAnchorDriftToleranceBoundary`, `testUnanchoredToleranceBoundary`; for the secondary `CodexSecondaryPlaceholderTests`, `testSecondaryRawAnchorOfPreviousAccountIsNotCompared`, `CodexSecondaryPlaceholderStoreTests`)

Reasons:

- **Why drift, not value.** A genuine start also looks like 0 % with a reset one width out, because the first turn's usage has not registered. But a placeholder's `reset − time asked` stays constant across polls, while a real reset's shrinks with the clock. It holds across a long sleep as well as one poll gap (test `testWithdrawnWindowStaysUnanchoredAcrossAnEightyNineMinuteGap`). A required extra clause can only make the rule fire less, so it cannot bring back the storm.
- **Why only a placeholder-shaped predecessor.** Drift only means something if the previous reading could have been a placeholder. Against a withdrawn live window, "drift" is hours, so the withdrawal would read as a new window and a false reset would be recorded. With the pair cleared, the withdrawal poll reads as not started, which the engine's withdrawn-window branch needs
  ([quota readings, Resets](quota-readings.md#resets); test
  `testLiveWindowThenWithdrawalReadsAnchoredThenUnanchored`).
- **The cost, accepted.** On the first poll or after a non-candidate poll, a genuine start that
  began less than 60 s before the poll reads as not started for one poll; after a placeholder
  poll, so does one whose drift is at most 5 s plus the reply time. Recognition resumes at the next
  informative reading. The adapter keeps one pair of state per window.
- **Why drift on the secondary too, not two clauses as on model windows.** The weekly's reset feeds
  the weekly record, the weekly pace and the usage-breakdown week, so a genuine start hidden for a
  poll costs what it costs on the primary; the drift clause tells a 20 s-old start from the
  placeholder whenever a placeholder poll came before it. The cost is one more in-memory pair.
- **Why at the adapter.** Reset detection and notifications read the raw reading, so only the
  adapter covers them, the forecast, the display and storage at once (test
  `testUnanchoredPollSequenceFiresNoResetNotifications`).

The rule reads neither plan nor tool; Claude's not-started shape comes from its own payload ([claude account](claude-account.md)).

**Past readings use the same two-clause test, measured from the line's own time.** The one-time
import of the limits on Codex's session-log lines
([stops and plan check](stops-and-plan-check.md#how-an-import-runs)) has no request: it calls
`isPlaceholderShaped` with the line's time as both the time sent and the time read. A window that
matches keeps its used percent and width and drops its reset. There is no drift clause, because
there is no previous poll. (Test `CodexPastLimitsTests.testPlaceholderUsesTheLinesOwnTime`)

## Plan types

**The plan is a raw string, never an enum,** stored and passed on as received
([PATTERNS.md](../../PATTERNS.md#naming-conventions-baseline-4)). New values appear without notice.
Sources: app-server `account/read` `account.planType`, else `rateLimits.planType`; web `plan_type`.

**Each reply's plan is also kept as read,** for the record of runs
([stops and plan check](stops-and-plan-check.md#the-plan-on-record)): one plan reading per reply that
named a plan, with its source (`codex_account`, `codex_rate_limits`, `codex_web`) and the time that
reply came back. The two app-server replies are sequential, so each keeps its own time
(`CodexRPCReceipt`). When `account/read` and `rateLimits.planType` name different plans, both are kept; the plan
shown still follows `account/read`. A plan taken from the adapter's cache is no reading. The monthly
supplement's web plan is kept once its owner is proven, also when the reply has no usable monthly
limit and nothing else of it is merged. (`ReadingProvenance`; tests `CodexReadingProvenanceTests`)

**No window rule reads the plan.** Windows come only from what the payload reports
([quota readings](quota-readings.md#limits-and-windows)). Reason: window sizes depend on the plan,
are not documented for all of them, and vary even within one plan: the tests and fixtures hold Go
with one 30-day window, Plus both with one 7-day window and with a five-hour plus a weekly window,
and `prolite` with one 7-day window plus a Spark model allowance.

Code that reads the plan:

| Reader | Effect | Owner |
|---|---|---|
| Monthly supplement gate (`enterprise`, `business`, case-insensitive) | Whether a window-less app-server reply also asks the web endpoint | This page (Decided 2) |
| `QuotaSnapshot.isLowAllowanceShape` | Rate-derived states off | [state.md](state.md) |
| `DisplayFormatter.planDisplayName` | The plan badge; Codex `team` reads `Business` (Claude's `team` stays `Team`); the stored value stays `team` | [account summary](account-summary.md#plan-badge-and-email) |
| `DisplayFormatter.planChangeName` | History's `Changes` row and plan counts: the raw value, except Codex `team`, which reads `Business` | [History](history.md#the-limits-table) |
| `DisplayFormatter.codexCreditsSpend` | The Codex credits and spend section (Enterprise only) | [Credits and monthly limits](credits-and-monthly-limits.md) |
| `DisplayFormatter.isOrganizationPlan` | "Organization pays" wording on the value note | [Estimated value](estimated-value.md) |
| `DiscontinuityDetector` (`plan_changed`, damped by `PlanChangeStability`) | Records a plan change; suppresses `early_reset` in that comparison | [quota-readings.md](quota-readings.md#resets), [storage](storage.md) |

`LimitsDatabaseAdapter` is keyed by plan too, but nothing in the app calls it at runtime today.

## Rejected alternatives

- **Restarting the app-server when the plan changes.** Replaced by the restart when the sign-in
  file changes ([decision 0006](../decisions/0006-accounts.md)): a plan change inside one account
  needs no restart, and a switch is seen in the file, not in the plan.
- **Proving every reading's owner with a web call, or taking the numbers from the web reply on
  every poll.** The child's own ids, checked against the sign-in file, settle the owner with no
  extra request.
- **Persisting the raw anchor pair across relaunches** to close the first-poll gap. The cost it
  removes is one poll.
- **A threshold on the reset's value.** Every such guard ended up comparing against the poll cadence; replaced by the drift test.

- **Reacting to app-server notifications.** None useful was ever seen; `account/updated` was checked
  in the live checks and a child that predates a switch never reports it.
- **The undocumented `account/usage/read` method.** Not called; per the record its token totals differ from Kvotar's.

## Known gaps

| Gap | Today | Proposed |
|---|---|---|
| `initialize` sends a fixed version | `CodexRPCClient` defaults `appVersion` to `pre-alpha`; `App/AppDelegate.swift` never passes the real one | Pass the bundle's short version, with a test on the sent line |
| A refused supplement call is invisible to polling | `supplementMonthlyLimitIfNeeded` swallows every error, a 429 included: no ladder rung, no hold, no refusal record, so a qualifying idle account keeps calling while refused | Decided 2: pass a supplement 429 to the coordinator as a refusal, or skip the supplement while a hold is pending; with a test. Lands before or with the gate change |
| Plan can flip between sources | `mergeIdentity` lets any source overwrite the cached plan | Decided 1: keep `account/read`'s plan once seen; other sources only fill an empty one; with a test |
| A plan label can hide credits | `DisplayFormatter.codexCreditsSpend` returns nothing unless the plan is exactly `enterprise`, so a `business` (or variant) account with credits data shows no credits section | Decided 1: decide the section from the data, not the plan string; with a test |
| Monthly supplement is gated on two plan strings | `isPeriodQuotaPlan` misses `enterprise_cbp_usage_based` and `self_serve_business_usage_based` | Decided 2: add both strings, with a test; after or with the refusal fix |
| Credits balance sent as a string reads as missing | `CodexCredits` decodes `balance` only as a number; captured fixtures send `"0"`, which becomes `nil` on the credit row. The record of runs keeps it (`recordedBalance`) | Show a numeric string too; settle its meaning on the credits page |
| The `usage_limited` signal has no time bound | Any such row, however old, sets over quota on every poll; whether Codex clears it is unverified | Check; if it can linger, bound it, for example to goals updated inside the current window |
| The drift clause's real boundary on both windows | After a placeholder poll a genuine start with at most 5 s of drift (plus the reply time) still reads as not started; on the first poll or after a non-candidate poll the 60 s two-clause fallback applies. Recognition resumes at the next informative reading | Accepted (see *The cost, accepted*) |
| App-server timing starts before the quota call | The app-server path takes its request time on entry to `rpc.poll()`, which includes a child start and the account lookup before the quota call; that span counts as reply time, so it widens both the clause 2 interval and the drift allowance and can postpone recognising a genuine start by a poll | Accepted; take the time just before the quota call inside the client if it is ever seen to matter |
| Exact-time help beside other dateless text | Outside this change: the primary hero's `not started` line can still open the exact-time reset card, and the test-only `quotaRows` builder can attach the weekly date card to a bare `—` | Gate those on a shown date as the Other Limits rows now are |
| A poll rejected after normalization clears the secondary pair | When the RPC reading is normalized and the poll is then rejected (the monthly supplement cancelled, or the sign-in file changing during the call), normalization has already replaced the weekly's pair, so a genuine start right after can read *not started* for one poll | Accepted for now (rare, one poll late); fix by committing the new pair only once the poll is accepted, keeping the owner-switch boundary, with a test through the fetch entry point |
| Placeholder weekly dates stored before this rule stay | Readings and weekly records already written from a sliding secondary reset are not rewritten | Accepted: no migration; new readings carry no placeholder date |
| No captured not-started main secondary | The captured Plus start sequence has a seven-day primary and a null secondary; the secondary tests simulate the reported shape on both transports | Capture one when a fixture-only chance arises |
| A restored not-started weekly reads *reset unknown* | `poll_snapshots` stores no secondary width, so before the first successful poll after launch the restored weekly fails `secondaryWindowIsUnanchored` | Accepted: no storage change, never infer a width from a zero; the first poll corrects it seconds after launch |
| A filled list of saved resets never captured | Every fixture sends `"credits": []`; the shape of an entry is taken from OpenAI's published app-server schema, and the tests use an invented one | Capture one when a fixture-only chance arises |
| `account/read` decodes strictly | A wrong type in `account.email`, `planType` or `type` fails the app-server poll | Decode those fields leniently, like the rest |
| The supplemented reading is tagged `.wham` | Windows came from the app-server | Moot once display-semantics Decided 2 lands; otherwise tag by the windows' source |
| Two different emails never seen live | The owner rules were exercised live with one login in two workspaces and a sign-out and sign-in; two logins only in synthetic tests | Proposal: a live check by a tester with two logins |
| How often the child restarts is unknown | Every change of the sign-in file restarts the child, token rotation included; each restart is logged | Look at the logged rate after a few days of use |
| One email in two workspaces on the same plan reads alike | The switch line and History name an account by email and plan only | Proposal: add the workspace name, which `account/read` already returns (`account.workspaceName`), to the account name |
| Only the signed-in workspace is read | One login's other workspace is read only after a switch in Codex | Proposal, its own decision: read the other workspace live under the same login (`ChatGPT-Account-Id`), with a shared request budget, and a refusal there never marking the live login signed out |
| Stale code comments | `CodexRPCClient.ClientError.unavailable` promises a "Codex Desktop not installed" UI (withdrawn, never built). `CodexRPCClient.init` says one fresh restart attempt after the cooldown (the count resets). `CodexWhamSeams` says the headers serve "proactive slowdown" (deleted). `normalize(account:rateLimits:)` calls Enterprise the only validated plan | Fix with the next change to each file |
| The weekly history request is unproven live | Built on invented fixtures; the reply's id field and time format are read leniently | One authorised live read on the maintainer's account |

## Code and tests

| What | Where |
|---|---|
| Transport order, normalization, placeholder rule, monthly supplement, model allowances, the owner of a reading and the restart rules | `Packages/CodexAdapter/Sources/CodexAdapter/CodexAccountAdapter.swift` |
| The sign-in file's state and fingerprint | `CodexSignInFile`, `CodexAuthFileReader` in `Packages/CodexAdapter/Sources/CodexAdapter/CodexTokenProvider.swift` |
| The account key | `Packages/KvotarCore/Sources/KvotarCore/Accounts/AccountKey.swift` |
| App-server client, handshake, restarts, timeouts | `Packages/CodexAdapter/Sources/CodexAdapter/CodexRPCClient.swift`, `CodexRPCSeams.swift` (locator), `CodexProcessTransportLive.swift` (launch arguments) |
| Payload shapes and the decoding rule | `Packages/CodexAdapter/Sources/CodexAdapter/CodexRPCResponses.swift`, `CodexWhamResponses.swift` |
| Web request and status mapping | `Packages/CodexAdapter/Sources/CodexAdapter/CodexWhamHTTPClient.swift`, `CodexHTTPFetcher.swift` |
| The weekly history request, its decode and the binding | `CodexWhamHTTPClient.fetchPlanLimitHistory`, `CodexPlanLimitHistory.swift`, `CodexHistoryBinding` in `CodexWhamSeams.swift`, `CodexHistoryReading` in `CodexAccountAdapter.swift`, `CodexAdapterComposition.swift` |
| Binary candidates | `Packages/KvotarCore/Sources/KvotarCore/Adapters/CodexBinaryCandidates.swift` |
| Wiring (bundle lookup, capture, adapter) | `App/AppDelegate.swift` |
| Tests | `Packages/CodexAdapter/Tests/CodexAdapterTests/`: `CodexAccountAdapterTests`, `CodexAccountAdapterOwnerTests`, `CodexAuthFileReaderTests`, `CodexRPCClientTests`, `CodexProcessTransportLiveTests`, `CodexWhamHTTPClientTests`, `CodexBinaryDiscoveryTests`, `NoRefreshNetworkSeamTests`, `CodexHistoryRequestTests`, `CodexReadingProvenanceTests`; fixtures in `TestFixtures/` |
