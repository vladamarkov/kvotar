---
summary: What Kvotar reads, keeps and sends, how it reads each credential, and why it never refreshes one.
read_when: Changing anything that reads a credential, calls the network, writes to disk, logs, or builds a diagnostics bundle.
---

# Credentials and privacy

## In one paragraph

Kvotar runs on your Mac. There is no Kvotar account, and your usage and session data are never
uploaded: the only requests that reach a Kvotar-run server are update checks (daily, or when you ask), described below. To show your quota it asks your providers, with the sign-in Claude, Claude
Code and Codex already keep on your Mac, and it reads the session logs those tools already write. It
reads both credentials and never changes them.

## Credentials

### Claude

- **Where:** the Keychain item `Claude Code-credentials`, written by Claude Code.
- **How:** Kvotar runs `/usr/bin/security find-generic-password -s "Claude Code-credentials" -w` and
  decodes `claudeAiOauth.accessToken`, the subscription type and the expiry. The refresh token in
  the same item is never decoded or kept. (`ClaudeAdapter/KeychainTokenProvider.swift`)
- **Why through `security`:** the item allows one trusted app, `/usr/bin/security`, because Claude Code
  created it with that tool. If Kvotar read the item itself, macOS would show a password dialog. Going
  through the trusted tool reads it silently. See
  [decision 0002](decisions/0002-read-claude-credential-through-security.md).
- **When:** fresh on every poll. The token is not cached, so when Claude Code refreshes its own
  sign-in, Kvotar picks the new token up on the next poll.

### Claude app (optional)

If Claude Code's credential is positively absent, or readable but past its own expiry, and the
installed Claude app has an OAuth cache,
**Connect Claude app** can request macOS access to its `Claude Safe Storage` key. Only that click
(or the permission Retry action) may prompt. Launch, wake, Re-check, notifications, timers and
diagnostics never authorize a dialog. Denial is remembered until you click again.

Kvotar decrypts the cache in memory and verifies the selected account and organization using the
profile endpoint before quota reads. It never decodes or keeps refresh credentials, writes the
config, modifies Keychain items or access lists, or asks Claude to renew a sign-in. The derived key
may remain in memory until quit; it is never saved. A relaunch or failed decryption requires a
new silent key read, so a revoked grant is noticed then. **Always Allow** is saved by macOS,
conditional on the grant, Keychain item and Kvotar signing identity remaining unchanged.

Only a digest of the verified identity, connection intent and permission/reconnect flags are
saved in Kvotar settings. A changed account stops the source until **Connect again**, which adds
an identity-free history marker. An expired CLI token lets you connect, but never starts
a connection on its own. You then see the Claude app account's quota, which may be a different
account from the one Terminal uses. The [decision record](decisions/0005-claude-app-consent.md)
describes this one prompt-policy exception.

### Codex

- **Where:** `~/.codex/auth.json`, written by Codex.
- **How:** on the web fallback leg, a plain file read of the access token and account id. Never written.
  (`CodexAdapter/CodexTokenProvider.swift`)
- **Around every poll,** the same passive read tells Kvotar whose sign-in the file holds: whether it
  is there, the account id, and a hash of its bytes, so a sign-in change is noticed. These stay in
  memory; the token is sent only on the web leg and with the weekly history request below. See
  [decision 0006](decisions/0006-accounts.md).

### Never a refresh

Kvotar never refreshes a token and never asks another program to. If the Claude token it reads has
expired, it sends **no request** and shows that the sign-in expired; its owning tool renews it,
and Kvotar recovers on its next poll. (One narrow case is not gated yet: after a 401 or 403, a token
that another program rotated in the meantime is retried once without checking its expiry. That sends
a request; it never refreshes anything.)

Why: a refresh token can be used once. When two programs share one, a refresh by one can make the
other replay a token that is already used. The provider rejects it, and Claude Code then clears its
own Keychain item, which forces you to sign in again. An earlier Kvotar version triggered exactly
that. See [decision 0001](decisions/0001-never-refresh-a-token.md).

## What it reads on your Mac

| Source | What is taken from it |
|---|---|
| `~/.claude/projects/` (Claude Code session logs) | Token counts, model, timestamps, session id, the project folder, and the account a session belongs to (the account and organisation ids of its owner lines, turned into a digest at once) |
| `~/.codex/sessions/` and `~/.codex/archived_sessions/` (Codex session logs) | The same, plus the account that started each session (its user and workspace ids, turned into a digest at once) |
| `~/.codex/state_5.sqlite`, `~/.codex/goals_1.sqlite` | Thread metadata (model, file location) and an over-quota flag; opened read-only |
| The `.git` file of a git worktree folder directly inside `/private/tmp` | Only while a Claude Code session or Codex thread works there right now: the one line naming the repository the worktree belongs to, read once per session and kept as text. Nothing outside `/private/tmp` is opened, links are not followed, and the repository folder itself is never opened, checked or listed |
| `/Applications/Claude.app`, Claude app support folder | App metadata, bounded cache-marker presence and capped session-folder counts; an explicitly connected source decrypts only its OAuth cache in memory |
| `plan-usage-history.json` in the Claude app support folder | Once, until it is read: the time and percent used of each past five-hour and weekly reading of the organization Kvotar's own Claude reading names. The organization is compared in memory and never stored |
| The limit fields on Codex's session-log lines | Once, until read: the percent used, width, reset, limit id and name and plan of each past reading, for the time before Kvotar watched |
| `~/.claude.json` | The account email, only if the provider's profile returns none and the file names the same account |

The text of your prompts, Claude's replies and tool output is never stored. The session files
themselves are never copied.

What you tell the Plan check (your answer about work, who pays, whether a monthly limit is shared,
the price you entered, a suggestion hidden) stays in Kvotar's database on this Mac. It leaves only
in an extended diagnostics file you choose to share, or in a request message you copy and send
yourself: Kvotar sends nothing, and a copied message holds no email, project or prompt.

## The network

Processing is local. Network use is listed here in full.

1. **Your providers, with your own credentials:**
   - Claude: `api.anthropic.com` — `/api/oauth/usage` (quota) on each poll, `/api/oauth/profile`
     (whose account it is, email and plan) once per token while the app runs, asked again on the
     next poll only when it failed in a way that may pass, and the prepaid-credits balance only on Pro
     and Max accounts, at most every 15 minutes while the app runs (a relaunch or a new token starts
     both again).
   - Codex: the `codex app-server` process on your Mac, sent `initialize` when it starts and then only
     `account/read` and `account/rateLimits/read`. Kvotar calls `chatgpt.com/backend-api/wham/usage`
     when that fails, and also when an Enterprise or Business account's reply has no windows and no
     monthly limit, to fill in the monthly limit. At most once a day, after a successful reading of
     a signed-in account, Kvotar also asks `chatgpt.com/backend-api/wham/usage/plan_limit_history?days=7`
     for your finished weeks by product. The request carries your Codex token, your workspace id
     and Kvotar's version.
   - Direct requests to the providers identify themselves honestly with `User-Agent: Kvotar/<version>`. The
     `codex app-server` sees Kvotar's name in `initialize`.
   - How often: see [decision 0003](decisions/0003-polling-and-rate-limits.md).
2. **Updates:** Sparkle asks `updates.kvotar.com/appcast.xml` once a day, or when you choose
   **Check for Updates…**, whether there is a newer
   version. The request carries the app version; the server sees your IP address and the time. No
   system profile is sent. Nothing installs without your click.
3. **Links you click:** for example "Manage in Claude web" opens `claude.ai` in your browser. Kvotar
   does not fetch these pages itself.

There is no analytics, telemetry or crash reporting.

## Launching `codex`

To read Codex quota, Kvotar starts your installed `codex` program as
`codex -s read-only -a never app-server` and only sends it `initialize` and the two account questions
above. It finds
the program by its app bundle id, then a list of known install paths, then `which codex`.

What `codex` does when it starts (its own network calls, its own handling of its sign-in) is Codex's
behavior, not Kvotar's. Kvotar never asks it to run a command or touch a file.

Kvotar stops and starts this process again once when `~/.codex/auth.json` changes, because a running
process can keep answering for the account it started with. It sends the new process nothing more
than the first: `initialize` and the two account questions.

## What Kvotar keeps

| Where | What |
|---|---|
| `~/Library/Application Support/Kvotar/kvotar.db` | Quota readings, local token counts per session, project folders (and, for a session in a git worktree, the repository folder it belongs to), model names, account email and plan, state and notification history, settings. Every account it has seen, for Claude and Codex: a digest (SHA-256) of the user and workspace (for Claude, organisation) ids beside the plain email and plan, never the ids themselves. The digest is the same in every export, so it does not hide who the account is. For Codex, per account (its digest) and finished week: OpenAI's id for the week, the plan, the week's start, end and length, the total and each product's key and share of the weekly limit, OpenAI's data time and its completeness and approximation flags, and when Kvotar read it; per account, when it last asked and whether OpenAI answered "no report" or refused; and a health record when the request is refused with a wait. The reply itself is not kept |
| `~/Library/Logs/Kvotar/` | The app's own logs (and the CLI's, in a separate file): about 5 MB per file, the active file plus up to ten older ones each. They contain your home folder path; emails are written as `<redacted>` |
| `~/Library/Application Support/Kvotar/kvotar.pid` | A lock so only one copy polls at a time |

To remove Kvotar's data: quit Kvotar, delete the app, and delete those two folders. macOS and the
updater also keep caches under Kvotar's identifier: `~/Library/Caches/com.vladimirmarkovic.kvotar`,
`~/Library/HTTPStorages/com.vladimirmarkovic.kvotar` and `~/Library/WebKit/com.vladimirmarkovic.kvotar`;
delete them too. Diagnostics zips you saved stay on your Desktop until you delete them, and the
update settings live in Kvotar's preferences (`defaults delete com.vladimirmarkovic.kvotar`). If
you installed Kvotar with Homebrew, `brew uninstall --zap --cask kvotar` removes the app and all
of these except the zips.

## Diagnostics

**Save Diagnostics…** (right-click menu) writes a zip to your Desktop. It is never sent anywhere by the
app. You can open it before sharing it.

An ordinary bundle holds:

- aggregate counts from the database (no project names, no usage rows), plus two record lists: when extended diagnostics were switched on or off, and any model names the price table
  did not know, with when they were seen
- the app's log files
- a short environment description (app version, macOS, time zone, which tools are installed and
  their version lines)
- what the popover was showing (its own wording and your percentages)
- a `WHAT_LOOKED_WRONG.txt` for your note

**Extended diagnostics** are off unless you turn them on with **Enable Extended Diagnostics for 24
Hours…**, which asks for confirmation first. While on, the menu offers **Turn Off Extended
Diagnostics…**. During that window Kvotar keeps the providers' quota replies after redaction, and a
bundle saved in the window also carries a full copy of the database, which is not redacted.
Redaction replaces fields whose names look like a token, content or a personal identifier (tokens,
prompts, content, email, full and display names, UUIDs) with `<redacted>`, and rejects replies from
unknown endpoints. It is not anonymization: plain `name` fields and Codex's `user_id` and
`account_id` are kept. Capture ends when you turn it off or after 24 hours at most; the stored
replies are deleted then if Kvotar is running, or at its next launch if it is not. Zips you already
saved are yours and are not touched.

A notification Kvotar posts for an account carries the account's digest (never an id or email) in its
data, which macOS keeps with the notice in Notification Center.

Even an ordinary bundle describes how you work. **Never attach one to a public issue**; send it to
`hello@kvotar.com`. See [decision 0004](decisions/0004-diagnostics-consent-and-redaction.md).
