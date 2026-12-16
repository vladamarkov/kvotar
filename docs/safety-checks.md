---
summary: The four safety rules Kvotar never breaks, why each exists, and the tests and static checks that enforce them.
read_when: Changing credentials, network calls, storage, logging, diagnostics, or anything that launches a process.
---

# Safety checks

Kvotar reads other tools' credentials and session files. Four rules keep that safe. Each one is enforced by **behavior tests**, which are the real protection, and by **static checks** (`make check`), which catch drift early. A pull request that breaks either fails.

Run them with:

```sh
make check   # static checks, a few seconds
make test    # every test suite, with live access disabled
```

## The rules

### R1 — Never store prompts, code, transcripts, tool outputs or refresh tokens

**Why.** Session files hold everything a person typed and every file an agent read. Kvotar needs only token counts, models and timestamps. Anything more on disk, in a log or in a diagnostics bundle is a privacy leak that outlives the session.

| Suite | Test | What it proves |
|---|---|---|
| ClaudeAdapter | `NoContentStoredTests.testConversationContentReachesNoTableLogOrBundle` | A marker placed in a prompt, answer, tool call, tool output and an undecodable line, ingested by both the launch backfill and the live watcher with DEBUG logging and diagnostics capture on, reaches no cell of any table, the log, or an ordinary diagnostics bundle |
| CodexAdapter | `NoContentStoredTests.testConversationContentReachesNoTableLogOrBundle` | The same, for a Codex rollout (prompt, reasoning, tool call and output, answer) |
| CodexAdapter | `NoContentStoredTests.testPastLimitFieldsReachNoTableLogErrorOrBundle` | The one-time import of past limit readings: a marker in every other field of a limit line and of the first line, the raw creator ids, a file that cannot be read and a write that fails reach no table, the log, a returned error or an ordinary bundle, and the valid readings beside them arrive |
| ClaudeAdapter | `NoContentStoredTests.testPastLimitFileFieldsReachNoTableLogErrorOrBundle` | The same for the Claude desktop app's file of past readings, with the raw organization ids |
| KvotarCore | `DiagnosticsPayloadSanitizerTests.testForbiddenContentAndCredentialsNeverSurvive` | Captured provider payloads lose tokens, prompts and code before storage |
| KvotarCore | `DiagnosticsBundleTests.testOrdinaryArchiveCarriesLogsButNoDatabaseAndNoSessionFile` | An ordinary bundle never carries the database or a session file (an extended one, under consent, carries the database) |
| KvotarCore | `SQLiteStoreDiagnosticsCaptureTests.testParseAnomalyStoresNamesNotValues` | An undecodable line is recorded by field names, never values |
| ClaudeAdapter, CodexAdapter | `ClaudeParseAnomalyTests` / `CodexParseAnomalyTests.testAnomalyCarriesFieldNamesButNeverValues` | The parsers report names only |
| ClaudeAdapter | `ClaudeAccountAdapterTests.testRateLimited429BodyRedactsBearerToken` | A captured error body has the access token removed |
| KvotarCore, CodexAdapter | `SQLiteStoreAccountsTests.testAccountStorageHoldsNoRawId`, `CodexJSONLParserTests.testSessionMetaTagBecomesKey` | An account is stored as a digest of its login and workspace ids; the account tables, the account columns and ordinary account data hold no raw id (a reply captured under the consent window is the one place raw ids are kept), and a session file's tag becomes the same digest |
| ClaudeAdapter | `ClaudeAccountAdapterOwnerTests.testNoRawIdInTheLogOrAnyTable`, `ClaudeSessionOwnerTests.testNoRawIdInAnyTableOrTheLog` | A Claude account is stored and logged only as the digest of its account and organisation ids, from the profile or from a session file's owner lines; no raw id reaches a table or the log, with debug logging on |
| KvotarCore | `LoggerTests.testRateLimitDetailsBodyNeverReachesTheDescription` | A response body never reaches a log line |
| KvotarCore | `SQLiteStorePollHealthTests.testWriteCredentialExpiredReclassifiedRowDropsResponseContent`, `EndpointRejectionSinkTests.testHealthRowNeverStoresBodyWhenExtendedCaptureIsOn` | Health records keep no response headers or bodies |
| CodexAdapter | `CodexHistoryRequestTests.testAHistoryReplyIsNeverCaptured` | Built as the app builds it, with capture on: a weekly history reply and its 429, each carrying a marker, reach no captured payload, no table and no log line, while an ordinary usage reply is still captured |

### R2 — Never write credential files (`~/.claude/`, `~/.codex/auth.json`, the Keychain)

**Why.** Those files belong to Claude Code and Codex. A stray write can corrupt a login or another tool's state, and the user would not know Kvotar did it.

| Suite | Test | What it proves |
|---|---|---|
| KvotarCore | `CredentialTreesUntouchedTests.testEveryWriterLeavesTheCredentialTreesAlone` | Every writer — the database and its migrations, the log writer, both PID locks, the legacy importer, the diagnostics bundle — runs against a fake home on the path it would use for real; afterwards `~/.claude/`, `~/.codex/` and `~/.claude.json` are byte-identical with nothing added |
| KvotarCLI | `CredentialTreesUntouchedTests.testImportingABundleLeavesTheCredentialTreesAlone` | The same for the CLI's bundle reader and import corpus |
| CodexAdapter | `NoRefreshNetworkSeamTests.testReadingAuthJSONLeavesItByteIdentical` | Reading `auth.json`, alone or through a poll, leaves its bytes and modification time unchanged |

### R3 — Never refresh an OAuth or Codex token, and never trigger a refresh

**Why.** Refresh tokens are single-use. If Kvotar refreshes — or makes another tool refresh — at the wrong moment, it can consume a token Claude Code still holds, and Claude Code then signs the user out. This happened once, through a delegated `claude doctor` call; that path is gone and no refresh path of any shape may come back. When a token expires, Kvotar says so and waits for the owning tool to renew it.

| Suite | Test | What it proves |
|---|---|---|
| ClaudeAdapter | `NoRefreshNetworkSeamTests.testAFullCycleReachesOnlyTheQuotaEndpointsAndNeverSendsARefreshToken` | Across a normal poll, an expired credential, a 401 with and without rotation, a 429 and a credential changed mid-run, every request goes to the usage, profile or prepaid endpoint on `api.anthropic.com`; none to a token endpoint; no header carries a refresh token or `grant_type` |
| CodexAdapter | `NoRefreshNetworkSeamTests.testAFullCycleSpeaksOnlyTheQuotaMethodsAndNeverSendsARefreshToken` | The app-server hears only `initialize`, `account/read` and `account/rateLimits/read`; HTTP goes only to `wham/usage`; nothing carries the refresh token |
| CodexAdapter | `CodexHistoryRequestTests.testAnEligibleHistoryRequestIsOneGetToOneAddress`, `testARedirectIsNotFollowedAndCountsAsAFailure` | One eligible weekly history request, under the real fetcher, is one GET to `wham/usage/plan_limit_history?days=7` with the file's token, the workspace header and Kvotar's user agent, no cookie, no body and no refresh marker, `auth.json` unchanged; a redirect is never followed |
| ClaudeAdapter | `ClaudeAccountAdapterTests.testExpiredCredentialGatesPollNoRequestSent`, `testExpiredCredentialGatesWithNoRefreshSeam` | An expired token sends no request at all |
| ClaudeAdapter | `ClaudeAccountAdapterTests.testZeroNetworkRecoveryPollsWhenExpiryFlipsFuture`, `testEpisodeEndsOnCredentialHealthNotOnAPoll` | Recovery happens only when the owning tool has renewed the token |

### R4 — Read credentials only the safe way, and never show an unexpected dialog

**Why.** The Claude token sits in a Keychain item that trusts only `/usr/bin/security`. Reading it through that tool is silent; reading it any other way raises a system dialog. `auth.json` is only ever read.

| Suite | Test | What it proves |
|---|---|---|
| ClaudeAdapter | `NoRefreshNetworkSeamTests.testAFullCycle…` (above) | Every Keychain access runs with exactly `find-generic-password -s "Claude Code-credentials" -w` |
| ClaudeAdapter | `NoRefreshNetworkSeamTests.testTheDefaultAccessorIsUsrBinSecurity` | The accessor is `/usr/bin/security` |
| ClaudeAdapter | `KeychainTokenProviderTests` (four tests) | Absent, denied and unlaunchable reads are told apart, never retried another way |
| ClaudeAdapter | `ClaudeAccountAdapterTests.testCredentialChangedIsFalseWhenTheReadFails` | A failed read probes nothing |
| CodexAdapter | `CodexBinaryDiscoveryTests.testLaunchArgumentsArePinned` | The Codex app-server is launched read-only (`-s read-only -a never`) |

### Claude app extension (issue #26)

Only explicit Connect/Retry permits a macOS prompt. The same lock covers interactive reads and
background save/disable/read/restore. Denial is persisted; the derived key is memory-only.
`ClaudeAppSuppressionTests` asserts call order, saved-state restoration and fail-closed errors.
`ClaudeAppSourceTests` covers click gating, relaunch denial memory, profile-before-usage,
identity/precedence, expiry, config changes and no credential renewal. The typed cache model has
no refresh field; a wrong-typed synthetic field is ignored. `ClaudeAppPresenceTests` proves
bounded metadata detection, symlink handling and no fake token/email/UUID in environment output.
The existing credential-tree and network-seam suites still run.

Actual prompt behavior is maintainer-only proof: Connect/Deny/Retry/Allow with `make run`;
background silence after revocation on the next key read (relaunch or cleared key cache); Always
Allow persistence using a signed build, and two signed builds if update continuity is promised.
Fixtures cannot prove macOS runtime ACL behavior.

## Static checks (`make check`)

`scripts/check_rules.sh` uses only Bash and the standard macOS command-line tools. Static checks catch drift; the behavior tests above are the protection. They are lexical and can be fooled — they exist to stop honest mistakes.

Over every file under `Packages/*/Sources` and `App`, the run fails on:

| Rule | Check |
|---|---|
| R2 | `SecItemAdd`, `SecItemUpdate`, `SecItemDelete` |
| R4 | Direct `SecItemCopyMatching` and process interaction-control calls outside `ClaudeAppSafeStorage` |
| R2/R4 | a `security` password or keychain subcommand (`*-generic-password`, `*-internet-password`, `*-keychain`) other than `find-generic-password`; `"/usr/bin/security"` outside `KeychainTokenProvider` |
| R3 | `refresh_token` / `refreshToken`, `grant_type`, `/oauth/token`, `auth.openai.com`, `console.anthropic.com` |
| R2 | a file write outside the approved writers: the database (`SQLiteStore*`), `LogFileWriter`, `PIDLock`, `LegacyDataMigrator`, `DiagnosticsBundle`, `ProductIdentity`, and the CLI's `BundleReader` and `AnalysisStore`. This catches a *new* writer; a wrong destination inside an approved one is the job of `CredentialTreesUntouchedTests` |
| R3 | a network host other than `api.anthropic.com` and `chatgpt.com` (quota traffic), `claude.ai` (links), `updates.kvotar.com` (the update feed, `Info.plist` only) |
| R2/R4 | a process launch outside the five known sites: `KeychainTokenProvider` (`/usr/bin/security`), `CodexProcessTransportLive` (`codex app-server`), `CodexRPCSeams` (`/usr/bin/env which codex`), `DiagnosticsBundle` (`ditto`, and `claude --version` / `codex --version` for the report), the CLI's `BundleReader` (`ditto -x`) |

**Exceptions** live in `scripts/check_rules.exceptions`, one per line with a reason. An exception whose text is no longer in its file fails the run, so the list cannot go stale.

**Doc paths.** The same run checks backticked paths in the agent and contributor docs that start with one of a fixed list of top-level folders (`App/`, `Packages/`, `Resources/`, `scripts/`, `docs/` and a few private ones) and contain no spaces; each must exist. Placeholders, Markdown links and bare root filenames are not checked.

## What is outside these checks

- What the `codex` binary does internally once Kvotar launches it. Kvotar launches it read-only; see `docs/credentials-and-privacy.md`.
- How often Kvotar polls and how it backs off. Those are product decisions with their own records in `docs/decisions/`.
- **The copy rule.** User-facing text never names polling internals ("throttled", "retry", "rate limit"…). It is a product voice rule, not a safety rule: the permission button `Retry` is explicitly agreed in #26; otherwise one shared word list (`UserCopyRules.pollingWords`) is checked by the explanation-registry and notification tests, and changing the rule needs the maintainer's approval.
