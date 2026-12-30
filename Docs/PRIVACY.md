# What stays on your Mac

[Back to the README](../README.md)

QuotaMile (formerly CodexPeek Community) is a local menu bar app. It has no account service, analytics SDK or crash collector of its own. The normal app can contact services through the Codex CLI. Extra integrations are optional. To try the UI without reading your accounts or usage, launch with `--demo`.

## Data flow

| Feature | Reads and writes | Network behavior |
| --- | --- | --- |
| Codex limits | Starts `codex app-server --listen stdio://` in the selected Codex home. Requests account metadata and limit windows. It asks the CLI to skip the extra lookup for reset-credit details. Reads local sign-in metadata where present. | The signed-in CLI communicates with OpenAI and may renew its own login. QuotaMile does not send inference prompts. |
| Fallback limits | Checks recent session records and the profile’s saved snapshot if a live lookup fails. Expired windows disappear from fallback readings. | None beyond the attempted live lookup. |
| Usage History | Reads local Codex session logs, including archived sessions. Optional Claude Code history uses local project logs and older aggregate stats where available. | Parsing and cost estimates run locally. |
| Billing | Saves your organization label, amount, optional renewal day and save time. A digest derived from the profile and email identifies the record. | Manual entry only. The billing links open in your browser. |
| Claude Code | Off initially. Reads local plan metadata and project logs when enabled. An optional status-line helper saves only limit readings, reset times and observation time. | Does not request Claude login tokens or poll an Anthropic endpoint. Claude Code’s own network activity is separate. |
| Model prices | Built-in rates and model-family reference estimates work offline. Enabling updates checks [LiteLLM’s public pricing file](https://github.com/BerriAI/litellm/blob/main/model_prices_and_context_window.json) and caches rates. | An optional HTTPS GET to `raw.githubusercontent.com` contains no account or session payload. GitHub receives ordinary connection information such as your IP address. |

The [Codex app-server protocol](https://learn.chatgpt.com/docs/app-server) and [Claude Code status-line fields](https://code.claude.com/docs/en/statusline#rate-limit-usage) can change. Missing readings are unavailable, never a guarantee of a full allowance. A replayed or resetless Claude reading cannot replace a known reset window; an expired window stays unavailable until a later dated reading arrives. A true within-window reset is not inferred from an unverified local status-line drop. History follows each local log directory, so accounts that have shared a Codex home may share its past token history.

## Storage and permissions

**Treat the whole support directory as private.** It lives at `~/Library/Application Support/CodexPeek Community/`. The app creates private directories and files for this macOS user. They are not encrypted by QuotaMile. Backups and other software running as your user may be able to read them.

- `accounts.json` and `Profiles/` hold the profile list and optional managed Codex homes. Each managed home may contain real CLI credentials, configuration and logs.
- Snapshots may include an email, an account ID, plan information, reset times and quota data. The **Show Account Email** switch controls visibility in the menu. It has no effect on stored files.
- Session indexes and reports may include file paths, timestamps, model identifiers, request IDs, token totals, and estimates. The parser reads log lines that can contain prompts. It keeps usage metadata and counters without archiving transcripts.
- `Billing/` stores manual readings as JSON. The digest identifies the record. The contents are unencrypted. Use a nickname for an organization. Never enter payment card details, passwords, keys, cookies or tokens.
- App preferences use the macOS bundle ID `io.github.Luffyfan789.CodexPeek`. This legacy identifier and support-directory name are retained through the QuotaMile rename to keep existing data and preferences. The upstream app has a separate identity and support directory.

### Accounts and sign-in

The default profile reads `~/.codex` or an absolute `CODEX_HOME`. **Sign In** and **Add Account** ask Terminal to run the installed Codex CLI. macOS may ask for permission to automate Terminal. Login runs only when you choose one of those actions. The CLI handles authentication.

An extra account has a separate Codex home and uses [file-based credential storage](https://learn.chatgpt.com/docs/auth#credential-storage). Selecting a profile changes the monitor. **Open Codex** launches the installed OpenAI desktop app using its existing login. QuotaMile does not swap the desktop app’s credentials, restart it, edit its workspace preferences or log it out.

Only run a trusted CLI. The app searches your executable path and common local install folders. Set `CODEX_CLI_PATH` to the absolute path of your intended binary to override discovery.

### Optional Claude status line

After enabling Claude Code in Settings, choose **Enable Claude local usage** and read the confirmation. Setup writes to the Claude config directory, normally `~/.claude` or the value of `CLAUDE_CONFIG_DIR`.

| File | Purpose |
| --- | --- |
| `settings.json` | Adds or wraps the status-line command. An existing command continues to receive its original input. |
| `settings.json.codexpeek-community-backup` | First backup of existing settings, beside the resolved target if settings are symlinked. Keep it private. |
| `.codexpeek-community-statusline` | Private executable copy that accepts the status-line JSON on standard input. |
| `codexpeek-community-usage.json` | Last reported quota windows, per-window observation times and last dated resets for replay protection, without conversation text or credentials. |

Claude Code can include sensitive context in its status-line input. The helper parses the quota fields locally. If a previous status command is present, it still receives the full input, so review it before setup. Disabling the Claude tab stops scans in QuotaMile but does not uninstall the helper. After replacing the app, you can rerun setup to update the helper.

## Clearing data and uninstalling

1. Clear a saved reading from **API credits → Update Billing Details… → Clear saved details…**. To remove a managed profile, review its files first. **Remove Current Account…** deletes that profile’s managed home, including its saved login. The default Codex home stays in place. Historical indexes and cached reports may remain in the support folder until you clear it.
2. Turn off **Launch at Login** if enabled. To remove a Claude helper, quit Claude Code and restore only the previous `statusLine` setting from your backup. If there was no previous status line, remove just that entry. Preserve any other later settings changes. Once the command no longer references the helper, remove the helper, its usage cache and any backup you no longer need.
3. Quit QuotaMile and move **QuotaMile.app** (or **CodexPeek Community.app** for the previous release) to the Trash. For a complete local reset, review and then remove **only** the `CodexPeek Community` support folder and its preferences. Removing that folder deletes any managed logins and cached history. Leave your default Codex and Claude directories in place.

## Reporting problems

**Copy Debug Info** contains the app and OS version, provider flags, data source, stale status and integration flags. Review it before posting. Never upload authentication files, backups, raw logs, account details, real billing figures or unredacted screenshots. See [SECURITY.md](../SECURITY.md) for private reporting.
