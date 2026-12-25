---
summary: The current rules for finding and reading the Claude and Codex credentials — where each token lives, the Codex sign-in file's state read on every poll, how background reads stay silent and explicit Claude app consent works, the outcomes of a read, the Claude expiry gate, a rejected token, and what Kvotar never does with a credential.
read_when: Changing KeychainTokenProvider, CodexTokenProvider, CodexAuthFileReader or CodexSignInFile, ClaudeTokenProvider or ClaudeCredential, the credential read or the expiry gate in ClaudeAccountAdapter, the 401/403 re-read, credentialChanged, the setupRequired / credentialUnreadable / reauthRequired / credentialExpired errors, DetectionStatus.classify, or anything that could read, write or prompt for a credential.
---

# Credentials

## Questions for owner

None.

## Decided

The maintainer ruled on these on 2026-10-04 (STEP_249). The code does not follow them yet; each
has a row in *Known gaps* below, which a later agreed issue closes.

1. **An observe-only spike checks what Codex does with its own sign-in inside the
   `codex app-server` child.** It runs only the child and records whether `auth.json` changed (for
   example its modification time, as a changed / not changed flag), never the file's contents or
   any token. It never provokes a refresh: no deliberately expired token, no request that asks for
   one. Reason: Kvotar starts the child, keeps it running and sends it no token or refresh request
   (tested; see *What is never done*), but whether Codex itself renews its token inside the child
   while a Codex session also runs is unobserved; that the child manages the credential at all is
   an inference about Codex ([credentials and privacy](../credentials-and-privacy.md#launching-codex)
   calls it Codex's behaviour). Restarting the child per poll is not a fix: each start is another
   chance for Codex to renew. The ruling changes no safety rule; Kvotar still never refreshes and
   never asks anything to. Today no such observation exists. Since
   [decision 0006](../decisions/0006-accounts.md) the child is restarted once each time the sign-in
   file changes (a new file is Codex's own write, a sign-in or a token rotation), and when it
   answers for another workspace than the file's: at most once per poll and for at most three polls
   in a row, after which it is not restarted for that conflict again until the file changes or the
   replies agree. Never on every poll ([Codex account](codex-account.md#whose-reading-it-is)).
2. **A rejected token (401 or 403) gets its own sign-in line, for Claude and Codex,** like the
   expired one. [Decision 0001](../decisions/0001-never-refresh-a-token.md) stays as written.
   Reason: waiting will not fix a rejected token, and the line names the one action that helps.
   Today it has no wording of its own.
3. **A present but undecodable credential takes the "could not look" (idle) path, for both tools,
   never "not set up".** This covers a corrupt `auth.json` and Keychain output that does not
   decode. Reason: the credential is there, so first-run would tell a signed-in user to set up a
   tool they already use. Codex follows it since decision 0006; Claude still reads as absent.

## About this page

This page is the specification for reading credentials. It replaces the private Implementation
Baseline §8.0.1 (Credential source), the credential rows of §5.1 and §5.2 (credential posture,
fallback auth, expired-token behaviour) and the Keychain-sharing row of §5.3, plus the private
revision records on token rotation, the expiry gate and the "could not look" outcome. Baseline §7
has no credential rule; its topics belong to the [Claude account](claude-account.md) page and the
[local usage](local-usage.md) page. Change this page in the same commit as the code.

The safety rules are in [AGENTS.md](../../AGENTS.md#the-four-safety-rules), word for word; this
page changes none of them. Their reasons are
[decision 0001](../decisions/0001-never-refresh-a-token.md) (never refresh) and
[decision 0002](../decisions/0002-read-claude-credential-through-security.md) (read through
`/usr/bin/security`); their tests and static checks are in [safety checks](../safety-checks.md).
The user-facing explanation is [credentials and privacy](../credentials-and-privacy.md).

Neighbours: cadence, holds and the new-token probe are [polling](polling.md); what is sent with
each token is the [Claude account](claude-account.md) and [Codex account](codex-account.md) pages;
what the user sees is [display semantics](display-semantics.md).

## Terms used here

| Term | Meaning on this page |
|---|---|
| Credential | What Kvotar takes from a tool's sign-in: the access token and a few fields beside it. Never the refresh token |
| Credential read | One call to a token provider (`ClaudeTokenProvider` or `CodexTokenProvider`). It reads and never writes; only an explicit Claude app connection action may ask macOS for access |
| Absent | The read worked and the credential is not there. The only outcome that may mean "not set up" |
| Could not look | The read itself failed (the tool would not start, the file would not open). Says nothing about whether the user is signed in |
| Re-auth required | The provider rejected the token with 401 or 403 |
| Credential expired | As defined on [polling](polling.md#terms-used-here) (including a countdown 429 reclassified near expiry) |

## Where each credential lives

### Claude Code

- **Where:** the macOS Keychain item `Claude Code-credentials`, written by Claude Code. Kvotar
  looks for no credentials file.
- **How:** run `/usr/bin/security find-generic-password -s "Claude Code-credentials" -w`, read its
  standard output to the end, discard its standard error. (`KeychainTokenProvider.credential`)
  Reason: decision 0002.
- **What is decoded:** `claudeAiOauth.accessToken`, `subscriptionType` and `expiresAt` (epoch
  milliseconds). The refresh token is in the same output but not in the decoded shape, so it is
  never decoded or kept; only the decoded fields outlive the read. (`ClaudeCredential`) How
  `subscriptionType` feeds the plan is for the claude-account page.
- **Only one place launches `security`,** and only with those arguments. (`make check`;
  `NoRefreshNetworkSeamTests.testTheDefaultAccessorIsUsrBinSecurity`,
  `testAFullCycleReachesOnlyTheQuotaEndpointsAndNeverSendsARefreshToken`)

### Codex

- **Where:** `~/.codex/auth.json`, written by Codex. (`CodexAuthFileReader.defaultPath`)
- **How:** a plain file read. The whole JSON object is parsed and only `tokens.access_token` and
  `tokens.account_id` are taken from it; the refresh token is never taken out, stored or logged.
  The file is never written.
  (`CodexAuthFileReader.credential`; `NoRefreshNetworkSeamTests.testReadingAuthJSONLeavesItByteIdentical`)
- **The token only on the web leg.** The normal path is the local `codex app-server`, which uses
  Codex's own sign-in; Kvotar sends it no token. Kvotar sends the token only when it calls
  `wham/usage`: when the app-server path fails, or to fill in a missing monthly limit.
  (`CodexWhamHTTPClient.fetchUsage`; `CodexAccountAdapter.fetchViaWham`,
  `supplementMonthlyLimitIfNeeded`) When each leg runs is for the codex-account page.
- **The same token on the weekly history request.** At most once a day the usage breakdown's
  history request sends it to `wham/usage/plan_limit_history`, read fresh from the file in the
  same way, never refreshed, never followed through a redirect
  ([codex account](codex-account.md#the-weekly-history-request)). That read also records where
  the file is (`CodexSignInIdentity`: the file's device, inode, size, modification and change
  time, and the Codex home folder's device and inode only, never its times), held in memory
  only, never stored or logged, so a rename or rewrite there and back is seen. A sign-in file or
  Codex home that is a link gets no history request at all; the check is repeated right before
  the day's attempt is reserved. A whole Codex home moved away and back with its files untouched
  is accepted: the file is the same file, so the data is that account's
  ([decision 0006](../decisions/0006-accounts.md)). (`CodexAuthFileReader.signInRead()`)
- **The file's state on every poll.** Around every poll, app-server polls included, the adapter
  reads `auth.json` passively to learn whose sign-in it holds ([decision 0006](../decisions/0006-accounts.md)):
  its state (`CodexSignInFile`: absent, unreadable, malformed, or present with `tokens.account_id`
  as the workspace) and a SHA-256 fingerprint of its bytes, so a replacement of the same size and
  time is still seen. Only the state, the workspace id and the fingerprint leave the read; they
  are held in memory and never stored or logged. The fingerprint is not the account key.
  (`CodexAuthFileReader.signInFile`; tests
  `CodexAuthFileReaderTests.testStateTellsAbsentUnreadableMalformedAndPresentApart`,
  `testSameSizeSameTimeFileReplacementIsDetected`)

## The Claude app connection

`ClaudeSourceResolver` sits before the existing account adapter. `ClaudeAppDetector` is shared by
its gate and diagnostics. It reads only app metadata, a bounded (8 MB) byte search for cache key
names, and capped (1,000 visited entries) session-folder counts without following symlinks. An
error is unknown, never zero. No value is decoded by the detector.

Connect requires `/Applications/Claude.app`, a config cache marker, and a Claude Code item that is
missing (exit 44) or decodable and past its own `expiresAt`. A missing `expiresAt` never counts as
expired. Present but undecodable CLI output still follows its existing behavior, but never enables
this gate; nor do denied and unreadable items. The click checks it all again before access, so a
token renewed since the offer stops there.

An expired item is kept apart from a missing one (`ClaudeAppConnection.codeExpired`): the poll still
ends as credential expired and the tool stays detected. It enables the first Connect and the
permission Retry only, not Connect again, and a Retry beside it stops if the app's account changed.

`ClaudeAppSafeStorage` reads service `Claude Safe Storage`, account `Claude Key`. Only Connect/Retry
allows interaction. A shared lock protects the interactive read and background get-flag / disable /
read / restore sequence. A get/disable failure prevents the read; failed restoration discards the
result. LAContext/UIFail supplement the process switch. Permission denial, authentication failure
and cancellation latch until a deliberate click, including across relaunches.

The PBKDF2-HMAC-SHA1 key (salt `saltysalt`, 1,003 iterations, 16 bytes) decrypts Electron `v10`
AES-128-CBC with a sixteen-space IV. The key lives only in process memory; it is reread silently
at relaunch or after failed decryption. Revocation is detected at that next key read. Plain Allow
therefore remains useful for the current process. Always Allow is macOS's grant, conditional on
the grant, item and Kvotar signing identity staying unchanged.

`ClaudeAppCache` decodes only access token, expiry and subscription type. Wrong-typed unknown
fields are ignored; missing access/expiry is not eligible. Account-tagged entries must match
`lastKnownAccountUuid`, supported client `9d1c250a-e61b-44d9-88ed-5944d1962f5e`, exact production
host and `user:profile`. Expiry is strict, with no margin. Normalized V2 entries overwrite V1,
including tombstones, expired and empty entries. Duplicate logical keys fail closed. More than
one eligible organization stops selection. Production full-scope suitability, full scope, scope
count, then expiry determine preference; an unresolved tie stops selection. File identity,
modification metadata and content are checked again after selection and awaited profile proof.

The profile must confirm both selected IDs before first usage. Its verified identity digest is
saved before use, with connection intent, permission denial and reconnect-required flags in
`claude_app_connection`. Nothing rebinds silently. A selected identity change stops the source,
leaves historical readings labelled, and requires Connect again. That action still requires the
original gate and records one `account_rebound` event for a different verified binding. The event
holds no binding identity: its `new_value` is the arrived account's key, the same digest a switch
row holds ([decision 0006](../decisions/0006-accounts.md)), so History folds it into the switch it
led to ([History](history.md#claude-app-account-reconnection)). The verified profile also names the owner of the
app source's readings, with no second profile call
([Claude account](claude-account.md#whose-reading-it-is)). A profile 429 met by the resolver ends
the poll before any Claude app request; one met during Connect is held and stored as a deadline
when Connect returns ([polling](polling.md#claudes-secondary-calls)).

A valid CLI credential beside an existing connection wins only after its profile verifies the
same account and organization. A mismatch or unverifiable identity leaves the app source in use
with an explanation. An expired CLI token is not profile-checked and leaves the connected app in
use; with no connection it only offers Connect. Quitting
Claude.app does not disconnect; presence checks inspect files, not its running process.

The ordered states and actions are on [popover](popover.md#claude-app-connection).
Tests: `ClaudeAppSourceTests`, `ClaudeAppSuppressionTests`, `ClaudeAppPresenceTests`.

## The outcomes of a read

Every read ends in one of three outcomes, kept apart on purpose:

| Outcome | Claude | Codex | Error and health |
|---|---|---|---|
| Present | `security` exits 0 and the output decodes | the file opens and decodes | a credential |
| Absent | `security` exits 44 (item not found) | the file does not exist, or it is valid and has no `tokens` object (no ChatGPT sign-in in it) | `setupRequired` |
| Could not look | `security` will not start, or exits with any other code | the file exists but will not open (permissions, no free file handles, I/O), or it was read and is malformed: not a JSON object, or a `tokens` object with no access token | `credentialUnreadable`; health `unknown` |

A fourth case, **present but undecodable**, is filed as absent today for Claude; it should be
"could not look" (Decided 3). Codex already files it so (tests
`CodexAuthFileReaderTests.testMalformedFileThrowsInsteadOfReadingAsAbsent`,
`testFileWithoutTokensHasNoCredential`). (`KeychainTokenProvider.credential`; `CodexAuthFileReader.credential`;
`ClaudeAccountAdapter.fetchQuotaSnapshot`; `CodexAccountAdapter.health(for:)`;
`KeychainTokenProviderTests`, `CodexAuthFileReaderTests`)

- **Before the tool's first successful poll, absent with no local session logs since launch means
  "not detected".** It is the only input that makes a tool first-run; any other failure leaves it
  detected and idle. After a success, any failure freezes the last reading.
  (`DetectionStatus.classify`, called from `PollCoordinator` only before a success;
  `DetectionStatusTests`; display: [first-run window](first-run-window.md#when-it-opens),
  [display semantics](display-semantics.md#unknown-missing-and-stale))
- **Could not look is never "not set up".** Reason: once, when the app ran out of file handles,
  both reads failed and the session-log watchers stopped too, and the user saw a first-run welcome
  on a Mac where both tools were signed in.
  (`DetectionStatusTests.testCredentialUnreadableIsNeverFirstRunEvenWithNoLocalActivity`)
- **A failed Claude Code read is never retried another way.** Only positive exit 44 enables the
  separate, explicit Claude app connection below. The next poll reads the CLI again.

## Read fresh, kept in memory only

- **Claude: a fresh read before every poll.** Nothing caches the token between polls, so a token
  Claude Code renewed is used on the next poll. Reason: Claude Code can rotate the token at any
  time. (`ClaudeAccountAdapter.fetchQuotaSnapshot`)
- **Claude: two other reads**, with the same provider: after a 401 or 403 (below), and during a
  [hold](polling.md#the-hold), to notice a new token (`ClaudeAccountAdapter.credentialChanged`,
  called from `PollCoordinator.sleepRespectingHold`). A read that fails or finds nothing is "no
  change". (`testCredentialChangedIsFalseWhenTheReadFails`)
- **Codex: a fresh read on every `wham/usage` call, and of the file's state around every poll.**
  No cache of the token. The last fingerprint the child was started under is kept in memory only.
- **In memory only.** The token (for Claude, also the last one sent, to notice a rotation) is
  never written to the database, a setting, a log or a diagnostics bundle. A response body kept
  for diagnostics has it replaced by `<redacted>` first. (`ClaudeAccountAdapter.redactedBody`, `CodexWhamHTTPClient.redactedBody`;
  `ClaudeAccountAdapterTests.testRateLimited429BodyRedactsBearerToken`) Log lines from a read carry
  the exit code or the error, never the output.

## The Claude expiry gate

Claude Code's access token lasts a few hours and is renewed only while Claude Code runs, so an idle
Mac often holds an expired one.

- **The gate runs after the read and before any request.** If now is at or past `expiresAt`, no
  request is sent; the poll ends as credential expired. (`ClaudeAccountAdapter.isCredentialExpired`;
  `testExpiredCredentialGatesPollNoRequestSent`, `testExpiredCredentialGatesWithNoRefreshSeam`)
  Reason: the provider answers an expired token with a 429 and a long countdown, not a 401, so a
  request would only collect a fake refusal.
- **No safety margin:** the gate never blocks a token the local clock still shows as valid. A clock
  running ahead blocks only for the size of its error.
- **No `expiresAt`, no gate.** An absent or null expiry is never expired; the request goes out.
  (`testAbsentOrFutureExpiryDoesNotGate`)
- **A countdown 429 near expiry** counts as credential expired; that rule and its tests are on
  [polling](polling.md#when-the-claude-credential-has-lapsed).
- **Recovery needs no extra step.** The next read that shows a future expiry polls normally.
  (`testZeroNetworkRecoveryPollsWhenExpiryFlipsFuture`, `testEpisodeEndsOnCredentialHealthNotOnAPoll`)
- **Kvotar waits; it does not act.** Only Claude Code renewing its own token ends the gate.
  Cadence and the ladder: [polling](polling.md#when-the-claude-credential-has-lapsed).
- **Codex has no expiry gate.** Its token is sent as read; a rejected one is re-auth required.

## A rejected token (401 or 403)

- **Claude usage call:** read the credential once more. If the token on disk differs, retry the
  usage call once with it. If the read fails, finds nothing or shows the same token, or the retry
  is rejected again, the poll fails as re-auth required. One retry, never a loop.
  (`ClaudeAccountAdapter.fetchQuotaSnapshot`, `checkUsageStatus`; `test401RotationSelfHeals`,
  `test401SameTokenStillReauths`, `test401PersistsThrowsAfterOneRetry`) Reason: Claude Code can
  rotate the token between Kvotar's read and its request; the retry uses the token Claude Code
  already wrote. It reads; it never renews.
- **Claude profile and prepaid calls:** the claude-account page.
- **Codex `wham/usage`:** re-auth required, no re-read. (`CodexWhamHTTPClient.checkStatus`;
  `CodexWhamHTTPClientTests.testExpiredToken401`, `CodexAccountAdapterTests.testExpiredTokenReauthRequired`)

## What is never done

The rules are in [AGENTS.md](../../AGENTS.md#the-four-safety-rules). In this code they mean:

- **No refresh, by Kvotar or through another program.** No token endpoint is called, and no refresh
  token is decoded or sent. The only `claude` or `codex` launches are the `codex app-server` child
  and the `--version` lines of a diagnostics bundle (`make check` pins the launch sites); none is
  run to renew a sign-in. Kvotar never asks the app-server child to refresh: every line sent to it
  is checked (`NoRefreshNetworkSeamTests.testAFullCycleSpeaksOnlyTheQuotaMethodsAndNeverSendsARefreshToken`).
  What Codex does on its own inside it is for the spike (Decided 1). The expiry gate is the whole answer to an
  expired token. (`NoRefreshNetworkSeamTests`, both adapters)
- **No write.** No Keychain write API, no `security` subcommand but `find-generic-password`, no
  write under `~/.claude/`, `~/.codex/` or to `~/.claude.json`.
  (`CredentialTreesUntouchedTests` in KvotarCore and KvotarCLI; `make check`)
- **No unexpected dialog.** Claude Code still uses the delegated reader. Only the explicit Claude
  app Connect/Retry click allows interaction; every background Safe Storage read suppresses it.
  A failed background read never asks for authorization.
- **No cookies or session keys.** No browser cookies and no claude.ai session keys (decision 0002), and no
  API keys (see *Rejected alternatives*).
- **The CLI reads no credential.** `kvotar` never calls a provider ([ARCHITECTURE.md](../../ARCHITECTURE.md#the-cli)).

## Files next to the credentials

- **`~/.claude.json`:** read only for the account email, when the profile names none and the
  file's `accountUuid` and `organizationUuid` name the reading's own account. Not a credential;
  owned by the claude-account page. (`ClaudeAccountAdapter.localConfigEmail(for:)`)
- **Diagnostics:** an ordinary bundle records whether `~/.codex/auth.json` and `~/.claude.json`
  exist, never their contents ([diagnostics](diagnostics.md)). (`DiagnosticsBundle`)

## Rejected alternatives

- **Reading the Claude Code Keychain item directly, refreshing a token, or asking another program to refresh
  one:** see decisions [0002](../decisions/0002-read-claude-credential-through-security.md) and
  [0001](../decisions/0001-never-refresh-a-token.md).
- **Kvotar's own sign-in** (its own login flow and Keychain item). A large change; it would break
  the never-refresh rule, which has no exceptions (decision 0001); and whether the provider allows
  a third-party app to use its login client is unanswered.
- **Browser cookies or claude.ai session keys.** Fragile and against the read-only posture.
- **Usage or admin API keys.** Only organisation admins can have them.
- **Caching the token between polls.** A rotation would leave Kvotar on a stale token.
- **Treating a failed read as "not set up".** It showed a first-run welcome to signed-in users.

## Known gaps

| Gap | Today | Proposed |
|---|---|---|
| Re-auth required has no wording | A 401/403 sets `reauthRequired`; `DisplayFormatter` forks only on `rateLimited` and `credentialExpired`. The user sees the idle card before a first success; after one, the last reading frozen, then, once stale, "No fresh reading — showing last known". Decision 0001 says the account is shown as needing sign-in | Decided 2: add a sign-in line for Claude and Codex, like the expired one, with tests; decision 0001 stays as written |
| A present but undecodable credential reads as "not set up" | The Claude provider returns `nil` on a decode failure (Keychain output that does not decode), which becomes `setupRequired` and can show the first-run welcome; Codex's malformed `auth.json` now throws `credentialUnreadable`. This includes a Claude item whose `expiresAt` is present with the wrong type: comments say an "unparseable" expiry decodes to nil and skips the gate, but a wrong-typed value fails the whole decode | Decided 3: throw `credentialUnreadable` on a decode failure in the Claude provider; decode `expiresAt` on its own so a bad value only skips the gate; tests for each |
| Codex's own sign-in inside the child is unobserved | Kvotar never asks the `codex app-server` child to refresh, but whether Codex renews its token inside the long-running child is not known | The observe-only spike (Decided 1): record only whether `auth.json` changed, never its contents or a token, and never provoke a refresh |
| The rotated token after a 401/403 is not expiry-checked | The one retry sends the re-read token without the gate. It sends a request; it never refreshes. Already stated in decision 0001 and the privacy doc | Run the gate on the re-read credential before the retry, with a test |
| The `security` call has no time limit | `waitUntilExit` blocks the Claude adapter until the tool exits; behaviour on a locked login keychain is not recorded | Treat a timeout as "could not look", with a test; check the locked case on a test account. Never add a path that can show a dialog |
| Direct Keychain reads now checked | `make check` restricts `SecItemCopyMatching` and interaction-control calls to `ClaudeAppSafeStorage`; writes remain banned | Covered by issue #26 |
| Provider tests miss two paths | No decode-failure test in the Claude provider, and its test does not assert `expiresAt` | Add with the decode fix above |
| Fixed Codex path | `auth.json` is always read from `~/.codex/`. Codex lets a user move its home folder (`CODEX_HOME`); Kvotar does not follow it. Not checked against a real install | Decide whether to support it; if so, read the variable the way Codex does, with a test |
| Stale code comments | Inaccessible Keychain read as absent: `ClaudeTokenProvider.credential`, `AdapterHealth.setupRequired`. A re-auth ask that does not exist: `AdapterHealth.reauthRequired`, `headerVerdict`. Sign-in-expired copy described wrongly: `AdapterHealth.credentialExpired`, the `credentialExpired` catch in `PollCoordinator`. "Unparseable" expiry decodes to nil: `KeychainTokenProvider`, `ClaudeCredential.expiresAt`. A fast clock never blocks: `ClaudeAccountAdapter.credentialSkewTolerance`. | Fix with the next change to each file |

## Code and tests

- Claude read: `Packages/ClaudeAdapter/Sources/ClaudeAdapter/KeychainTokenProvider.swift`;
  `ClaudeTokenProvider` and `ClaudeCredential` in `Packages/ClaudeAdapter/Sources/ClaudeAdapter/Seams.swift`.
- Codex read: `Packages/CodexAdapter/Sources/CodexAdapter/CodexTokenProvider.swift` (`CodexAuthFileReader`,
  `CodexSignInFile`); its use in
  `Packages/CodexAdapter/Sources/CodexAdapter/CodexWhamHTTPClient.swift`; the legs and error
  mapping (`fetchViaWham`, `supplementMonthlyLimitIfNeeded`, `health(for:)`) in
  `Packages/CodexAdapter/Sources/CodexAdapter/CodexAccountAdapter.swift`.
- Gate, 401/403 re-read, `credentialChanged`:
  `Packages/ClaudeAdapter/Sources/ClaudeAdapter/ClaudeAccountAdapter.swift`.
- Outcomes: `AccountAdapterError`, `AdapterHealth` and `DetectionStatus` in
  `Packages/KvotarCore/Sources/KvotarCore/Adapters/AccountAdapter.swift`; the first-run and idle
  paths and `sleepRespectingHold` in `App/PollCoordinator.swift`.
- Tests: `KeychainTokenProviderTests`, `NoRefreshNetworkSeamTests` and the credential tests in
  `ClaudeAccountAdapterTests` (ClaudeAdapter); `CodexAuthFileReaderTests`,
  `NoRefreshNetworkSeamTests`, `CodexWhamHTTPClientTests` (CodexAdapter); `DetectionStatusTests`
  and `CredentialTreesUntouchedTests` (KvotarCore); `CredentialTreesUntouchedTests` (KvotarCLI).
- Static checks: `scripts/check_rules.sh`, described in [safety checks](../safety-checks.md).
