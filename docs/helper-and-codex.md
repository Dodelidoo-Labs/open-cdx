# Helper and Codex setup

The signed macOS companion from [GitHub Releases](https://github.com/Dodelidoo-Labs/open-cdx/releases/latest) is the normal interface. It includes the helper; users do not download or install `router-helper` separately. The commands below document the equivalent or advanced flows.

## Pair a Mac

The equivalent CLI flow is:

```sh
router-helper enroll --router https://router.example.com --name "Work Mac" --no-wait
# Approve the pending device in the dashboard.
router-helper pair
router-helper daemon
```

On macOS, the enrollment secret, one-time issued device token, and local token secret are stored through macOS Keychain under service `com.dodelidoo.opencdx.helper`. The JSON helper config contains the router URL, opaque device ID, loopback port, and catalog path only. It never contains OpenAI or OpenRouter credentials.

Each helper has an independently revocable device credential. Approval delivers it exactly once; the helper acknowledges receipt, after which the router removes the encrypted issuance copy.

## Add OpenAI accounts

Use the menu app or:

```sh
router-helper login-openai
```

The helper binds `localhost:1455`, falling back to `1457`, before asking the router to start OAuth. It opens the browser, validates returned state locally, and forwards only code, state, and transaction ID to the router. The router owns the PKCE verifier and token exchange.

For an already-registered stable ChatGPT account, the first login is rejected as a duplicate. Explicitly choose replacement and repeat the browser login:

```sh
router-helper login-openai --replace
```

Replacement keeps the account's router ID, so its usage history, allowance
history, primary flag, and route order stay attached to it. Only the stored
tokens change.

### Sign in again

OpenAI can end an account's sign-in by rejecting its refresh token, for
example with `refresh_token_expired`. Since late 2026 this recurs every few
weeks on accounts with two-factor authentication. The router then marks the
account `reauthentication_required` and stops routing to it; once the other
accounts are exhausted, Codex reports only "exceeded retry limit" with a 429.

The account row then reads **SIGN-IN NEEDED**, and the menu shows
**Sign In Again as ...**. It runs `router-helper login-openai --replace`; sign
in as that account in the browser. Signing in as a different account adds
that account instead.

No existing Codex, ChatGPT app, browser-cookie, keyring, or `~/.codex/auth.json` state is read.

## Generate Codex configuration

```sh
router-helper sync-catalog
router-helper config
```

The generated snippet has this shape:

```toml
model_provider = "opencdx"
model_catalog_json = "/Users/USER/Library/Application Support/com.dodelidoo.opencdx/catalog.json"

[model_providers.opencdx]
name = "OpenCDX Router"
base_url = "http://127.0.0.1:17464/v1"
wire_api = "responses"
supports_websockets = false

[model_providers.opencdx.auth]
command = "/path/to/OpenCDX Router.app/Contents/Resources/router-helper"
args = ["token"]
timeout_ms = 5000
refresh_interval_ms = 300000
```

The provider ID is deliberately `opencdx`, rather than the generic `router`.
Codex records this ID in rollout metadata, which lets reconciliation identify
OpenCDX-routed work without confusing it with another custom proxy.

Copy it manually into `~/.codex/config.toml`. Do not add `requires_openai_auth = true`. The command returns a five-minute HMAC-authenticated local token. The loopback daemon removes that token and authenticates remotely with the separate device credential.

Codex must restart after a catalog file changes. The menu app and catalog endpoint report this explicitly. The reminder clears automatically when the helper observes a Codex process that started after the catalog was written; older running instances do not count. It can also be acknowledged manually from the menu.

Recent Codex versions run sessions in a long-lived app-server daemon that Codex installs and updates under `~/.codex/packages/app-server-daemon`. The `codex` command attaches to it, and the daemon reads the catalog only when it starts, so quitting and reopening `codex` keeps the old model list. While the daemon runs, the menu shows **Restart app server** with a **Restart** action, which asks for confirmation and runs `codex app-server daemon restart` through your login shell, so the daemon keeps your shell's `PATH` for MCP servers. The restart interrupts work in progress in every open Codex session. Running the same command in a terminal also clears the reminder within 15 seconds. The helper reports the newer of the `codex` command's version and the daemon's version to the router, because the daemon can update before the command does.

The helper checks the router catalog every minute. After a Codex upgrade, that sync refreshes each active account's native catalog using the newer detected version. The router preserves the newest successfully used discovery version per account across restarts; background and dashboard refreshes reuse it, and older devices cannot lower it. Refreshes for the same account run sequentially so an older response cannot overwrite an upgrade. If no real version is known yet, refreshes preserve the cached catalog until a helper reports one. Successful upstream refreshes can still remove models that OpenAI no longer lists.

## ChatGPT app bypass

The new ChatGPT desktop app shares Codex configuration. Selecting the
`opencdx` provider globally makes the app use custom-provider authentication;
native Chat, Work, and dots features depend on the app's native provider and
ChatGPT sign-in. Forwarding more Responses headers cannot restore those
client-side feature gates.

To use the app's native ChatGPT connection while routing CLI and IDE clients:

1. Quit **ChatGPT**, allowing any active work to finish first.
2. Choose **Launch ChatGPT** from the OpenCDX menu, below **Add OpenAI Account…**.
   **Settings → Open ChatGPT Without Routing** provides the same launch.
3. Sign in to ChatGPT on first use. Your cloud chats and dot belong to that
   ChatGPT account; the router's account pool is separate.
4. Use either launch button whenever starting ChatGPT. Opening it from the
   Dock or Finder does not supply the app-specific environment and can make
   it read the routed `~/.codex` configuration again. Disable ChatGPT's own
   launch-at-login option if it starts through that path.

The equivalent helper command is:

```sh
router-helper open-chatgpt --dry-run # Show paths; no files or app launch.
router-helper open-chatgpt
```

For a source checkout, without installing a companion build:

```sh
go run ./cmd/router-helper open-chatgpt
```

The command opens the **existing** `ChatGPT.app` in `/Applications` or
`~/Applications`, checks its new-app bundle identity, and refuses to launch
while it is running. It does not quit an app or create another instance.
ChatGPT Classic is not selected.

Only this launch gets `CODEX_HOME` pointing to
`~/Library/Application Support/com.dodelidoo.opencdx/chatgpt-home` (beside the
helper configuration when a custom `--config` is used). The initial config
selects `openai` and file-based native authentication. The app has its own
SQLite directory and starts its bundled app-server instead of reusing a
daemon from the routed home. No global environment variables, router settings,
`~/.codex/config.toml`, or existing credential files are changed or copied.
Later launches preserve the app's settings and sign-in in this separate home.

On ChatGPT 26.930.21537, live acceptance confirmed the dot became available
through this bypass; Chat/Work tabs did not return. The bypass restores the
native connection, but account and app feature availability still apply.

Local Codex histories, plugins, and custom settings in `~/.codex` are not
copied into the app home. Existing CLI and IDE sessions remain there. The
default Codex history import continues to scan only `~/.codex`; explicitly
importing this other home replaces this machine's previous reconciliation
snapshot, as described below.

App traffic goes directly to OpenAI using its own account, so it does not
benefit from router failover or the router's Ollama/OpenRouter picker. Work
and Codex still use the native account's allowance. OpenCDX cannot count
bypassed app requests as routed telemetry. Provider routing and account
allowance observation remain available for the clients using the router.

## Import Codex history

**Import Codex History…** in Settings previews and imports only the
default Codex home at `~/.codex`. Claude Code usage has its own
**Import Claude Code History…** in Settings; see [Claude Code](claude-code.md).
Before replacement it shows the resolved directory plus scanned-file and
routed/native request counts. It never discovers or combines other Codex homes.

The local scan extracts only UTC day, provider, model, routing classification,
request count, and input/cached/cache-write/output/reasoning token totals from
`sessions` and `archived_sessions`. Prompts, responses, credentials, paths,
and account identifiers are ignored. Routed/native classification comes from
Codex's durable `model_provider = "opencdx"` rollout metadata.

Use the helper directly when Codex runs with a custom `CODEX_HOME`:

```sh
router-helper reconcile-usage --codex-home /absolute/path/to/codex-home --dry-run
# Review the routed/native counts, then replace this machine’s telemetry:
router-helper reconcile-usage --codex-home /absolute/path/to/codex-home
```

The chosen directory is the complete reconciliation source. A successful run
replaces only the authenticated machine’s telemetry rather than merging it.
The first import adds that machine’s history; subsequent imports replace it.
Other machines’ usage and reconciliation metadata are preserved. Importing a
different home later replaces the same machine’s previous snapshot. The router keeps ingestion
source (reconciled or live proxy) separate from routing classification (routed
or native), so later reconciliations preserve the dashboard's routed/native
view.

The dashboard’s **Machine** filter applies to totals, charts, activity, and CSV
exports. New routed requests are attributed to the authenticated device, and
reconciled history is tagged with that same identity by the server. Names are
shown alongside device IDs so machines with identical names remain distinct.
Deleting an enrollment preserves its usage under its device ID; enrolling again
creates a new identity. Old usage remains under **Unknown device** because it
cannot be attributed retrospectively.

To rebuild attribution from local history, reset telemetry once, then reconcile
each machine’s own history. Do not reset between machines. Avoid importing the
same copied session history from multiple machines, which would count it once
for each importing device. Update the server before using this workflow; older
servers replace telemetry globally.

This deletes server telemetry for **every machine**, including imported usage and
allowance observations. It is available only in Settings, with confirmation;
reconciliation replaces **this machine’s** history only. To start the dashboard
counters over without changing local history, use
**Settings → Delete All Server History…** in the macOS app or run:

```sh
router-helper reset-telemetry
```

This removes only aggregate telemetry and reconciliation metadata from the
router. It leaves providers, devices, accounts, and all `~/.codex` and
`~/.claude` files intact. Claude Code usage keeps its own request-level
deduplication; Codex reconciliation never replaces it.

## Useful commands

| Command | Effect |
|---|---|
| `router-helper token` | Print only a short-lived local credential for Codex |
| `router-helper login-openai [--replace]` | Add an OpenAI account, or with `--replace` renew a registered one's sign-in |
| `router-helper status` | Read helper/menu status as JSON |
| `router-helper refresh-catalog` | Refresh providers, atomically download catalog |
| `router-helper restart-codex-app-server` | Restart Codex's app-server daemon so it loads the current catalog; interrupts running Codex work |
| `router-helper refresh-quotas` | Refresh account quotas |
| `router-helper reconnect` | Recheck remote connectivity |
| `router-helper reconcile-usage [--codex-home PATH] [--dry-run]` | Preview or replace this machine’s telemetry from one Codex history root |
| `router-helper reset-telemetry` | Reset router telemetry without changing local Codex or Claude Code history or router configuration |
| `router-helper claude-setup [--remove] [--apply]` | Preview or change the Claude Code settings entries; see [Claude Code](claude-code.md) |
| `router-helper claude-import [--dry-run]` | Import Claude Code usage from local transcripts; see [Claude Code](claude-code.md) |
| `router-helper open-dashboard` | Open the configured dashboard |
| `router-helper open-chatgpt [--dry-run]` | Open the installed new ChatGPT app with a separate native home; keep CLI/IDE routing |
| `router-helper quit` | Stop the user helper daemon |
| `router-helper config` | Print, but never install, the Codex TOML snippet |

## Uninstall

`scripts/uninstall-macos-app.sh` stops the helper, removes its three Keychain entries, and moves the app and its application-support folder to Trash. It deliberately does not read or change `~/.codex`, the Codex executable, or native Codex authentication. If Claude Code is connected, it first removes the OpenCDX entries from `~/.claude/settings.json` and restores the original status line. Remove the manually pasted provider snippet yourself if desired.

### Request timestamps and time ranges

The current helper preserves the original timestamp of each unique usage event.
The router uses these timestamps for hourly chart bars and applies its
viewer's selected reporting timezone to calendar days. Upgrade the router before importing
with the updated helper. Reconcile the same original Codex home to add timestamps
to older daily-only imports that already have machine attribution; do not reset
telemetry first in that case. For v1.2.0 upgrades with unattributed history, use
the one-time server reset and per-machine import procedure above. Other machines retain
their history and must be reconciled separately. See
[Dashboard timezone and time ranges](deployment.md#dashboard-timezone-and-time-ranges).

The telemetry bar chart includes small `↻` markers for observed weekly Codex
allowance window transitions. Hover or focus a marker for a preview; activate it
(or expand **cycle details**) for observation bounds and recorded input + output
tokens and requests through the next transition. Several transitions in one
chart bucket share a marker and count. Cycle totals cover the full interval,
independent of the chart date filter, and respect the selected machine. All times
use the selected viewing timezone. The activity heatmap has no reset markers.

Updated helpers import minimal weekly allowance observations from local rollout
history at the next usage reconciliation. Older helpers remain compatible but
cannot supply this history. Historical observations identify a machine, not the
billed account: account switches can resemble resets and multiple machines may
observe the same reset. These are inferred transitions, not a unique account
reset count. Future server quota polls retain account attribution; their cycle
totals include only usage whose account is still known. Reconciled history has
no account attribution and is excluded from those account totals. Main weekly
Codex windows supply these reset markers; five-hour and Spark limits are excluded
from weekly reset detection.

A reset deadline alone is not evidence of a reset. A subsequent window change
is required. Early transitions are bounded by adjacent observations; the chart
uses the first new observation as their marker time. Cycle totals are approximate
when boundaries are inferred, and daily-only records are excluded and flagged.
Cached input is included in token totals; these counts are not allowance billing
units. Clearing telemetry also clears the allowance observations.

### Allowance history overlay

On Telemetry, select **Show allowances** below the chart. It is off by default; the
browser remembers the toggle, selected window, and hidden accounts. Choose an
available window (for example, Weekly or 5 hours) and click account names to
show or hide their lines. A fixed right axis shows remaining allowance from
0–100%; the left axis continues to show tokens or requests. Bars are hourly,
daily, weekly, or monthly depending on the zoom level. Lines are labelled with
the provider's logo and the masked account email.

The line follows the visible window and timezone. Machine filtering changes
usage, never the account balance. Hover or focus a usage bucket to see usage
and nearby allowance readings, with the actual observation time. Token counts
are not allowance billing units, and activity outside this router can also
consume the same account balance.

Only account-attributed server polls supply the lines. Existing live weekly
readings remain available after migration; short-window history begins after
upgrading the router. Imported machine history cannot identify the billed
account and is excluded from the overlay. Only the main Codex rate-limit
windows are included; independently metered additional limits such as Spark
remain on Accounts. No allowance history is fabricated from token totals.

Readings are normally collected every five minutes. The chart does not extend
past the last observation or connect readings more than 15 minutes apart;
single readings appear as dots. Window transitions appear at the first observed
new balance, not an invented exact reset time. Clearing telemetry clears this
history too. No companion-app change is needed.
