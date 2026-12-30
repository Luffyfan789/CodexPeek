# Source and changes

QuotaMile (formerly CodexPeek Community) is an independent edition of the Swift menu bar app originally developed by Navpreet Singh. The upstream project is now named [FuelPeek](https://github.com/20ns/FuelPeek).

The public source starts with the [MIT-licensed CodexPeek 1.0.19 revision](https://github.com/20ns/FuelPeek/tree/bafc632587a7ebe39ff3a31fd5de25661a64716c), commit `bafc632587a7ebe39ff3a31fd5de25661a64716c`. The [upstream license](https://github.com/20ns/FuelPeek/blob/bafc632587a7ebe39ff3a31fd5de25661a64716c/LICENSE) is preserved in [LICENSE](../LICENSE) and in the app bundle. This repository starts with a clean source snapshot. Version numbers for the Community edition are independent of upstream.

## What changed

The Community edition carries forward customizations originally made to a local CodexPeek 1.0.14 installation.

- Remaining allowance is consistent across the status gauge, quota bars, weekly pace marks, detail views and history.
- A per-account manual API balance includes a saved timestamp, a link to billing and an optional renewal day. Stale personal-plan dates can roll forward, with estimates identified in the UI.
- An independent bundle ID and local storage keep the edition separate. Profile selection monitors the chosen account without replacing the desktop app’s login.
- Optional Claude support uses a local status line and log parsing. Online prices are opt-in. There is no third provider or automatic helper replacement.
- The project includes a separate icon, an offline demo, fresh screenshots, additional Swift tests, local packaging and a test-only CI workflow.

No upstream maintainer credentials, release automations, binaries, local history, user configuration or real account screenshots are part of this source snapshot. Codex, ChatGPT and Claude Code belong to their respective owners. The installed tools and their services retain their own terms.

## Upstream compatibility refresh (unreleased Community source)

This source update selectively adapts changes from [FuelPeek v1.1.3](https://github.com/20ns/FuelPeek/tree/319f0825f93735fed4ca92a05db9757e94a35a01), official tag `v1.1.3`, exact commit `319f0825f93735fed4ca92a05db9757e94a35a01`. Credit for the upstream pricing-table coverage, family-reference pricing approach and log-scan memory relief belongs to Navpreet Singh and the FuelPeek project under the preserved MIT license.

The name QuotaMile is new; the Community edition retains its independent bundle identifier, storage, local-only Claude status-line integration, opt-in price updates, billing fields and remaining-quota UI. The upstream authoritative account-endpoint reset merge is not imported because it needs credential-backed network access; instead, this edition strengthens the local replay and reset guard. It does not add Anthropic OAuth polling, Antigravity support, desktop credential switching or upstream release automation. The upstream version number is not the Community version number.
