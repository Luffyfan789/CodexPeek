<p align="center">
  <img src="AppResources/AppLogo.svg" width="94" alt="">
</p>

<h1 align="center">QuotaMile</h1>

<p align="center">
  <strong>Know your AI allowance at a glance.</strong><br>
  See your five-hour and weekly allowances, reset times and usage history from the Mac menu bar.<br>
  <sub>Formerly CodexPeek Community · Codex and optional Claude Code support</sub>
</p>

<p align="center">
  <strong><a href="https://github.com/Luffyfan789/QuotaMile/releases/latest">Download for Mac</a></strong> &nbsp;·&nbsp;
  <a href="#try-the-demo">Try the demo</a> &nbsp;·&nbsp;
  <a href="#build-from-source">Build from source</a> &nbsp;·&nbsp;
  <a href="Docs/PRIVACY.md">Privacy</a><br>
  <sub>macOS 14 or later &nbsp;·&nbsp; Apple silicon and Intel &nbsp;·&nbsp; <a href="LICENSE">MIT</a></sub>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/Images/codex-dark.png">
    <img src="Docs/Images/codex.png" width="372" alt="Codex menu with 72% left in the five-hour window, 56% left for the week, a saved API balance and cost estimates">
  </picture>
  <br><sub>The demo uses a sample account and fictional billing details.</sub>
</p>

**Read the bars from full to empty.** If Codex reports 28% used, the menu shows **72% left**. The small tick on the weekly bar marks how much time remains. In the example above, the fill goes past the tick, so there’s more allowance left than time left in the week.

QuotaMile labels cached readings, shows Spark separately when available, and flags live restrictions even if an individual window still has room. You can save an API credit balance and renewal date by hand for each account. Estimated renewals are marked **est.**

**QuotaMile 1.1.0 (unreleased source):** The current source selectively incorporates FuelPeek v1.1.3 pricing coverage and scan memory relief, with safer local Claude reset handling. See [the changelog](Docs/CHANGELOG.md) and [upstream attribution](Docs/ORIGIN.md). The existing downloadable release remains v1.0.0 under the CodexPeek Community name. Build the current source to use QuotaMile 1.1.0 and the new changes. The original bundle ID and support directory are deliberately retained, so existing profiles and saved billing details persist.

Only Codex is on by default. Claude Code and online price updates are optional. The app has no subscription, telemetry service or API key form.

## Install

Live Codex limits require the [Codex CLI](https://learn.chatgpt.com/docs/cli) signed in with a supported ChatGPT account. You can [try the demo](#try-the-demo) without signing in.

Download both the [universal ZIP](https://github.com/Luffyfan789/QuotaMile/releases/download/v1.0.0/CodexPeek-1.0.0-universal.zip) and the [SHA-256 checksum](https://github.com/Luffyfan789/QuotaMile/releases/download/v1.0.0/CodexPeek-1.0.0-universal.zip.sha256). Verify the ZIP in Terminal before opening it.

```sh
cd ~/Downloads
shasum -a 256 -c CodexPeek-1.0.0-universal.zip.sha256
```

If the result says **OK**, expand the ZIP, drag **CodexPeek Community.app** to Applications and open it. Click the gauge near the clock. There is no Dock icon. If verification fails, discard the download.

The app uses an ad-hoc signature and has no Apple notarization. macOS may block the downloaded app. Review [Apple’s guidance on apps from unidentified developers](https://support.apple.com/en-us/102445) or build from source.

### Build from source

Install Xcode with a Swift 6 toolchain. There are no external Swift package dependencies.

```sh
git clone https://github.com/Luffyfan789/QuotaMile.git
cd QuotaMile
./Scripts/build_app.sh
open ".build/QuotaMile.app"
```

The build stays inside this checkout. To install it, quit the older Community app and copy **QuotaMile.app** into Applications. Keep only one Community edition running at a time; their bundle identifier, settings and storage are shared deliberately. The separate upstream FuelPeek app is unaffected.

### Try the demo

Quit any running copy. If you installed the app in Applications, run this in Terminal.

```sh
open "/Applications/QuotaMile.app" --args --demo
```

For the old v1.0.0 release, use `open "/Applications/CodexPeek Community.app" --args --demo`. For a local build, use `open ".build/QuotaMile.app" --args --demo`. Explore **All**, **Codex**, **Claude** and **Usage History** with synthetic data. The demo skips CLI calls, account loading, log scans and network refreshes. Quit and reopen normally to see your own data.

<details>
<summary>See the combined Codex and Claude Code menu</summary>
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/Images/overview-dark.png">
    <img src="Docs/Images/overview.png" width="372" alt="Combined menu with separate Codex and Claude Code allowances and reset times">
  </picture>
</p>
</details>

## Using QuotaMile

| Action | Where to find it |
| --- | --- |
| Refresh limits | Use the circular arrow. Automatic refreshes run every five minutes. |
| Review model history | Open **Usage History** and choose a provider and date range. |
| Save or clear a credit balance | Choose **Codex → API credits → Update Billing Details…** while signed in. |
| Switch the account being monitored | Open the account menu on the Codex tab. It leaves the desktop app’s login alone. |
| Enable Claude Code | Choose **Settings → Show Providers → Claude Code**, then **Enable Claude local usage** for quota readings. |
| Change the menu bar gauge | Choose **Settings → Menu Bar Icon**. The selected provider stays enabled. |
| Enable daily price updates | Choose **Settings → Update Model Prices from GitHub**. Otherwise the app uses built-in or previously cached rates. |

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Docs/Images/history-dark.png">
    <img src="Docs/Images/history.png" width="860" alt="Usage History showing estimated API value and a daily breakdown by model for Codex and Claude Code">
  </picture>
</p>

**What the dollar amounts mean.** The balance is a saved reading from your API billing page. Token estimates approximate the value of logged work using known API prices or model-family reference rates for recognizable unlisted models. These fallback rates are illustrative, not verified list prices for the particular model; unknown namespaces and unsupported speed tiers remain unpriced. Your subscription charges, current credit balance and remaining quota are independent. Refreshing the menu never updates your saved balance or makes a purchase.

### Troubleshooting

- **No readings** — In Terminal, check `codex --version` and `codex login status`. Run `codex login` if needed. A key-only account may have no subscription windows.
- **CLI installed in a custom folder** — Quit the app and run `CODEX_CLI_PATH="$(command -v codex)" ".build/QuotaMile.app/Contents/MacOS/CodexPeek"`. Use absolute paths for `CODEX_CLI_PATH`, `CODEX_HOME` and `CLAUDE_CONFIG_DIR`.
- **No Claude limits** — After enabling the optional status line, restart Claude Code in a terminal and use it normally. Claude supplies the readings only for eligible sessions. The refresh button rereads local data.
- **Partial history** — Only retained sessions can be counted. Compressed Codex logs also require [zstd](https://facebook.github.io/zstd/), available with `brew install zstd`.
- **Missing menu icon** — Look for the gauge near the clock. On a crowded menu bar, try closing another menu bar icon or switching displays.

Read [privacy and removal instructions](Docs/PRIVACY.md) before enabling integrations. Report reproducible bugs using [Issues](https://github.com/Luffyfan789/QuotaMile/issues) with synthetic data. Use [Security](SECURITY.md) for sensitive reports.

## Development

[View the macOS test runs](https://github.com/Luffyfan789/QuotaMile/actions/workflows/ci.yml) or run the same core checks locally.

```sh
swift test --jobs 2
swift run CodexPeek --self-test
./Scripts/check_auth_watcher.sh
./Scripts/build_app.sh
./Scripts/check_app.sh
```

The last check needs a logged-in macOS desktop. It launches the packaged app with a temporary mock CLI, tests a temporary Claude configuration and opens the interactive demo. [Contributing](CONTRIBUTING.md) covers screenshots and release checks.

## Origin and license

QuotaMile is the independent **Community** edition (formerly CodexPeek Community) maintained by [Luffyfan789](https://github.com/Luffyfan789). It builds on [Navpreet Singh’s CodexPeek](https://github.com/20ns/FuelPeek/tree/bafc632587a7ebe39ff3a31fd5de25661a64716c), now FuelPeek. [See the source history and changes](Docs/ORIGIN.md).

[MIT](LICENSE) · Copyright © 2026 Navpreet Singh. This independent community project is unaffiliated with OpenAI, Anthropic or the upstream maintainer.
