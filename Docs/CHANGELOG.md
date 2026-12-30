# Community changelog

## 1.1.0 (unreleased source)

- Renamed the product to QuotaMile (formerly CodexPeek Community), retaining the existing Community bundle identifier and storage so profiles, saved balances and optional settings remain intact.
- Selectively adapted [FuelPeek v1.1.3](https://github.com/20ns/FuelPeek/tree/319f0825f93735fed4ca92a05db9757e94a35a01) pricing coverage, including GPT-6.x Cyber and Rosalind, GPT-5.x legacy models, Claude Opus/Sonnet 5.6, and historical Haiku IDs.
- Added clearly approximate family-reference pricing for recognizable unlisted models; preserve logged model names, exact known or opt-in feed rates, and unpriced unknown namespaces or unsupported tiers.
- Added local-only Claude quota replay/reset guards and regression fixtures. No OAuth endpoint, new provider, credentials or extra network access.
- Adopted log-scan idle-memory relief from upstream.
- Preserved Community branding, isolated profiles/storage, countdown UI, manually saved balances, and fixture-only tests.

## v1.0.0

- Initial independent Community source and macOS universal ZIP release.
